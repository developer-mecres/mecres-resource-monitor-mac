// Brings stuck background work and a stuck window back. See docs/WATCHDOG.md.
//
// Each background module has a `Worker`: its pulse, its limit and what to do
// when it hangs. `WorkGuard` checks them all on every reading. macOS can't
// cancel a file call that hangs, so a stuck module is given up: its pulse is
// retired, which makes it change nothing more if it ever comes back, and the
// module starts again.
//
// The main thread can't look after itself, so `MainGuard` has one small
// thread that asks it for a sign of life every few seconds.
//
// Thread safety: workers and WorkGuard belong to the main actor; a pulse and
// `Away` have locks of their own, held for a few instructions only.

import AppKit
import MonitorCore

@MainActor
final class Worker {
    /// Shown in the log line, so never a path or a name from the Mac.
    let name: String
    private(set) var pulse = Pulse()
    private var minder: Minder
    /// Starts the module again. The old pulse is retired by then.
    var replace: (@MainActor () -> Void)?

    /// `limit`: the longest one healthy step can take, in seconds.
    init(_ name: String, limit: Double) {
        self.name = name
        minder = Minder(limit: limit)
        WorkGuard.shared.add(self)
    }

    /// A pulse for work that starts now. Whatever had the old one is retired.
    func renew() -> Pulse {
        pulse.retire()
        pulse = Pulse()
        return pulse
    }

    func check(passed: Double) {
        switch minder.check(pulse, passed: passed) {
        case .fine: break
        case .nudge: Report.log("warn", "The \(name) work seems stuck")
        case .replace:
            Report.log("error", "The \(name) work was stuck and was started again")
            _ = renew()
            replace?()
        }
    }
}

@MainActor
final class WorkGuard {
    static let shared = WorkGuard()

    private struct Weak { weak var worker: Worker? }
    private var list: [Weak] = []
    private var last = ProcessInfo.processInfo.systemUptime

    fileprivate func add(_ w: Worker) {
        list.removeAll { $0.worker == nil }
        list.append(Weak(worker: w))
    }

    /// On every reading; takes a few locks when all is well.
    func check() {
        let now = ProcessInfo.processInfo.systemUptime // Stands still while the Mac sleeps.
        let passed = now - last
        last = now
        for w in list.compactMap(\.worker) { w.check(passed: passed) }
    }
}

/// Open while the main thread waits for something only the user can end,
/// such as macOS' question whether the app may use the keychain.
enum Away {
    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add(_ d: Int) { lock.lock(); n += d; lock.unlock() }
        var any: Bool { lock.lock(); defer { lock.unlock() }; return n > 0 }
    }

    private static let count = Count()
    static var now: Bool { count.any }

    static func during<T>(_ work: () -> T) -> T {
        count.add(1)
        defer { count.add(-1) }
        return work()
    }
}

/// Asks the main thread for a sign of life.
final class MainPing: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting = false

    /// True when the last question was answered. Then asks the next one; one
    /// that is still open isn't asked twice.
    func answered() -> Bool {
        lock.lock()
        let open = waiting
        waiting = true
        lock.unlock()
        if open { return false }
        // Also answered while a menu, a drag or a message box is open.
        let modes = [CFRunLoopMode.commonModes.rawValue, "NSModalPanelRunLoopMode" as CFString, "NSEventTrackingRunLoopMode" as CFString] as CFArray
        CFRunLoopPerformBlock(CFRunLoopGetMain(), modes) { [self] in
            lock.lock()
            waiting = false
            lock.unlock()
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        return true
    }
}

enum MainGuard {
    static let every = 15.0
    /// Tells the new copy not to open its window.
    static let quietFlag = "--quiet"

    /// Starts looking after the main thread. Call once.
    static func start() {
        let t = Thread {
            let ping = MainPing()
            var watch = HangWatch()
            var last = ProcessInfo.processInfo.systemUptime
            while true {
                Thread.sleep(forTimeInterval: every)
                let now = ProcessInfo.processInfo.systemUptime
                let step = watch.check(answered: ping.answered(), away: Away.now, passed: now - last)
                last = now
                guard step != .none else { continue }
                CrashCapture.writeHang()
                if step == .reportAndRestart { startAgain() }
            }
        }
        t.name = "main guard"
        t.stackSize = 256 * 1024
        t.qualityOfService = .utility
        t.start()
    }

    /// Opens a new copy once this one is gone, and ends this one. A normal
    /// quit would wait for the thread that hangs.
    private static func startAgain() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The path is an argument, never part of the script.
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open -g \"$2\" --args \(quietFlag)",
                       "sh", String(getpid()), Bundle.main.bundlePath]
        do { try p.run() } catch { return }
        _exit(1)
    }
}
