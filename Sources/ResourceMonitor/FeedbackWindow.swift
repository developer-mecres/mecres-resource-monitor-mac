// The "Send feedback" window: a message, an optional email, Send. Sends one
// PostHog event (see MonitorCore/Feedback.swift) only when the person presses
// Send, whatever the "Share usage data" setting says.

import AppKit
import MonitorCore

@MainActor
final class FeedbackWindow: NSObject, NSWindowDelegate {
    private static var current: FeedbackWindow?
    private let kind: FeedbackKind
    /// No redirects, bounded timeouts, fails at once offline (Net.swift).
    private static let session = Net.session(requestTimeout: 15, resourceTimeout: 20)

    private let window: NSWindow
    private var message = NSTextView()
    private let email = NSTextField()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let sendButton = NSButton(title: "Send", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var sending = false
    private var sent = false

    /// Opens the window, or brings the open one forward.
    static func show(_ kind: FeedbackKind = .feedback) {
        if let w = current, w.kind == kind {
            NSApp.activate(ignoringOtherApps: true)
            w.window.makeKeyAndOrderFront(nil)
            return
        }
        current?.window.close()
        let w = FeedbackWindow(kind)
        current = w
        NSApp.activate(ignoringOtherApps: true)
        w.window.center()
        w.window.makeKeyAndOrderFront(nil)
        w.window.makeFirstResponder(w.message)
    }

    private init(_ kind: FeedbackKind) {
        self.kind = kind
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 480),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = kind == .support ? "Contact support" : "Send feedback"
        window.isReleasedWhenClosed = false
        window.delegate = self
        build()
    }

    func windowWillClose(_ notification: Notification) {
        FeedbackWindow.current = nil
    }

    private func build() {
        let head = NSTextField(labelWithString: kind == .support ? "Contact support" : "Send feedback")
        head.font = .systemFont(ofSize: 22, weight: .semibold)
        let sub = NSTextField(wrappingLabelWithString: kind == .support
            ? "Tell us what's wrong. We reply by email."
            : "Ideas, bugs, anything you'd change. We read every message.")
        sub.font = .systemFont(ofSize: 13)
        sub.textColor = .secondaryLabelColor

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
        message.setAccessibilityLabel("Your feedback")

        let emailLabel = NSTextField(labelWithString: kind == .support
            ? "Your email (required, we reply here)"
            : "Your email (optional, only if you'd like a reply)")
        emailLabel.font = .systemFont(ofSize: 12)
        emailLabel.textColor = .secondaryLabelColor
        email.placeholderString = "name@example.com"
        email.setAccessibilityLabel("Your email, optional")

        let privacy = NSTextField(wrappingLabelWithString:
            "Pressing Send sends this text, the email, and the app version, over HTTPS to Mecres. Nothing else about you or your Mac is sent.")
        privacy.font = .systemFont(ofSize: 11)
        privacy.textColor = .secondaryLabelColor
        privacy.preferredMaxLayoutWidth = 470

        status.font = .systemFont(ofSize: 12)
        status.preferredMaxLayoutWidth = 470

        sendButton.target = self
        sendButton.action = #selector(sendTapped)
        sendButton.keyEquivalent = "\r"
        sendButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.bezelStyle = .rounded
        let buttons = NSStackView(views: [NSView(), cancelButton, sendButton])
        buttons.orientation = .horizontal
        buttons.spacing = 10

        let stack = NSStackView(views: [head, sub, scroll, emailLabel, email, privacy, status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(14, after: sub)
        stack.setCustomSpacing(14, after: scroll)
        stack.setCustomSpacing(14, after: email)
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

    @objc private func cancelTapped() { window.close() }

    @objc private func sendTapped() {
        if sent { window.close(); return }
        guard !sending else { return }
        switch FeedbackForm.check(kind, message: message.string, email: email.stringValue) {
        case .failure(let p):
            show(p.text, ok: false)
        case .success(let fb):
            let id = "fb-" + (InstallID.uuidV4(TelemetrySender.randomBytes(16)) ?? "unknown")
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
            let body = FeedbackForm.body(kind, fb, distinctID: id, version: version)
            setBusy(true)
            show("Sending...", ok: true)
            post(body)
        }
    }

    /// Sends the happy/angry mood to the rating survey. One tap is the person's own choice,
    /// so like the form it does not depend on "Share usage data". No retry.
    static func sendRating(liked: Bool) {
        let id = "rt-" + (InstallID.uuidV4(TelemetrySender.randomBytes(16)) ?? "unknown")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        guard let url = URL(string: FeedbackForm.captureURL) else { return }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.httpShouldHandleCookies = false
        r.httpBody = Data(FeedbackForm.ratingBody(liked: liked, distinctID: id, version: version).utf8)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        session.dataTask(with: r) { _, _, _ in }.resume()
    }

    private func post(_ body: String) {
        // A captive portal's redirect, or a reply from another host, is not
        // "sent": only a 2xx from PostHog's own host is (Net.post).
        Net.post(FeedbackWindow.session, FeedbackForm.captureURL, body: Data(body.utf8), contentType: "application/json") { [weak self] code in
            Task { @MainActor in self?.finished(ok: SendResult.isSuccess(status: code)) }
        }
    }

    private func finished(ok: Bool) {
        setBusy(false)
        if ok {
            sent = true
            message.isEditable = false
            email.isEnabled = false
            cancelButton.isHidden = true
            sendButton.title = "Close"
            show(kind == .support ? "Sent. We'll reply to your email." : "Sent. Thank you, it helps us a lot.", ok: true, done: true)
        } else {
            show("Couldn't send it. Check your internet connection and try again.", ok: false)
        }
    }

    private func setBusy(_ on: Bool) {
        sending = on
        sendButton.isEnabled = !on
        message.isEditable = !on
        email.isEnabled = !on
    }

    private func show(_ text: String, ok: Bool, done: Bool = false) {
        status.stringValue = text
        status.textColor = ok ? (done ? .systemGreen : .secondaryLabelColor) : .systemRed
    }
}
