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
    /// Memory it uses, in RAM or in the swap files.
    public var memory: UInt64
    /// Processor time since it started, in seconds.
    public var cpuSecs: Double

    public init(pid: Int32, start: UInt64, name: String, written: UInt64, memory: UInt64 = 0, cpuSecs: Double = 0) {
        self.pid = pid
        self.start = start
        self.name = name
        self.written = written
        self.memory = memory
        self.cpuSecs = cpuSecs
    }
}

/// The app whose memory grew most, and by how much.
public struct MemoryGrowth: Equatable, Sendable {
    public var name: String
    public var grew: UInt64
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
    /// Late evidence: a spike's cause is settled this long after it fires.
    /// Folder events come in gathered, and a big write can be counted after
    /// the drop in free space was seen.
    public static let settleSecs: UInt64 = 10
    /// An app is named as the reason the swap files grew when its own memory
    /// grew by at least this share of it.
    public static let memoryShare = 0.25
}

private struct Key: Hashable, Comparable {
    var pid: Int32
    var start: UInt64
    static func < (a: Key, b: Key) -> Bool { (a.pid, a.start) < (b.pid, b.start) }
}

private struct Numbers {
    var written: UInt64
    var memory: UInt64
}

public struct WriteTracker: Sendable {
    private var readings: [(at: UInt64, row: [Key: Numbers])] = []
    private var names: [Key: String] = [:]

    public init() {}

    public var count: Int { readings.count }

    public mutating func clear() {
        readings.removeAll()
        names.removeAll()
    }

    /// Kernel bookkeeping that writes for everyone; naming it tells nothing.
    /// Asked for every process on every reading, so the length is looked at
    /// first: it rules out most names without making a new text.
    static func isSystem(_ name: String) -> Bool {
        switch name.utf8.count {
        case 4: return name.lowercased() == "idle"
        case 6: return name.lowercased() == "system"
        case 7: return name.lowercased() == "launchd"
        case 11: return name.lowercased() == "kernel_task"
        default: return false
        }
    }

    public mutating func record(at: UInt64, _ samples: [IoSample], windowSecs: UInt64) {
        if let last = readings.last, at < last.at { clear() } // Clock went backwards.
        var row: [Key: Numbers] = [:]
        row.reserveCapacity(samples.count)
        for s in samples where !WriteTracker.isSystem(s.name) && !s.name.isEmpty {
            let k = Key(pid: s.pid, start: s.start)
            row[k] = Numbers(written: s.written, memory: s.memory)
            if names[k] == nil { names[k] = s.name }
        }
        let spacing = max(windowSecs / WriterLimits.readingsPerWindow, 1)
        let n = readings.count
        if n >= 2, at &- readings[n - 2].at < spacing, at >= readings[n - 2].at {
            readings[n - 1] = (at, row)
        } else {
            readings.append((at, row))
        }
        let from = sub(at, windowSecs + WriterLimits.settleSecs)
        var drop = 0
        while readings.count - drop >= 2, readings[drop + 1].at <= from { drop += 1 }
        if drop > 0 { readings.removeFirst(drop) }
        if names.count > 4 * (readings.last?.row.count ?? 0) + 64 {
            var live = Set<Key>()
            for r in readings { live.formUnion(r.row.keys) }
            names = names.filter { live.contains($0.key) }
        }
    }

    /// The baseline for `from` (the newest reading at or before it, else the
    /// oldest) and the newest numbers of each process seen after it, so one
    /// that quit meanwhile still counts. Nil until there are two readings.
    private func since(_ from: UInt64) -> (base: [Key: Numbers], last: [Key: Numbers])? {
        let baseIdx = readings.lastIndex { $0.at <= from } ?? 0
        guard readings.count >= baseIdx + 2 else { return nil }
        var last: [Key: Numbers] = [:]
        for r in readings[(baseIdx + 1)...] {
            for (k, v) in r.row { last[k] = v }
        }
        return (base: readings[baseIdx].row, last: last)
    }

    /// The app whose memory grew the most since `from`, if it explains swap
    /// files that grew by `swap`.
    public func memoryGrew(from: UInt64, swap: UInt64) -> MemoryGrowth? {
        guard let (base, last) = since(from) else { return nil }
        // Growth of all its processes, shown name, biggest single growth.
        var byName: [String: (total: Double, name: String, top: Double)] = [:]
        for (k, now) in last {
            guard let name = names[k] else { continue }
            let grew = Double(now.memory) - Double(base[k]?.memory ?? 0)
            var e = byName[name.lowercased()] ?? (total: 0, name: name, top: -Double.infinity)
            e.total += grew
            if grew > e.top || (grew == e.top && name < e.name) {
                e.name = name
                e.top = grew
            }
            byName[name.lowercased()] = e
        }
        guard let top = byName.values.max(by: { $0.total != $1.total ? $0.total < $1.total : $0.name > $1.name }),
              top.total >= max(Double(swap) * WriterLimits.memoryShare, 1) else { return nil }
        return MemoryGrowth(name: top.name, grew: UInt64(top.total))
    }

    /// The app that wrote the most since `from`, if its writes cover at least
    /// half of `drop` bytes. Nil until there are two readings.
    public func likely(from: UInt64, drop: UInt64) -> LikelyWriter? {
        guard let (base, last) = since(from) else { return nil }
        // (count, total, shown name, biggest single writer)
        var byName: [String: (count: Int, total: UInt64, name: String, top: UInt64)] = [:]
        for (k, now) in last {
            // Not in the baseline: it started since, so its total began at 0.
            let was = base[k]?.written ?? 0
            guard now.written > was, let name = names[k] else { continue }
            let wrote = now.written - was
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
