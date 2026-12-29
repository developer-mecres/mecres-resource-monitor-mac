// What each app used over the last week, for the Activity screen's graphs.
//
// Every ten seconds the app hands over one reading of the user's processes.
// They are added up per app and kept as one bucket a minute for the last
// hour and one per 15 minutes for the last seven days, so the memory and the
// file stay small however long the app runs.
//
// App names stay on this Mac: they are never logged or sent.
//
// `UsageHistory` is a value owned by the main actor. It has no locks and no
// shared state, so it can't race or deadlock.

import Foundation

/// One process at one moment, with its totals since it started.
public struct UsageReading: Equatable, Sendable {
    public var pid: Int32
    /// Start time, which tells a reused pid apart.
    public var start: UInt64
    public var name: String
    public var cpuSecs: Double
    /// Memory it uses, in bytes, swapped-out memory included.
    public var mem: UInt64
    public var written: UInt64

    public init(pid: Int32, start: UInt64, name: String, cpuSecs: Double = 0, mem: UInt64 = 0, written: UInt64 = 0) {
        self.pid = pid; self.start = start; self.name = name
        self.cpuSecs = cpuSecs; self.mem = mem; self.written = written
    }
}

/// A drive at one moment. `swap`: the size of the swap files on it.
public struct DriveNow: Equatable, Sendable {
    public var id: String
    public var free: UInt64
    public var swap: UInt64
    public init(id: String, free: UInt64, swap: UInt64 = 0) { self.id = id; self.free = free; self.swap = swap }
}

/// An app (its place in the name table) and how much: bytes, or percent.
/// Written as [app, amount] so the file stays small.
public struct AppUse: Codable, Equatable, Sendable {
    public var app: Int
    public var amount: Double

    public init(_ app: Int, _ amount: Double) { self.app = app; self.amount = amount }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        app = try c.decode(Int.self)
        amount = try c.decode(Double.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(app)
        try c.encode(amount)
    }
}

public struct DriveUse: Codable, Equatable, Sendable {
    public var id: String
    public var free: Double
    /// Space each app took since the bucket before. Less than zero when the
    /// swap files shrank.
    public var took: [AppUse]
}

/// What went over the network since the bucket before, in bytes.
public struct NetMoved: Codable, Equatable, Sendable {
    public var down = 0.0
    public var up = 0.0
    /// Each app's part, both ways together. Never more than `down` + `up`.
    public var apps: [AppUse] = []
}

public struct UsageBucket: Codable, Equatable, Sendable {
    public var at: UInt64
    /// CPU in percent of the whole Mac; in a 15-minute bucket, its busiest
    /// minute.
    public var cpu: Double
    public var cpuApps: [AppUse]
    /// Memory in use; in a 15-minute bucket, its fullest minute.
    public var mem: Double
    public var memApps: [AppUse]
    public var drives: [DriveUse]
    /// Nil in buckets from before the network was recorded.
    public var net: NetMoved?
}

public struct UsageHistory: Sendable {
    /// Time between two readings.
    public static let sampleSecs: UInt64 = 10
    /// A longer gap (sleep, the app was closed) starts the counting again.
    public static let gapSecs: UInt64 = 120
    public static let coarseSecs: UInt64 = 15 * 60
    /// A file bigger than this isn't ours.
    public static let maxFile = 8 * 1024 * 1024
    /// The swap files' place in the name table.
    public static let swapID = 0
    static let fineSecs: UInt64 = 60
    static let fineKeep = 62
    static let coarseKeep = 7 * 24 * 4 + 1
    static let weekSecs: UInt64 = 7 * 24 * 3600 + 15 * 60
    static let version = 1
    // What's kept per bucket: the biggest few, and nothing too small to see.
    static let memKeep = 20
    private static let mb = 1024.0 * 1024
    private static let memMin = 64 * mb
    private static let cpuKeep = 8
    private static let cpuMin = 1.0
    private static let tookKeep = 8
    private static let tookMin = mb
    private static let netKeep = 8
    private static let netMin = 64.0 * 1024

