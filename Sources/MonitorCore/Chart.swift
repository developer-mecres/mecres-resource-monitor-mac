// The Activity screen's graphs: growing layers, one per app.
//
// - Disk: starts at zero and stacks up what each app took from the drive.
// - Memory: starts at zero and stacks up what each app added.
// - CPU: stacks what each app uses, as a share of the whole processor.
// - Network: starts at zero and stacks up what each app moved, both ways.
//
// This file turns the history (Usage.swift) into layers, axis marks and
// texts; the app only draws them.

import Foundation

private let GB = 1024.0 * 1024 * 1024
private let MB = 1024.0 * 1024

public enum ChartMetric: Int, CaseIterable, Sendable {
    case disk, memory, cpu, network

    public var label: String {
        switch self {
        case .disk: return L("Disk")
        case .memory: return L("Memory")
        case .cpu: return L("CPU")
        case .network: return L("Network")
        }
    }

    /// Its key in `ActivityLog.filter`.
    public var filter: String {
        switch self {
        case .disk: return "storage"
        case .memory: return "memory"
        case .cpu: return "cpu"
        case .network: return "network"
        }
    }

    /// The tab an alert is listed on (Network: only those of old versions).
    public static func of(_ kind: AlertKind) -> ChartMetric? { allCases.first { $0.filter == kind.filter } }
}

public enum ChartRange: Int, CaseIterable, Sendable {
    case hour, day, week

    public var label: String {
        switch self {
        case .hour: return L("Last hour")
        case .day: return L("24 hours")
        case .week: return L("7 days")
        }
    }

    public var secs: UInt64 {
        switch self {
        case .hour: return 3600
        case .day: return 24 * 3600
        case .week: return 7 * 24 * 3600
        }
    }
}

public struct ChartLayer: Equatable, Sendable {
    public var name: String
    /// Which colour: 0 to `UsageChart.named` - 1, or `UsageChart.rest`.
    public var color: Int
    /// One per time in `UsageChart.times`.
    public var values: [Double]

    public var end: Double { values.last ?? 0 }
    public var peak: Double { values.max() ?? 0 }
}

/// An alert on the graph.
public struct ChartMark: Equatable, Sendable {
    public var entry: UInt64
    public var at: UInt64
    public var label: String
}

/// A row beside the graph. `color` is nil for a row that isn't drawn.
public struct LegendRow: Equatable, Sendable {
    public var color: Int?
    public var name: String
    public var value: String
}

/// Remembers which app has which colour, so it keeps it when the range or
/// the tab changes.
public struct LayerColors: Sendable {
    private var known: [String: Int] = [:]
    /// The colour kept for the swap files.
    static let swap = 0

    public init() {}

    /// A colour for each name, all different. At most `UsageChart.named` names.
    mutating func pick(_ names: [(name: String, swap: Bool)]) -> [Int] {
        if known.count > 200 { known.removeAll() }
        var out = [Int](repeating: UsageChart.rest, count: names.count)
        var free = [1, 2, 3, LayerColors.swap]
        func take(_ want: Int) -> Int? {
            guard let i = free.firstIndex(of: want) else { return nil }
            return free.remove(at: i)
        }
        for (i, n) in names.enumerated() where n.swap { out[i] = take(LayerColors.swap) ?? UsageChart.rest }
        for (i, n) in names.enumerated() where !n.swap {
            if let want = known[n.name], let c = take(want) { out[i] = c }
        }
        for (i, n) in names.enumerated() where out[i] == UsageChart.rest && !free.isEmpty {
            out[i] = free.removeFirst()
            if known[n.name] == nil { known[n.name] = out[i] }
        }
        return out
    }
}

public struct UsageChart: Equatable, Sendable {
    /// Layers with a name of their own; the others are "Everything else".
    public static let named = 4
    /// The colour of "Everything else"; apps use 0 to `named` - 1.
    public static let rest = 4
    static let restName = N_("Everything else")
    /// The only layer of the network graph when no app could be measured.
    static let togetherName = N_("All apps together")
    /// A layer thinner than this share of the graph isn't worth a name.
    private static let minShare = 0.02

    public var metric: ChartMetric
    /// The time the graph covers: from the first reading in the range.
    public var from: UInt64
    public var to: UInt64
    public var times: [UInt64]
    /// Places in `times` where nothing was measured before (the Mac slept or
    /// the app was closed): the graph is broken there.
    public var breaks: [Int]
    /// Bottom first.
    public var layers: [ChartLayer]
    /// Axis marks, from zero to the top of the graph.
    public var ticks: [Double]
    /// Free space, memory in use or CPU, at the first and the last time; on
    /// Network, all that was downloaded and all that was uploaded.
    public var first: Double
    public var last: Double
    /// Bytes other apps gave back, which the layers don't show.
    public var freed: Double
    /// The drive's name, on Disk.
    public var drive: String
    public var marks: [ChartMark] = []

