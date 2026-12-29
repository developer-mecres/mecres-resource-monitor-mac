// Storage spike detection: free space on a volume fell by at least the
// user's limit within the window. The folder watcher's growth records name
// the folder (the deepest one holding at least 70% of the growth). Without
// Endpoint Security the watcher can't say which app wrote a file, so we also
// keep each process's running write total (see Writers.swift) and name the
// app that wrote the most during the window as "likely". If no app wrote
// enough, the alert names the folder only.
//
// macOS makes swap files on its own when memory runs short. No app writes
// them, so their size is watched too (`recordSwap`), and the app whose memory
// grew most in that time is named as the likely reason.
//
// The alert goes out at once with what is known, but the evidence can come in
// later than the drop. So each spike stays open for `settleSecs`, takes in
// what the volume loses meanwhile, and is then looked at again: see
// `takeSettled`. Spikes that follow each other are marked `continues` and
// share one alert (see Episode.swift).

public struct Growth: Equatable, Sendable {
    public var at: UInt64
    public var volume: String
    public var folder: String
    public var bytes: UInt64
    /// App that wrote the file, if known (needs Endpoint Security).
    public var app: String?

    public init(at: UInt64, volume: String, folder: String, bytes: UInt64, app: String? = nil) {
        self.at = at
        self.volume = volume
        self.folder = folder
        self.bytes = bytes
        self.app = app
    }
}

/// How much the swap files grew, and the app behind it.
public struct SwapGrowth: Equatable, Sendable {
    public var bytes: UInt64
    /// The app whose memory grew most meanwhile.
    public var by: MemoryGrowth?
}

public struct SpikeInfo: Equatable, Sendable {
    /// Tells spikes apart; the settled answer has the same one.
    public var id: UInt64
    public var volume: String
    /// "Macintosh HD"
    public var label: String
    /// The time looked at.
    public var from: UInt64
    public var at: UInt64
    /// It goes on from the last spike on this volume.
    public var continues = false
    /// Settled only: it was in a folder the user ignores.
    public var ignored = false
    public var swap: SwapGrowth?
    public var folder: String?
    public var grew: UInt64
    public var windowSecs: Int
    public var app: String?
    /// The app that most likely did it, from write totals, when `app` is nil.
    public var likely: LikelyWriter?
    public var freeNow: UInt64

    /// One short line for the notification, naming the app if we can.
    public var appLine: String? {
        if let a = app { return L("Written by {0}.", a) }
        return likely.map { L("Likely {0}.", $0.name) }
    }
}

public enum SpikeLimits {
    public static let attributionShare = 0.70
    public static let minCoverage = 0.50
    public static let maxGrowthRecords = 100_000
    /// After a spike on a volume, the same volume alerts again within this
    /// time only if it lost another full limit beyond where it was at the
    /// alert. Cloud drives fill and empty their cache in waves, and each
    /// wave looked like a new spike (found on the owner's Windows laptop, 20 Dec).
    public static let repeatSecs: UInt64 = 10 * 60
    /// A spike this soon after the last one on the same volume belongs to
    /// it, unless the space had come back in between.
    public static let mergeSecs: UInt64 = 30 * 60
    /// A volume that never stops losing space gets a new alert after this.
    public static let episodeSecs: UInt64 = 2 * 3600
    /// The swap files are mentioned from this share of the lost space.
    public static let swapShare = 0.10
}

public struct SpikeDetector {
    private var free: [String: [(at: UInt64, free: UInt64)]] = [:]
    private var growth: [Growth] = []
    private(set) var writes = WriteTracker()
    /// Swap file bytes per volume, oldest first; only changes are kept.
    private var swaps: [(at: UInt64, bytes: [String: UInt64])] = []
    private var lastAt: UInt64?
    /// Per volume: when it last alerted, its free space then, and when the
    /// first spike of that alert was.
    private var alerted: [String: (at: UInt64, free: UInt64, first: UInt64)] = [:]
    /// Spikes waiting for late evidence, per volume.
    private var pending: [String: Pending] = [:]
    private var settled: [SpikeInfo] = []
    private var nextID: UInt64 = 0

    private struct Pending {
        var info: SpikeInfo
        /// Free space before the drop, and the least seen since.
        var start: UInt64
        var low: UInt64
        var due: UInt64
    }

    public init() {}

    public mutating func record(_ g: Growth) {
        growth.append(g)
        if growth.count > SpikeLimits.maxGrowthRecords {
            growth.removeFirst(growth.count - SpikeLimits.maxGrowthRecords)
        }
    }