    private struct ProcKey: Hashable, Sendable {
        var pid: Int32
        var start: UInt64
    }

    private struct Totals: Sendable {
        var cpuSecs = 0.0
        var written: UInt64 = 0
    }

    /// What was counted since the last minute was closed.
    private struct Counting: Sendable {
        var from: UInt64 = 0
        /// CPU readings of the whole Mac.
        var cpuSum = 0.0
        var cpuCount = 0
        var cpuSecs: [Int: Double] = [:]
        var secs: UInt64 = 0
        var written: [Int: Double] = [:]
        /// Network readings of the whole Mac: bytes a second.
        var down = 0.0
        var up = 0.0
        var netCount = 0
        var netApps: [Int: Double] = [:]
    }

    private struct File: Codable {
        var version: Int
        var names: [String]
        var fine: [UsageBucket]
        var coarse: [UsageBucket]
    }

    private(set) var names: [String] = [Episode.swapName]
    private var byName: [String: Int] = [Episode.swapName.lowercased(): UsageHistory.swapID]
    /// One minute per bucket, oldest first.
    public private(set) var fine: [UsageBucket] = []
    /// One per 15 minutes, oldest first. The last one is still being filled.
    public private(set) var coarse: [UsageBucket] = []
    private var prev: [ProcKey: Totals] = [:]
    private var prevAt: UInt64?
    private var now = Counting()
    /// Each app's memory at the last reading.
    private var memNow: [Int: Double] = [:]
    /// The last 15-minute bucket is the moment the counting started: what
    /// comes next goes into one of its own, so growth has a point to start from.
    private var started = false
    /// Drives when the last minute was closed.
    private var drives: [String: DriveNow] = [:]

    public init() {}

    private mutating func id(_ name: String) -> Int {
        let key = name.lowercased()
        if let i = byName[key] { return i }
        names.append(name)
        byName[key] = names.count - 1
        return names.count - 1
    }

    public func name(_ id: Int) -> String { names.indices.contains(id) ? names[id] : "" }

    /// The biggest `keep` of at least `min`, biggest first.
    private static func biggest(_ all: [Int: Double], min: Double, keep: Int) -> [AppUse] {
        let big = all.filter { $0.value >= min }.map { AppUse($0.key, $0.value) }
        return Array(big.sorted(by: larger).prefix(keep))
    }

    private static func larger(_ a: AppUse, _ b: AppUse) -> Bool {
        abs(a.amount) != abs(b.amount) ? abs(a.amount) > abs(b.amount) : a.app < b.app
    }

    // MARK: Recording

    /// The CPU use of the whole Mac, at every tick.
    public mutating func cpu(_ percent: Double) {
        guard percent.isFinite else { return }
        now.cpuSum += Swift.min(Swift.max(percent, 0), 100)
        now.cpuCount += 1
    }

    /// The network speed of the whole Mac, in bytes a second, at every tick.
    public mutating func net(down: Double, up: Double) {
        guard down.isFinite, up.isFinite else { return }
        now.down += Swift.max(down, 0)
        now.up += Swift.max(up, 0)
        now.netCount += 1
    }

    /// Bytes apps moved over the network since the last call, by name.
    public mutating func netApps(_ moved: [String: Double]) {
        for (name, bytes) in moved where bytes.isFinite && bytes > 0 { now.netApps[id(name), default: 0] += bytes }
    }

    /// The network use of `secs` seconds. What was measured per app can come
    /// out a little above the total (the two are read at different moments);
    /// the apps are then scaled down, so the total is always right.
    private static func moved(_ n: Counting) -> NetMoved {
        guard n.netCount > 0 else { return NetMoved() }
        let secs = Double(n.secs) / Double(n.netCount)
        let down = n.down * secs, up = n.up * secs
        let named = n.netApps.values.reduce(0, +)
        guard named > 0 else { return NetMoved(down: down, up: up) }
        let share = Swift.min((down + up) / named, 1)
        return NetMoved(down: down, up: up, apps: biggest(n.netApps.mapValues { $0 * share }, min: netMin, keep: netKeep))
    }

