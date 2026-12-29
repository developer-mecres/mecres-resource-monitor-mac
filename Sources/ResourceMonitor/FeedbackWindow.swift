// The "Send feedback" window: a category, a message, an optional email, Send.
// Sends PostHog survey responses (see MonitorCore/Feedback.swift), whatever
// the "Share usage data" setting says: one for the feedback when Send is
// pressed and, if the window was opened with Happy or Angry, exactly one for
// the rating (with the text on Send, the rating alone on closing). What can't
// be sent now waits on this Mac (Outbox.swift).

import AppKit
import MonitorCore

@MainActor
final class FeedbackWindow: NSObject, NSWindowDelegate {
    private static var current: FeedbackWindow?

    private let window: NSWindow
    private var message = NSTextView()
    private let email = NSTextField()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let sendButton = PrimaryButton(L("Send"))
    private let cancelButton = NSButton(title: L("Cancel"), target: nil, action: nil)
    private var sending = false
    private var sent = false
    /// The Happy (true) or Angry (false) tap still to be reported.
    private var rating: Bool?
    private var chips: [ChipButton] = []
    private var category: FeedbackCategory?
    private let sub = NSTextField(wrappingLabelWithString: "")
    private let ratingNote = NSTextField(wrappingLabelWithString: L("Closing this window without sending sends just your rating."))

