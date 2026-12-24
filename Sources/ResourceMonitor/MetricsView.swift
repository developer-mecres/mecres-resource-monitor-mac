// The drawn part of the main window's screens: numbers, bars and graphs.

import AppKit
import MonitorCore

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Draws the Overview, Memory, CPU, Network and Disks screens. Uses the
/// system's colours, so it follows light and dark mode.
@MainActor
final class MetricsView: NSView {
    var page: Page = .overview { didSet { needsDisplay = true } }
    var data = ViewData() { didSet { needsDisplay = true } }
    /// Memory screen: false once the graph card's X was pressed.
    var graphShown = true { didSet { needsDisplay = true } }
    /// Where the graph card starts, for the X button over it.
    static let graphTop: CGFloat = 136
    /// Opens another screen when a card or the Display modes button is clicked.
    var navigate: ((Page) -> Void)?
    private var targets: [(NSRect, Page)] = []

    override var isFlipped: Bool { true }

    @discardableResult
    private func text(_ s: String, _ r: NSRect, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = Mock.text,
                      right: Bool = false, lines: Int = 1) -> CGFloat {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        para.alignment = right ? .right : .left
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: para]
        let box = NSRect(x: r.minX, y: r.minY, width: max(r.width, 1), height: size * 1.35 * CGFloat(lines))
        (s as NSString).draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        return min((s as NSString).size(withAttributes: attrs).width, r.width)
    }

    private func measure(_ s: String, size: CGFloat = 13) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)]).width
    }

    private func card(_ r: NSRect, _ fill: NSColor = Mock.panel) {
        let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        fill.setFill()
        p.fill()
        Mock.cardBorder.setStroke()
        p.stroke()
    }

    private func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ pct: Double, _ limit: Int, _ color: NSColor) {
        Mock.rowLine.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: 6), xRadius: 3, yRadius: 3).fill()
        let l = Double(limit)
        (pct >= l ? NSColor.systemRed : (pct >= l - 10 ? NSColor.systemOrange : color)).setFill()
        let f = w * CGFloat(min(max(pct, 0), 100) / 100)
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: f, height: 6), xRadius: 3, yRadius: 3).fill()
    }

    /// The mockup's graph: a line with a light fill under it, oldest on the
    /// left. A nil max scales to the largest value.
    private func area(_ r: NSRect, _ values: [Double], max top: Double?, _ color: NSColor) {
        guard values.count >= 2 else { return }
        let m = Swift.max(top ?? (values.max() ?? 0), 1e-9)
        let line = NSBezierPath()
        for (i, v) in values.enumerated() {
            let x = r.minX + r.width * CGFloat(i) / CGFloat(values.count - 1)
            let y = r.maxY - 1 - (r.height - 2) * CGFloat(Swift.min(Swift.max(v / m, 0), 1))
            i == 0 ? line.move(to: NSPoint(x: x, y: y)) : line.line(to: NSPoint(x: x, y: y))
        }
        let fill = line.copy() as! NSBezierPath
        fill.line(to: NSPoint(x: r.maxX, y: r.maxY))
        fill.line(to: NSPoint(x: r.minX, y: r.maxY))
        fill.close()
        color.withAlphaComponent(0.12).setFill()
        fill.fill()
        color.setStroke()
        line.lineWidth = 1.5
        line.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let t = targets.first(where: { $0.0.contains(p) }) { navigate?(t.1) }
    }

    override func resetCursorRects() {
        for t in targets { addCursorRect(t.0, cursor: .pointingHand) }
    }

    override func draw(_ dirtyRect: NSRect) {
        targets.removeAll()
        defer { window?.invalidateCursorRects(for: self) }
        let w = bounds.width, h = bounds.height
        guard let s = data.snap else {
            text("Reading your Mac...", NSRect(x: 0, y: 0, width: w, height: 20), color: Mock.muted)
            return
        }
        let cpu = data.hist.map(\.cpu), mem = data.hist.map(\.mem)
        let down = data.hist.map(\.down), up = data.hist.map(\.up)
        switch page {
        case .overview: overview(s, w, h, cpu, mem, down)
        case .memory:
            metric(s, w, h, big: Format.bytes(s.memFree), sub: "free  \u{b7}  \(Format.bytes(s.memUsed)) of \(Format.bytes(s.memTotal)) in use",
                   color: Mock.ram, pct: s.memPercent, limit: data.memLimit, label: "Memory use: alert above \(data.memLimit)%", values: mem, max: 100)
        case .cpu:
            metric(s, w, h, big: Format.percent(s.cpuPercent), sub: "all processor cores together", color: Mock.cpu,
                   pct: s.cpuPercent, limit: data.cpuLimit, label: "CPU use: alert above \(data.cpuLimit)% for 1 minute", values: cpu, max: 100)
        case .network:
            metric(s, w, h, big: "\u{2193} \(Format.mbps(s.netDownBps))", sub: "down  \u{b7}  \u{2191} \(Format.mbps(s.netUpBps)) up", color: Mock.net,
                   pct: nil, limit: 0, label: "Download and upload. There are no network alerts.", values: down, max: nil, second: up)
        case .gpu:
            let g = s.gpuPercent
            metric(s, w, h, big: g.map(Format.percent) ?? "-", sub: g == nil ? "Reading the GPU..." : "graphics processor busy",
                   color: Mock.gpu, pct: g, limit: 101, label: "GPU use", values: data.hist.compactMap(\.gpu), max: 100)
        default: break
        }
    }

    private func overview(_ s: Snapshot, _ w: CGFloat, _ h: CGFloat, _ cpu: [Double], _ mem: [Double], _ down: [Double]) {
        let gap: CGFloat = 16
        let ch: CGFloat = 172
        let main = s.volumes.first { $0.id == "/" } ?? s.volumes.first
        var cards: [(String, String, String, [Double], Double?, NSColor, Page?)] = [
            ("CPU", Format.percent(s.cpuPercent), "All processor cores together", cpu, 100, Mock.cpu, .cpu),
            ("Free RAM", Format.bytes(s.memFree), "\(Format.bytes(s.memUsed)) of \(Format.bytes(s.memTotal)) in use (\(Format.percent(s.memPercent)))", mem, 100, Mock.ram, .memory),
            ("Network", "\u{2193} \(Format.mbps(s.netDownBps))", "down  \u{b7}  \u{2191} \(Format.mbps(s.netUpBps)) up", down, nil, Mock.net, .network),
            (main?.label ?? "Disk", main.map { Format.bytes($0.free) } ?? "-", main.map { "free of \(Format.bytes($0.total))" } ?? "No drives monitored", [], nil, Mock.disk, .disks),
        ]
        // Only when turned on in Settings and the Mac reports them.
        if data.showGPU {
            cards.append(("GPU", s.gpuPercent.map(Format.percent) ?? "-", "Graphics processor busy", data.hist.compactMap(\.gpu), 100, Mock.gpu, .gpu))
        }
        if data.showTemp {
            cards.append(("Temperature", s.tempC.map(Format.temp) ?? "-", "CPU, average of its sensors", data.hist.compactMap(\.temp), 110, Mock.temp, nil))
        }
        let cols: CGFloat = w < 760 ? 2 : (cards.count <= 4 ? 4 : (w >= 1100 ? CGFloat(cards.count) : 3))
        let cw = (w - gap * (cols - 1)) / cols
        var bottomOfCards: CGFloat = 0
        for (i, c) in cards.enumerated() {
            let col = CGFloat(i).truncatingRemainder(dividingBy: cols), row = (CGFloat(i) / cols).rounded(.down)
            let r = NSRect(x: col * (cw + gap), y: row * (ch + gap), width: cw, height: ch)
            bottomOfCards = r.maxY
            card(r)
            if let p = c.6 { targets.append((r, p)) }
            let ix = r.minX + 16, iw = r.width - 32
            text(c.0, NSRect(x: ix, y: r.minY + 14, width: iw, height: 16), size: 13, color: Mock.muted)
            text(c.1, NSRect(x: ix, y: r.minY + 32, width: iw, height: 40), size: 30, weight: .semibold, color: c.5)
            text(c.2, NSRect(x: ix, y: r.minY + 76, width: iw, height: 16), size: 13, color: Mock.muted)
            let g = NSRect(x: ix, y: r.minY + 104, width: iw, height: r.height - 118)
            if i == 3, let v = main {
                bar(ix, g.minY + 20, iw, v.usedPercent, data.diskLimit, Mock.disk)
                text("\(Format.percent(v.usedPercent)) used", NSRect(x: ix, y: g.minY + 34, width: iw, height: 16), size: 13, color: Mock.muted)
            } else {
                area(g, c.3, max: c.4, c.5)
            }
        }
        let below = bottomOfCards + gap
        let bottom = Swift.max(h, below + 160)
        let split = (w - gap) * 2 / 3
        // Drives: free space first, on the right, so a long name is what's cut.
        let dr = NSRect(x: 0, y: below, width: split, height: bottom - below)
        card(dr)
        targets.append((dr, .disks))
        text("Drives", NSRect(x: 16, y: dr.minY + 14, width: dr.width - 32, height: 20), size: 16, weight: .semibold)
        var y = dr.minY + 48
        for v in s.volumes where y + 36 < dr.maxY {
            let right = "\(Format.bytes(v.free)) free of \(Format.bytes(v.total))"
            let rw = measure(right)
            text(right, NSRect(x: dr.maxX - 16 - rw - 2, y: y, width: rw + 2, height: 18), color: Mock.muted, right: true)
            text(v.label, NSRect(x: 16, y: y, width: dr.width - 44 - rw, height: 18))
            bar(16, y + 24, dr.width - 32, v.usedPercent, data.diskLimit, Mock.disk)
            y += 42
        }
        if s.volumes.isEmpty { text("No drives monitored. Turn them on on the Disks screen.", NSRect(x: 16, y: y, width: dr.width - 32, height: 18), color: Mock.muted) }
        // Alerts: a short title with the limit on its own line, so neither is cut.
        let ar = NSRect(x: split + gap, y: below, width: w - split - gap, height: bottom - below)
        card(ar)
        targets.append((ar, .activity))
        text("Alerts", NSRect(x: ar.minX + 16, y: ar.minY + 14, width: ar.width - 32, height: 20), size: 16, weight: .semibold)
        var over: [(String, String)] = []
        if data.memOn, s.memPercent > Double(data.memLimit) { over.append(("Memory \(Format.percent(s.memPercent))", "Over your \(data.memLimit)% limit")) }
        if data.cpuOn, s.cpuPercent > Double(data.cpuLimit) { over.append(("CPU \(Format.percent(s.cpuPercent))", "Over your \(data.cpuLimit)% limit")) }
        if data.diskOn {
            for v in s.volumes where v.usedPercent > Double(data.diskLimit) {
                over.append(("\(v.label) \(Format.percent(v.usedPercent)) full", "Over your \(data.diskLimit)% limit"))
            }
        }
        var ay = ar.minY + 48
        func box(_ bg: NSColor, _ dot: NSColor, _ t: String, _ sub: String) {
            let b = NSRect(x: ar.minX + 16, y: ay, width: ar.width - 32, height: 54)
            bg.setFill()
            NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6).fill()
            dot.setFill()
            NSBezierPath(ovalIn: NSRect(x: b.minX + 12, y: b.minY + 12, width: 12, height: 12)).fill()
            text(t, NSRect(x: b.minX + 34, y: b.minY + 8, width: b.width - 42, height: 18), weight: .semibold)
            text(sub, NSRect(x: b.minX + 34, y: b.minY + 28, width: b.width - 42, height: 16), size: 13, color: Mock.muted)
            ay += 62
        }
        if over.isEmpty { box(Mock.okBG, Mock.disk, "All within your limits", "Memory, CPU and drives are fine.") }
        for o in over.prefix(2) { box(Mock.warnBG, Mock.warnFG, o.0, o.1) }
        if let last = data.recent.first, ay + 40 < ar.maxY {
            let when = DateFormatter.localizedString(from: Date(timeIntervalSince1970: TimeInterval(last.1)), dateStyle: .none, timeStyle: .short)
            text("Last alert, \(when)", NSRect(x: ar.minX + 16, y: ay + 4, width: ar.width - 32, height: 16), size: 13, color: Mock.muted)
            text(last.0, NSRect(x: ar.minX + 16, y: ay + 22, width: ar.width - 32, height: 54), lines: 3)
        }
    }

    private func metric(_ s: Snapshot, _ w: CGFloat, _ h: CGFloat, big: String, sub: String, color: NSColor, pct: Double?, limit: Int,
                        label: String, values: [Double], max top: Double?, second: [Double]? = nil) {
        let head = NSRect(x: 0, y: 0, width: w, height: 120)
        card(head)
        text(big, NSRect(x: 20, y: 18, width: w - 40, height: 40), size: 30, weight: .semibold, color: color)
        text(sub, NSRect(x: 20, y: 62, width: w - 40, height: 18), color: Mock.muted)
        if let p = pct { bar(20, 92, w - 40, p, limit, color) }
        guard graphShown || page != .memory else { return }
        let g = NSRect(x: 0, y: MetricsView.graphTop, width: w, height: Swift.max(h - MetricsView.graphTop, 140))
        card(g)
        // Room on the right (left in right-to-left languages) for the X.
        let lx: CGFloat = NSApp.userInterfaceLayoutDirection == .rightToLeft ? 44 : 20
        text(label, NSRect(x: lx, y: g.minY + 14, width: w - 64, height: 18), weight: .semibold)
        text("The last \(values.count) readings", NSRect(x: lx, y: g.minY + 34, width: w - 64, height: 16), size: 13, color: Mock.muted)
        let inner = NSRect(x: 20, y: g.minY + 60, width: w - 40, height: g.height - 80)
        if let second {
            let half = inner.height / 2
            area(NSRect(x: inner.minX, y: inner.minY, width: inner.width, height: half - 10), values, max: top, color)
            text("Upload speed", NSRect(x: inner.minX, y: inner.minY + half, width: inner.width, height: 16), size: 13, color: Mock.muted)
            area(NSRect(x: inner.minX, y: inner.minY + half + 20, width: inner.width, height: half - 20), second, max: nil, Mock.cpu)
        } else {
            area(inner, values, max: top, color)
        }
    }
}
