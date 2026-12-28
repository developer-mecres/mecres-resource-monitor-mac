// Reading GPU use and CPU temperature from what macOS reports (owner,
// 21 Dec). The app does the IOKit calls; the parsing is here so it is tested.
//
// GPU: every IOAccelerator in the I/O Registry has "PerformanceStatistics";
// Apple silicon and recent Intel/AMD drivers put "Device Utilization %"
// there, older drivers "GPU Activity(%)". No admin rights are needed.
//
// Temperature: macOS has no public API. On Apple silicon the die sensors
// are HID services ("PMU tdie1", "SOC MTR Temp Sensor0"...); on Intel the
// SMC keys TC0P / TC0D hold the CPU temperature as a signed 8.8 number.

public enum GPUStats {
    public static let keys = ["Device Utilization %", "GPU Activity(%)"]

    /// The busy percent in one accelerator's PerformanceStatistics.
    public static func utilization(_ stats: [String: Any]) -> Double? {
        for k in keys {
            guard let v = stats[k] else { continue }
            let d: Double?
            switch v {
            case let n as Double: d = n
            case let n as Int: d = Double(n)
            case let n as Int64: d = Double(n)
            case let n as UInt64: d = Double(n)
            case let n as Float: d = Double(n)
            default: d = nil
            }
            if let d, d.isFinite, d >= 0 { return min(d, 100) }
        }
        return nil
    }

    /// Several GPUs (an Intel Mac with two): the busiest one.
    public static func combine(_ values: [Double]) -> Double? { values.max() }
}

public enum Thermal {
    /// Apple silicon CPU die sensors, matched without case.
    public static let cpuSensorNames = ["pmu tdie", "soc mtr temp"]

    /// Readings outside this are a sensor that isn't wired up, or garbage.
    public static func plausible(_ c: Double) -> Bool { c.isFinite && c > 5 && c < 130 }

    /// The average of the CPU die sensors; nil when none reads.
    public static func cpuAverage(_ sensors: [(name: String, celsius: Double)]) -> Double? {
        let v = sensors.filter { s in
            let n = s.name.lowercased()
            return cpuSensorNames.contains { n.contains($0) } && plausible(s.celsius)
        }.map(\.celsius)
        guard !v.isEmpty else { return nil }
        return v.reduce(0, +) / Double(v.count)
    }

    /// SMC "sp78": a signed fixed-point number with 8 fraction bits.
    public static func sp78(_ hi: UInt8, _ lo: UInt8) -> Double {
        Double(Int16(bitPattern: UInt16(hi) << 8 | UInt16(lo))) / 256
    }

    /// An SMC key such as "TC0P" as the 32-bit number the SMC expects.
    public static func fourCC(_ s: String) -> UInt32 {
        var v: UInt32 = 0
        for b in s.utf8.prefix(4) { v = v << 8 | UInt32(b) }
        return v
    }
}
