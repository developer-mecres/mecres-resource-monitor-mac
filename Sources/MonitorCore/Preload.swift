// Rules for reading the Disks screen's folder sizes before it is opened:
// only while the Mac isn't busy, and using a small share of the CPU.
// Pure logic; the app does the sleeping (DiskPreloader).

public enum PreloadRules {
    /// The whole Mac's CPU use at which the preload pauses.
    public static let cpuCeiling = 65.0
    /// The share of one thread the preload may use. One thread is at most
    /// one core, so this is also at most 25% of the whole Mac.
    public static let share = 0.25
    /// How long preloaded sizes are reused, in seconds.
    public static let maxAge = 3600.0

    /// No reading counts as busy.
    public static func cpuAllows(_ cpu: Double?) -> Bool {
        guard let c = cpu, c.isFinite else { return false }
        return c < cpuCeiling
    }

    /// The rest owed after `work` seconds of work, to stay within `share`.
    public static func rest(afterWorking work: Double) -> Double {
        guard work.isFinite, work > 0 else { return 0 }
        return work * (1 - share) / share
    }

    public static func isFresh(age: Double) -> Bool { age >= 0 && age < maxAge }

    /// The longest wait between two readings nobody looked at, in seconds.
    public static let maxWait = 24 * 3600.0

    /// How long to wait before reading everything again, when the Disks
    /// screen wasn't opened during the last `unused` readings: 1, 2, 4 ...
    /// up to 24 hours, so a disk isn't read every hour for nobody.
    public static func wait(unused: Int) -> Double {
        min(maxAge * Double(1 << min(max(unused - 1, 0), 10)), maxWait)
    }

    /// Asking macOS for Full Disk Access opens a protected file, so while
    /// it's off the question is asked at most this often, in seconds.
    public static let askEvery = 60.0

    /// `since`: seconds since it was last asked; nil when it wasn't yet.
    public static func mayAsk(since: Double?) -> Bool {
        guard let s = since else { return true }
        return s < 0 || s >= askEvery
    }
}

/// Collects the rest owed, so the app sleeps now and then instead of for a
/// few microseconds after every folder.
public struct DutyCycle: Sendable {
    public static let minSleep = 0.02
    /// One very slow folder (mostly waiting for the disk) never stalls longer.
    public static let maxSleep = 5.0
    private var owed = 0.0

    public init() {}

    /// Adds `work` seconds; returns how long to sleep now (0: not yet).
    public mutating func worked(_ work: Double) -> Double {
        owed += PreloadRules.rest(afterWorking: work)
        guard owed >= DutyCycle.minSleep else { return 0 }
        defer { owed = 0 }
        return min(owed, DutyCycle.maxSleep)
    }
}
