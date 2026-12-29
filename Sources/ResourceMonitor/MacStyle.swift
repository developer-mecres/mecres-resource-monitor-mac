// The Mac mockup's look: colours, the left list of screens with icons and
// a blue marker, and the white main panel.

import AppKit
import MonitorCore

enum Mock {
    static let windowBG = NSColor(srgbRed: 0xEC / 255, green: 0xEC / 255, blue: 0xEE / 255, alpha: 1)
    static let panel = NSColor.white
    static let border = NSColor(srgbRed: 0xDC / 255, green: 0xDC / 255, blue: 0xDE / 255, alpha: 1)
    static let cardBorder = NSColor(srgbRed: 0xE5 / 255, green: 0xE5 / 255, blue: 0xE5 / 255, alpha: 1)
    static let rowLine = NSColor(srgbRed: 0xEF / 255, green: 0xEF / 255, blue: 0xEF / 255, alpha: 1)
    static let text = NSColor(srgbRed: 0x1B / 255, green: 0x1B / 255, blue: 0x1B / 255, alpha: 1)
    static let muted = NSColor(srgbRed: 0x6E / 255, green: 0x6E / 255, blue: 0x73 / 255, alpha: 1)
    static let iconStroke = NSColor(srgbRed: 0x7C / 255, green: 0x3A / 255, blue: 0xED / 255, alpha: 1)
    static let iconFill = NSColor(srgbRed: 0xC4 / 255, green: 0xB5 / 255, blue: 0xFD / 255, alpha: 1)
    static let accent = NSColor(srgbRed: 0x7C / 255, green: 0x3A / 255, blue: 0xED / 255, alpha: 1)
    static let selected = NSColor(srgbRed: 0xEC / 255, green: 0xE6 / 255, blue: 0xFB / 255, alpha: 1)
    static let hover = NSColor(srgbRed: 0xF3 / 255, green: 0xEF / 255, blue: 0xFD / 255, alpha: 1)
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
    /// Unread support replies; 0 shows nothing.
    var badge = 0 {
        didSet {
            setAccessibilityLabel(badge > 0 ? L("{0}, {1} unread", page.title, badge) : page.title)
            needsDisplay = true
        }
    }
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
        if hovering && !isCurrent {
            // A lilac outline so the hover is clearly seen.
            Mock.accent.withAlphaComponent(0.35).setStroke()
            NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).stroke()
        }
        // Right to left: the marker, icon and name start at the right edge,
        // the badge sits on the left.
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        func lead(_ x: CGFloat, _ w: CGFloat) -> CGFloat { rtl ? r.maxX - x - w : r.minX + x }
        if isCurrent {
            Mock.accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: lead(0, 3), y: r.midY - 8, width: 3, height: 16), xRadius: 1.5, yRadius: 1.5).fill()
        }
        NavButton.icon(page, in: NSRect(x: lead(10, 16), y: r.midY - 8, width: 16, height: 16))
        let n = "\(badge)" as NSString
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                                                    .foregroundColor: NSColor.white]
        let badgeSize = n.size(withAttributes: small)
        let badgeW = max(16, badgeSize.width + 8)
        // A long name is cut short with "..." before the badge.
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        para.alignment = rtl ? .right : .left
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: isCurrent ? .semibold : .regular),
                                                    .foregroundColor: hovering && !isCurrent ? Mock.accent : Mock.text,
                                                    .paragraphStyle: para]
        let s = page.title as NSString
        let h = ceil(s.size(withAttributes: attrs).height) + 1
        let room = max(r.width - 36 - (badge > 0 ? badgeW + 16 : 8), 10)
        s.draw(in: NSRect(x: lead(36, room), y: r.midY - h / 2, width: room, height: h), withAttributes: attrs)
        if badge > 0 {
            let dot = NSRect(x: rtl ? r.minX + 8 : r.maxX - badgeW - 8, y: r.midY - 8, width: badgeW, height: 16)
            Mock.accent.setFill()
            NSBezierPath(roundedRect: dot, xRadius: 8, yRadius: 8).fill()
            n.draw(at: NSPoint(x: dot.midX - badgeSize.width / 2, y: dot.midY - badgeSize.height / 2), withAttributes: small)
        }
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).stroke()
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    /// The 16-point duotone icons: Mecres purple outline, lilac fill.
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
        var fills: [NSBezierPath] = []   // Shapes that also get the lilac fill.
        func filled(_ b: NSBezierPath) -> NSBezierPath { fills.append(b); return b }
        switch p {
        case .overview: paths = [filled(rect(1.5, 1.5, 5.5, 5.5)), rect(9, 1.5, 5.5, 5.5), rect(1.5, 9, 5.5, 5.5), filled(rect(9, 9, 5.5, 5.5))]
        case .activity:
            // A bell: filled body, rim, clapper and top stud.
            paths = [filled(line([(4, 11), (4, 6.5), (5.2, 3.8), (8, 2.5), (10.8, 3.8), (12, 6.5), (12, 11)])),
                     line([(2.5, 11), (13.5, 11)]), line([(6.5, 13.5), (9.5, 13.5)]), line([(8, 1), (8, 2.5)])]
            fills.last.map { $0.close() }
        case .memory:
            paths = [filled(rect(1, 4, 14, 6.5)), line([(4, 7.2), (6, 7.2)]), line([(10, 7.2), (12, 7.2)])]
                + (0..<4).map { line([(3.5 + CGFloat($0) * 3, 10.5), (3.5 + CGFloat($0) * 3, 13)]) }
        case .cpu:
            paths = [filled(rect(3.5, 3.5, 9, 9)), rect(6.2, 6.2, 3.6, 3.6)]
            for v: CGFloat in [6, 10] {
                paths += [line([(v, 1), (v, 3.5)]), line([(v, 12.5), (v, 15)]), line([(1, v), (3.5, v)]), line([(12.5, v), (15, v)])]
            }
        case .network: paths = [line([(5, 13), (5, 3)]), line([(2.5, 5.5), (5, 3), (7.5, 5.5)]), line([(11, 3), (11, 13)]), line([(8.5, 10.5), (11, 13), (13.5, 10.5)])]
        case .disks: paths = [filled(rect(1, 4.5, 14, 7)), line([(3.5, 8), (7.5, 8)]), circle(11.8, 8, 0.9)]
        case .display: paths = [filled(rect(1, 2, 14, 9.5, 1.5)), rect(10, 4, 3, 5.5, 0.5), line([(5.5, 14), (10.5, 14)]), line([(8, 11.5), (8, 14)])]
        case .help:
            // The support-agent headset (as in Battery Doctor and Family Den):
            // band over the head, two filled ear cups and the microphone arm.
            let band = NSBezierPath()
            band.appendArc(withCenter: pt(8, 7), radius: 5, startAngle: 180, endAngle: 0, clockwise: true)
            paths = [band, filled(rect(1.5, 7, 3, 4.5, 1)), filled(rect(11.5, 7, 3, 4.5, 1)),
                     line([(13, 11.5), (13, 13.5), (9.5, 14.5)]), circle(8.5, 14.5, 1)]
        case .about: paths = [filled(circle(8, 8, 6.5)), line([(8, 7.2), (8, 11.2)]), circle(8, 4.9, 0.6)]
        case .settings:
            // Two sliders with lilac knobs.
            paths = [line([(2, 5), (14, 5)]), line([(2, 11), (14, 11)]), filled(circle(6, 5, 2.2)), filled(circle(10.5, 11, 2.2))]
        case .gpu:
            // A graphics card: the board, its fan and the bracket.
            paths = [filled(rect(1, 4, 14, 7.5, 1.5)), circle(10, 7.8, 2.4), line([(4, 6.5), (4, 9)]), line([(6, 6.5), (6, 9)]),
                     line([(3.5, 11.5), (3.5, 14)])]
        }
        Mock.iconFill.setFill()
        for b in fills { b.fill() }
        Mock.iconStroke.setStroke()
        for b in paths {
            b.lineWidth = 1.3
            b.lineCapStyle = .round
            b.lineJoinStyle = .round
            b.stroke()
        }
    }
}

