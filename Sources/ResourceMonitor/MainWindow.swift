// The main window, as in the mockup: a list of screens on the left
// (Overview, Activity, Memory, CPU, Network, Disks, Display, Settings,
// Help and support, About) and the chosen screen on the right.
// Everything here runs on the main actor.

import AppKit
import MonitorCore

/// What the number and graph screens draw.
struct ViewData {
    var snap: Snapshot?
    /// (cpu %, memory %, down B/s, up B/s), oldest first.
    var hist: [(Double, Double, Double, Double)] = []
    var memLimit = 80
    var cpuLimit = 90
    var diskLimit = 90
    var modeText = ""
    var spikeText = ""
    var refreshSecs = 3
    var memOn = true
    var cpuOn = true
    var diskOn = true
    /// The newest alerts: (title, when).
    var recent: [(String, UInt64)] = []
}

enum Page: Int, CaseIterable {
    case overview, activity, memory, cpu, network, disks, display, settings, help, about

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .activity: return "Activity"
        case .memory: return "Memory"
        case .cpu: return "CPU"
        case .network: return "Network"
        case .disks: return "Disks"
        case .display: return "Display modes"
        case .settings: return "Settings"
        case .help: return "Help and support"
        case .about: return "About"
        }
    }

    var painted: Bool { [.overview, .memory, .cpu, .network, .disks].contains(self) }
}

/// What the window needs from the app, so it holds no app state of its own.
@MainActor
protocol MainWindowHost: AnyObject {
    var settings: Settings { get }
    func change(_ f: (inout Settings) -> Void)
    func screenViewed(_ page: Page)
    func openLink(_ s: String)
    func openSettingsFile()
    var versionText: String { get }
    var scanText: String { get }
    var feedbackURL: String { get }
    var supportURL: String { get }
    var repoURL: String { get }
    /// Every volume found, turned-off ones included.
    var allVolumes: [Volume] { get }
    func showWelcome()
    func checkForUpdates()
    var updateNote: String { get }
}

/// A button target that runs a closure.
@MainActor
final class Action: NSObject {
    private let run: @MainActor (Any?) -> Void
    init(_ run: @escaping @MainActor (Any?) -> Void) { self.run = run }
    @objc func fire(_ sender: Any?) { run(sender) }
}

