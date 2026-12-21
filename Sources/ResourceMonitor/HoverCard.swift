// The card that appears when the pointer rests on the widget, the sidebar
// or the menu bar icon: the top 3 processes by CPU and the top 5 by memory.
//
// Processes are read only while the card shows (when it opens, then once a
// second), so it costs nothing the rest of the time. CPU needs two readings,
// so for the first second the CPU list says "Measuring...". Without admin
// rights macOS only gives the numbers of your own processes; the others
// (WindowServer, kernel_task and other system ones) are counted, not shown.
// Process names stay on screen; they are never logged or sent.

import AppKit
import Darwin
import MonitorCore

@MainActor
final class HoverCard {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var prev: (Date, [ProcSample])?
    private var pending: DispatchWorkItem?
    private var anchor = NSPoint.zero
    private var below = true
    private static let width: CGFloat = 280
    static let radius: CGFloat = 10

    /// A stretchable rounded rectangle, for NSVisualEffectView.maskImage.
    static func roundedMask(_ r: CGFloat) -> NSImage {
        let d = r * 2 + 1
        let img = NSImage(size: NSSize(width: d, height: d), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: HoverCard.width, height: 100),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        let bg = NSVisualEffectView()
        bg.material = .popover
        bg.state = .active
        // Rounded like the main window. A mask image (not only a layer
        // corner radius) also gives the window's shadow the rounded shape.
        bg.maskImage = HoverCard.roundedMask(HoverCard.radius)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.maximumNumberOfLines = 0
        bg.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: bg.topAnchor, constant: 10),
        ])
        panel.contentView = bg
    }

    /// Shows the card after a short rest, next to the pointer. `below` puts
    /// it under the pointer (for the menu bar).
    func hover(below: Bool) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.show(at: NSEvent.mouseLocation, below: below) }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func hide() {
        pending?.cancel()
        pending = nil
        timer?.invalidate()
        timer = nil
        prev = nil // Nothing is kept between hovers.
        panel.orderOut(nil)
    }

    private func show(at p: NSPoint, below: Bool) {
        guard !panel.isVisible else { return }
        anchor = p
        self.below = below
        prev = nil
        refresh()
        panel.orderFrontRegardless()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func refresh() {
        let (now, hidden) = HoverCard.sample()
        let at = Date()
        let mem = Processes.topMemory(now, 5)
        let cpu = prev.map { Processes.topCPU(before: $0.1, now: now, elapsed: at.timeIntervalSince($0.0), cores: ProcessInfo.processInfo.activeProcessorCount, 3) }
        prev = (at, now)
        label.attributedStringValue = HoverCard.text(cpu: cpu, mem: mem, hidden: hidden)
        let h = label.attributedStringValue.boundingRect(with: NSSize(width: HoverCard.width - 24, height: 1000),
                                                         options: [.usesLineFragmentOrigin]).height + 22
        place(NSSize(width: HoverCard.width, height: ceil(h)))
    }

    private func place(_ size: NSSize) {
        let screen = NSScreen.screens.first { NSMouseInRect(anchor, $0.frame, false) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = anchor.x + 12
        if x + size.width > vf.maxX { x = anchor.x - size.width - 12 }
        var y = below ? anchor.y - size.height - 14 : anchor.y - size.height / 2
        x = min(max(x, vf.minX), vf.maxX - size.width)
        y = min(max(y, vf.minY), vf.maxY - size.height)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.invalidateShadow() // The shadow follows the rounded shape at the new size.
    }

    private static func text(cpu: [TopProc]?, mem: [TopProc], hidden: Int) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .right, location: width - 24)]
        para.lineBreakMode = .byTruncatingMiddle
        let headA: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .paragraphStyle: para,
                                                     .foregroundColor: NSColor.labelColor]
        let rowA: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .paragraphStyle: para,
                                                    .foregroundColor: NSColor.labelColor]
        let noteA: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        let s = NSMutableAttributedString()
        func row(_ name: String, _ value: String) {
            // Long names are cut so the value always fits.
            let short = name.count > 26 ? String(name.prefix(25)) + "\u{2026}" : name
            s.append(NSAttributedString(string: "\(short)\t\(value)\n", attributes: rowA))
        }
        s.append(NSAttributedString(string: "Top CPU\n", attributes: headA))
        switch cpu {
        case nil: s.append(NSAttributedString(string: "Measuring...\n", attributes: noteA))
        case let list? where list.isEmpty: s.append(NSAttributedString(string: "Nothing busy\n", attributes: noteA))
        case let list?: for t in list { row(Processes.label(t), Format.percent(t.value)) }
        }
        s.append(NSAttributedString(string: "\nTop memory\n", attributes: headA))
        if mem.isEmpty { s.append(NSAttributedString(string: "Not available\n", attributes: noteA)) }
        for t in mem { row(Processes.label(t), Format.bytes(UInt64(t.value))) }
        if hidden > 0 {
            s.append(NSAttributedString(string: "\n\(hidden) system processes aren't shown: macOS needs admin rights for them.", attributes: noteA))
        }
        return s
    }

    /// Every process now that macOS gives numbers for, and how many it
    /// doesn't (other users' processes, without admin rights).
    static func sample() -> ([ProcSample], Int) {
        let (all, hidden) = ProcReader.read(paths: false)
        return (all.filter { $0.mem != nil }.map(\.sample), hidden)
    }
}

/// Watches the pointer over a view without owning it.
@MainActor
final class HoverTracker: NSResponder {
    var entered: () -> Void = {}
    var exited: () -> Void = {}
    override func mouseEntered(with event: NSEvent) { entered() }
    override func mouseExited(with event: NSEvent) { exited() }

    func attach(to view: NSView) {
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }
}
