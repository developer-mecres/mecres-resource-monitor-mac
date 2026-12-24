// Notices a background module that is stuck, and says what to do about it.
// See docs/WATCHDOG.md. The same rules as on Windows.
//
// The code doing the work shares a `Pulse` with whoever looks after it. It
// says when it starts and stops working, and beats after each small step. A
// resting module is never stuck, however long it rests. A `Minder` compares
// the pulse with what it saw last time: work with no beat for too long is
// first noted (`nudge`), and if that lasts the module is given up and
// replaced (`replace`).
//
// Thread safety: the pulse has a lock of its own that is held for a few
// instructions and never while anything else is called, so watching a module
// can't race or deadlock. A `Minder` has one owner.
//
// Time comes in as "how long since the last check", and one check never
// counts for more than `maxStep`, so a Mac that slept for a night doesn't
// make a healthy module look stuck.

import Foundation

/// Shared between the working code and its minder.
public final class Pulse: @unchecked Sendable {
    private let lock = NSLock()
    private var working = false
    private var beats: UInt64 = 0
    private var given = false

    public init() {}

    /// Work starts now.
    public func begin() { lock.lock(); working = true; beats &+= 1; lock.unlock() }

    /// Still getting somewhere.
    public func beat() { lock.lock(); beats &+= 1; lock.unlock() }

    /// Waiting for something to do.
    public func rest() { lock.lock(); working = false; lock.unlock() }

    /// Something else has taken over. This work must change nothing more and end.
    public func retire() { lock.lock(); given = true; lock.unlock() }

    public var retired: Bool { lock.lock(); defer { lock.unlock() }; return given }

    var now: (working: Bool, beats: UInt64) { lock.lock(); defer { lock.unlock() }; return (working, beats) }
}

/// What to do about a module.
public enum Verdict: Equatable, Sendable {
    case fine
    /// Stuck. Said once per hang.
    case nudge
    /// Still stuck: retire it and start again.
    case replace
}

/// Looks after one module.
public struct Minder: Sendable {
    /// The most one check adds, in seconds, whatever the clock says.
    public static let maxStep = 30.0
    /// After a replacement, the next one waits this long. Doubles every time.
    public static let againFirst = 300.0
    /// But never longer than this.
    public static let againMax = 86_400.0

    private let limit: Double
    private var beats: UInt64 = 0
    private var still = 0.0
    private var nudged = false
    private var replaced = 0
    private var sinceReplaced = 0.0

    /// `limit`: the longest a healthy step can take, in seconds.
    public init(limit: Double) { self.limit = max(limit, 0.001) }

    /// Call regularly, with the seconds since the last call.
    public mutating func check(_ pulse: Pulse, passed: Double) -> Verdict {
        let p = passed.isFinite ? min(max(passed, 0), Minder.maxStep) : 0
        sinceReplaced += p
        let now = pulse.now
        if !now.working || now.beats != beats {
            beats = now.beats
            still = 0
            nudged = false
            if sinceReplaced >= Minder.againMax { replaced = 0 } // A good day: the past is forgotten.
            return .fine
        }
        still += p
        if still >= limit, !nudged {
            nudged = true
            return .nudge
        }
        if still >= limit * 2, mayReplace {
            replaced += 1
            sinceReplaced = 0
            still = 0
            nudged = false
            return .replace
        }
        return .fine
    }

    /// Each replacement leaves stuck work behind, so something that hangs
    /// every time is tried less and less often.
    private var mayReplace: Bool {
        guard replaced > 0 else { return true }
        return sinceReplaced >= min(Minder.againFirst * Double(1 << min(replaced - 1, 20)), Minder.againMax)
    }
}

/// What to do about the app's main thread.
public enum HangStep: Equatable, Sendable { case none, report, reportAndRestart }

/// Looks after the main thread, from another one.
public struct HangWatch: Sendable {
    /// A copy that hangs sooner than this after its start isn't started
    /// again, so a hang at every start can't go round in circles.
    public static let settled = 600.0

    private let pulse = Pulse()
    private var minder: Minder
    private var up = 0.0

    /// Silent for `limit` seconds is noted; for twice as long is a hang.
    public init(limit: Double = 60) {
        minder = Minder(limit: limit)
        pulse.begin()
    }

    /// `answered`: the main thread did something since the last call.
    /// `away`: it waits for something only the user can end.
    public mutating func check(answered: Bool, away: Bool, passed: Double) -> HangStep {
        up += passed.isFinite ? max(passed, 0) : 0
        if answered || away { pulse.beat() }
        guard minder.check(pulse, passed: passed) == .replace else { return .none }
        return up >= HangWatch.settled ? .reportAndRestart : .report
    }
}
