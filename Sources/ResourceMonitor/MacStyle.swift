// The Mac mockup's look: colours, the left list of screens with icons and
// a blue marker, and the white main panel.

import AppKit

enum Mock {
    static let windowBG = NSColor(srgbRed: 0xEC / 255, green: 0xEC / 255, blue: 0xEE / 255, alpha: 1)
    static let panel = NSColor.white
    static let border = NSColor(srgbRed: 0xDC / 255, green: 0xDC / 255, blue: 0xDE / 255, alpha: 1)
    static let cardBorder = NSColor(srgbRed: 0xE5 / 255, green: 0xE5 / 255, blue: 0xE5 / 255, alpha: 1)
    static let rowLine = NSColor(srgbRed: 0xEF / 255, green: 0xEF / 255, blue: 0xEF / 255, alpha: 1)
    static let text = NSColor(srgbRed: 0x1B / 255, green: 0x1B / 255, blue: 0x1B / 255, alpha: 1)
    static let muted = NSColor(srgbRed: 0x6E / 255, green: 0x6E / 255, blue: 0x73 / 255, alpha: 1)
    static let accent = NSColor(srgbRed: 0x00, green: 0x66 / 255, blue: 0xCC / 255, alpha: 1)
    static let selected = NSColor(srgbRed: 0xDC / 255, green: 0xDC / 255, blue: 0xE0 / 255, alpha: 1)
    static let hover = NSColor(srgbRed: 0xE0 / 255, green: 0xE0 / 255, blue: 0xE3 / 255, alpha: 1)
    static let cpu = NSColor(srgbRed: 0x00, green: 0x67 / 255, blue: 0xC0 / 255, alpha: 1)
    static let ram = NSColor(srgbRed: 0x7A / 255, green: 0x3E / 255, blue: 0xA8 / 255, alpha: 1)
    static let net = NSColor(srgbRed: 0xB5 / 255, green: 0x4D / 255, blue: 0x00, alpha: 1)
    static let disk = NSColor(srgbRed: 0x0F / 255, green: 0x7B / 255, blue: 0x0F / 255, alpha: 1)
    static let gpu = NSColor(srgbRed: 0x00, green: 0x7C / 255, blue: 0x89 / 255, alpha: 1)
    static let temp = NSColor(srgbRed: 0xC4 / 255, green: 0x2B / 255, blue: 0x1C / 255, alpha: 1)
    /// A light panel for a suggestion or a note.
    static let noteBG = NSColor(srgbRed: 0xEE / 255, green: 0xF4 / 255, blue: 0xFB / 255, alpha: 1)
    static let warnBG = NSColor(srgbRed: 1, green: 0xF4 / 255, blue: 0xCE / 255, alpha: 1)
    static let warnFG = NSColor(srgbRed: 0x9D / 255, green: 0x5D / 255, blue: 0x00, alpha: 1)
    static let okBG = NSColor(srgbRed: 0xDF / 255, green: 0xF6 / 255, blue: 0xDD / 255, alpha: 1)

    static func titleFont() -> NSFont { .systemFont(ofSize: 28, weight: .semibold) }
}

