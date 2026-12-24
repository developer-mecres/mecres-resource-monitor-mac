// Runs macOS's `nettop` once for each reading of who uses the network: while
// the Network screen or its hover card shows, and once a minute for the
// Activity graph. Looks up host names for the addresses on
// screen. Needs no admin rights. Nothing is logged or sent.

import Darwin
import Foundation
import MonitorCore

@MainActor
final class NetReader {
    static let shared = NetReader()

    private var busy = false
    private let work = Worker("network list", limit: 30) // nettop is stopped after 5 seconds.
    private var before: (Date, [NetSample])?
    /// The latest reading, busiest first. Nil until the first one.
    private(set) var latest: [NetUse]?
    /// Host names by address, for those that have one.
    private(set) var names: [String: String] = [:]
    private var asked: Set<String> = []
    private var wantNames = false
    /// A few at a time: each lookup holds a thread until macOS gives up on it.
    private let lookups: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .utility
        return q
    }()
    private var waiting: [@MainActor () -> Void] = []
    /// Bytes each app moved since `takeMoved` was last called, by name.
    private var moved: [String: Double] = [:]
    private var measured = Date.distantPast
    /// How often the Activity graph needs a reading of its own.
    private static let measureSecs: TimeInterval = 60

    /// What each app moved since the last call, for the Activity graph. Takes
    /// a new reading in the background when nothing else did for a minute;
    /// its result comes with a later call.
    func takeMoved() -> [String: Double] {
        // A clock set back counts too, or it would wait until that time.
        if abs(Date().timeIntervalSince(measured)) >= NetReader.measureSecs {
            measured = Date()
            refresh(names: false) {}
        }
        defer { moved = [:] }
        return moved
    }

    /// Adds up what moved between two readings, by app name.
    private func addMoved(_ before: [NetSample], _ now: [NetSample]) {
        let bytes = NetProcs.moved(before: before, now: now)
        guard !bytes.isEmpty else { return }
        // nettop cuts long names; the process list has the whole ones.
        let names = Dictionary(ProcReader.read(paths: false).procs.map { ($0.pid, $0.name) }, uniquingKeysWith: { a, _ in a })
        for s in now {
            if let b = bytes[s.pid] { moved[names[s.pid] ?? s.name, default: 0] += b }
        }
    }

    /// Takes a new reading off the main thread, then calls `done`. `names`:
    /// also look up who the addresses are (only for what is on screen).
    func refresh(names: Bool = true, _ done: @escaping @MainActor () -> Void) {
        waiting.append(done)
        if names { wantNames = true }
        guard !busy else { return }
        busy = true
        work.replace = { [weak self] in self?.received(nil) }
        let pulse = work.renew()
        pulse.begin()
        DispatchQueue.global(qos: .utility).async {
            let samples = NetReader.run().flatMap(NetProcs.parse)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    pulse.rest()
                    if !pulse.retired { NetReader.shared.received(samples) }
                }
            }
        }
    }

    private func received(_ samples: [NetSample]?) {
        busy = false
        if let samples {
            let now = Date()
            measured = now
            // The Mac slept, or this is the first: nobody saw what happened.
            if let b = before, (0...Double(UsageHistory.gapSecs)).contains(now.timeIntervalSince(b.0)) { addMoved(b.1, samples) }
            // An old reading would average over the time nobody was looking.
            let prev = before.flatMap { now.timeIntervalSince($0.0) < 60 ? $0 : nil }
            latest = NetProcs.uses(before: prev?.1, now: samples, elapsed: prev.map { now.timeIntervalSince($0.0) } ?? 0)
            before = (now, samples)
            if wantNames { for a in (latest ?? []).compactMap(\.remotes.first) { resolve(a) } }
        } else {
            latest = []
        }
        wantNames = false
        let calls = waiting
        waiting = []
        for c in calls { c() }
    }

    private func resolve(_ address: String) {
        guard !asked.contains(address) else { return }
        if asked.count >= 1000 {
            asked = []
            names = [:]
        }
        asked.insert(address)
        lookups.addOperation {
            guard let name = NetReader.hostName(address) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { NetReader.shared.names[address] = name }
            }
        }
    }

    /// The text `nettop` prints for one reading; nil if it can't run.
    nonisolated static func run() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        p.arguments = ["-L", "1", "-x", "-n", "-J", "bytes_in,bytes_out"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch {
            Report.failed("nettop couldn't start", error)
            return nil
        }
        let pid = p.processIdentifier
        // Never left running: stopped if it hangs.
        let stop = DispatchWorkItem { _ = kill(pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: stop)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        stop.cancel()
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated static func hostName(_ address: String) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(address, nil, &hints, &res) == 0, let a = res else { return nil }
        defer { freeaddrinfo(res) }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(a.pointee.ai_addr, a.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD) == 0 else { return nil }
        return String(cString: host)
    }
}

/// The biggest installed apps, and the Downloads and Documents folders, for
/// the sidebar's storage card. Added up in the background at most once an
/// hour, and only when the card is first shown.
@MainActor
final class StorageSizes {
    static let shared = StorageSizes()

    struct Sizes: Sendable {
        var apps: [(String, UInt64)]
        /// Empty without Full Disk Access: macOS would ask out of the blue.
        var folders: [(String, UInt64)]
    }

    private(set) var sizes: Sizes?
    private var at = Date.distantPast
    private var running = false
    private let work = Worker("app size", limit: 60)

    func refreshIfOld(fullAccess: Bool) {
        guard !running, Date().timeIntervalSince(at) > 3600 else { return }
        running = true
        // Stuck on a folder: what was known stays, and it's tried in an hour.
        work.replace = { [weak self] in
            self?.at = Date()
            self?.running = false
        }
        let pulse = work.renew()
        pulse.begin()
        DispatchQueue.global(qos: .utility).async {
            let result = StorageSizes.scan(fullAccess: fullAccess, pulse)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    pulse.rest()
                    guard !pulse.retired else { return }
                    let s = StorageSizes.shared
                    s.sizes = result
                    s.at = Date()
                    s.running = false
                }
            }
        }
    }

    nonisolated private static func walk(_ folder: String, _ pulse: Pulse) -> FolderScan {
        let devices = Set([DiskLister.device(folder)].compactMap { $0 })
        return FolderSizer(root: folder, devices: devices).run(list: { try DiskLister.list($0, $1, beat: pulse.beat) }, cancelled: { pulse.retired }, progress: { _ in })
    }

    nonisolated private static func scan(fullAccess: Bool, _ pulse: Pulse) -> Sizes {
        let home = NSHomeDirectory()
        var apps: [(String, UInt64)] = []
        for folder in ["/Applications", home + "/Applications"] {
            for r in walk(folder, pulse).rows where r.kind != .files {
                apps.append((r.name.hasSuffix(".app") ? String(r.name.dropLast(4)) : r.name, r.bytes))
            }
        }
        apps.sort { $0.1 > $1.1 }
        let folders = fullAccess ? ["Downloads", "Documents"].map { ($0, walk(home + "/" + $0, pulse).total) } : []
        return Sizes(apps: Array(apps.prefix(5)), folders: folders)
    }
}