    /// Whether it is time to call `record`.
    public func due(_ at: UInt64) -> Bool {
        guard let p = prevAt else { return true }
        return at < p || at - p >= UsageHistory.sampleSecs
    }

    /// Adds one reading. True when a minute was completed, so the graphs
    /// have something new to show.
    public mutating func record(at: UInt64, memUsed: UInt64, cores: Int, drives: [DriveNow], procs: [UsageReading]) -> Bool {
        var startOver = true
        var secs: UInt64 = 0
        if let p = prevAt {
            if at < p {
                // The clock went back: what's "later" now would never go away.
                fine.removeAll { $0.at >= at }
                coarse.removeAll { $0.at >= at }
            } else {
                secs = at - p
                startOver = secs > UsageHistory.gapSecs
            }
        }
        var seen: [ProcKey: Totals] = [:]
        seen.reserveCapacity(procs.count)
        memNow.removeAll(keepingCapacity: true)
        for p in procs {
            let app = id(p.name)
            memNow[app, default: 0] += Double(p.mem)
            let key = ProcKey(pid: p.pid, start: p.start)
            seen[key] = Totals(cpuSecs: p.cpuSecs, written: p.written)
            if startOver { continue }
            // One that wasn't there before started since: all of it counts.
            let was = prev[key] ?? Totals()
            if p.cpuSecs > was.cpuSecs { now.cpuSecs[app, default: 0] += p.cpuSecs - was.cpuSecs }
            if p.written > was.written { now.written[app, default: 0] += Double(p.written - was.written) }
        }
        prev = seen
        prevAt = at
        if startOver {
            // The whole Mac's CPU is known from the start; the apps' isn't.
            now = Counting(from: at, cpuSum: now.cpuSum, cpuCount: now.cpuCount)
            // Space lost while nobody was watching has no known cause: a
            // bucket without names keeps it apart from what comes next.
            close(at: at, mem: memUsed, cores: cores, drives: drives, start: true)
            return true
        }
        now.secs += secs
        guard sub(at, now.from) >= UsageHistory.fineSecs else { return false }
        close(at: at, mem: memUsed, cores: cores, drives: drives, start: false)
        return true
    }

    /// The busiest apps since the last minute was closed, in percent.
    private func busy(_ cores: Int) -> [AppUse] {
        guard now.secs > 0 else { return [] }
        let all = Double(now.secs) * Double(Swift.max(cores, 1))
        let share = now.cpuSecs.mapValues { Swift.min($0 / all * 100, 100) }
        return UsageHistory.biggest(share, min: UsageHistory.cpuMin, keep: UsageHistory.cpuKeep)
    }

    /// Who took `lost` bytes of a drive. The swap files' part is exact; the
    /// rest goes to the apps that wrote, never more than each wrote. What is
    /// given to an app is taken off `written`, so it isn't counted on two
    /// drives.
    static func split(lost: Double, swap: Double, written: inout [Int: Double]) -> [AppUse] {
        var out: [AppUse] = []
        if swap != 0 { out.append(AppUse(swapID, swap)) }
        let rest = Swift.max(lost - swap, 0)
        let total = written.values.reduce(0, +)
        guard rest > 0, total > 0 else { return out }
        let share = Swift.min(rest / total, 1)
        for (app, bytes) in written {
            let got = (bytes * share).rounded(.down)
            written[app] = bytes - got
            out.append(AppUse(app, got))
        }
        return out
    }

