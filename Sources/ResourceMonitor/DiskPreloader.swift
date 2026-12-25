// Reads the startup drive's folder sizes before the Disks screen is opened:
// at background priority, resting three quarters of the time, and pausing
// while the Mac is busy. Opening the screen lifts the limit and the screen
// takes over what has been read so far.
//
// Only with Full Disk Access: without it macOS would ask the user for
// Desktop, Documents and Downloads out of the blue.

import Foundation
import MonitorCore

/// What the main actor tells a preload's thread.
final class PreloadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var limited = true
    private var busy = false

    var isLimited: Bool {
        get { lock.lock(); defer { lock.unlock() }; return limited }
        set { lock.lock(); limited = newValue; lock.unlock() }
    }

    var isBusy: Bool {
        get { lock.lock(); defer { lock.unlock() }; return busy }
        set { lock.lock(); busy = newValue; lock.unlock() }
    }

    /// Sleeps the rest that is owed, and for as long as the Mac is busy.
    /// Returns early once the limit is lifted or the scan is cancelled.
    func pause(_ seconds: Double, cancelled: () -> Bool) {
        var left = seconds
        while !cancelled() && isLimited && (left > 0 || isBusy) {
            let step = isBusy ? 0.5 : min(left, 0.1)
            Thread.sleep(forTimeInterval: step)
            left -= step
        }
    }
}

@MainActor
final class DiskPreloader {
    static let shared = DiskPreloader()

    private let scanner = DiskScanner()
    private let gate = PreloadGate()
    /// The drive read, and what was found so far.
    private(set) var mount: String?
    private(set) var scan: FolderScan?
    private(set) var finishedAt: Date?
    private(set) var running = false
    private var paneActive = false
    /// Readings finished since the Disks screen was last open.
    private var unused = 0
    /// When Full Disk Access was last asked for, in seconds since startup.
    private var askedAt: Double?
    private var onUpdate: (@MainActor (FolderScan) -> Void)?

    var isFresh: Bool { finishedAt.map { PreloadRules.isFresh(age: Date().timeIntervalSince($0)) } ?? false }

    /// Old enough to read again; later each time nobody looked.
    private var isDue: Bool {
        guard let f = finishedAt else { return true }
        let age = Date().timeIntervalSince(f)
        return age < 0 || age >= PreloadRules.wait(unused: unused)
    }

    /// Called on every reading. `allowed` is only asked before starting, at
    /// most once a minute.
    func tick(cpu: Double, volumes: [Volume], allowed: () -> Bool) {
        gate.isBusy = !PreloadRules.cpuAllows(cpu)
        guard !running, !paneActive, !gate.isBusy,
              let v = volumes.first(where: { $0.id == "/" }) ?? volumes.first,
              mount != v.id || isDue else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard PreloadRules.mayAsk(since: askedAt.map { now - $0 }) else { return }
        askedAt = now
        guard allowed() else { return }
        mount = v.id
        scan = FolderScan(path: v.id)
        finishedAt = nil
        running = true
        gate.isLimited = true
        scanner.start(folder: v.id, mount: v.id, gate: gate) { [weak self] s in self?.received(s) }
    }

    private func received(_ s: FolderScan) {
        scan = s
        if s.done {
            running = false
            finishedAt = Date()
            unused = paneActive ? 0 : unused + 1
        }
        onUpdate?(s)
    }

    /// The Disks screen is showing.
    func paneShown() {
        paneActive = true
        unused = 0
    }

    /// The screen takes over a running preload: full speed from now.
    func lift(_ update: @escaping @MainActor (FolderScan) -> Void) {
        onUpdate = update
        gate.isLimited = false
    }

    /// The screen was left: back within the limit.
    func paneHidden() {
        paneActive = false
        onUpdate = nil
        gate.isLimited = true
    }

    /// The user's own scan comes first. Finished results are kept.
    func cancel() {
        guard running else { return }
        scanner.cancel()
        running = false
        onUpdate = nil
        scan = nil
        mount = nil
    }
}
