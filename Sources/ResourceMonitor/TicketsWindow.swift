// "My tickets": the support requests kept on this Mac, and one ticket's
// conversation, fetched when it is opened. There is no reply box: answers go
// by email. Nothing shown here is logged or reported.

import AppKit
import MonitorCore

@MainActor
final class TicketsWindow: NSObject, NSWindowDelegate {
    private static var current: TicketsWindow?

    private let window: NSWindow
    private let head = NSTextField(labelWithString: L("My tickets"))
    private let sub = NSTextField(wrappingLabelWithString: "")
    private let listScroll = NSScrollView()
    private let rows = NSStackView()
    private let threadScroll = NSTextView.scrollableTextView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let clearButton = NSButton(title: Support.clear, target: nil, action: nil)
    private let closeButton = NSButton(title: L("Close"), target: nil, action: nil)
    private let openButton = PrimaryButton(LC("open a ticket\u{4}Open"))
    /// The row picked in the list.
    private var selected: String?
    /// The ticket being read; nil while the list shows.
    private var opened: String?

    /// Opens the window, or brings the open one forward.
    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = current {
            w.window.makeKeyAndOrderFront(nil)
        } else {
            let w = TicketsWindow()
            current = w
            w.window.center()
            w.window.makeKeyAndOrderFront(nil)
        }
        SupportClient.refresh()
    }

    /// The stored tickets changed.
    static func reload() {
        if let w = current, w.opened == nil { w.showList() }
    }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 540),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = L("My tickets")
        window.isReleasedWhenClosed = false
        window.delegate = self
        build()
        showList()
    }

    func windowWillClose(_ notification: Notification) {
        TicketsWindow.current = nil
    }

    private func build() {
        head.font = .systemFont(ofSize: 22, weight: .semibold)
        head.lineBreakMode = .byTruncatingTail
        sub.font = .systemFont(ofSize: 13)
        sub.preferredMaxLayoutWidth = 550
        sub.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        status.preferredMaxLayoutWidth = 550

        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 2
        rows.translatesAutoresizingMaskIntoConstraints = false
        let flip = FlippedView()
        flip.translatesAutoresizingMaskIntoConstraints = false
        flip.addSubview(rows)
        listScroll.hasVerticalScroller = true
        listScroll.drawsBackground = false
        listScroll.borderType = .bezelBorder
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.documentView = flip

        threadScroll.borderType = .bezelBorder
        threadScroll.translatesAutoresizingMaskIntoConstraints = false
        if let tv = threadScroll.documentView as? NSTextView {
            tv.isEditable = false
            tv.textContainerInset = NSSize(width: 6, height: 6)
            tv.setAccessibilityLabel(L("Conversation"))
        }

        for (b, action) in [(clearButton, #selector(clearTapped)), (closeButton, #selector(closeTapped))] {
            b.target = self
            b.action = action
            b.bezelStyle = .rounded
        }
        closeButton.keyEquivalent = "\u{1b}"
        openButton.target = self
        openButton.action = #selector(openTapped)
        openButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [clearButton, NSView(), closeButton, openButton])
        buttons.orientation = .horizontal
        buttons.spacing = 10

        let stack = NSStackView(views: [head, sub, listScroll, threadScroll, status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(14, after: sub)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        window.contentView = root
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 25),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -25),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            listScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            listScroll.heightAnchor.constraint(equalToConstant: 360),
            threadScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            threadScroll.heightAnchor.constraint(equalToConstant: 360),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            flip.widthAnchor.constraint(equalTo: listScroll.contentView.widthAnchor),
            rows.topAnchor.constraint(equalTo: flip.topAnchor),
            rows.leadingAnchor.constraint(equalTo: flip.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: flip.trailingAnchor),
            flip.bottomAnchor.constraint(equalTo: rows.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: 600),
        ])
    }

    private func showList() {
        opened = nil
        let tickets = SupportData.load().tickets
        if !tickets.contains(where: { $0.id == selected }) { selected = tickets.first?.id }
        for v in rows.arrangedSubviews { v.removeFromSuperview() }
        for t in tickets {
            let row = TicketRow(t, date: TicketsWindow.dateText(t.createdAt, time: false))
            row.isCurrent = t.id == selected
            row.target = self
            row.action = #selector(rowPressed(_:))
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        head.stringValue = L("My tickets")
        let waiting = OutboxText.waiting(Outbox.shared.waitingSupport)
        sub.stringValue = (tickets.isEmpty ? Support.ticketsEmpty : L("Pick a ticket to read it.")) + (waiting.isEmpty ? "" : " \(waiting)")
        status.stringValue = ""
        listScroll.isHidden = tickets.isEmpty
        threadScroll.isHidden = true
        clearButton.isHidden = false
        openButton.title = LC("open a ticket\u{4}Open")
        openButton.isEnabled = !tickets.isEmpty
    }

    @objc private func rowPressed(_ sender: TicketRow) {
        selected = sender.ticketID
        for case let row as TicketRow in rows.arrangedSubviews { row.isCurrent = row === sender }
        // clickCount may only be read from a mouse event.
        if let e = NSApp.currentEvent, e.type == .leftMouseUp, e.clickCount >= 2 { openSelected() }
    }

    @objc private func openTapped() {
        if opened != nil { showList() } else { openSelected() }
    }

    @objc private func closeTapped() { window.close() }

    /// Marks the reply as seen and fetches the messages.
    private func openSelected() {
        var store = SupportData.load()
        guard let t = store.tickets.first(where: { $0.id == selected }) else { return }
        opened = t.id
        store.markSeen(t.id)
        SupportData.save(store)
        head.stringValue = L("Ticket #{0}", t.number)
        sub.stringValue = "\(t.status.text). \(Support.replyByEmail)"
        setStatus(L("Loading..."), color: .secondaryLabelColor)
        (threadScroll.documentView as? NSTextView)?.string = ""
        listScroll.isHidden = true
        threadScroll.isHidden = false
        clearButton.isHidden = true
        openButton.title = L("Back")
        SupportClient.post("/v1/tickets/messages", Support.messagesBody(id: t.id, token: t.token)) { [weak self] code, data in
            self?.fetched(t.id, code == 200 ? Support.parseMessages(data) : nil)
        }
    }

    private func fetched(_ id: String, _ messages: [SupportMessage]?) {
        // Went back or opened another one meanwhile: stale.
        guard opened == id else { return }
        guard let messages else {
            setStatus(Support.loadFailed, color: .systemRed)
            return
        }
        setStatus("", color: .secondaryLabelColor)
        let text = NSMutableAttributedString()
        for m in messages {
            let who = m.fromYou ? L("You") : Support.sender
            let when = TicketsWindow.dateText(m.at, time: true)
            text.append(NSAttributedString(string: when.isEmpty ? "\(who)\n" : "\(who)  \u{b7}  \(when)\n",
                                           attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                                        .foregroundColor: NSColor.secondaryLabelColor]))
            text.append(NSAttributedString(string: m.text + "\n\n",
                                           attributes: [.font: NSFont.systemFont(ofSize: 13),
                                                        .foregroundColor: NSColor.labelColor]))
        }
        (threadScroll.documentView as? NSTextView)?.textStorage?.setAttributedString(text)
    }

    /// "Clear my support data", after a confirmation (Cancel is the default).
    @objc private func clearTapped() {
        let a = NSAlert()
        a.messageText = Support.clear
        a.informativeText = Support.clearConfirm
        a.addButton(withTitle: L("Cancel"))
        a.addButton(withTitle: LC("delete data\u{4}Clear"))
        a.beginSheetModal(for: window) { response in
            guard response == .alertSecondButtonReturn else { return }
            MainActor.assumeIsolated { SupportData.clear() }
        }
    }

    private func setStatus(_ text: String, color: NSColor) {
        status.stringValue = text
        status.textColor = color
    }

    /// The local date for a relay time, or "" when it can't be read.
    private static func dateText(_ iso: String, time: Bool) -> String {
        guard let secs = SupportStore.parseISO(iso) else { return "" }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = time ? .short : .none
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(secs)))
    }
}