    public var top: Double { ticks.last ?? 1 }

    // MARK: Building

    /// Each app's values over time, before the small ones are put together.
    private typealias Stack = [Int: [Double]]
    private typealias Point = (bucket: UsageBucket, value: Double)
    private typealias Built = (stack: Stack, rest: [Double], freed: Double)

    /// The buckets of a range, oldest first, and how far apart they are.
    private static func buckets(_ h: UsageHistory, _ range: ChartRange, _ now: UInt64) -> (list: [UsageBucket], step: UInt64) {
        let from = sub(now, range.secs)
        let hour = range == .hour
        return ((hour ? h.fine : h.coarse).filter { $0.at >= from }, hour ? UsageHistory.gapSecs : UsageHistory.coarseSecs)
    }

    private static func use(_ b: UsageBucket, _ drive: String) -> DriveUse? { b.drives.first { $0.id == drive } }

    /// The drive that lost the most space, for "All drives". The first one
    /// when none lost any.
    public static func busiestDrive(_ h: UsageHistory, _ range: ChartRange, now: UInt64) -> String? {
        let all = buckets(h, range, now).list
        guard let first = all.first, let last = all.last else { return nil }
        let lost = last.drives.map { d in (id: d.id, lost: max((use(first, d.id)?.free ?? d.free) - d.free, 0)) }
        return lost.min { $0.lost != $1.lost ? $0.lost > $1.lost : $0.id < $1.id }?.id
    }

    /// Axis marks from zero to just above `most`: four steps at most.
    static func ticks(_ most: Double) -> [Double] {
        let most = max(most, 0)
        // 0.25, 0.5, 1, 2, 5, 10, 20, 50 ...
        var step = 0.25 * GB
        var i = 0
        while most > step * 4, i <= 60 {
            if i == 0 {
                step = 0.5 * GB
            } else {
                step = [1.0, 2.0, 5.0][(i - 1) % 3] * pow(10, Double((i - 1) / 3)) * GB
            }
            i += 1
        }
        let n = max(Int((most / step).rounded(.up)), 1)
        return (0...n).map { Double($0) * step }
    }

    /// The same for the network, which often moves far less than a GB: 1, 2,
    /// 5, 10 ... 200 MB.
    static func netTicks(_ most: Double) -> [Double] {
        let steps = [1.0, 2, 5, 10, 20, 50, 100, 200].map { $0 * MB }
        guard let step = steps.first(where: { most <= $0 * 4 }) else { return ticks(most) }
        let n = max(Int((most / step).rounded(.up)), 1)
        return (0...n).map { Double($0) * step }
    }

    /// Data moved since the first point, adding up.
    private static func networkLayers(_ points: [Point]) -> Built {
        let n = points.count
        var stack = Stack()
        var rest = [Double](repeating: 0, count: n)
        for i in 1..<n {
            rest[i] = rest[i - 1]
            for app in stack.keys { stack[app]![i] = stack[app]![i - 1] }
            guard let net = points[i].bucket.net else { continue }
            var named = 0.0
            for a in net.apps {
                stack[a.app, default: [Double](repeating: 0, count: n)][i] += a.amount
                named += a.amount
            }
            rest[i] += max(net.down + net.up - named, 0)
        }
        return (stack, rest, 0)
    }

    /// Space taken, adding up.
    private static func diskLayers(_ points: [Point], _ drive: String) -> Built {
        let n = points.count
        var stack = Stack()
        var rest = [Double](repeating: 0, count: n)
        var freed = 0.0
        for i in 1..<n {
            rest[i] = rest[i - 1]
            for app in stack.keys { stack[app]![i] = stack[app]![i - 1] }
            var known = 0.0
            for t in use(points[i].bucket, drive)?.took ?? [] {
                var v = stack[t.app] ?? [Double](repeating: 0, count: n)
                known += t.amount
                v[i] += t.amount
                if v[i] < 0 {
                    freed -= v[i]
                    v[i] = 0
                }
                stack[t.app] = v
            }
            let other = points[i - 1].value - points[i].value - known
            if other >= 0 {
                rest[i] += other
                continue
            }
            // Space came back. Who deleted what isn't known, so it comes off
            // the unnamed part first, then off the apps, each by its share.
            // The swap files' size is known: it stays.
            var back = -other
            let cut = min(back, rest[i])
            rest[i] -= cut
            back -= cut
            let apps = stack.keys.filter { $0 != UsageHistory.swapID }
            let sum = apps.reduce(0.0) { $0 + stack[$1]![i] }
            if sum > 0 {
                let keep = max(1 - back / sum, 0)
                for app in apps { stack[app]![i] *= keep }
                back = max(back - sum, 0)
            }
            freed += back
        }
        return (stack, rest, freed)
    }

