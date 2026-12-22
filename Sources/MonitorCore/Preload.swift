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