/// One ticket in the list: unread dot, number, status, date, and the start of
/// the message.
@MainActor
final class TicketRow: NSButton {
    let ticketID: String
    var isCurrent = false { didSet { needsDisplay = true } }
    private let line: String
    private let preview: String
    private let unread: Bool

    init(_ t: SupportTicket, date: String) {
        ticketID = t.id
        line = "#\(t.number)   \(t.status.text)   \(date)"
        preview = t.preview
        unread = t.unread
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 46).isActive = true
        setAccessibilityLabel((unread ? L("Unread.") + " " : "") + "\(line). \(preview)")
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        if isCurrent {
            Mock.accent.withAlphaComponent(0.15).setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        }
        // Right to left: the dot on the right, the text right-aligned.
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        if unread {
            Mock.accent.setFill()
            NSBezierPath(ovalIn: NSRect(x: rtl ? r.maxX - 16 : 8, y: r.midY - 4, width: 8, height: 8)).fill()
        }
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingTail
        cut.alignment = rtl ? .right : .left
        let top: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                  .foregroundColor: NSColor.labelColor, .paragraphStyle: cut]
        let low: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12),
                                                  .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: cut]
        let x: CGFloat = rtl ? 8 : 24
        (line as NSString).draw(in: NSRect(x: x, y: 5, width: r.width - 32, height: 18), withAttributes: top)
        (preview as NSString).draw(in: NSRect(x: x, y: 24, width: r.width - 32, height: 18), withAttributes: low)
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).stroke()
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
}
