// The on-screen readout: the desktop widget and the floating sidebar.
// (The third mode, the menu bar readout, is the status item itself.)
// macOS has no public way to reserve a screen edge, so the sidebar floats
// above other windows instead of pushing them aside.

import AppKit
import MonitorCore

struct ReadoutLine: Equatable {
    /// `brand` is the logo-and-name bar, always drawn along the bottom.
    enum Kind { case brand, separator, label, text, sub }
    var text: String
    /// Drawn right-aligned and first, so a long name is cut, never a number.
    var right = ""
    /// 0 normal, 1 near the limit, 2 over the limit.
    var level: Int
    var kind = Kind.text
    /// What the hover card shows when the pointer rests on this line.
    var topic = HoverTopic.all

    var height: CGFloat {
        switch kind {
        case .brand: return 46
        case .separator: return 13
        case .label: return 24
        case .text: return 20
        case .sub: return 17
        }
    }
}

@MainActor
final class ReadoutView: NSView {
    /// Drawn again only when a number changed.
    var lines: [ReadoutLine] = [] { didSet { if lines != oldValue { needsDisplay = true } } }
    var menuProvider: (() -> NSMenu)?
    static let pad: CGFloat = 12
    static let radius: CGFloat = 10

    /// The window itself is rounded (the layer clips it, so the window's
    /// shadow takes the same shape). The sidebar keeps square corners on the
    /// side that touches the screen edge.
    func round(_ corners: CACornerMask) {
        wantsLayer = true
        layer?.cornerRadius = ReadoutView.radius
        layer?.maskedCorners = corners
        layer?.masksToBounds = true
    }

    static let allCorners: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]

    override var isFlipped: Bool { true }

    /// Right to left (Arabic, Hebrew, Persian, Urdu): each row is mirrored,
    /// the name on the right and the number on the left. The panel itself
    /// stays where the user put it.
    private var rtl: Bool { userInterfaceLayoutDirection == .rightToLeft }

    private func mx(_ r: NSRect) -> NSRect {
        rtl ? NSRect(x: bounds.width - r.maxX, y: r.minY, width: r.width, height: r.height) : r
    }

    /// The section under a point of this view; `.all` on empty space.
    func topic(at p: NSPoint) -> HoverTopic {
        var y: CGFloat = 8
        for l in lines where l.kind != .brand {
            if p.y >= y && p.y < y + l.height { return l.topic }
            y += l.height
        }
        return .all
    }

    private func color(_ level: Int, _ normal: NSColor) -> NSColor {
        level == 2 ? .systemRed : (level == 1 ? .systemOrange : normal)
    }

    override func draw(_ dirtyRect: NSRect) {
        // The layer rounds the corners; fill the whole view.
        NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.19, alpha: 1).setFill()
        bounds.fill()
        let muted = NSColor(white: 0.68, alpha: 1)
        var y: CGFloat = 8
        let w = bounds.width - ReadoutView.pad * 2
        for l in lines {
            let r = NSRect(x: ReadoutView.pad, y: y, width: w, height: l.height)
            switch l.kind {
            case .separator:
                NSColor(white: 1, alpha: 0.16).setFill()
                NSRect(x: r.minX, y: r.midY, width: r.width, height: 1).fill()
            case .brand:
                break // Drawn last, along the bottom.
            default:
                let small = l.kind == .label || l.kind == .sub
                let nameFont: NSFont = small ? .systemFont(ofSize: 11) : .systemFont(ofSize: 12, weight: .medium)
                let valueFont: NSFont = l.kind == .sub ? .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                    : .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
                var used: CGFloat = 0
                if !l.right.isEmpty {
                    used = draw(l.right, in: r, font: valueFont, color: color(l.level, l.kind == .sub ? muted : .white), right: true)
                }
                let nameR = NSRect(x: r.minX, y: r.minY, width: max(r.width - used - (used > 0 ? 8 : 0), 0), height: r.height)
                draw(l.text, in: nameR, font: nameFont, color: l.right.isEmpty ? color(l.level, small ? muted : .white) : (small ? muted : .white), right: false)
            }
            y += l.height
        }
        if let brand = lines.first(where: { $0.kind == .brand }) { drawBrand(height: brand.height) }
    }

    /// The Mecres logo with the full name on two lines, in a bar along the
    /// bottom (one line doesn't fit a narrow sidebar).
    private func drawBrand(height: CGFloat) {
        let bar = NSRect(x: 0, y: bounds.maxY - height, width: bounds.width, height: height)
        NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.14, alpha: 1).setFill()
        bar.fill()
        NSColor(white: 1, alpha: 0.16).setFill()
        NSRect(x: 0, y: bar.minY, width: bar.width, height: 1).fill()
        let iconR = NSRect(x: ReadoutView.pad, y: bar.midY - 14, width: 28, height: 28)
        NSApp.applicationIconImage?.draw(in: mx(iconR), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let x = iconR.maxX + 8
        let w = max(bar.width - x - ReadoutView.pad, 0)
        draw("Mecres", in: NSRect(x: x, y: bar.midY - 16, width: w, height: 16),
             font: .systemFont(ofSize: 13, weight: .semibold), color: .white, right: false)
        draw("Resource Monitor", in: NSRect(x: x, y: bar.midY, width: w, height: 16),
             font: .systemFont(ofSize: 12), color: .white, right: false)
    }

    /// Draws one line centred in `r`; returns its width.
    @discardableResult
    private func draw(_ s: String, in r: NSRect, font: NSFont, color: NSColor, right: Bool) -> CGFloat {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        para.alignment = right != rtl ? .right : .left
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
        let size = (s as NSString).size(withAttributes: attrs)
        let box = mx(NSRect(x: r.minX, y: r.midY - size.height / 2, width: r.width, height: size.height))
        (s as NSString).draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        return min(size.width, r.width)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let m = menuProvider?() { NSMenu.popUpContextMenu(m, with: event, for: self) }
    }

    static func height(for lines: [ReadoutLine]) -> CGFloat { 8 + 12 + max(lines.reduce(0) { $0 + $1.height }, 20) }
}

