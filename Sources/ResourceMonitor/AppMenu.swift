// The rows of the app's menus.

import AppKit

/// One row of the app's menus, drawn in the app's colours: white, lilac
/// behind the row pointed at, purple icons.
@MainActor
final class ThemedMenuRow: NSView {
    private let title: String
    private let symbol: String
    private var hovering = false { didSet { needsDisplay = true } }
    private static let font = NSFont.systemFont(ofSize: 13)

    init(title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
        let w = (title as NSString).size(withAttributes: [.font: ThemedMenuRow.font]).width
        super.init(frame: NSRect(x: 0, y: 0, width: max(240, w.rounded(.up) + 56), height: 28))
        autoresizingMask = [.width]
        appearance = NSAppearance(named: .aqua)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseUp(with event: NSEvent) { choose() }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        // Return, keypad Enter and Space choose; arrows and Escape go to the menu.
        if [36, 76, 49].contains(event.keyCode) { choose() } else { super.keyDown(with: event) }
    }
    override func accessibilityPerformPress() -> Bool { choose(); return true }
    override func viewDidMoveToWindow() { hovering = false }

    private func choose() {
        guard let item = enclosingMenuItem, let menu = item.menu else { return }
        menu.cancelTracking()
        let i = menu.index(of: item)
        if i >= 0 { menu.performActionForItem(at: i) }
    }

    override func draw(_ dirtyRect: NSRect) {
        Mock.panel.setFill()
        bounds.fill()
        if hovering || enclosingMenuItem?.isHighlighted == true {
            Mock.selected.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
        // Right to left (Arabic, Hebrew, Persian, Urdu): icon and text from the right edge.
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [Mock.accent])) {
            let x = rtl ? bounds.maxX - 14 - img.size.width : 14
            img.draw(in: NSRect(x: x, y: bounds.midY - img.size.height / 2, width: img.size.width, height: img.size.height))
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: ThemedMenuRow.font, .foregroundColor: Mock.text]
        let size = (title as NSString).size(withAttributes: attrs)
        let x = rtl ? bounds.maxX - 40 - size.width : 40
        (title as NSString).draw(at: NSPoint(x: x, y: bounds.midY - size.height / 2), withAttributes: attrs)
    }
}

/// A menu item that runs a closure, so menus need no selector plumbing.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private var run: (@MainActor () -> Void)?

    convenience init(title: String, run: @escaping @MainActor () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.run = run
        target = self
    }

    @objc private func fire() { run?() }
}
