// The first-run window: how do you want to see your numbers? Three choices
// on the left; picking one shows a preview of it on a drawn desktop and
// what it means; Next confirms. Also opened from "Help me choose...".

import AppKit
import MonitorCore

private struct Choice {
    let mode: DisplayMode
    let title: String
    let line: String
    let explain: String
}

private let choices = [
    Choice(mode: .widget, title: L("Desktop widget"), line: L("A small panel you drag anywhere"),
           explain: L("A small panel on your desktop with CPU, memory and disk. Drag it anywhere. It can stay on top of other windows, be see-through, and let clicks pass through to what's under it.")),
    Choice(mode: .taskbar, title: L("Menu bar readout"), line: L("One or two numbers in the menu bar"),
           explain: L("One or two numbers in the menu bar, next to the clock, such as CPU and memory. It takes no room on your desktop. Click it for the menu and the main window.")),
    Choice(mode: .sidebar, title: L("Floating sidebar"), line: L("A panel along a screen edge"),
           explain: L("A tall panel along the left or right edge of a screen. It floats above windows. macOS has no way to reserve screen space, so a maximized window can go under it.")),
]

@MainActor
final class WelcomeWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private var pick: Int
    private var confirmed = false
    private var buttons: [NSButton] = []
    private let preview = PreviewView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let explain = NSTextField(wrappingLabelWithString: "")

    private init(current: DisplayMode) {
        pick = choices.firstIndex { $0.mode == current } ?? 0
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = L("Welcome to Mecres Resource Monitor")
        window.delegate = self
        build()
        select(pick)
    }

    /// Runs the window until Next or close. Nil if closed without Next.
    static func ask(current: DisplayMode) -> DisplayMode? {
        let w = WelcomeWindow(current: current)
        NSApp.activate(ignoringOtherApps: true)
        w.window.center()
        w.window.makeKeyAndOrderFront(nil)
        NSApp.runModal(for: w.window)
        w.window.orderOut(nil)
        return w.confirmed ? choices[w.pick].mode : nil
    }

    private func build() {
        let root = NSView()
        window.contentView = root
        // Both wrap, so a long translation stays inside the window.
        let head = NSTextField(wrappingLabelWithString: L("How do you want to see your numbers?"))
        head.font = .systemFont(ofSize: 24, weight: .semibold)
        head.preferredMaxLayoutWidth = 836
        let sub = NSTextField(wrappingLabelWithString: L("Pick one to see what it looks like. You can change it any time on the Display screen."))
        sub.preferredMaxLayoutWidth = 836
        sub.font = .systemFont(ofSize: 13)
        sub.textColor = .secondaryLabelColor
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 10
        for (i, c) in choices.enumerated() {
            let b = NSButton(radioButtonWithTitle: "", target: self, action: #selector(choose(_:)))
            b.tag = i
            // A long translation is cut with "..."; the tip and the screen reader get it whole.
            let cut = NSMutableParagraphStyle()
            cut.lineBreakMode = .byTruncatingTail
            let title = NSMutableAttributedString(string: c.title + "\n", attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                                                                       .paragraphStyle: cut])
            title.append(NSAttributedString(string: c.line, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
                                                                         .paragraphStyle: cut]))
            b.attributedTitle = title
            b.setAccessibilityLabel(L("{0}. {1}", c.title, c.line))
            b.toolTip = L("{0}. {1}", c.title, c.line)
            buttons.append(b)
            list.addArrangedSubview(b)
        }
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        explain.font = .systemFont(ofSize: 13)
        explain.textColor = .secondaryLabelColor
        let next = NSButton(title: L("Next"), target: self, action: #selector(nextPressed))
        next.keyEquivalent = "\r"
        next.bezelStyle = .rounded
        next.controlSize = .large
        preview.wantsLayer = true
        preview.layer?.cornerRadius = 8
        preview.layer?.masksToBounds = true
        for v in [head, sub, list, preview, titleLabel, explain, next] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: root.topAnchor, constant: 28),
            head.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 32),
            sub.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 6),
            sub.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            head.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -32),
            sub.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -32),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: preview.trailingAnchor),
            list.topAnchor.constraint(equalTo: sub.bottomAnchor, constant: 28),
            list.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            list.widthAnchor.constraint(equalToConstant: 270),
            preview.topAnchor.constraint(equalTo: list.topAnchor),
            preview.leadingAnchor.constraint(equalTo: list.trailingAnchor, constant: 28),
            preview.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -32),
            preview.heightAnchor.constraint(equalToConstant: 300),
            titleLabel.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            explain.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            explain.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            explain.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
            next.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -32),
            next.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            next.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
        ])
    }

    private func select(_ i: Int) {
        pick = i
        for (j, b) in buttons.enumerated() { b.state = j == i ? .on : .off }
        preview.mode = choices[i].mode
        titleLabel.stringValue = choices[i].title
        explain.stringValue = choices[i].explain
    }

    @objc private func choose(_ sender: NSButton) { select(sender.tag) }

    @objc private func nextPressed() {
        confirmed = true
        NSApp.stopModal()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.stopModal()
    }
}