/// One screen in the left list: a 30-point row with a line icon.
@MainActor
final class NavButton: NSButton {
    let page: Page
    var isCurrent = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }

    init(page: Page) {
        self.page = page
        super.init(frame: .zero)
        isBordered = false
        title = page.title
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        if isCurrent || hovering {
            (isCurrent ? Mock.selected : Mock.hover).setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        }
        if isCurrent {
            Mock.accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: r.midY - 8, width: 3, height: 16), xRadius: 1.5, yRadius: 1.5).fill()
        }
        NavButton.icon(page, in: NSRect(x: 10, y: r.midY - 8, width: 16, height: 16))
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: isCurrent ? .semibold : .regular),
                                                    .foregroundColor: Mock.text]
        let s = page.title as NSString
        let h = s.size(withAttributes: attrs).height
        s.draw(at: NSPoint(x: 36, y: r.midY - h / 2), withAttributes: attrs)
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).stroke()
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    /// The mockup's 16-point line icons.
    static func icon(_ p: Page, in r: NSRect) {
        // The view isn't flipped: y grows upward, so flip the mockup's y.
        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: r.minX + x, y: r.maxY - y) }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rad: CGFloat = 1.5) -> NSBezierPath {
            NSBezierPath(roundedRect: NSRect(x: r.minX + x, y: r.maxY - y - h, width: w, height: h), xRadius: rad, yRadius: rad)
        }
        func line(_ pts: [(CGFloat, CGFloat)]) -> NSBezierPath {
            let b = NSBezierPath()
            for (i, q) in pts.enumerated() { i == 0 ? b.move(to: pt(q.0, q.1)) : b.line(to: pt(q.0, q.1)) }
            return b
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ rad: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: NSRect(x: r.minX + x - rad, y: r.maxY - y - rad, width: rad * 2, height: rad * 2))
        }
        var paths: [NSBezierPath] = []
        switch p {
        case .overview: paths = [rect(1.5, 1.5, 5.5, 5.5), rect(9, 1.5, 5.5, 5.5), rect(1.5, 9, 5.5, 5.5), rect(9, 9, 5.5, 5.5)]
        case .activity: paths = [line([(4, 11.5), (4, 6), (6, 2.5), (10, 2.5), (12, 6), (12, 11.5)]), line([(2.5, 11.5), (13.5, 11.5)]), line([(6.5, 13.5), (9.5, 13.5)])]
        case .memory: paths = [rect(1.5, 4, 13, 7)] + (0..<4).map { line([(4 + CGFloat($0) * 3, 11), (4 + CGFloat($0) * 3, 13.5)]) }
        case .cpu:
            paths = [rect(3.5, 3.5, 9, 9), rect(6, 6, 4, 4)]
            for v: CGFloat in [6, 10] {
                paths += [line([(v, 1), (v, 3.5)]), line([(v, 12.5), (v, 15)]), line([(1, v), (3.5, v)]), line([(12.5, v), (15, v)])]
            }
        case .network: paths = [line([(5, 13), (5, 3)]), line([(2.5, 5.5), (5, 3), (7.5, 5.5)]), line([(11, 3), (11, 13)]), line([(8.5, 10.5), (11, 13), (13.5, 10.5)])]
        case .disks: paths = [rect(1.5, 4.5, 13, 7), line([(4, 8), (8, 8)]), circle(11.5, 8, 0.8)]
        case .display: paths = [rect(1.5, 2.5, 13, 9, 1), rect(10, 4, 3, 6, 0), line([(5.5, 14), (10.5, 14)])]
        case .help:
            // A question mark in a circle: an arc over the top, then the stem and the dot.
            let hook = NSBezierPath()
            hook.appendArc(withCenter: pt(8, 6.2), radius: 2.1, startAngle: 165, endAngle: -45, clockwise: true)
            hook.line(to: pt(8, 8.9))
            hook.line(to: pt(8, 9.9))
            paths = [circle(8, 8, 6.5), hook, circle(8, 12, 0.45)]
        case .about: paths = [circle(8, 8, 6.5), line([(8, 7.2), (8, 11.2)]), circle(8, 4.9, 0.5)]
        case .settings:
            // A cogwheel: eight teeth around a ring, and the hole in the middle.
            var gear: [(CGFloat, CGFloat)] = []
            for i in 0..<8 {
                let a = CGFloat(i) * 45
                for (da, rad) in [(-17.0, 5.0), (-9.0, 7.0), (9.0, 7.0), (17.0, 5.0)] as [(CGFloat, CGFloat)] {
                    let t = (a + da) * .pi / 180
                    gear.append((8 + rad * cos(t), 8 + rad * sin(t)))
                }
            }
            let g = line(gear)
            g.close()
            g.lineJoinStyle = .round
            paths = [g, circle(8, 8, 2.1)]
        case .gpu:
            // A graphics card: the board, its fan and the connector.
            paths = [rect(1.5, 3.5, 13, 8, 1.5), circle(6, 7.5, 2.2), line([(10, 6), (12.5, 6)]), line([(10, 9), (12.5, 9)]),
                     line([(3.5, 11.5), (3.5, 13.5)]), line([(7, 11.5), (7, 13.5)])]
        }
        Mock.text.setStroke()
        for b in paths {
            b.lineWidth = 1.2
            b.lineCapStyle = .round
            b.stroke()
        }
    }
}