/// The primary button (Send, Open): filled with the Mecres purple, whatever
/// the system's accent colour is.
@MainActor
final class PrimaryButton: NSButton {
    override var title: String {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    init(_ text: String) {
        super.init(frame: .zero)
        title = text
        isBordered = false
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { nil }

    private var textAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white]
    }

    override var intrinsicContentSize: NSSize {
        let w = (title as NSString).size(withAttributes: textAttributes).width
        return NSSize(width: max(80, w.rounded(.up) + 32), height: 28)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        Mock.accent.withAlphaComponent(!isEnabled ? 0.4 : (isHighlighted ? 0.75 : 1)).setFill()
        NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        let s = title as NSString
        let size = s.size(withAttributes: textAttributes)
        s.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: textAttributes)
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).stroke()
        }
    }

    override var acceptsFirstResponder: Bool { isEnabled }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
}

/// One choice in a small picker: outlined, filled with the Mecres purple
/// when chosen.
@MainActor
final class ChipButton: NSButton {
    var isChosen = false {
        didSet {
            setAccessibilityValue(isChosen ? 1 : 0)
            needsDisplay = true
        }
    }

    init(_ text: String) {
        super.init(frame: .zero)
        title = text
        isBordered = false
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        setAccessibilityRole(.radioButton)
        setAccessibilityValue(0)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        (isChosen ? Mock.accent : Mock.panel).setFill()
        path.fill()
        (isChosen ? Mock.accent : Mock.border).setStroke()
        path.stroke()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: isChosen ? .semibold : .regular),
            .foregroundColor: (isChosen ? NSColor.white : Mock.text).withAlphaComponent(isEnabled ? 1 : 0.5),
        ]
        let s = title as NSString
        let size = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attrs)
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).stroke()
        }
    }

    override var acceptsFirstResponder: Bool { isEnabled }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
}