@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    private weak var host: MainWindowHost?
    private var navButtons: [NavButton] = []
    private let content = NSView()
    private let pageTitle = NSTextField(labelWithString: "")
    /// On the Overview's title row, as in the mockup.
    private let refreshNote = NSTextField(labelWithString: "")
    private var displayButton = NSButton()
    private let metrics = MetricsView()
    let activity = ActivityPane()
    private var forms: [Page: NSView] = [:]
    private(set) var page: Page = .overview
    private var actions: [Action] = []
    private var checks: [String: NSButton] = [:]
    private var radios: [DisplayMode: NSButton] = [:]
    private var popups: [String: NSPopUpButton] = [:]
    private var numbers: [String: NSTextField] = [:]
    private var rateText = NSTextField(wrappingLabelWithString: "")
    private var shareDetails = NSButton()
    private let drives = NSStackView()
    private var driveIDs: [String] = []

    init(host: MainWindowHost) {
        self.host = host
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Mecres Resource Monitor"
        window.contentMinSize = NSSize(width: 860, height: 520)
        window.isReleasedWhenClosed = false
        window.delegate = self
        // Never bigger than the screen it opens on (a 13-inch MacBook, say).
        if let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            window.setContentSize(NSSize(width: min(1180, vf.width - 40), height: min(760, vf.height - 60)))
        }
        window.center()
        window.setFrameAutosaveName("MecresMainWindow")

        // The mockup's layout: a grey window with the list of screens on
        // the left, and a white panel with a line on its left for the screen.
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = Mock.windowBG.cgColor
        window.contentView = root
        window.backgroundColor = Mock.windowBG
        window.titlebarAppearsTransparent = true

        let navStack = NSStackView()
        navStack.orientation = .vertical
        navStack.alignment = .leading
        navStack.spacing = 2
        navStack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        navStack.translatesAutoresizingMaskIntoConstraints = false
        let section = NSTextField(labelWithString: "Monitor")
        section.font = .systemFont(ofSize: 11, weight: .semibold)
        section.textColor = Mock.muted
        navStack.addArrangedSubview(section)
        navStack.setCustomSpacing(6, after: section)
        // As in the mockup: Help, About and Settings sit at the bottom.
        let top: [Page] = [.overview, .activity, .memory, .cpu, .network, .disks, .display]
        let bottom: [Page] = [.help, .about, .settings]
        for p in top + bottom {
            if p == bottom[0] {
                let spacer = NSView()
                spacer.setContentHuggingPriority(.init(1), for: .vertical)
                navStack.addArrangedSubview(spacer)
            }
            let b = NavButton(page: p)
            b.target = self
            b.action = #selector(navPressed(_:))
            navStack.addArrangedSubview(b)
            b.widthAnchor.constraint(equalTo: navStack.widthAnchor, constant: -20).isActive = true
            navButtons.append(b)
        }

        let panel = NSView()
        panel.wantsLayer = true
        panel.layer?.backgroundColor = Mock.panel.cgColor
        panel.translatesAutoresizingMaskIntoConstraints = false
        let edge = NSView()
        edge.wantsLayer = true
        edge.layer?.backgroundColor = Mock.border.cgColor
        edge.translatesAutoresizingMaskIntoConstraints = false
        pageTitle.font = Mock.titleFont()
        pageTitle.textColor = Mock.text
        pageTitle.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(navStack)
        root.addSubview(panel)
        panel.addSubview(edge)
        panel.addSubview(pageTitle)
        panel.addSubview(content)
        NSLayoutConstraint.activate([
            navStack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            navStack.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            navStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            navStack.widthAnchor.constraint(equalToConstant: 240),
            panel.leadingAnchor.constraint(equalTo: navStack.trailingAnchor),
            panel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            panel.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            panel.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            edge.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            edge.topAnchor.constraint(equalTo: panel.topAnchor),
            edge.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            edge.widthAnchor.constraint(equalToConstant: 1),
            pageTitle.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 28),
            pageTitle.topAnchor.constraint(equalTo: panel.topAnchor, constant: 24),
            content.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 28),
            content.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -28),
            content.topAnchor.constraint(equalTo: pageTitle.bottomAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -24),
        ])
        metrics.navigate = { [weak self] p in self?.show(p) }
        displayButton = NSButton(title: "Display modes", target: self, action: #selector(openDisplay))
        displayButton.bezelStyle = .rounded
        refreshNote.font = .systemFont(ofSize: 12)
        refreshNote.textColor = Mock.muted
        for v in [displayButton, refreshNote] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(v)
        }
        NSLayoutConstraint.activate([
            displayButton.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -28),
            displayButton.centerYAnchor.constraint(equalTo: pageTitle.centerYAnchor),
            refreshNote.trailingAnchor.constraint(equalTo: displayButton.leadingAnchor, constant: -12),
            refreshNote.centerYAnchor.constraint(equalTo: pageTitle.centerYAnchor),
        ])
        buildForms()
        show(.overview)
    }

    // MARK: Navigation

    @objc private func navPressed(_ sender: NavButton) { show(sender.page) }
    @objc private func openDisplay() { show(.display) }

    func show(_ p: Page) {
        page = p
        host?.screenViewed(p)
        for b in navButtons { b.isCurrent = b.page == p }
        pageTitle.stringValue = p.title
        displayButton.isHidden = p != .overview
        refreshNote.isHidden = p != .overview
        content.subviews.forEach { $0.removeFromSuperview() }
        let v: NSView
        if p.painted {
            metrics.page = p
            v = metrics
        } else if p == .activity {
            v = activity.view
        } else {
            v = forms[p] ?? NSView()
        }
        v.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(v)
        if p.painted || p == .activity {
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                v.topAnchor.constraint(equalTo: content.topAnchor),
                v.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        } else {
            // Forms sit at the top-left in a scroll view, so a small window
            // can still reach every control.
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            v.removeFromSuperview()
            let flip = FlippedView()
            flip.translatesAutoresizingMaskIntoConstraints = false
            flip.addSubview(v)
            scroll.documentView = flip
            content.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: content.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                flip.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                v.leadingAnchor.constraint(equalTo: flip.leadingAnchor),
                v.topAnchor.constraint(equalTo: flip.topAnchor),
                v.trailingAnchor.constraint(lessThanOrEqualTo: flip.trailingAnchor),
                flip.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: 20),
            ])
        }
    }

    func update(_ data: ViewData) {
        metrics.data = data
        refreshNote.stringValue = "Updates every \(data.refreshSecs) s"
    }

    // MARK: Building the forms

    private func target(_ f: @escaping @MainActor (Any?) -> Void) -> Action {
        let a = Action(f)
        actions.append(a)
        return a
    }

    private func head(_ s: String) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = .systemFont(ofSize: 15, weight: .semibold)
        t.textColor = Mock.text
        return t
    }

    private func note(_ s: String) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.textColor = Mock.muted
        t.font = .systemFont(ofSize: 12)
        t.preferredMaxLayoutWidth = 560
        return t
    }

    private func check(_ key: String, _ title: String, _ apply: @escaping (inout Settings, Bool) -> Void) -> NSButton {
        let a = target { [weak self] sender in
            guard let b = sender as? NSButton else { return }
            let on = b.state == .on
            self?.host?.change { apply(&$0, on) }
        }
        let b = NSButton(checkboxWithTitle: title, target: a, action: #selector(Action.fire(_:)))
        checks[key] = b
        return b
    }

    private func popup(_ key: String, _ items: [String], _ apply: @escaping (inout Settings, Int) -> Void) -> NSPopUpButton {
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.addItems(withTitles: items)
        let a = target { [weak self] sender in
            guard let p = sender as? NSPopUpButton, p.indexOfSelectedItem >= 0 else { return }
            let i = p.indexOfSelectedItem
            self?.host?.change { apply(&$0, i) }
        }
        p.target = a
        p.action = #selector(Action.fire(_:))
        popups[key] = p
        return p
    }

    private func number(_ key: String, _ range: ClosedRange<Int>, _ apply: @escaping (inout Settings, Int) -> Void) -> NSTextField {
        let f = NSTextField()
        let fmt = NumberFormatter()
        fmt.allowsFloats = false
        fmt.minimum = NSNumber(value: range.lowerBound)
        fmt.maximum = NSNumber(value: range.upperBound)
        f.formatter = fmt
        f.alignment = .center
        f.widthAnchor.constraint(equalToConstant: 56).isActive = true
        // Applied on Return or when leaving the box; an empty or bad value
        // goes back to the saved one at the next sync.
        f.cell?.sendsActionOnEndEditing = true
        let a = target { [weak self] sender in
            guard let f = sender as? NSTextField else { return }
            let text = f.stringValue.trimmingCharacters(in: .whitespaces)
            guard let v = Int(text) else {
                self?.sync()
                return
            }
            self?.host?.change { apply(&$0, v) }
            self?.sync() // Shows the clamped value if it was out of range.
        }
        f.target = a
        f.action = #selector(Action.fire(_:))
        numbers[key] = f
        return f
    }

    private func button(_ title: String, _ run: @escaping @MainActor () -> Void) -> NSButton {
        let a = target { _ in run() }
        return NSButton(title: title, target: a, action: #selector(Action.fire(_:)))
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = 8
        s.alignment = .firstBaseline
        return s
    }

    private func form(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 10
        return s
    }

    private func gap() -> NSView {
        let v = NSView()
        v.heightAnchor.constraint(equalToConstant: 8).isActive = true
        return v
    }

    private func buildForms() {
        // Display
        var modeViews: [NSView] = [head("How do you want to see your numbers?")]
        let modes: [(DisplayMode, String, String)] = [
            (.widget, "Desktop widget", "A small panel you can drag anywhere."),
            (.taskbar, "Menu bar readout", "One or two numbers in the menu bar."),
            (.sidebar, "Floating sidebar", "A panel along the left or right edge. It floats over windows; macOS can't reserve the space."),
        ]
        defer { modeViews.append(button("See previews of each") { [weak self] in self?.host?.showWelcome() }) }
        for (m, title, desc) in modes {
            let a = target { [weak self] _ in self?.host?.change { $0.displayMode = m; $0.displayChosen = true } }
            let r = NSButton(radioButtonWithTitle: title, target: a, action: #selector(Action.fire(_:)))
            radios[m] = r
            modeViews.append(row([r, note(desc)]))
        }
        let metricsList: [(Metric, String)] = [(.cpu, "CPU"), (.ram, "Memory"), (.net, "Network"), (.disk, "Disk")]
        let tbChecks = metricsList.map { m, name in
            check("tb_\(m.rawValue)", name) { s, _ in Picks.toggle(&s.taskbarMetrics, m) }
        }
        // One choice for both the widget and the sidebar. The last one can't
        // be turned off, or they would show nothing.
        let showChecks = metricsList.map { m, name in
            check("ws_\(m.rawValue)", name) { s, on in
                if !on && s.widgetMetrics == [m] { return }
                for path in [\Settings.widgetMetrics, \Settings.sidebarMetrics] {
                    s[keyPath: path].removeAll { $0 == m }
                    if on {
                        s[keyPath: path].append(m)
                        s[keyPath: path].sort { a, b in Metric.allCases.firstIndex(of: a)! < Metric.allCases.firstIndex(of: b)! }
                    }
                }
            }
        }
        forms[.display] = form(modeViews + [
            gap(), head("Widget and sidebar show"),
            row(showChecks),
            note("Network is off by default."),
            gap(), head("Desktop widget"),
            check("ontop", "Always on top") { s, on in s.widgetOnTop = on },
            check("click", "Click-through (Control-Option-Command-M turns it off)") { s, on in s.widgetClickThrough = on },
            row([NSTextField(labelWithString: "Opacity"), popup("opacity", ["100%", "85%", "70%", "50%"]) { s, i in s.widgetOpacity = [100, 85, 70, 50][i] }]),
            gap(), head("Menu bar readout shows (pick up to two)"),
            row(tbChecks),
            gap(), head("Floating sidebar"),
            row([NSTextField(labelWithString: "Edge"), popup("edge", ["Left", "Right"]) { s, i in s.sidebarEdge = i == 0 ? .left : .right },
                 NSTextField(labelWithString: "Width"), popup("width", ["180", "240", "300", "360"]) { s, i in s.sidebarWidth = [180, 240, 300, 360][i] },
                 NSTextField(labelWithString: "Display"), popup("monitor", ["Main display"]) { s, i in s.sidebarMonitor = i }]),
        ])

        // Settings
        drives.orientation = .vertical
        drives.alignment = .leading
        drives.spacing = 8
        forms[.settings] = form([
            head("General"),
            row([NSTextField(labelWithString: "Refresh every"),
                 popup("refresh", ["1 second", "3 seconds", "5 seconds", "10 seconds"]) { s, i in s.refreshSecs = refreshChoices[i] }]),
            check("login", "Open at login") { s, on in s.startWithOS = on },
            row([NSTextField(labelWithString: "Menu bar icon shows"),
                 popup("tray", ["CPU", "Memory", "Network", "Mecres icon"]) { s, i in s.trayShows = [.cpu, .ram, .net, .iconOnly][i] }]),
            check("notify", "Show alert notifications") { s, on in s.notifications = on },
            gap(), head("Alerts"),
            row([check("mem", "Memory above") { s, on in s.memAlert = on }, number("memLimit", 10...99) { s, v in s.memLimit = v }, NSTextField(labelWithString: "%")]),
            row([check("cpu", "CPU above") { s, on in s.cpuAlert = on }, number("cpuLimit", 50...100) { s, v in s.cpuLimit = v }, NSTextField(labelWithString: "% for 1 minute")]),
            row([check("disk", "Storage above") { s, on in s.diskAlert = on }, number("diskLimit", 50...99) { s, v in s.diskLimit = v }, NSTextField(labelWithString: "% full")]),
            row([check("spike", "Storage spike: a folder grows by") { s, on in s.storageSpike = on },
                 number("spikeGB", 1...100) { s, v in s.spikeGB = v }, NSTextField(labelWithString: "GB within"),
                 popup("window", ["30 seconds", "1 minute", "5 minutes"]) { s, i in s.spikeWindowSecs = spikeWindows[i] }]),
            check("memSpike", "Memory spike (free RAM falls 3 GB in a minute)") { s, on in s.memSpike = on },
            check("cpuSpike", "CPU spike (jumps 50 points and stays up)") { s, on in s.cpuSpike = on },
            note("There are no network alerts."),
            gap(), head("Drives to monitor"),
            note("Turned-off drives leave the screens, the readouts and the alerts. New drives start on."),
            drives,
            gap(), head("Privacy"),
            check("share", "Share usage and diagnostic data") { s, on in
                s.shareData = on
                // A clear choice here also answers the EU/UK question.
                if s.consent != .unknown || on { s.consent = on ? .granted : .denied }
            },
            note("Never sent: file, folder or app names, anything you type, or any personal or financial information."),
            gap(),
            button("Open the settings file") { [weak self] in self?.host?.openSettingsFile() },
        ])

        // Help and support
        rateText.preferredMaxLayoutWidth = 520
        shareDetails = button("Share details") { [weak self] in
            if let h = self?.host { h.openLink(h.feedbackURL) }
        }
        shareDetails.isHidden = true
        forms[.help] = form([
            head("Get help"),
            row([button("Contact support") { [weak self] in if let h = self?.host { h.openLink(h.supportURL) } },
                 note("Open a support ticket. We reply by email.")]),
            row([button("Submit feedback") { [weak self] in if let h = self?.host { h.openLink(h.feedbackURL) } },
                 note("Ideas, bugs, anything you'd change.")]),
            gap(), head("Liking Mecres Resource Monitor so far?"),
            row([button("\u{1F44D} Yes") { [weak self] in self?.rated(true) },
                 button("\u{1F44E} Not really") { [weak self] in self?.rated(false) }]),
            rateText,
            shareDetails,
        ])

        // About
        forms[.about] = form([
            head("Mecres Resource Monitor"),
            NSTextField(labelWithString: host?.versionText ?? ""),
            gap(), head("Updates"),
            check("autoUpdate", "Install updates automatically") { s, on in s.autoUpdate = on },
            check("beta", "Get beta versions") { s, on in s.beta = on },
            button("Check for updates") { [weak self] in self?.host?.checkForUpdates() },
            note(host?.updateNote ?? ""),
            gap(), head("\u{1F512} Security"),
            note(host?.scanText ?? ""),
            gap(), head("Open source"),
            note("The full code is public under the GNU AGPL 3.0, so anyone can check what the app does."),
            button("View source code") { [weak self] in if let h = self?.host { h.openLink(h.repoURL) } },
            gap(),
            note("\u{a9} 2026 Mecres LLC"),
        ])
        sync()
    }

    /// The drive list: one switch for every volume found.
    private func syncDrives(_ c: Settings) {
        let vols = host?.allVolumes ?? []
        if vols.map(\.id) != driveIDs {
            driveIDs = vols.map(\.id)
            drives.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for v in vols {
                let id = v.id
                let a = target { [weak self] sender in
                    guard let b = sender as? NSButton else { return }
                    let on = b.state == .on
                    self?.host?.change { $0.setVolumeMonitored(id, on) }
                }
                // The sizes come first, so a long name is the part that's cut.
                let b = NSButton(checkboxWithTitle: "\(Format.bytes(v.free)) free of \(Format.bytes(v.total))  \u{b7}  \(v.label)",
                                 target: a, action: #selector(Action.fire(_:)))
                b.lineBreakMode = .byTruncatingTail
                checks["drive:\(id)"] = b
                drives.addArrangedSubview(b)
            }
            if vols.isEmpty { drives.addArrangedSubview(note("Reading your drives...")) }
        }
        for v in vols { checks["drive:\(v.id)"]?.state = c.monitorsVolume(v.id) ? .on : .off }
    }

    private func rated(_ liked: Bool) {
        rateText.stringValue = liked
            ? "Thank you for the feedback, and for your continued trust and support! If you're feeling generous, a review on TrustRadius or Capterra helps other people find us."
            : "We're sorry it isn't working well for you. Do you want to share more details? It helps us fix it."
        shareDetails.isHidden = liked
    }

    /// Puts every control in step with the settings. A number box being
    /// typed in is left alone.
    func sync() {
        guard let c = host?.settings else { return }
        for (m, r) in radios { r.state = c.displayMode == m ? .on : .off }
        let on: [String: Bool] = [
            "ontop": c.widgetOnTop, "click": c.widgetClickThrough, "login": c.startWithOS, "notify": c.notifications,
            "mem": c.memAlert, "cpu": c.cpuAlert, "disk": c.diskAlert, "spike": c.storageSpike,
            "memSpike": c.memSpike, "cpuSpike": c.cpuSpike, "share": c.shareData, "autoUpdate": c.autoUpdate, "beta": c.beta,
        ]
        for (k, v) in on { checks[k]?.state = v ? .on : .off }
        for m in Metric.allCases {
            checks["ws_\(m.rawValue)"]?.state = c.widgetMetrics.contains(m) ? .on : .off
            checks["tb_\(m.rawValue)"]?.state = c.taskbarMetrics.contains(m) ? .on : .off
            checks["tb_\(m.rawValue)"]?.isEnabled = !Picks.isDisabled(c.taskbarMetrics, m)
        }
        popups["opacity"]?.selectItem(at: [100, 85, 70, 50].firstIndex(of: c.widgetOpacity) ?? 1)
        popups["edge"]?.selectItem(at: c.sidebarEdge == .left ? 0 : 1)
        let widths = [180, 240, 300, 360]
        popups["width"]?.selectItem(at: widths.indices.min { abs(widths[$0] - c.sidebarWidth) < abs(widths[$1] - c.sidebarWidth) } ?? 1)
        if let p = popups["monitor"] {
            let n = max(NSScreen.screens.count, 1)
            if p.numberOfItems != n {
                p.removeAllItems()
                p.addItems(withTitles: (0..<n).map { $0 == 0 ? "Main display" : "Display \($0 + 1)" })
            }
            // A display that's gone shows as the main one, where the sidebar goes.
            p.selectItem(at: c.sidebarMonitor < n ? c.sidebarMonitor : 0)
        }
        popups["refresh"]?.selectItem(at: refreshChoices.firstIndex(of: c.refreshSecs) ?? 1)
        popups["tray"]?.selectItem(at: [TrayShows.cpu, .ram, .net, .iconOnly].firstIndex(of: c.trayShows) ?? 0)
        popups["window"]?.selectItem(at: spikeWindows.firstIndex(of: c.spikeWindowSecs) ?? 0)
        let editing = window.firstResponder as? NSTextView
        let nums: [String: Int] = ["memLimit": c.memLimit, "cpuLimit": c.cpuLimit, "diskLimit": c.diskLimit, "spikeGB": c.spikeGB]
        for (k, v) in nums {
            guard let f = numbers[k] else { continue }
            // While typing, the field editor belongs to this field; leave it.
            if let e = editing, e.delegate === f { continue }
            f.stringValue = String(v)
        }
        syncDrives(c)
        numbers["memLimit"]?.isEnabled = c.memAlert
        numbers["cpuLimit"]?.isEnabled = c.cpuAlert
        numbers["diskLimit"]?.isEnabled = c.diskAlert
        numbers["spikeGB"]?.isEnabled = c.storageSpike
        popups["window"]?.isEnabled = c.storageSpike
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Draws the Overview, Memory, CPU, Network and Disks screens. Uses the
/// system's colours, so it follows light and dark mode.
@MainActor
final class MetricsView: NSView {
    var page: Page = .overview { didSet { needsDisplay = true } }
    var data = ViewData() { didSet { needsDisplay = true } }
    /// Opens another screen when a card or the Display modes button is clicked.
    var navigate: ((Page) -> Void)?
    private var targets: [(NSRect, Page)] = []

    override var isFlipped: Bool { true }

    @discardableResult
    private func text(_ s: String, _ r: NSRect, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = Mock.text,
                      right: Bool = false, lines: Int = 1) -> CGFloat {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        para.alignment = right ? .right : .left
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: para]
        let box = NSRect(x: r.minX, y: r.minY, width: max(r.width, 1), height: size * 1.35 * CGFloat(lines))
        (s as NSString).draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        return min((s as NSString).size(withAttributes: attrs).width, r.width)
    }

    private func measure(_ s: String, size: CGFloat = 13) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)]).width
    }

    private func card(_ r: NSRect, _ fill: NSColor = Mock.panel) {
        let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        fill.setFill()
        p.fill()
        Mock.cardBorder.setStroke()
        p.stroke()
    }

    private func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ pct: Double, _ limit: Int, _ color: NSColor) {
        Mock.rowLine.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: 6), xRadius: 3, yRadius: 3).fill()
        let l = Double(limit)
        (pct >= l ? NSColor.systemRed : (pct >= l - 10 ? NSColor.systemOrange : color)).setFill()
        let f = w * CGFloat(min(max(pct, 0), 100) / 100)
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: f, height: 6), xRadius: 3, yRadius: 3).fill()
    }

    /// The mockup's graph: a line with a light fill under it, oldest on the
    /// left. A nil max scales to the largest value.
    private func area(_ r: NSRect, _ values: [Double], max top: Double?, _ color: NSColor) {
        guard values.count >= 2 else { return }
        let m = Swift.max(top ?? (values.max() ?? 0), 1e-9)
        let line = NSBezierPath()
        for (i, v) in values.enumerated() {
            let x = r.minX + r.width * CGFloat(i) / CGFloat(values.count - 1)
            let y = r.maxY - 1 - (r.height - 2) * CGFloat(Swift.min(Swift.max(v / m, 0), 1))
            i == 0 ? line.move(to: NSPoint(x: x, y: y)) : line.line(to: NSPoint(x: x, y: y))
        }
        let fill = line.copy() as! NSBezierPath
        fill.line(to: NSPoint(x: r.maxX, y: r.maxY))
        fill.line(to: NSPoint(x: r.minX, y: r.maxY))
        fill.close()
        color.withAlphaComponent(0.12).setFill()
        fill.fill()
        color.setStroke()
        line.lineWidth = 1.5
        line.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let t = targets.first(where: { $0.0.contains(p) }) { navigate?(t.1) }
    }

    override func resetCursorRects() {
        for t in targets { addCursorRect(t.0, cursor: .pointingHand) }
    }

    override func draw(_ dirtyRect: NSRect) {
        targets.removeAll()
        defer { window?.invalidateCursorRects(for: self) }
        let w = bounds.width, h = bounds.height
        guard let s = data.snap else {
            text("Reading your Mac...", NSRect(x: 0, y: 0, width: w, height: 20), color: Mock.muted)
            return
        }
        let cpu = data.hist.map { $0.0 }, mem = data.hist.map { $0.1 }
        let down = data.hist.map { $0.2 }, up = data.hist.map { $0.3 }
        switch page {
        case .overview: overview(s, w, h, cpu, mem, down)
        case .memory:
            metric(s, w, h, big: Format.bytes(s.memFree), sub: "free  \u{b7}  \(Format.bytes(s.memUsed)) of \(Format.bytes(s.memTotal)) in use",
                   color: Mock.ram, pct: s.memPercent, limit: data.memLimit, label: "Memory use: alert above \(data.memLimit)%", values: mem, max: 100)
        case .cpu:
            metric(s, w, h, big: Format.percent(s.cpuPercent), sub: "all processor cores together", color: Mock.cpu,
                   pct: s.cpuPercent, limit: data.cpuLimit, label: "CPU use: alert above \(data.cpuLimit)% for 1 minute", values: cpu, max: 100)
        case .network:
            metric(s, w, h, big: "\u{2193} \(Format.mbps(s.netDownBps))", sub: "down  \u{b7}  \u{2191} \(Format.mbps(s.netUpBps)) up", color: Mock.net,
                   pct: nil, limit: 0, label: "Download and upload. There are no network alerts.", values: down, max: nil, second: up)
        case .disks: disks(s, w, h)
        default: break
        }
    }

    private func overview(_ s: Snapshot, _ w: CGFloat, _ h: CGFloat, _ cpu: [Double], _ mem: [Double], _ down: [Double]) {
        let gap: CGFloat = 16
        let cols: CGFloat = w >= 760 ? 4 : 2
        let cw = (w - gap * (cols - 1)) / cols, ch: CGFloat = 172
        let main = s.volumes.first { $0.id == "/" } ?? s.volumes.first
        let cards: [(String, String, String, [Double], Double?, NSColor, Page)] = [
            ("CPU", Format.percent(s.cpuPercent), "All processor cores together", cpu, 100, Mock.cpu, .cpu),
            ("Free RAM", Format.bytes(s.memFree), "\(Format.bytes(s.memUsed)) of \(Format.bytes(s.memTotal)) in use (\(Format.percent(s.memPercent)))", mem, 100, Mock.ram, .memory),
            ("Network", "\u{2193} \(Format.mbps(s.netDownBps))", "down  \u{b7}  \u{2191} \(Format.mbps(s.netUpBps)) up", down, nil, Mock.net, .network),
            (main?.label ?? "Disk", main.map { Format.bytes($0.free) } ?? "-", main.map { "free of \(Format.bytes($0.total))" } ?? "No drives monitored", [], nil, Mock.disk, .disks),
        ]
        var bottomOfCards: CGFloat = 0
        for (i, c) in cards.enumerated() {
            let col = CGFloat(i).truncatingRemainder(dividingBy: cols), row = (CGFloat(i) / cols).rounded(.down)
            let r = NSRect(x: col * (cw + gap), y: row * (ch + gap), width: cw, height: ch)
            bottomOfCards = r.maxY
            card(r)
            targets.append((r, c.6))
            let ix = r.minX + 16, iw = r.width - 32
            text(c.0, NSRect(x: ix, y: r.minY + 14, width: iw, height: 16), size: 12, color: Mock.muted)
            text(c.1, NSRect(x: ix, y: r.minY + 32, width: iw, height: 40), size: 30, weight: .semibold, color: c.5)
            text(c.2, NSRect(x: ix, y: r.minY + 76, width: iw, height: 16), size: 12, color: Mock.muted)
            let g = NSRect(x: ix, y: r.minY + 104, width: iw, height: r.height - 118)
            if i == 3, let v = main {
                bar(ix, g.minY + 20, iw, v.usedPercent, data.diskLimit, Mock.disk)
                text("\(Format.percent(v.usedPercent)) used", NSRect(x: ix, y: g.minY + 34, width: iw, height: 16), size: 12, color: Mock.muted)
            } else {
                area(g, c.3, max: c.4, c.5)
            }
        }
        let below = bottomOfCards + gap
        let bottom = Swift.max(h, below + 160)
        let split = (w - gap) * 2 / 3
        // Drives: free space first, on the right, so a long name is what's cut.
        let dr = NSRect(x: 0, y: below, width: split, height: bottom - below)
        card(dr)
        targets.append((dr, .disks))
        text("Drives", NSRect(x: 16, y: dr.minY + 14, width: dr.width - 32, height: 20), size: 16, weight: .semibold)
        var y = dr.minY + 48
        for v in s.volumes where y + 36 < dr.maxY {
            let right = "\(Format.bytes(v.free)) free of \(Format.bytes(v.total))"
            let rw = measure(right)
            text(right, NSRect(x: dr.maxX - 16 - rw - 2, y: y, width: rw + 2, height: 18), color: Mock.muted, right: true)
            text(v.label, NSRect(x: 16, y: y, width: dr.width - 44 - rw, height: 18))
            bar(16, y + 24, dr.width - 32, v.usedPercent, data.diskLimit, Mock.disk)
            y += 42
        }
        if s.volumes.isEmpty { text("No drives monitored. Turn them on in Settings.", NSRect(x: 16, y: y, width: dr.width - 32, height: 18), color: Mock.muted) }
        // Alerts: a short title with the limit on its own line, so neither is cut.
        let ar = NSRect(x: split + gap, y: below, width: w - split - gap, height: bottom - below)
        card(ar)
        targets.append((ar, .activity))
        text("Alerts", NSRect(x: ar.minX + 16, y: ar.minY + 14, width: ar.width - 32, height: 20), size: 16, weight: .semibold)
        var over: [(String, String)] = []
        if data.memOn, s.memPercent > Double(data.memLimit) { over.append(("Memory \(Format.percent(s.memPercent))", "Over your \(data.memLimit)% limit")) }
        if data.cpuOn, s.cpuPercent > Double(data.cpuLimit) { over.append(("CPU \(Format.percent(s.cpuPercent))", "Over your \(data.cpuLimit)% limit")) }
        if data.diskOn {
            for v in s.volumes where v.usedPercent > Double(data.diskLimit) {
                over.append(("\(v.label) \(Format.percent(v.usedPercent)) full", "Over your \(data.diskLimit)% limit"))
            }
        }
        var ay = ar.minY + 48
        func box(_ bg: NSColor, _ dot: NSColor, _ t: String, _ sub: String) {
            let b = NSRect(x: ar.minX + 16, y: ay, width: ar.width - 32, height: 54)
            bg.setFill()
            NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6).fill()
            dot.setFill()
            NSBezierPath(ovalIn: NSRect(x: b.minX + 12, y: b.minY + 12, width: 12, height: 12)).fill()
            text(t, NSRect(x: b.minX + 34, y: b.minY + 8, width: b.width - 42, height: 18), weight: .semibold)
            text(sub, NSRect(x: b.minX + 34, y: b.minY + 28, width: b.width - 42, height: 16), size: 12, color: Mock.muted)
            ay += 62
        }
        if over.isEmpty { box(Mock.okBG, Mock.disk, "All within your limits", "Memory, CPU and drives are fine.") }
        for o in over.prefix(2) { box(Mock.warnBG, Mock.warnFG, o.0, o.1) }
        if let last = data.recent.first, ay + 40 < ar.maxY {
            let when = DateFormatter.localizedString(from: Date(timeIntervalSince1970: TimeInterval(last.1)), dateStyle: .none, timeStyle: .short)
            text("Last alert, \(when)", NSRect(x: ar.minX + 16, y: ay + 4, width: ar.width - 32, height: 16), size: 12, color: Mock.muted)
            text(last.0, NSRect(x: ar.minX + 16, y: ay + 22, width: ar.width - 32, height: 54), lines: 3)
        }
    }

    private func metric(_ s: Snapshot, _ w: CGFloat, _ h: CGFloat, big: String, sub: String, color: NSColor, pct: Double?, limit: Int,
                        label: String, values: [Double], max top: Double?, second: [Double]? = nil) {
        let head = NSRect(x: 0, y: 0, width: w, height: 120)
        card(head)
        text(big, NSRect(x: 20, y: 18, width: w - 40, height: 40), size: 30, weight: .semibold, color: color)
        text(sub, NSRect(x: 20, y: 62, width: w - 40, height: 18), color: Mock.muted)
        if let p = pct { bar(20, 92, w - 40, p, limit, color) }
        let g = NSRect(x: 0, y: head.maxY + 16, width: w, height: Swift.max(h - head.maxY - 16, 140))
        card(g)
        text(label, NSRect(x: 20, y: g.minY + 14, width: w - 40, height: 18), weight: .semibold)
        text("The last \(data.hist.count) readings", NSRect(x: 20, y: g.minY + 34, width: w - 40, height: 16), size: 12, color: Mock.muted)
        let inner = NSRect(x: 20, y: g.minY + 60, width: w - 40, height: g.height - 80)
        if let second {
            let half = inner.height / 2
            area(NSRect(x: inner.minX, y: inner.minY, width: inner.width, height: half - 10), values, max: top, color)
            text("Upload speed", NSRect(x: inner.minX, y: inner.minY + half, width: inner.width, height: 16), size: 12, color: Mock.muted)
            area(NSRect(x: inner.minX, y: inner.minY + half + 20, width: inner.width, height: half - 20), second, max: nil, Mock.cpu)
        } else {
            area(inner, values, max: top, color)
        }
    }

    private func disks(_ s: Snapshot, _ w: CGFloat, _ h: CGFloat) {
        var y: CGFloat = 0
        for v in s.volumes where y + 84 < h - 130 {
            let r = NSRect(x: 0, y: y, width: w, height: 72)
            card(r)
            let right = "\(Format.bytes(v.free)) free of \(Format.bytes(v.total))"
            let rw = measure(right)
            text(right, NSRect(x: w - 20 - rw - 2, y: y + 14, width: rw + 2, height: 18), color: Mock.muted, right: true)
            text(v.label, NSRect(x: 20, y: y + 14, width: w - 52 - rw, height: 18), weight: .semibold)
            bar(20, y + 44, w - 40, v.usedPercent, data.diskLimit, Mock.disk)
            y += 84
        }
        if s.volumes.isEmpty {
            text("No drives monitored. Turn them on in Settings.", NSRect(x: 0, y: y, width: w, height: 18), color: Mock.muted)
            y += 32
        }
        let r = NSRect(x: 0, y: y + 8, width: w, height: 110)
        card(r)
        text("Sudden growth alerts", NSRect(x: 20, y: r.minY + 16, width: w - 40, height: 20), size: 16, weight: .semibold)
        text(data.spikeText, NSRect(x: 20, y: r.minY + 46, width: w - 40, height: 18))
        text("A drive fuller than \(data.diskLimit)% also alerts. Change these, or which drives are watched, in Settings.",
             NSRect(x: 20, y: r.minY + 72, width: w - 40, height: 16), size: 12, color: Mock.muted)
    }
}
