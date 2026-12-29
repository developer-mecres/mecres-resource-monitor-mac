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

/// What the card shows: the sidebar's section under the pointer, or both
/// lists anywhere else.
enum HoverTopic { case all, cpu, memory, network, storage }

@MainActor
final class HoverCard {
    private var topic = HoverTopic.all
    var fullAccess: @MainActor () -> Bool = { false }
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var prev: (Date, [ProcSample])?
    private var pending: DispatchWorkItem?
    private var anchor = NSPoint.zero
    private var below = true
    private static let width: CGFloat = 320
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
    func hover(below: Bool, topic: HoverTopic = .all) {
        // Still on the same section: leave the card as it is.
        if topic == self.topic && (panel.isVisible || pending != nil) { return }
        hide()
        self.topic = topic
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

    /// One part of the card: a heading, its rows, and what to say with none.
    private struct Part {
        var title: String
        var rows: [(String, String)]
        var empty: String
    }

    private func refresh() {
        var parts: [Part] = []
        var note = ""
        let cores = ProcessInfo.processInfo.activeProcessorCount
        switch topic {
        case .all, .cpu:
            let (now, hidden) = HoverCard.sample()
            let at = Date()
            let cpu = prev.map { Processes.topCPU(before: $0.1, now: now, elapsed: at.timeIntervalSince($0.0), cores: cores, 3) }
            prev = (at, now)
            parts.append(Part(title: L("Top CPU"), rows: (cpu ?? []).map { (Processes.label($0), Format.percent($0.value)) },
                              empty: cpu == nil ? L("Measuring...") : L("Nothing busy")))
            if topic == .all {
                parts.append(Part(title: L("Top memory"), rows: Processes.topMemory(now, 5).map { (Processes.label($0), Format.bytes(UInt64($0.value))) },
                                  empty: L("Not available")))
            }
            // English says "processes" for any count, as before.
            if hidden > 0 {
                note = LN("{0} system processes aren't shown: macOS needs admin rights for them.",
                          "{0} system processes aren't shown: macOS needs admin rights for them.", hidden)
            }
        case .memory:
            let groups = ProcessGroups.group(ProcReader.read(paths: true).procs).filter { $0.kind != .system && $0.mem > 0 }
            parts.append(Part(title: L("Top memory by app"),
                              rows: groups.prefix(5).map { ($0.count > 1 ? "\($0.name) (\($0.count))" : $0.name, Format.bytes($0.mem)) },
                              empty: L("Not available")))
        case .network:
            NetReader.shared.refresh {} // Shown at the next tick.
            var by: [String: Double] = [:]
            for u in NetReader.shared.latest ?? [] where u.down != nil { by[u.name, default: 0] += (u.down ?? 0) + (u.up ?? 0) }
            let top = by.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(3)
            parts.append(Part(title: L("Top network"), rows: top.map { ($0.key, Format.mbps($0.value)) },
                              empty: by.isEmpty ? L("Measuring...") : L("Nothing transferring")))
        case .storage:
            StorageSizes.shared.refreshIfOld(fullAccess: fullAccess())
            let sizes = StorageSizes.shared.sizes
            parts.append(Part(title: L("Biggest apps"), rows: (sizes?.apps ?? []).map { ($0.0, Format.bytes($0.1)) },
                              empty: sizes == nil ? L("Adding up...") : L("None found")))
            if let f = sizes?.folders, !f.isEmpty {
                parts.append(Part(title: L("Your folders"), rows: f.map { (HoverCard.folderName($0.0), Format.bytes($0.1)) }, empty: ""))
            } else if sizes != nil {
                note = L("Downloads and Documents need Full Disk Access.")
            }
        }
        label.attributedStringValue = HoverCard.text(parts, note: note)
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

    /// The two home folders the card sizes, by the names Finder shows.
    private static func folderName(_ n: String) -> String {
        switch n {
        case "Downloads": return L("Downloads")
        case "Documents": return L("Documents")
        default: return n
        }
    }

    private static func text(_ parts: [Part], note: String) -> NSAttributedString {
        // Right to left: right-aligned, each value after its name, with no
        // tab column (a tab stop's side differs between the two directions).
        let rtl = NSApp.userInterfaceLayoutDirection == .rightToLeft
        let para = NSMutableParagraphStyle()
        if rtl {
            para.alignment = .right
            para.baseWritingDirection = .rightToLeft
        } else {
            para.tabStops = [NSTextTab(textAlignment: .right, location: width - 24)]
        }
        para.lineBreakMode = .byTruncatingMiddle
        let headA: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .paragraphStyle: para,
                                                     .foregroundColor: NSColor.labelColor]
        let rowA: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular), .paragraphStyle: para,
                                                    .foregroundColor: NSColor.labelColor]
        let notePara: NSParagraphStyle = rtl ? para : .default
        let noteA: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
                                                     .paragraphStyle: notePara]
        let s = NSMutableAttributedString()
        func row(_ name: String, _ value: String) {
            // Long names are cut so the value always fits.
            let short = name.count > 26 ? String(name.prefix(25)) + "\u{2026}" : name
            s.append(NSAttributedString(string: "\(short)\(rtl ? "   " : "\t")\(value)\n", attributes: rowA))
        }
        for (i, part) in parts.enumerated() {
            s.append(NSAttributedString(string: "\(i > 0 ? "\n" : "")\(part.title)\n", attributes: headA))
            if part.rows.isEmpty { s.append(NSAttributedString(string: "\(part.empty)\n", attributes: noteA)) }
            for r in part.rows { row(r.0, r.1) }
        }
        if !note.isEmpty { s.append(NSAttributedString(string: "\n\(note)", attributes: noteA)) }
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
    var moved: () -> Void = {}
    override func mouseMoved(with event: NSEvent) { moved() }
    override func mouseEntered(with event: NSEvent) { entered() }
    override func mouseExited(with event: NSEvent) { exited() }

    func attach(to view: NSView) {
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }
}