/// The coloured rating faces: yellow and smiling, or red and angry.
enum Face {
    static func image(happy: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            (happy ? NSColor.systemYellow : NSColor.systemRed).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
            let ink = happy ? Mock.text : NSColor.white
            ink.setFill()
            ink.setStroke()
            NSBezierPath(ovalIn: NSRect(x: 5, y: 9, width: 2.4, height: 2.4)).fill()
            NSBezierPath(ovalIn: NSRect(x: 10.6, y: 9, width: 2.4, height: 2.4)).fill()
            let mouth = NSBezierPath()
            mouth.lineWidth = 1.4
            mouth.lineCapStyle = .round
            if happy {
                mouth.move(to: NSPoint(x: 5, y: 7))
                mouth.curve(to: NSPoint(x: 13, y: 7), controlPoint1: NSPoint(x: 6.5, y: 3), controlPoint2: NSPoint(x: 11.5, y: 3))
            } else {
                mouth.move(to: NSPoint(x: 5.5, y: 4.5))
                mouth.curve(to: NSPoint(x: 12.5, y: 4.5), controlPoint1: NSPoint(x: 7, y: 7.5), controlPoint2: NSPoint(x: 11, y: 7.5))
                // Frowning brows.
                mouth.move(to: NSPoint(x: 4.5, y: 13.8))
                mouth.line(to: NSPoint(x: 7.8, y: 12))
                mouth.move(to: NSPoint(x: 13.5, y: 13.8))
                mouth.line(to: NSPoint(x: 10.2, y: 12))
            }
            mouth.stroke()
            return true
        }
        img.accessibilityDescription = happy ? L("Happy") : L("Angry")
        return img
    }
}

/// A number with up and down arrows. In the box, the arrow keys and + and -
/// change it by one step too.
@MainActor
final class NumberBox: NSObject, NSTextFieldDelegate {
    let view: NSStackView
    private let field = NSTextField()
    private let stepper = NSStepper()
    private let range: ClosedRange<Double>
    private let step: Double
    private var value: Double
    private let changed: @MainActor (Double) -> Void

    var isEnabled = true {
        didSet {
            field.isEnabled = isEnabled
            stepper.isEnabled = isEnabled
        }
    }

    init(range: ClosedRange<Double>, step: Double, changed: @escaping @MainActor (Double) -> Void) {
        self.range = range
        self.step = step
        self.value = range.lowerBound
        self.changed = changed
        view = NSStackView(views: [field, stepper])
        super.init()
        view.orientation = .horizontal
        view.spacing = 2
        view.alignment = .centerY
        field.alignment = .center
        field.widthAnchor.constraint(equalToConstant: 52).isActive = true
        field.delegate = self
        stepper.minValue = range.lowerBound
        stepper.maxValue = range.upperBound
        stepper.increment = step
        stepper.valueWraps = false
        stepper.target = self
        stepper.action = #selector(stepped)
    }

    /// With the language's decimal separator; typing either "," or "." works.
    private static func text(_ v: Double) -> String { LNumG(v) }

    private var typed: Double? {
        let s = field.stringValue.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        return Double(s).flatMap { $0.isFinite ? $0 : nil }
    }

    /// The saved value. A box being typed in is left alone.
    func show(_ v: Double) {
        value = v
        stepper.doubleValue = v
        if field.currentEditor() == nil { field.stringValue = NumberBox.text(v) }
    }

    private func commit(_ v: Double) {
        let new = min(max((v / step).rounded() * step, range.lowerBound), range.upperBound)
        value = new
        stepper.doubleValue = new
        field.stringValue = NumberBox.text(new)
        changed(new)
    }

    @objc private func stepped() { commit(stepper.doubleValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.moveUp(_:)) {
            commit((typed ?? value) + step)
            return true
        }
        if selector == #selector(NSResponder.moveDown(_:)) {
            commit((typed ?? value) - step)
            return true
        }
        return false
    }

    func controlTextDidChange(_ obj: Notification) {
        let s = field.stringValue
        let up = s.contains("+") || s.contains("=")
        guard up || s.contains("-") else { return }
        field.stringValue = s.filter { "0123456789.,".contains($0) }
        commit((typed ?? value) + (up ? step : -step))
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if let v = typed { commit(v) } else { field.stringValue = NumberBox.text(value) }
    }
}