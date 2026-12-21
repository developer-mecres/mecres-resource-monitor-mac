// Storage spike detection: free space on a volume fell by at least the
// user's limit within the window. The folder watcher's growth records name
// the folder (the deepest one holding at least 70% of the growth). Without
// Endpoint Security the watcher can't say which app wrote a file, so we also
// keep each process's running write total (see Writers.swift) and name the
// app that wrote the most during the window as "likely". If no app wrote
// enough, the alert names the folder only.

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

public struct SpikeInfo: Equatable, Sendable {
    public var volume: String
    public var folder: String?
    public var grew: UInt64
    public var windowSecs: Int
    public var app: String?
    /// The app that most likely did it, from write totals, when `app` is nil.
    public var likely: LikelyWriter?
    public var freeNow: UInt64

    /// One short line for the notification, naming the app if we can.
    public var appLine: String? {
        if let a = app { return "Written by \(a)." }
        return likely.map { "Likely \($0.name)." }
    }
}

public enum SpikeLimits {
    public static let attributionShare = 0.70
    public static let minCoverage = 0.50
    public static let maxGrowthRecords = 100_000
    /// After a spike on a volume, the same volume alerts again within this
    /// time only if it lost another full limit beyond where it was at the
    /// alert. Cloud drives fill and empty their cache in waves, and each
    /// wave looked like a new spike (found on Arif's Windows laptop, 20 Dec).
    public static let repeatSecs: UInt64 = 10 * 60
}

public struct SpikeDetector {
    private var free: [String: [(at: UInt64, free: UInt64)]] = [:]
    private var growth: [Growth] = []
    private(set) var writes = WriteTracker()
    private var lastAt: UInt64?
    /// Per volume: when it last alerted and its free space then.
    private var alerted: [String: (at: UInt64, free: UInt64)] = [:]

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

    public mutating func check(_ s: Snapshot, _ cfg: Settings) -> [(Alert, SpikeInfo)] {
        let now = s.at
        let window = UInt64(max(cfg.spikeWindowSecs, 1))
        if let prev = lastAt, now < prev || now - prev > AlertLimits.maxGapSecs {
            free.removeAll()
            growth.removeAll()
            alerted.removeAll()
            writes.clear()
        }
        lastAt = now
        let keepFrom = sub(now, window)
        growth.removeAll { $0.at < keepFrom }
        let live = Set(s.volumes.map(\.id))
        free = free.filter { live.contains($0.key) }
        alerted = alerted.filter { live.contains($0.key) && $0.value.at <= now && now - $0.value.at < SpikeLimits.repeatSecs }

        var out: [(Alert, SpikeInfo)] = []
        let limit = UInt64(cfg.spikeGB) * 1024 * 1024 * 1024
        for v in s.volumes {
            var hist = free[v.id] ?? []
            hist.append((now, v.free))
            hist.removeAll { $0.at < keepFrom }
            defer { free[v.id] = hist }
            guard cfg.storageSpike else { continue }
            let maxFree = hist.map(\.free).max() ?? v.free
            let drop = sub(maxFree, v.free)
            guard drop >= limit else { continue }
            if let then = alerted[v.id], v.free &+ limit > then.free {
                // A cache wave that comes back to where it was: not new.
                hist = [(now, v.free)]
                continue
            }
            let (folder, app) = attribute(growth.filter { $0.volume == v.id && $0.at >= keepFrom }, drop)
            if let f = folder, cfg.ignoredFolders.contains(where: { PathUtil.isWithin(f, $0) }) {
                hist = [(now, v.free)]
                continue
            }
            let name = folder.map(PathUtil.lastSegment) ?? v.label
            let likely = app == nil ? writes.likely(from: keepFrom, drop: drop) : nil
            var details = [
                Detail("Folder", folder ?? "Couldn't name the folder"),
                Detail("Grew by", Format.bytes(drop)),
                Detail("Window", Format.window(cfg.spikeWindowSecs)),
            ]
            details += SpikeDetector.writerDetails(app: app, likely: likely)
            details.append(Detail("Volume", "\(v.label), \(Format.bytes(v.free)) free"))
            if folder == nil {
                details.append(Detail("Why", "The app can't see where this happened without Full Disk Access"))
            }
            let alert = Alert(kind: .storageSpike, at: now,
                title: "\(name) grew by \(Format.bytes(drop)) in \(Format.window(cfg.spikeWindowSecs))", details: details,
                drive: v.label)
            out.append((alert, SpikeInfo(volume: v.id, folder: folder, grew: drop, windowSecs: cfg.spikeWindowSecs, app: app, likely: likely, freeNow: v.free)))
            alerted[v.id] = (now, v.free)
            // Fresh baseline so the same drop doesn't fire again.
            hist = [(now, v.free)]
            growth.removeAll { $0.volume == v.id }
        }
        // Two volumes can show the same folder: one alert for it.
        var seen = Set<String>()
        return out.filter { seen.insert($0.0.title).inserted }
    }

    /// Detail rows naming the app: the exact one, the likely one, or neither.
    static func writerDetails(app: String?, likely: LikelyWriter?) -> [Detail] {
        if let a = app { return [Detail("Written by", a)] }
        guard let l = likely else { return [Detail("Written by", "Unknown app")] }
        let who = l.count > 1 ? "\(l.name) (\(l.count) processes)" : l.name
        var v = [Detail("Likely written by", "\(who), wrote \(Format.bytes(l.written)) in this time")]
        if let a = l.also { v.append(Detail("Also writing", "\(a.name), \(Format.bytes(a.written))")) }
        v.append(Detail("How we know", "From how much each app wrote during this time. Naming the exact app needs Endpoint Security permission"))
        return v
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