    private mutating func close(at: UInt64, mem: UInt64, cores: Int, drives list: [DriveNow], start: Bool) {
        let apps = busy(cores)
        let named = apps.reduce(0) { $0 + $1.amount }
        let mean = now.cpuCount > 0 ? now.cpuSum / Double(now.cpuCount) : 0
        var written = now.written
        var lost: [(drive: DriveNow, lost: Double, swap: Double)] = list.map { d in
            guard let p = drives[d.id] else { return (drive: d, lost: 0, swap: 0) }
            return (drive: d, lost: Double(p.free) - Double(d.free), swap: Double(d.swap) - Double(p.swap))
        }
        // The drive that lost most first: the big writes belong to it.
        lost.sort { $0.lost - $0.swap > $1.lost - $1.swap }
        let uses = lost.map { l -> DriveUse in
            let took = UsageHistory.split(lost: l.lost, swap: l.swap, written: &written)
                .filter { abs($0.amount) >= UsageHistory.tookMin }
                .sorted(by: UsageHistory.larger)
            return DriveUse(id: l.drive.id, free: Double(l.drive.free), took: Array(took.prefix(UsageHistory.tookKeep)))
        }
        let b = UsageBucket(at: at, cpu: Swift.min(Swift.max(mean, named), 100), cpuApps: apps, mem: Double(mem),
                            memApps: UsageHistory.biggest(memNow, min: UsageHistory.memMin, keep: UsageHistory.memKeep), drives: uses,
                            // At a start there is nothing before to count from.
                            net: start ? NetMoved() : UsageHistory.moved(now))
        drives = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        now = Counting(from: at)
        let fresh = started
        started = start
        addCoarse(b, fresh: start || fresh)
        fine.append(b)
        if fine.count > UsageHistory.fineKeep { fine.removeFirst(fine.count - UsageHistory.fineKeep) }
    }

    private mutating func addCoarse(_ b: UsageBucket, fresh: Bool) {
        let step = UsageHistory.coarseSecs
        guard !fresh, var o = coarse.last, o.at / step == b.at / step else {
            coarse.append(b)
            if coarse.count > UsageHistory.coarseKeep { coarse.removeFirst(coarse.count - UsageHistory.coarseKeep) }
            return
        }
        o.at = b.at
        if b.cpu > o.cpu { (o.cpu, o.cpuApps) = (b.cpu, b.cpuApps) }
        if b.mem > o.mem { (o.mem, o.memApps) = (b.mem, b.memApps) }
        if let n = b.net {
            var sum = o.net ?? NetMoved()
            sum.down += n.down
            sum.up += n.up
            for a in n.apps {
                if let k = sum.apps.firstIndex(where: { $0.app == a.app }) {
                    sum.apps[k].amount += a.amount
                } else {
                    sum.apps.append(a)
                }
            }
            o.net = sum
        }
        for d in b.drives {
            guard let i = o.drives.firstIndex(where: { $0.id == d.id }) else {
                o.drives.append(d)
                continue
            }
            o.drives[i].free = d.free
            for t in d.took {
                if let k = o.drives[i].took.firstIndex(where: { $0.app == t.app }) {
                    o.drives[i].took[k].amount += t.amount
                } else {
                    o.drives[i].took.append(t)
                }
            }
        }
        coarse[coarse.count - 1] = o
    }

    // MARK: Alerts

    /// The app behind a memory or CPU alert that fired now, for its details.
    public func cause(memory: Bool, cores: Int) -> Detail? {
        guard memory else {
            // The current minute, or the last one while this has just begun.
            let live = now.secs >= UsageHistory.fineSecs / 2 ? busy(cores) : []
            guard let top = live.first ?? fine.last?.cpuApps.first else { return nil }
            return Detail(N_("Used most"), "\(name(top.app)), \(Format.percent(top.amount))")
        }
        // Compared with two minutes ago, so a jump just now is seen whole.
        if let before = fine.count >= 2 ? fine[fine.count - 2] : fine.last {
            let was = Dictionary(before.memApps.map { ($0.app, $0.amount) }, uniquingKeysWith: { a, _ in a })
            var grew: [Int: Double] = [:]
            for (app, mem) in memNow { grew[app] = mem - (was[app] ?? 0) }
            if let top = UsageHistory.biggest(grew, min: 1024 * UsageHistory.mb, keep: 1).first {
                return Detail(N_("Grew most"), "\(name(top.app)), +\(Format.bytes(UInt64(top.amount)))")
            }
        }
        guard let top = UsageHistory.biggest(memNow, min: UsageHistory.memMin, keep: 1).first else { return nil }
        return Detail(N_("Uses most"), "\(name(top.app)), \(Format.bytes(UInt64(top.amount)))")
    }

