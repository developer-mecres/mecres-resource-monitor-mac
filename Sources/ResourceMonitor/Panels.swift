// The on-screen readout: the desktop widget and the floating sidebar.
// (The third mode, the menu bar readout, is the status item itself.)
// macOS has no public way to reserve a screen edge, so the sidebar floats
// above other windows instead of pushing them aside.

import AppKit
import MonitorCore

struct ReadoutLine {
    var text: String
    /// 0 normal, 1 near the limit, 2 over the limit.
    var level: Int
}

@MainActor
final class ReadoutView: NSView {
    var lines: [ReadoutLine] = [] { didSet { needsDisplay = true } }
    var menuProvider: (() -> NSMenu)?
    static let rowHeight: CGFloat = 20
    static let pad: CGFloat = 10

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.19, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        for (i, l) in lines.enumerated() {
            let color: NSColor = l.level == 2 ? .systemRed : (l.level == 1 ? .systemOrange : .white)
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
            let r = NSRect(x: ReadoutView.pad, y: ReadoutView.pad + CGFloat(i) * ReadoutView.rowHeight,
                           width: bounds.width - ReadoutView.pad * 2, height: ReadoutView.rowHeight)
            (l.text as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let m = menuProvider?() { NSMenu.popUpContextMenu(m, with: event, for: self) }
    }

    static func height(for count: Int) -> CGFloat { pad * 2 + rowHeight * CGFloat(max(count, 1)) }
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
    }

    func close() { panel.orderOut(nil) }

    func apply(_ cfg: Settings, lines: [ReadoutLine]) {
        view.lines = lines
        switch cfg.displayMode {
        case .widget:
            // The widget may stay over full-screen apps, as asked for.
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel.level = cfg.widgetOnTop ? .floating : .normal
            panel.alphaValue = CGFloat(cfg.widgetOpacity) / 100
            panel.ignoresMouseEvents = cfg.widgetClickThrough
            panel.isMovableByWindowBackground = !cfg.widgetClickThrough
            placeWidget(cfg, count: lines.count)
        case .sidebar:
            // A full-screen game or video covers the sidebar, as on Windows.
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            panel.level = .floating
            panel.alphaValue = 1
            panel.ignoresMouseEvents = false
            panel.isMovableByWindowBackground = false
            placeSidebar(cfg)
        case .taskbar:
            panel.orderOut(nil)
            return
        }
        panel.orderFrontRegardless()
    }

    private func placeWidget(_ cfg: Settings, count: Int) {
        let size = NSSize(width: 240, height: ReadoutView.height(for: count))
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
    func resetIfOffScreen(_ cfg: Settings, count: Int) {
        if cfg.displayMode == .widget, !ReadoutPanel.onScreen(panel.frame) {
            panel.orderOut(nil)
            placeWidget(cfg, count: count)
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
