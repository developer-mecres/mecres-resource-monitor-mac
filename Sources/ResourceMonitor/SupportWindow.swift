// The "Contact support" window: a message and an email (remembered). Send
// posts to the Mecres support relay; the ticket is then kept on this Mac and
// shown under My tickets. When that can't be done now, the request waits on
// this Mac (Outbox.swift). Nothing typed here is logged or reported.

import AppKit
import MonitorCore

@MainActor
final class SupportWindow: NSObject, NSWindowDelegate {
    private static var current: SupportWindow?
    /// No new request before this time (after a send, or when the relay asks).
    private static var waitUntil: UInt64 = 0

    private let window: NSWindow
    private var message = NSTextView()
    private let email = NSTextField()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let sendButton = PrimaryButton(L("Send"))
    private let cancelButton = NSButton(title: L("Cancel"), target: nil, action: nil)
    private var sending = false
    private var sent = false
    private var showingWait = false
    private var waitTimer: Timer?
    /// Made when the form opens, kept across retries of the same text.
    private var requestID = UUID().uuidString.lowercased()
    private var lastTried: SupportRequest?
    /// The kept request whose text the form was opened with.
    private var draftID: String?

    /// Opens the window, or brings the open one forward.
    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = current {
            w.window.makeKeyAndOrderFront(nil)
            return
        }
        let w = SupportWindow()
        current = w
        w.window.center()
        w.window.makeKeyAndOrderFront(nil)
        w.window.makeFirstResponder(w.message)
        w.useDraft()
        w.syncWait()
    }

    /// Fills in the text of a request that didn't get through.
    private func useDraft() {
        guard let d = Outbox.shared.draft() else { return }
        draftID = d.id
        message.string = d.request.message
        email.stringValue = d.request.email
        show(OutboxText.draft, color: .secondaryLabelColor)
    }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 500),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = L("Contact support")
        window.isReleasedWhenClosed = false
        window.delegate = self
        build()
    }

    /// Closing while a send is in flight would hide the answer.
    func windowShouldClose(_ sender: NSWindow) -> Bool { !sending }

    func windowWillClose(_ notification: Notification) {
        waitTimer?.invalidate()
        waitTimer = nil
        SupportWindow.current = nil
    }

    private func build() {
        let head = NSTextField(wrappingLabelWithString: L("Contact support"))
        head.font = .systemFont(ofSize: 22, weight: .semibold)
        head.preferredMaxLayoutWidth = 470
        let sub = NSTextField(wrappingLabelWithString: L("Tell us what's wrong. We reply by email."))
        sub.font = .systemFont(ofSize: 13)
        sub.textColor = .secondaryLabelColor
        sub.preferredMaxLayoutWidth = 470

        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        if let tv = scroll.documentView as? NSTextView { message = tv }
        message.isRichText = false
        message.allowsUndo = true
        message.font = .systemFont(ofSize: 13)
        message.textContainerInset = NSSize(width: 6, height: 6)
        message.isAutomaticQuoteSubstitutionEnabled = false
        message.isAutomaticDashSubstitutionEnabled = false
        message.setAccessibilityLabel(L("Your message"))

        let emailLabel = NSTextField(labelWithString: L("Your email"))
        emailLabel.lineBreakMode = .byTruncatingTail
        emailLabel.font = .systemFont(ofSize: 12)
        emailLabel.textColor = .secondaryLabelColor
        email.placeholderString = "name@example.com"
        email.stringValue = SupportData.load().email
        email.setAccessibilityLabel(L("Your email"))

        let reason = small(Support.emailReason)
        let privacy = small("\(Support.privacyLine) \(OutboxText.supportPrivacy)")
        status.font = .systemFont(ofSize: 12)
        status.preferredMaxLayoutWidth = 470

        sendButton.target = self
        sendButton.action = #selector(sendTapped)
        sendButton.keyEquivalent = "\r"
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.bezelStyle = .rounded
        let buttons = NSStackView(views: [NSView(), cancelButton, sendButton])
        buttons.orientation = .horizontal
        buttons.spacing = 10

        let stack = NSStackView(views: [head, sub, scroll, emailLabel, email, reason, privacy, status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(14, after: sub)
        stack.setCustomSpacing(14, after: scroll)
        stack.setCustomSpacing(14, after: privacy)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        window.contentView = root
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 25),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -25),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 190),
            email.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            root.widthAnchor.constraint(equalToConstant: 520),
        ])
    }

    private func small(_ s: String) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.font = .systemFont(ofSize: 11)
        t.textColor = .secondaryLabelColor
        t.preferredMaxLayoutWidth = 470
        return t
    }

    private static func now() -> UInt64 { UInt64(max(Date().timeIntervalSince1970, 0)) }

    /// Shows the wait (with Send off) while one is running, else frees Send.
    private func syncWait() {
        guard !sending, !sent else { return }
        let now = SupportWindow.now()
        if SupportWindow.waitUntil > now {
            showingWait = true
            sendButton.isEnabled = false
            show(Support.waitText(SupportWindow.waitUntil - now), color: .systemRed)
            guard waitTimer == nil else { return }
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncWait() }
            }
            RunLoop.main.add(t, forMode: .common)
            waitTimer = t
        } else {
            waitTimer?.invalidate()
            waitTimer = nil
            sendButton.isEnabled = true
            // Only the wait text is cleared, never an error still needed.
            if showingWait { show("", color: .secondaryLabelColor) }
            showingWait = false
        }
    }

    @objc private func cancelTapped() { window.close() }

    @objc private func sendTapped() {
        if sent { window.close(); return }
        guard !sending, SupportWindow.waitUntil <= SupportWindow.now() else { return }
        switch Support.check(message: message.string, email: email.stringValue) {
        case .failure(let p):
            show(p.text, color: .systemRed)
        case .success(let request):
            // Changed text is a new request.
            if let last = lastTried, last != request { requestID = UUID().uuidString.lowercased() }
            lastTried = request
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
            let body = Support.createBody(request, version: version, os: FeedbackWindow.osName, requestID: requestID)
            setBusy(true)
            show(L("Sending..."), color: .secondaryLabelColor)
            // Holds the window object, so the ticket is saved whatever happens.
            Outbox.shared.submit(Outbox.item(.support, body)) { outcome in
                switch outcome {
                case .sent(let code, let data), .refused(let code, let data):
                    self.finished(request, Support.classifyCreate(status: code, data: data))
                case .kept: self.waits()
                case .failed: self.finished(request, .failed)
                }
            }
        }
    }

    private func finished(_ request: SupportRequest, _ outcome: SupportOutcome) {
        setBusy(false)
        switch outcome {
        case .created(let c):
            SupportData.add(c, request)
            formDone()
            show(Support.sentText(c.number), color: .systemGreen)
        case .wait(let secs):
            SupportWindow.waitUntil = SupportWindow.now() + secs
            syncWait()
        case .field(let p):
            show(p.text, color: .systemRed)
        case .failed:
            // The typed text stays, so pressing Send tries again.
            show(Support.failed, color: .systemRed)
        }
    }

    /// It couldn't be sent now, and goes out by itself later.
    private func waits() {
        setBusy(false)
        formDone()
        show(OutboxText.kept, color: .secondaryLabelColor)
    }

    /// The form is finished: the one button left closes it.
    private func formDone() {
        SupportWindow.waitUntil = SupportWindow.now() + Support.cooldownSecs
        sent = true
        if let id = draftID { Outbox.shared.forget(id) }
        draftID = nil
        message.string = ""
        message.isEditable = false
        email.isEnabled = false
        cancelButton.isHidden = true
        sendButton.title = L("Close")
    }

    private func setBusy(_ on: Bool) {
        sending = on
        sendButton.isEnabled = !on
        cancelButton.isEnabled = !on
        message.isEditable = !on
        email.isEnabled = !on
    }

    private func show(_ text: String, color: NSColor) {
        status.stringValue = text
        status.textColor = color
    }
}