    // MARK: The file

    /// The file's contents. Names no bucket uses any more are dropped first.
    public mutating func save() -> Data? {
        forgetNames()
        return try? JSONEncoder().encode(File(version: UsageHistory.version, names: names, fine: fine, coarse: coarse))
    }

    private mutating func forgetNames() {
        var new = [UsageHistory.swapID: UsageHistory.swapID]
        var kept = [Episode.swapName]
        let old = names
        func keep(_ app: Int) -> Int {
            if let n = new[app] { return n }
            kept.append(old.indices.contains(app) ? old[app] : "")
            new[app] = kept.count - 1
            return kept.count - 1
        }
        func moved(_ list: [AppUse]) -> [AppUse] { list.map { AppUse(keep($0.app), $0.amount) } }
        func moved(_ list: [UsageBucket]) -> [UsageBucket] {
            list.map { b in
                var b = b
                b.cpuApps = moved(b.cpuApps)
                b.memApps = moved(b.memApps)
                for i in b.drives.indices { b.drives[i].took = moved(b.drives[i].took) }
                if let n = b.net { b.net?.apps = moved(n.apps) }
                return b
            }
        }
        func moved(_ map: [Int: Double]) -> [Int: Double] {
            var out: [Int: Double] = [:]
            for (app, v) in map { out[keep(app)] = v }
            return out
        }
        fine = moved(fine)
        coarse = moved(coarse)
        now.cpuSecs = moved(now.cpuSecs)
        now.written = moved(now.written)
        now.netApps = moved(now.netApps)
        memNow = moved(memNow)
        names = kept
        byName = Dictionary(kept.enumerated().map { ($0.element.lowercased(), $0.offset) }, uniquingKeysWith: { a, _ in a })
    }

    /// Reads the file. Nil when it is damaged; the caller then starts with
    /// an empty history.
    public static func load(_ data: Data, now: UInt64) -> UsageHistory? {
        guard data.count <= maxFile, let f = try? JSONDecoder().decode(File.self, from: data),
              f.version == version, f.names.first == Episode.swapName else { return nil }
        func known(_ list: [AppUse]) -> Bool {
            list.allSatisfy { f.names.indices.contains($0.app) && $0.amount.isFinite && abs($0.amount) < 1e18 }
        }
        func sane(_ v: Double) -> Bool { v.isFinite && v >= 0 && v < 1e18 }
        func good(_ b: UsageBucket) -> Bool {
            guard b.at <= now, sub(now, b.at) <= weekSecs, sane(b.cpu), sane(b.mem) else { return false }
            guard known(b.cpuApps), known(b.memApps) else { return false }
            if let n = b.net, !(sane(n.down) && sane(n.up) && known(n.apps)) { return false }
            return b.drives.allSatisfy { sane($0.free) && known($0.took) }
        }
        func tidy(_ list: [UsageBucket], _ keep: Int) -> [UsageBucket] {
            var out: [UsageBucket] = []
            for b in list.filter(good).sorted(by: { $0.at < $1.at }) where b.at != out.last?.at { out.append(b) }
            return Array(out.suffix(keep))
        }
        var h = UsageHistory()
        h.fine = tidy(f.fine, fineKeep)
        h.coarse = tidy(f.coarse, coarseKeep)
        h.names = f.names
        h.byName = Dictionary(f.names.enumerated().map { ($0.element.lowercased(), $0.offset) }, uniquingKeysWith: { a, _ in a })
        return h
    }
}
