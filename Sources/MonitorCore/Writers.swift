// Which app most likely caused a storage spike, without Endpoint Security.
//
// macOS keeps a running total of the bytes each process has written to disk
// since it started. The app reads those totals on each tick (for the user's
// own processes; others need root) and hands them here. When a spike fires
// we compare each process's total now with its total at the start of the
// spike window: the one that wrote the most in that time most likely filled
// the disk.
//
// It is a likely answer, not a certain one: the totals count writes to every
// disk, and a file can be written twice. So the app shows it as "Likely
// written by" and only names a process whose writes cover at least half of
// the drop. The exact answer (which process wrote which file) needs Apple's
// Endpoint Security permission.
//
// Process names are shown on screen only. They are never logged or sent.

public struct IoSample: Equatable, Sendable {
    public var pid: Int32
    /// When the process started, in any unit. With the pid it tells a reused
    /// pid apart from the old process.
    public var start: UInt64
    public var name: String
    /// Bytes written since the process started.
    public var written: UInt64

    public init(pid: Int32, start: UInt64, name: String, written: UInt64) {
        self.pid = pid
        self.start = start
        self.name = name
        self.written = written
    }
}

public struct LikelyWriter: Equatable, Sendable {
    public var name: String
    /// How many processes with this name wrote (an app's helpers).
    public var count: Int
    /// Bytes they wrote during the window.
    public var written: UInt64
    /// A second app that also wrote a lot, if any.
    public var also: (name: String, written: UInt64)?

    public static func == (a: LikelyWriter, b: LikelyWriter) -> Bool {
        a.name == b.name && a.count == b.count && a.written == b.written
            && a.also?.name == b.also?.name && a.also?.written == b.also?.written
    }
}

public enum WriterLimits {
    /// The writer must cover at least this share of the space lost.
    public static let minShare = 0.50
    /// A second writer is mentioned when it wrote at least this share too.
    public static let alsoShare = 0.25
    /// About this many readings are kept per window (plus the baseline and
    /// the newest), so the 5-minute window stays under 100 KB.
    public static let readingsPerWindow: UInt64 = 10
}

private struct Key: Hashable, Comparable {
    var pid: Int32
    var start: UInt64
    static func < (a: Key, b: Key) -> Bool { (a.pid, a.start) < (b.pid, b.start) }
}

public struct WriteTracker: Sendable {
    private var readings: [(at: UInt64, row: [Key: UInt64])] = []
    private var names: [Key: String] = [:]

    public init() {}

    public var count: Int { readings.count }

    public mutating func clear() {
        readings.removeAll()
        names.removeAll()
    }

    /// Kernel bookkeeping that writes for everyone; naming it tells nothing.
    static func isSystem(_ name: String) -> Bool {
        ["kernel_task", "launchd", "system", "idle"].contains(name.lowercased())
    }

    public mutating func record(at: UInt64, _ samples: [IoSample], windowSecs: UInt64) {
        if let last = readings.last, at < last.at { clear() } // Clock went backwards.
        var row: [Key: UInt64] = [:]
        row.reserveCapacity(samples.count)
        for s in samples where !WriteTracker.isSystem(s.name) && !s.name.isEmpty {
            let k = Key(pid: s.pid, start: s.start)
            row[k] = s.written
            if names[k] == nil { names[k] = s.name }
        }
        let spacing = max(windowSecs / WriterLimits.readingsPerWindow, 1)
        let n = readings.count
        if n >= 2, at &- readings[n - 2].at < spacing, at >= readings[n - 2].at {
            readings[n - 1] = (at, row)
        } else {
            readings.append((at, row))
        }
        let from = at >= windowSecs ? at - windowSecs : 0
        var drop = 0
        while readings.count - drop >= 2, readings[drop + 1].at <= from { drop += 1 }
        if drop > 0 { readings.removeFirst(drop) }
        if names.count > 4 * (readings.last?.row.count ?? 0) + 64 {
            var live = Set<Key>()
            for r in readings { live.formUnion(r.row.keys) }
            names = names.filter { live.contains($0.key) }
        }
    }

    /// The app that wrote the most since `from`, if its writes cover at least
    /// half of `drop` bytes. Nil until there are two readings.
    public func likely(from: UInt64, drop: UInt64) -> LikelyWriter? {
        let baseIdx = readings.lastIndex { $0.at <= from } ?? 0
        guard readings.count >= baseIdx + 2 else { return nil }
        let base = readings[baseIdx].row
        // Newest total of each process seen after the baseline, so one that
        // wrote and then quit still counts.
        var last: [Key: UInt64] = [:]
        for r in readings[(baseIdx + 1)...] {
            for (k, v) in r.row { last[k] = v }
        }
        // (count, total, shown name, biggest single writer)
        var byName: [String: (count: Int, total: UInt64, name: String, top: UInt64)] = [:]
        for (k, now) in last {
            // Not in the baseline: it started since, so its total began at 0.
            let was = base[k] ?? 0
            guard now > was, let name = names[k] else { continue }
            let wrote = now - was
            var e = byName[name.lowercased()] ?? (count: 0, total: 0, name: name, top: 0)
            e.count += 1
            e.total = e.total &+ wrote
            // Show the name as the busiest of them spells it, so it doesn't
            // change between alerts.
            if wrote > e.top || (wrote == e.top && name < e.name) {
                e.name = name
                e.top = wrote
            }
            byName[name.lowercased()] = e
        }
        let list = byName.values.sorted {
            $0.total != $1.total ? $0.total > $1.total : $0.name.lowercased() < $1.name.lowercased()
        }
        guard let top = list.first else { return nil }
        let need = { (share: Double) in max(Double(drop) * share, 1) }
        guard Double(top.total) >= need(WriterLimits.minShare) else { return nil }
        var also: (name: String, written: UInt64)?
        if list.count > 1, Double(list[1].total) >= need(WriterLimits.alsoShare) {
            also = (name: list[1].name, written: list[1].total)
        }
        return LikelyWriter(name: top.name, count: top.count, written: top.total, also: also)
    }
}