    /// One reading of every process's write total. Call it on each tick
    /// before `check`, only while storage spike alerts are on.
    public mutating func recordWrites(at: UInt64, _ samples: [IoSample], _ cfg: Settings) {
        writes.record(at: at, samples, windowSecs: UInt64(max(cfg.spikeWindowSecs, 1)))
    }

    /// The size of the swap files on each volume. Call it like `recordWrites`.
    public mutating func recordSwap(at: UInt64, _ bytes: [String: UInt64], _ cfg: Settings) {
        if let last = swaps.last, at < last.at { swaps.removeAll() } // Clock went backwards.
        if swaps.last?.bytes != bytes { swaps.append((at: at, bytes: bytes)) }
        let from = sub(at, UInt64(max(cfg.spikeWindowSecs, 1)) + WriterLimits.settleSecs)
        while swaps.count >= 2, swaps[1].at <= from { swaps.removeFirst() }
    }

    /// How much a volume's swap files grew since `from`, if that is a fair
    /// share of `drop`.
    private func swapGrew(_ volume: String, from: UInt64, drop: UInt64) -> SwapGrowth? {
        guard let now = swaps.last?.bytes[volume] else { return nil }
        let base = swaps[swaps.lastIndex { $0.at <= from } ?? 0].bytes[volume] ?? 0
        let bytes = min(sub(now, base), drop)
        guard Double(bytes) >= max(Double(drop) * SpikeLimits.swapShare, 1) else { return nil }
        return SwapGrowth(bytes: bytes, by: writes.memoryGrew(from: from, swap: bytes))
    }

    /// Fills in what is known now about a spike.
    private func explain(_ info: inout SpikeInfo) {
        let volume = info.volume, from = info.from
        let (folder, app) = attribute(growth.filter { $0.volume == volume && $0.at >= from }, info.grew)
        info.folder = folder
        info.app = app
        info.likely = app == nil ? writes.likely(from: from, drop: info.grew) : nil
        info.swap = swapGrew(volume, from: from, drop: info.grew)
    }

    /// Spikes whose late evidence is in, looked at again. Call after `check`.
    public mutating func takeSettled() -> [SpikeInfo] {
        defer { settled.removeAll() }
        return settled
    }

    /// Feed a snapshot; returns the spikes that fire now.
    public mutating func check(_ s: Snapshot, _ cfg: Settings) -> [(Alert, SpikeInfo)] {
        let now = s.at
        let window = UInt64(max(cfg.spikeWindowSecs, 1))
        if let prev = lastAt, now < prev || now - prev > AlertLimits.maxGapSecs {
            free.removeAll()
            growth.removeAll()
            alerted.removeAll()
            writes.clear()
            swaps.removeAll()
            pending.removeAll()
        }
        lastAt = now
        let keepFrom = sub(now, window)
        let needed = pending.values.reduce(keepFrom) { min($0, $1.info.from) }
        growth.removeAll { $0.at < needed }
        let live = Set(s.volumes.map(\.id))
        free = free.filter { live.contains($0.key) }
        alerted = alerted.filter { live.contains($0.key) && $0.value.at <= now && now - $0.value.at < SpikeLimits.mergeSecs }
        pending = pending.filter { live.contains($0.key) && cfg.storageSpike }

        var out: [(Alert, SpikeInfo)] = []
        let limit = UInt64(cfg.spikeGB * 1024 * 1024 * 1024)
        func ignored(_ folder: String?) -> Bool {
            guard let f = folder else { return false }
            return cfg.ignoredFolders.contains { PathUtil.isWithin(f, $0) }
        }
        for v in s.volumes {
            if var p = pending[v.id] {
                // What it loses meanwhile is the same spike.
                p.low = min(p.low, v.free)
                if now < p.due {
                    pending[v.id] = p
                    continue
                }
                pending[v.id] = nil
                p.info.grew = sub(p.start, p.low)
                p.info.at = now
                p.info.freeNow = v.free
                explain(&p.info)
                p.info.ignored = ignored(p.info.folder)
                settled.append(p.info)
                if let l = alerted[v.id] { alerted[v.id] = (at: now, free: p.low, first: l.first) }
                // Fresh baseline so the same drop doesn't fire again.
                free[v.id] = [(at: now, free: v.free)]
                growth.removeAll { $0.volume == v.id }
                continue
            }
            var hist = free[v.id] ?? []
            hist.append((now, v.free))
            hist.removeAll { $0.at < keepFrom }
            defer { free[v.id] = hist }
            guard cfg.storageSpike else { continue }
            let maxFree = hist.map(\.free).max() ?? v.free
            let drop = sub(maxFree, v.free)
            guard drop >= limit else { continue }
            var last = alerted[v.id]
            let soon = last.map { now - $0.at < SpikeLimits.repeatSecs } ?? false
            if soon, let l = last, v.free &+ limit > l.free {
                // A cache wave that comes back to where it was: not new.
                hist = [(at: now, free: v.free)]
                continue
            }
            // Space that came back since the last spike ends its alert.
            if let l = last, sub(now, l.first) >= SpikeLimits.episodeSecs || !(soon || maxFree < l.free &+ limit) { last = nil }
            let start = min(maxFree, last?.free ?? maxFree)
            var info = SpikeInfo(id: nextID, volume: v.id, label: v.label,
                                 // Nothing the last spike already claimed.
                                 from: max(keepFrom, last?.at ?? 0), at: now, continues: last != nil,
                                 grew: sub(start, v.free), windowSecs: cfg.spikeWindowSecs, freeNow: v.free)
            hist = [(at: now, free: v.free)]
            explain(&info)
            if ignored(info.folder) { continue }
            nextID += 1
            let text = Episode(entry: 0, info).text()
            out.append((Alert(kind: .storageSpike, at: now, title: text.title, details: text.details, drive: v.label), info))
            alerted[v.id] = (at: now, free: v.free, first: last?.first ?? now)
            pending[v.id] = Pending(info: info, start: start, low: v.free, due: now + WriterLimits.settleSecs)
        }
        // Two volumes can show the same folder: one alert for it.
        var seen = Set<String>()
        var unique: [(Alert, SpikeInfo)] = []
        for hit in out {
            if seen.insert(hit.0.title).inserted {
                unique.append(hit)
            } else {
                pending[hit.1.volume] = nil
            }
        }
        return unique
    }