    /// Memory added since the first point.
    private static func memoryLayers(_ points: [Point]) -> Built {
        let n = points.count
        var stack = Stack()
        let base = points[0].bucket.memApps
        let was = Dictionary(base.map { ($0.app, $0.amount) }, uniquingKeysWith: { a, _ in a })
        // An app missing from a full list had no more than the smallest in it.
        let least = base.count >= UsageHistory.memKeep ? (base.last?.amount ?? 0) : 0
        for (i, p) in points.enumerated() {
            for m in p.bucket.memApps {
                let grew = m.amount - (was[m.app] ?? least)
                if grew > 0 { stack[m.app, default: [Double](repeating: 0, count: n)][i] = grew }
            }
        }
        let named = (0..<n).map { i in stack.values.reduce(0.0) { $0 + $1[i] } }
        let rest = (0..<n).map { max(points[$0].value - points[0].value - named[$0], 0) }
        let freed = max(named[n - 1] - (points[n - 1].value - points[0].value), 0)
        return (stack, rest, freed)
    }

    private static func cpuLayers(_ points: [Point]) -> Built {
        let n = points.count
        var stack = Stack()
        var rest = [Double](repeating: 0, count: n)
        for (i, p) in points.enumerated() {
            var named = 0.0
            for a in p.bucket.cpuApps {
                stack[a.app, default: [Double](repeating: 0, count: n)][i] = a.amount
                named += a.amount
            }
            rest[i] = max(p.value - named, 0)
        }
        return (stack, rest, 0)
    }

    /// The graph for one tab. `drive` is the volume's id and `label` its
    /// name. Nil until two moments were measured.
    public static func make(_ h: UsageHistory, colors: inout LayerColors, _ metric: ChartMetric, _ range: ChartRange,
                            drive: String = "", label: String = "", now: UInt64) -> UsageChart? {
        let (all, step) = buckets(h, range, now)
        var points: [Point] = []
        for b in all {
            switch metric {
            case .disk: if let d = use(b, drive) { points.append((b, d.free)) }
            case .memory: points.append((b, b.mem))
            case .cpu: points.append((b, b.cpu))
            case .network: if b.net != nil { points.append((b, 0)) }
            }
        }
        // A 15-minute bucket has its fullest minute: end with memory as it is now.
        if metric == .memory, range != .hour, let b = h.fine.last, points.last?.bucket.at == b.at { points.append((b, b.mem)) }
        guard points.count >= 2 else { return nil }
        let n = points.count
        let built: Built
        switch metric {
        case .disk: built = diskLayers(points, drive)
        case .memory: built = memoryLayers(points)
        case .cpu: built = cpuLayers(points)
        case .network: built = networkLayers(points)
        }
        var rest = built.rest
        let sums = (0..<n).map { i in built.stack.values.reduce(rest[i]) { $0 + $1[i] } }
        let tallest = sums.max() ?? 0

        var top = built.stack.map { (app: $0.key, name: h.name($0.key), peak: $0.value.max() ?? 0) }
        top = top.filter { $0.peak > 0 && $0.peak >= tallest * minShare }
        top.sort { $0.peak != $1.peak ? $0.peak > $1.peak : $0.name < $1.name }
        top = Array(top.prefix(named))
        let picked = colors.pick(top.map { (name: $0.name, swap: $0.app == UsageHistory.swapID) })
        // The swap files' layer is named in the user's language; apps by their own names.
        var layers = zip(top, picked).map { t, c in
            ChartLayer(name: t.app == UsageHistory.swapID ? L(t.name) : t.name, color: c, values: built.stack[t.app] ?? [])
        }
        let shown = Set(top.map { $0.app })
        for (app, v) in built.stack where !shown.contains(app) {
            for i in 0..<n { rest[i] += v[i] }
        }
        if (rest.max() ?? 0) > tallest * minShare {
            let name = metric == .network && built.stack.isEmpty ? togetherName : restName
            layers.append(ChartLayer(name: L(name), color: UsageChart.rest, values: rest))
        }
        let marks: [Double]
        var ends = (first: points[0].value, last: points[n - 1].value)
        switch metric {
        case .cpu: marks = [0, 25, 50, 75, 100]
        case .network:
            marks = netTicks(tallest)
            let nets = points.dropFirst().compactMap { $0.bucket.net }
            ends = (nets.reduce(0) { $0 + $1.down }, nets.reduce(0) { $0 + $1.up })
        case .disk, .memory: marks = ticks(tallest)
        }

        return UsageChart(metric: metric, from: points[0].bucket.at, to: max(now, points[n - 1].bucket.at),
                          times: points.map { $0.bucket.at },
                          breaks: (1..<n).filter { sub(points[$0].bucket.at, points[$0 - 1].bucket.at) > step * 2 },
                          layers: layers, ticks: marks,
                          first: ends.first, last: ends.last, freed: built.freed,
                          drive: metric == .disk ? label : "")
    }