/// A drawn Mac desktop showing where the chosen readout appears.
final class PreviewView: NSView {
    var mode = DisplayMode.widget { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        // Wallpaper.
        NSGradient(starting: NSColor(calibratedRed: 0.35, green: 0.55, blue: 0.85, alpha: 1),
                   ending: NSColor(calibratedRed: 0.62, green: 0.45, blue: 0.80, alpha: 1))?.draw(in: b, angle: -60)
        // Menu bar.
        let barH: CGFloat = 22
        let bar = NSRect(x: 0, y: b.maxY - barH, width: b.width, height: barH)
        NSColor(white: 1, alpha: 0.75).setFill()
        bar.fill()
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black]
        (("Finder   " + [L("File"), L("Edit"), L("View")].joined(separator: "   ")) as NSString)
            .draw(at: NSPoint(x: 28, y: bar.minY + 4), withAttributes: small)
        (PreviewView.clock as NSString).draw(at: NSPoint(x: b.maxX - 80, y: bar.minY + 4), withAttributes: small)
        // An app window, so the readout's place is clear.
        let win = NSRect(x: 40, y: 40, width: b.width * 0.55, height: b.height - barH - 80)
        NSColor(white: 0.97, alpha: 1).setFill()
        NSBezierPath(roundedRect: win, xRadius: 8, yRadius: 8).fill()
        NSColor(white: 0.85, alpha: 1).setFill()
        NSRect(x: win.minX, y: win.maxY - 24, width: win.width, height: 24).fill()
        // Dock.
        NSColor(white: 1, alpha: 0.35).setFill()
        NSBezierPath(roundedRect: NSRect(x: b.midX - 110, y: 6, width: 220, height: 26), xRadius: 8, yRadius: 8).fill()

        switch mode {
        case .widget:
            panel(NSRect(x: b.maxX - 190, y: b.maxY - barH - 170, width: 160, height: 150), rows: 5)
        case .taskbar:
            let r = NSRect(x: b.maxX - 200, y: bar.minY + 2, width: 112, height: barH - 4)
            NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            let strong: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.black]
            ((L("CPU {0}", "23%") + "  " + L("RAM {0}", "61%")) as NSString).draw(at: NSPoint(x: r.minX + 6, y: r.minY + 2), withAttributes: strong)
            arrow(to: NSPoint(x: r.midX, y: r.minY - 4))
        case .sidebar:
            panel(NSRect(x: b.maxX - 130, y: 0, width: 130, height: b.height - barH), rows: 9)
        }
    }

    /// A dark readout panel like the real one.
    private func panel(_ r: NSRect, rows: Int) {
        NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.19, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
        let title: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white]
        ("Resource Monitor" as NSString).draw(at: NSPoint(x: r.minX + 12, y: r.maxY - 22), withAttributes: title)
        let free = LC("free space\u{4}Free")
        let labels = [L("CPU"), L("Memory"), LC("memory\u{4}Free"), L("Disks"), "Macintosh HD", free, L("Backup"), free, ""]
        let values = ["23%", "61%", L("{0} GB", LNum(6.2, 1)), "", L("{0} used", "48%"), L("{0} GB", "250"), L("{0} used", "12%"),
                      L("{0} GB", "880"), ""]
        let muted: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor(white: 0.7, alpha: 1)]
        let value: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.white]
        var y = r.maxY - 30
        for i in 0..<min(rows, labels.count) {
            if i == 0 || i == 3 {
                NSColor(white: 1, alpha: 0.18).setFill()
                NSRect(x: r.minX + 12, y: y - 2, width: r.width - 24, height: 1).fill()
                y -= 6
            }
            y -= 16
            (labels[i] as NSString).draw(at: NSPoint(x: r.minX + 12, y: y), withAttributes: muted)
            let v = values[i] as NSString
            let w = v.size(withAttributes: value).width
            v.draw(at: NSPoint(x: r.maxX - 12 - w, y: y), withAttributes: value)
        }
    }

    /// Monday 2:30 in the afternoon, as the menu bar would show it.
    private static var clock: String {
        guard L10n.shared.language.tag != "en" else { return "Mon 2:30 PM" }
        let parts = DateComponents(year: 2026, month: 12, day: 21, hour: 14, minute: 30) // A Monday.
        guard let d = Calendar(identifier: .gregorian).date(from: parts) else { return "Mon 2:30 PM" }
        let f = DateFormatter()
        f.locale = Locale(identifier: L10n.shared.language.tag)
        f.setLocalizedDateFormatFromTemplate("EEEjmm")
        return f.string(from: d)
    }

    private func arrow(to p: NSPoint) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: p.x - 60, y: p.y - 60))
        path.line(to: p)
        path.move(to: NSPoint(x: p.x - 9, y: p.y - 3))
        path.line(to: p)
        path.line(to: NSPoint(x: p.x - 2, y: p.y - 10))
        path.lineWidth = 2.5
        NSColor.white.setStroke()
        path.stroke()
    }
}