    private func attribute(_ events: [Growth], _ drop: UInt64) -> (String?, String?) {
        let total = events.reduce(UInt64(0)) { $0 &+ $1.bytes }
        guard total > 0, Double(total) >= Double(drop) * SpikeLimits.minCoverage else { return (nil, nil) }
        var perFolder: [String: UInt64] = [:]
        // Folders are compared without case (Mac volumes are case-insensitive
        // by default) but shown as first seen.
        var shown: [String: String] = [:]
        for g in events {
            for a in PathUtil.ancestors(g.folder) {
                let k = a.lowercased()
                perFolder[k, default: 0] &+= g.bytes
                if shown[k] == nil { shown[k] = a }
            }
        }
        let need = Double(total) * SpikeLimits.attributionShare
        let best = perFolder
            .filter { Double($0.value) >= need }
            .max { (PathUtil.depth($0.key), $0.value) < (PathUtil.depth($1.key), $1.value) }
            .flatMap { shown[$0.key] }
        guard let folder = best else { return (nil, nil) }
        var perApp: [String: UInt64] = [:]
        for g in events where PathUtil.isWithin(g.folder, folder) {
            if let a = g.app { perApp[a, default: 0] &+= g.bytes }
        }
        return (folder, perApp.max { $0.value < $1.value }?.key)
    }
}

public enum PathUtil {
    static func segments(_ p: String) -> [Substring] {
        p.split(whereSeparator: { $0 == "/" || $0 == "\\" })
    }

    public static func depth(_ p: String) -> Int { segments(p).count }

    public static func lastSegment(_ p: String) -> String { segments(p).last.map(String.init) ?? p }

    /// "/Users/a/b" -> ["/Users", "/Users/a", "/Users/a/b"]
    public static func ancestors(_ p: String) -> [String] {
        let s = segments(p)
        guard !s.isEmpty else { return [] }
        let lead = p.hasPrefix("/") ? "/" : ""
        return (1...s.count).map { lead + s[0..<$0].joined(separator: "/") }
    }

    /// Case-insensitive, segment by segment, so "/a/bc" is not inside "/a/b".
    public static func isWithin(_ path: String, _ folder: String) -> Bool {
        let a = segments(path), b = segments(folder)
        guard !b.isEmpty, b.count <= a.count else { return false }
        return zip(a, b).allSatisfy { $0.lowercased() == $1.lowercased() }
    }
}
