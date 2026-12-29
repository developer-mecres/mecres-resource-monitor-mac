// The graph card on the Activity screen: growing layers, one colour per app,
// with the alerts marked on it and a legend beside it. The numbers and texts
// come from MonitorCore (Chart.swift); this file only draws them.

import AppKit
import MonitorCore

/// What the card shows.
struct ActivityGraph {
    /// Nil until there are two readings.
    var chart: UsageChart?
    /// Memory in this Mac, for the title.
    var memTotal: UInt64 = 0
    /// The CPU limit line, when that alert is on.
    var cpuLimit: Int?
}

/// Text on one line, cut with "..." when it doesn't fit.
enum LineText {
    static func width(_ s: String, _ font: NSFont) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }

    /// Centred vertically in `r`. For flipped views.
    static func draw(_ s: String, _ font: NSFont, _ color: NSColor, in r: NSRect, _ align: NSTextAlignment = .left) {
        guard r.width > 1 else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        let h = (s as NSString).size(withAttributes: [.font: font]).height
        (s as NSString).draw(in: NSRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h + 1), withAttributes: attrs)
    }
}

@MainActor
final class GraphView: NSView {
    /// By `ChartLayer.color`: blue, orange, green, yellow, and grey for
    /// everything else. They tell apart with colour-blind eyes; the legend
    /// and the names inside the layers say which is which too.
    private static let colors: [NSColor] = [0x257DE0, 0xF47230, 0x00B894, 0xF2A600, 0xB8B8C0].map { (v: Int) in
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    private static let small = NSFont.systemFont(ofSize: 11)
    private static let body = NSFont.systemFont(ofSize: 13)
    private static let strong = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let heading = NSFont.systemFont(ofSize: 15, weight: .semibold)

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()
    static let dayAndClock: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMdjmm")
        return f
    }()

    static func text(_ at: UInt64, _ f: DateFormatter) -> String { f.string(from: Date(timeIntervalSince1970: TimeInterval(at))) }