    // MARK: Texts

    /// Puts the alerts of this tab on the graph (newest first, as listed).
    public mutating func mark(_ entries: [Entry]) {
        marks = entries.compactMap { e in
            guard e.at >= from, e.at <= to, let label = ActivityLog.amount(e) else { return nil }
            return ChartMark(entry: e.id, at: e.at, label: label)
        }
    }

    public func tickLabel(_ v: Double) -> String {
        if metric == .cpu { return String(format: "%.0f%%", v) }
        if metric == .network, top < GB { return L("{0} MB", LNum(v / MB, 0)) }
        // "%g": 0.5, 1, 1.5 ... with the language's decimal separator.
        let g = String(format: "%g", v / GB)
        let sep = L10n.decimalSeparator(L10n.shared.language.tag)
        return L("{0} GB", sep == "." ? g : g.replacingOccurrences(of: ".", with: String(sep)))
    }

    private static func size(_ v: Double) -> String { Format.bytes(UInt64(min(max(v, 0), 1e18))) }

    /// `more` and `less` are whole translated sentences with {0} for the size.
    private static func change(_ up: Double, _ more: String, _ less: String, _ same: String) -> String {
        abs(up) < 0.05 * GB ? same : L10n.fill(up > 0 ? more : less, [size(abs(up))])
    }

    /// The line above the graph and the smaller one under it. `total`: the
    /// memory in this Mac. `time`: how a time is written.
    public func title(total: UInt64, time: (UInt64) -> String) -> (title: String, sub: String) {
        let since = time(from)
        let (a, b) = (UsageChart.size(first), UsageChart.size(last))
        switch metric {
        case .disk:
            return (UsageChart.change(first - last, L("Free space shrank by {0}"), L("Free space grew by {0}"),
                                      L("Free space hardly changed")),
                    L("{0} since {1}. {2} free then, {3} now", drive, since, a, b))
        case .memory:
            return (UsageChart.change(last - first, L("Memory use grew by {0}"), L("Memory use fell by {0}"),
                                      L("Memory use hardly changed")),
                    L("Since {0}. {1} in use then, {2} of {3} now", since, a, b, Format.bytes(total)))
        case .network:
            return (first + last < 1 ? L("No network use") : L("{0} moved over the network", UsageChart.size(first + last)),
                    L("Since {0}. {1} downloaded, {2} uploaded", since, a, b))
        case .cpu:
            let sums = times.indices.map { i in layers.reduce(0.0) { $0 + $1.values[i] } }
            let peak = sums.max() ?? 0
            let i = sums.firstIndex(of: peak) ?? 0
            let most = layers.filter { $0.color != UsageChart.rest && $0.values[i] > 0 }.max { $0.values[i] < $1.values[i] }
            let when = time(times[i])
            return (L("CPU peaked at {0}", Format.percent(peak)), most.map { L("Mostly {0}, at {1}", $0.name, when) } ?? L("At {0}", when))
        }
    }

    public var legendTitle: String {
        switch metric {
        case .disk: return L("What took the space")
        case .memory: return L("What added to it")
        case .cpu: return L("Highest use")
        case .network: return L("Who used it")
        }
    }