    static var osName: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return FeedbackForm.osName(major: v.majorVersion, minor: v.minorVersion, patch: v.patchVersion)
    }

    private static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }

    private static func randomID(_ prefix: String) -> String {
        prefix + (InstallID.uuidV4(TelemetrySender.randomBytes(16)) ?? "unknown")
    }

    /// Opens the window, or brings the open one forward. `liked` is the
    /// Happy or Angry tap that opened it.
    static func show(liked: Bool? = nil) {
        // A sent form is finished; a new tap gets a new one.
        if liked != nil, let w = current, w.sent { w.window.close() }
        if let w = current {
            if let liked { w.setRating(liked) }
            NSApp.activate(ignoringOtherApps: true)
            w.window.makeKeyAndOrderFront(nil)
            return
        }
        let w = FeedbackWindow()
        if let liked { w.setRating(liked) }
        current = w
        NSApp.activate(ignoringOtherApps: true)
        w.window.center()
        w.window.makeKeyAndOrderFront(nil)
        w.window.makeFirstResponder(w.message)
    }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 480),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = L("Send feedback")
        window.isReleasedWhenClosed = false
        window.delegate = self
        build()
    }

    /// Closing while a send is in flight would hide the answer.
    func windowShouldClose(_ sender: NSWindow) -> Bool { !sending }

    func windowWillClose(_ notification: Notification) {
        if let item = pendingRating(with: nil) { Outbox.shared.submit(item) { _ in } }
        FeedbackWindow.current = nil
    }

    /// Quitting with the form open counts as closing it. The app doesn't wait
    /// for an answer, so the rating goes out at the next start.
    static func closeForQuit() {
        if let item = current?.pendingRating(with: nil) { Outbox.shared.keep(item) }
    }

    private func setRating(_ liked: Bool) {
        rating = liked
        sub.stringValue = liked ? L("Glad to hear it. What do you like, or what would make it better?")
            : L("We're sorry it isn't working well. Tell us what's wrong.")
        ratingNote.isHidden = false
    }

    private func build() {
        let head = NSTextField(wrappingLabelWithString: L("Send feedback"))
        head.font = .systemFont(ofSize: 22, weight: .semibold)
        head.preferredMaxLayoutWidth = 470
        // The product's logo and name on top.
        let logo = NSImageView()
        logo.image = NSApp.applicationIconImage
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.widthAnchor.constraint(equalToConstant: 32).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let name = NSTextField(labelWithString: "Mecres Resource Monitor")
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        name.textColor = Mock.text
        let brand = NSStackView(views: [logo, name])
        brand.orientation = .horizontal
        brand.spacing = 8
        brand.alignment = .centerY

        head.textColor = Mock.text
        sub.stringValue = L("Ideas, bugs, anything you'd change. We read every message.")
        sub.preferredMaxLayoutWidth = 470
        sub.font = .systemFont(ofSize: 13)
        sub.textColor = .secondaryLabelColor

        // The chips show the category in the user's language; what is sent
        // is its English rawValue.
        chips = FeedbackCategory.allCases.map { c in
            let b = ChipButton(c.label)
            b.target = self
            b.action = #selector(chipTapped(_:))
            return b
        }
        // Three a row, or two when a translated name wouldn't fit in a third.
        let widest = chips.map { LineText.width($0.title, NSFont.systemFont(ofSize: 12, weight: .semibold)) }.max() ?? 0
        let perRow = widest + 24 <= (470 - 16) / 3 ? 3 : 2
        let chipRows = stride(from: 0, to: chips.count, by: perRow).map { i -> NSStackView in
            let r = NSStackView(views: Array(chips[i..<min(i + perRow, chips.count)]))
            r.orientation = .horizontal
            r.distribution = .fillEqually
            r.spacing = 8
            return r
        }
        let picker = NSStackView(views: chipRows)
        picker.orientation = .vertical
        picker.spacing = 8
        picker.setAccessibilityLabel(L("What is your feedback about?"))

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
        message.setAccessibilityLabel(L("Your feedback"))

        let emailLabel = NSTextField(wrappingLabelWithString: L("Your email (optional, only if you'd like a reply)"))
        emailLabel.font = .systemFont(ofSize: 12)
        emailLabel.preferredMaxLayoutWidth = 470
        emailLabel.textColor = .secondaryLabelColor
        email.placeholderString = "name@example.com"
        email.setAccessibilityLabel(L("Your email, optional"))

        let privacy = NSTextField(wrappingLabelWithString:
            L("Pressing Send sends this text, the category, the email, your rating if you gave one, the app version and your macOS version, over HTTPS to Mecres. Nothing else about you or your Mac is sent. {0}", OutboxText.privacy))
        privacy.font = .systemFont(ofSize: 11)
        privacy.textColor = .secondaryLabelColor
        privacy.preferredMaxLayoutWidth = 470

        status.font = .systemFont(ofSize: 12)
        status.preferredMaxLayoutWidth = 470

        ratingNote.font = .systemFont(ofSize: 11)
        ratingNote.textColor = .secondaryLabelColor
        ratingNote.preferredMaxLayoutWidth = 470
        ratingNote.isHidden = true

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

        let stack = NSStackView(views: [brand, head, sub, picker, scroll, emailLabel, email, privacy, ratingNote, status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(14, after: brand)
        stack.setCustomSpacing(14, after: sub)
        stack.setCustomSpacing(14, after: picker)
        stack.setCustomSpacing(14, after: scroll)
        stack.setCustomSpacing(14, after: email)
        stack.translatesAutoresizingMaskIntoConstraints = false

        // The app's light theme, also when macOS is in dark mode.
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = Mock.panel
        let root = NSView()
        window.contentView = root
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 25),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -25),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 150),
            picker.widthAnchor.constraint(equalTo: stack.widthAnchor),
            email.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            root.widthAnchor.constraint(equalToConstant: 520),
        ])
        for r in chipRows { r.widthAnchor.constraint(equalTo: picker.widthAnchor).isActive = true }
    }

    @objc private func cancelTapped() { window.close() }

    /// One category at most; a second click takes it away.
    @objc private func chipTapped(_ sender: ChipButton) {
        // By position: the chips were made from allCases, in order.
        let all = FeedbackCategory.allCases
        guard let i = chips.firstIndex(where: { $0 === sender }), i < all.count else { return }
        category = sender.isChosen ? nil : all[i]
        for (k, c) in chips.enumerated() { c.isChosen = k < all.count && all[k] == category }
    }

    @objc private func sendTapped() {
        if sent { window.close(); return }
        guard !sending else { return }
        switch FeedbackForm.check(message: message.string, email: email.stringValue, category: category) {
        case .failure(let p):
            show(p.text, ok: false)
        case .success(let fb):
            let body = FeedbackForm.body(fb, distinctID: FeedbackWindow.randomID("fb-"), version: FeedbackWindow.version,
                                         os: FeedbackWindow.osName, origin: TelemetrySender.origin)
            setBusy(true)
            show(L("Sending..."), ok: true)
            // Holds the window object, so a rating still follows whatever happens.
            Outbox.shared.submit(Outbox.item(.feedback, body)) { outcome in self.finished(fb, outcome) }
        }
    }

    /// The one rating response for the tap, if it is still owed.
    private func pendingRating(with fb: Feedback?) -> OutboxItem? {
        guard let liked = rating else { return nil }
        rating = nil
        let body = FeedbackForm.ratingBody(liked: liked, feedback: fb, distinctID: FeedbackWindow.randomID("rt-"),
                                           version: FeedbackWindow.version, os: FeedbackWindow.osName, origin: TelemetrySender.origin)
        return Outbox.item(.rating, body)
    }

    private func finished(_ fb: Feedback, _ outcome: Outbox.Outcome) {
        setBusy(false)
        var waits = false, done = false
        switch outcome {
        case .sent: done = true
        case .kept: (done, waits) = (true, true)
        case .refused, .failed: break
        }
        if done {
            sent = true
            if let item = pendingRating(with: fb) { Outbox.shared.submit(item) { _ in } }
            ratingNote.isHidden = true
            chips.forEach { $0.isEnabled = false }
            message.isEditable = false
            email.isEnabled = false
            cancelButton.isHidden = true
            sendButton.title = L("Close")
            show(waits ? L("Thank you. {0}", OutboxText.kept) : L("Sent. Thank you, it helps us a lot."), ok: true, done: !waits)
        } else {
            show(L("Couldn't send it. Check your internet connection and try again."), ok: false)
        }
    }

    private func setBusy(_ on: Bool) {
        sending = on
        sendButton.isEnabled = !on
        cancelButton.isEnabled = !on
        chips.forEach { $0.isEnabled = !on }
        message.isEditable = !on
        email.isEnabled = !on
    }

    private func show(_ text: String, ok: Bool, done: Bool = false) {
        status.stringValue = text
        status.textColor = ok ? (done ? .systemGreen : .secondaryLabelColor) : .systemRed
    }
}