    var graph = ActivityGraph() {
        didSet {
            setAccessibilityLabel(spoken())
            needsDisplay = true
        }
    }
    /// The picked alert: its mark is drawn solid.
    var picked: UInt64? { didSet { if picked != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { nil }

    private static let waiting = L("Recording what each app uses. The graph appears here within a few minutes.")

    private func title(_ c: UsageChart) -> (title: String, sub: String) {
        let long = c.to - c.from > 20 * 3600
        return c.title(total: graph.memTotal) { GraphView.text($0, long ? GraphView.dayAndClock : GraphView.clock) }
    }

    /// The graph in words, for screen readers.
    private func spoken() -> String {
        guard let c = graph.chart else { return GraphView.waiting }
        let t = title(c)
        let rows = c.legend().map { "\($0.name) \($0.value)" }.joined(separator: ", ")
        return L("{0}. {1}. {2}: {3}", t.title, t.sub, c.legendTitle, rows)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        let card = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        Mock.panel.setFill()
        card.fill()
        Mock.cardBorder.setStroke()
        card.stroke()
        guard let c = graph.chart else {
            LineText.draw(GraphView.waiting, GraphView.body, Mock.muted, in: r.insetBy(dx: 16, dy: 0), .center)
            return
        }
        // Right to left: the legend is on the left and the texts are
        // right-aligned; the graph itself still runs left to right in time.
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let side: CGFloat = r.width >= 660 ? 234 : 206
        let split = rtl ? r.minX + side : r.maxX - side
        line(NSPoint(x: split, y: r.minY + 14), NSPoint(x: split, y: r.maxY - 14), Mock.cardBorder)
        let t = title(c)
        let w = r.width - side - 30
        let mainX = rtl ? split + 14 : r.minX + 16
        let align: NSTextAlignment = rtl ? .right : .left
        LineText.draw(t.title, GraphView.heading, Mock.text, in: NSRect(x: mainX, y: r.minY + 10, width: w, height: 22), align)
        LineText.draw(t.sub, GraphView.small, Mock.muted, in: NSRect(x: mainX, y: r.minY + 32, width: w, height: 16), align)
        plot(NSRect(x: mainX, y: r.minY + 52, width: w, height: r.height - 62), c)
        legend(NSRect(x: rtl ? r.minX + 16 : split + 16, y: r.minY + 12, width: side - 32, height: r.height - 20), c)
    }

    private func line(_ a: NSPoint, _ b: NSPoint, _ color: NSColor, dash: [CGFloat] = []) {
        let p = NSBezierPath()
        p.move(to: a)
        p.line(to: b)
        p.lineWidth = 1
        if !dash.isEmpty { p.setLineDash(dash, count: dash.count, phase: 0) }
        color.setStroke()
        p.stroke()
    }

    /// Exactly the layers drawn, and the CPU limit's line.
    private func legend(_ r: NSRect, _ c: UsageChart) {
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        LineText.draw(c.legendTitle, GraphView.strong, Mock.text, in: NSRect(x: r.minX, y: r.minY, width: r.width, height: 20),
                      rtl ? .right : .left)
        let rows = c.legend()
        let limit = c.metric == .cpu ? graph.cpuLimit : nil
        let y0 = r.minY + 26
        let step = min((r.maxY - y0) / CGFloat(max(rows.count + (limit == nil ? 0 : 1), 1)), 26)
        if rows.isEmpty {
            LineText.draw(L("No app stood out."), GraphView.body, Mock.muted, in: NSRect(x: r.minX, y: y0, width: r.width, height: 26),
                          rtl ? .right : .left)
        }
        // Smaller text when a name wouldn't fit otherwise.
        let fits = rows.allSatisfy { LineText.width($0.name, GraphView.body) + LineText.width($0.value, GraphView.body) + 26 <= r.width }
        let font = fits ? GraphView.body : GraphView.small
        func row(_ i: Int, _ name: String, _ value: String, _ color: NSColor) -> CGFloat {
            let box = NSRect(x: r.minX, y: y0 + CGFloat(i) * step, width: r.width, height: step)
            let vw = LineText.width(value, font)
            // Mirrored right to left: the swatch and name on the right, the value on the left.
            LineText.draw(value, font, color, in: box, rtl ? .left : .right)
            let nameBox = NSRect(x: rtl ? box.minX + vw + 8 : box.minX + 18, y: box.minY, width: box.width - vw - 26, height: step)
            LineText.draw(name, font, color, in: nameBox, rtl ? .right : .left)
            return box.midY
        }
        for (i, l) in rows.enumerated() {
            let y = row(i, l.name, l.value, Mock.text)
            if let k = l.color {
                GraphView.color(k).setFill()
                NSBezierPath(roundedRect: NSRect(x: rtl ? r.maxX - 10 : r.minX, y: y - 5, width: 10, height: 10), xRadius: 2, yRadius: 2).fill()
            }
        }
        if let limit {
            let y = row(rows.count, L("Your limit"), "\(limit)%", Mock.muted)
            let x0 = rtl ? r.maxX - 12 : r.minX
            line(NSPoint(x: x0, y: y), NSPoint(x: x0 + 12, y: y), Mock.text, dash: [5, 2])
        }
    }

    private static func color(_ k: Int) -> NSColor { colors[min(max(k, 0), colors.count - 1)] }

    /// The axes, the layers, the names inside them and the alerts.
    private func plot(_ r: NSRect, _ c: UsageChart) {
        let small = GraphView.small, strong = GraphView.strong
        let labels = c.ticks.map(c.tickLabel)
        let left = r.minX + (labels.map { LineText.width($0, small) }.max() ?? 0) + 8
        let area = NSRect(x: left, y: r.minY + 18, width: r.maxX - left, height: r.height - 36)
        guard area.width >= 40, area.height >= 20 else { return }
        let span = Double(max(c.to - min(c.from, c.to), 1))
        let x = { (at: UInt64) -> CGFloat in area.minX + area.width * CGFloat(Double(at - min(c.from, at)) / span) }
        let y = { (v: Double) -> CGFloat in area.maxY - area.height * CGFloat(min(max(v / c.top, 0), 1)) }
        for (t, l) in zip(c.ticks, labels) {
            line(NSPoint(x: area.minX, y: y(t)), NSPoint(x: area.maxX, y: y(t)), Mock.rowLine)
            LineText.draw(l, small, Mock.muted, in: NSRect(x: r.minX, y: y(t) - 9, width: area.minX - 8 - r.minX, height: 18), .right)
        }

        // The layers, bottom first. `base` is the top of the one below.
        let xs = c.times.map(x)
        let n = xs.count
        var base = [Double](repeating: 0, count: n)
        var names: [(name: String, at: NSRect)] = []
        for l in c.layers {
            let top = zip(base, l.values).map { $0 + $1 }
            var from = 0
            for to in c.breaks + [n] {
                if to - from >= 2 {
                    let p = NSBezierPath()
                    p.move(to: NSPoint(x: xs[from], y: y(top[from])))
                    for i in from + 1..<to { p.line(to: NSPoint(x: xs[i], y: y(top[i]))) }
                    for i in (from..<to).reversed() { p.line(to: NSPoint(x: xs[i], y: y(base[i]))) }
                    p.close()
                    GraphView.color(l.color).setFill()
                    p.fill()
                    // A thin white line keeps neighbouring layers apart.
                    for i in from + 1..<to where base[i - 1] > 0 && base[i] > 0 && (l.values[i - 1] > 0 || l.values[i] > 0) {
                        line(NSPoint(x: xs[i - 1], y: y(base[i - 1])), NSPoint(x: xs[i], y: y(base[i])), Mock.panel)
                    }
                }
                from = to
            }
            if l.color < UsageChart.named {
                let need = LineText.width(l.name, strong) + 12
                if let at = room(xs, c.breaks, top: top.map(y), base: base.map(y), need: need) { names.append((l.name, at)) }
            }
            base = top
        }
        for n in names { LineText.draw(n.name, strong, Mock.text, in: n.at, .center) }

        if c.metric == .cpu, let limit = graph.cpuLimit {
            let ly = y(Double(limit))
            line(NSPoint(x: area.minX, y: ly), NSPoint(x: area.maxX, y: ly), Mock.text, dash: [8, 3])
        }

        // The alerts: the picked one first, then the newest, as far as there
        // is room for their labels.
        var taken: [ClosedRange<CGFloat>] = []
        for m in c.marks.filter({ $0.entry == picked }) + c.marks.filter({ $0.entry != picked }) {
            let mx = x(m.at)
            let lw = LineText.width(m.label, strong) + 4
            let lx = mx + 4 + lw <= area.maxX ? mx + 4 : mx - 4 - lw
            let place = min(lx, mx) - 4...max(lx + lw, mx) + 4
            if taken.contains(where: { $0.overlaps(place) }) { continue }
            taken.append(place)
            line(NSPoint(x: mx, y: r.minY), NSPoint(x: mx, y: area.maxY), Mock.text, dash: m.entry == picked ? [] : [2, 2])
            LineText.draw(m.label, strong, Mock.text, in: NSRect(x: lx, y: r.minY - 2, width: lw, height: 18))
        }

        // The time under the graph: hours for up to a day and a half, else days.
        let f = span > 36 * 3600 ? GraphView.day : GraphView.clock
        let steps = area.width >= 380 ? 4 : 2
        for i in 0...steps {
            let at = c.from + UInt64(span * Double(i) / Double(steps))
            let align: NSTextAlignment = i == 0 ? .left : (i == steps ? .right : .center)
            let lx = i == 0 ? x(at) : (i == steps ? x(at) - 100 : x(at) - 50)
            LineText.draw(GraphView.text(at, f), small, Mock.muted, in: NSRect(x: lx, y: area.maxY + 2, width: 100, height: 16), align)
        }
    }

    /// The best place for a name `need` wide inside a layer, where the layer
    /// is tall enough for that whole width. `top` and `base` are its edges,
    /// from the top of the view.
    private func room(_ xs: [CGFloat], _ breaks: [Int], top: [CGFloat], base: [CGFloat], need: CGFloat) -> NSRect? {
        let high: CGFloat = 20
        var best: (space: CGFloat, at: NSRect)?
        // Fifty places are plenty to choose from.
        for i in stride(from: 0, to: xs.count, by: max(xs.count / 50, 1)) {
            let l = xs[i] - need / 2, r = xs[i] + need / 2
            // The points just outside count too: the edge slopes towards them.
            guard let a = xs.lastIndex(where: { $0 <= l }), let b = xs.firstIndex(where: { $0 >= r }) else { continue }
            if breaks.contains(where: { $0 > a && $0 <= b }) { continue }
            guard let up = top[a...b].max(), let low = base[a...b].min() else { continue }
            if low - up >= high, low - up > (best?.space ?? 0) {
                best = (low - up, NSRect(x: l, y: (up + low - high) / 2, width: need, height: high))
            }
        }
        return best?.at
    }
}