@MainActor
final class ReadoutPanel {
    let panel: NSPanel
    let view = ReadoutView()

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // On every Space and over full-screen apps, and never in Cmd-Tab.
        // A borderless panel never takes keyboard focus.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = view
        view.round(ReadoutView.allCorners)
    }

    func close() { panel.orderOut(nil) }

    /// What the window was last set up for. Nil: set it up again.
    private var setUp: (cfg: Settings, height: CGFloat, screens: [NSRect])?

    /// Called on every reading. The window itself is only touched when the
    /// settings, the displays or the number of lines changed.
    func apply(_ cfg: Settings, lines: [ReadoutLine]) {
        view.lines = lines
        let height = ReadoutView.height(for: lines)
        let screens = NSScreen.screens.map(\.visibleFrame) // Also moves with the Dock.
        if let s = setUp, s.cfg == cfg, s.height == height, s.screens == screens, panel.isVisible, ReadoutPanel.onScreen(panel.frame) { return }
        setUp = (cfg: cfg, height: height, screens: screens)
        switch cfg.displayMode {
        case .widget:
            // The widget may stay over full-screen apps, as asked for.
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel.level = cfg.widgetOnTop ? .floating : .normal
            panel.alphaValue = CGFloat(cfg.widgetOpacity) / 100
            panel.ignoresMouseEvents = cfg.widgetClickThrough
            panel.isMovableByWindowBackground = !cfg.widgetClickThrough
            view.round(ReadoutView.allCorners)
            placeWidget(cfg, lines: lines)
        case .sidebar:
            // A full-screen game or video covers the sidebar, as on Windows.
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            panel.level = .floating
            panel.alphaValue = 1
            panel.ignoresMouseEvents = false
            panel.isMovableByWindowBackground = false
            // Square where it meets the screen edge, rounded on the inside.
            view.round(cfg.sidebarEdge == .left ? [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
                                                : [.layerMinXMinYCorner, .layerMinXMaxYCorner])
            placeSidebar(cfg)
        case .taskbar:
            panel.orderOut(nil)
            return
        }
        panel.orderFrontRegardless()
        // The shadow follows the rounded corners; work it out again only
        // when the size or the shape changed, not on every refresh.
        let shape = "\(panel.frame.size) \(cfg.displayMode) \(cfg.sidebarEdge)"
        if shape != shadowShape {
            shadowShape = shape
            panel.invalidateShadow()
        }
    }
    private var shadowShape = ""

    private func placeWidget(_ cfg: Settings, lines: [ReadoutLine]) {
        let size = NSSize(width: 240, height: ReadoutView.height(for: lines))
        let frame = panel.frame
        // Already placed: only keep the top-left corner steady when the
        // number of lines changes.
        if panel.isVisible, ReadoutPanel.onScreen(frame) {
            if frame.size != size {
                panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
            }
            return
        }
        var origin: NSPoint
        // Use the saved spot only if enough of the widget is still on some
        // screen (a display may have been unplugged since).
        if let p = cfg.widgetPos, ReadoutPanel.onScreen(NSRect(x: p.x, y: p.y, width: size.width, height: size.height)) {
            origin = NSPoint(x: p.x, y: p.y)
        } else if let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            origin = NSPoint(x: vf.maxX - size.width - 16, y: vf.maxY - size.height - 16)
        } else {
            origin = NSPoint(x: 100, y: 100)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// Moves the widget back to the default corner (after a display change
    /// left it off screen).
    func resetIfOffScreen(_ cfg: Settings, lines: [ReadoutLine]) {
        if cfg.displayMode == .widget, !ReadoutPanel.onScreen(panel.frame) {
            panel.orderOut(nil)
            placeWidget(cfg, lines: lines)
            panel.orderFrontRegardless()
        }
    }

    static func onScreen(_ r: NSRect) -> Bool {
        NSScreen.screens.contains { s in
            let i = s.visibleFrame.intersection(r)
            return i.width >= 40 && i.height >= 20
        }
    }

    private func placeSidebar(_ cfg: Settings) {
        let screens = NSScreen.screens
        let s = (cfg.sidebarMonitor < screens.count ? screens[cfg.sidebarMonitor] : nil) ?? NSScreen.main ?? screens.first
        guard let vf = s?.visibleFrame else { return }
        // Never wider than a third of a small screen.
        let w = min(CGFloat(cfg.sidebarWidth), max(vf.width / 3, 120))
        let x = cfg.sidebarEdge == .left ? vf.minX : vf.maxX - w
        panel.setFrame(NSRect(x: x, y: vf.minY, width: w, height: vf.height), display: true)
    }
}