    /// Exactly the layers drawn, the largest first, then what the graph
    /// can't show.
    public func legend() -> [LegendRow] {
        let key = { (l: ChartLayer) in metric == .cpu ? l.peak : l.end }
        let sorted = layers.sorted { a, b in
            let (ra, rb) = (a.color == UsageChart.rest, b.color == UsageChart.rest)
            return ra != rb ? rb : key(a) > key(b)
        }
        var out = sorted.map { l -> LegendRow in
            let value: String
            if metric == .cpu {
                value = Format.percent(l.peak)
            } else if metric == .network {
                value = UsageChart.size(l.end)
            } else if l.end < l.peak * 0.5 {
                // It took a lot and gave most of it back: the peak is what
                // the graph shows.
                value = L("peak {0}", UsageChart.size(l.peak))
            } else {
                value = "+\(UsageChart.size(l.end))"
            }
            return LegendRow(color: l.color, name: l.name, value: value)
        }
        if metric != .cpu, freed >= 0.05 * GB {
            out.append(LegendRow(color: nil, name: metric == .disk ? L("Space freed") : L("Other apps freed"),
                                 value: "\u{2212}\(UsageChart.size(freed))"))
        }
        return out
    }
}

// MARK: The list under the graph

extension ActivityLog {
    /// The text between two others in a title.
    private static func between(_ t: String, _ a: String, _ b: String) -> String? {
        guard let x = t.range(of: a), let y = t.range(of: b, range: x.upperBound..<t.endIndex) else { return nil }
        let s = t[x.upperBound..<y.lowerBound].trimmingCharacters(in: .whitespaces)
        return s.isEmpty || s.count >= 12 ? nil : s
    }

    /// "+10.3 GB", or "96%", for an alert: from its title, which this app
    /// wrote, so alerts from before this version have it too.
    public static func amount(_ e: Entry) -> String? {
        switch e.kind {
        case .storageSpike: return between(e.title, " grew by ", " in ").map { "+\($0)" }
        case .memorySpike: return between(e.title, " fell by ", " in ").map { "+\($0)" }
        case .memory: return between(e.title, " is ", ",")
        case .storage:
            guard e.title.hasSuffix(" full") else { return nil }
            return e.title.dropLast(5).split(separator: " ").last.map(String.init).flatMap { $0.hasSuffix("%") ? $0 : nil }
        case .cpu, .cpuSpike: return e.details.first { $0.label == "Now" }?.value
        case .network: return nil
        }
    }

    /// The title without the amount, which the list shows in a column of its
    /// own. A title that isn't ours is shown whole.
    public static func shortTitle(_ e: Entry) -> String {
        let t = e.title
        func before(_ s: String, last: Bool = false) -> String? {
            t.range(of: s, options: last ? .backwards : []).map { String(t[..<$0.lowerBound]) }
        }
        // In the user's language; the title itself is English (AlertText.swift).
        let short: String?
        switch e.kind {
        case .storageSpike: short = before(" grew by ", last: true).map { L("{0} grew", $0) }
        case .memorySpike: short = before(" by ").map { $0 == "Free RAM fell" ? L("Free RAM fell") : $0 }
        case .memory:
            if let p = AlertText.parts(AlertText.memoryTitle, t), p.count == 2 {
                short = L("Memory over your {0}% limit", p[1])
            } else {
                short = t.range(of: "over your").map { "Memory \(t[$0.lowerBound...])" }
            }
        case .storage: short = t.hasSuffix(" full") ? before(" is ", last: true).map { L("{0} is nearly full", $0) } : nil
        case .cpu:
            if let p = AlertText.parts(AlertText.cpuTitle, t), p.count == 1 {
                short = L("CPU above {0}%", p[0])
            } else {
                short = before(" for ")
            }
        case .cpuSpike: short = before(" and stayed").map { $0 == "CPU jumped by 50 points" ? L("CPU jumped by 50 points") : $0 }
        case .network: short = nil
        }
        return short ?? AlertText.title(e.kind, t)
    }

    /// The line under an alert in the list: what or who was behind it.
    public static func reason(_ e: Entry) -> String {
        func value(_ label: String) -> String? { e.details.first { $0.label == label && !$0.value.isEmpty }?.value }
        for label in ["Because of", "Grew most", "Used most", "Uses most", "Written by", "Likely written by", "Folder", "Cause"] {
            if let v = value(label), v != Suggestions.noApp, v != Suggestions.noFolder { return AlertText.value(v) }
        }
        switch e.kind {
        case .storage: return value("Free").map { L("{0} free", $0) } ?? ""
        case .memory, .memorySpike: return (value("Free RAM") ?? value("Free RAM now")).map { L("{0} of memory was free", $0) } ?? ""
        case .storageSpike: return L("Cause not found")
        case .cpu, .cpuSpike, .network: return ""
        }
    }
}
