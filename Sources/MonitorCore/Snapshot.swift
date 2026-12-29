import Foundation

// One reading of the whole system, taken by the sampler on each tick.
// Everything in MonitorCore is pure: no clocks, no OS calls, no threads.
// Time is passed in as seconds since 1970, which keeps it testable.

public struct Volume: Equatable, Sendable {
    /// The mount point, such as "/" or "/Volumes/Backup".
    public var id: String
    public var label: String
    public var free: UInt64
    public var total: UInt64

    public init(id: String, label: String, free: UInt64, total: UInt64) {
        self.id = id
        self.label = label
        self.free = free
        self.total = total
    }

    /// False for a volume with no disk behind it, such as Google Drive's: its
    /// free space is the startup disk's, so every spike there would be
    /// reported again for it. `device` is what the system says is mounted:
    /// "/dev/disk3s1" for a disk. No answer counts as a disk: a repeated
    /// alert is better than a missed one.
    public static func isOnDisk(device: String) -> Bool {
        device.isEmpty || device.lowercased().contains("disk")
    }

    public var usedPercent: Double {
        total == 0 ? 0 : Double(total &- min(free, total)) * 100 / Double(total)
    }
}

public struct Snapshot: Equatable, Sendable {
    public var at: UInt64
    public var cpuPercent: Double
    public var memUsed: UInt64
    public var memTotal: UInt64
    public var netDownBps: Double
    public var netUpBps: Double
    public var volumes: [Volume]
    /// GPU busy percent; nil when not read (off, or the Mac doesn't say).
    public var gpuPercent: Double?
    /// CPU temperature in degrees Celsius; nil when not read.
    public var tempC: Double?

    public init(at: UInt64 = 0, cpuPercent: Double = 0, memUsed: UInt64 = 0, memTotal: UInt64 = 0,
                netDownBps: Double = 0, netUpBps: Double = 0, volumes: [Volume] = [],
                gpuPercent: Double? = nil, tempC: Double? = nil) {
        self.gpuPercent = gpuPercent
        self.tempC = tempC
        self.at = at
        self.cpuPercent = cpuPercent
        self.memUsed = memUsed
        self.memTotal = memTotal
        self.netDownBps = netDownBps
        self.netUpBps = netUpBps
        self.volumes = volumes
    }

    public var memPercent: Double {
        memTotal == 0 ? 0 : Double(min(memUsed, memTotal)) * 100 / Double(memTotal)
    }

    public var memFree: UInt64 { memTotal > memUsed ? memTotal - memUsed : 0 }
}

/// Counter rates that never go negative or explode.
public enum Rates {
    /// A counter that went backwards (reset, wrap) gives 0, not a spike.
    public static func perSecond(prev: UInt64, now: UInt64, secs: Double) -> Double {
        guard secs > 0, now >= prev else { return 0 }
        return Double(now - prev) / secs
    }

    public static func cpuPercent(idlePrev: UInt64, totalPrev: UInt64, idleNow: UInt64, totalNow: UInt64) -> Double {
        guard totalNow > totalPrev, idleNow >= idlePrev else { return 0 }
        let total = Double(totalNow - totalPrev)
        let idle = Double(idleNow - idlePrev)
        return min(max((total - idle) * 100 / total, 0), 100)
    }
}

public enum Format {
    private static let kb = 1024.0

    /// "6.3 GB", "846 MB", "12 KB". Binary units, like Activity Monitor.
    public static func bytes(_ n: UInt64) -> String {
        let v = Double(n)
        // The number has the language's decimal separator; the unit is
        // translated ("Go" in French). English is unchanged.
        if v >= kb * kb * kb * kb { return L("{0} TB", LNum(v / (kb * kb * kb * kb), 1)) }
        if v >= kb * kb * kb { return L("{0} GB", LNum(v / (kb * kb * kb), 1)) }
        if v >= kb * kb { return L("{0} MB", LNum(v / (kb * kb), 0)) }
        if v >= kb { return L("{0} KB", LNum(v / kb, 0)) }
        return L("{0} B", String(n))
    }

    public static func mbps(_ bytesPerSec: Double) -> String {
        let v = max(bytesPerSec, 0) * 8 / 1_000_000
        return L("{0} Mbps", LNum(v, v >= 100 ? 0 : 1))
    }

    public static func percent(_ v: Double) -> String {
        let c = v.isFinite ? min(max(v, 0), 100) : 0
        return String(format: "%.0f%%", c)
    }

    /// "62°C", whole degrees.
    public static func temp(_ c: Double) -> String {
        guard c.isFinite else { return "-" }
        return String(format: "%.0f\u{00B0}C", c)
    }

    public static func window(_ secs: Int) -> String {
        // English always says "seconds" and "minutes" here (as before);
        // other languages get their plural forms.
        if secs < 60 { return LN("{0} seconds", "{0} seconds", secs) }
        if secs == 60 { return L("1 minute") }
        return LN("{0} minutes", "{0} minutes", secs / 60)
    }
}
