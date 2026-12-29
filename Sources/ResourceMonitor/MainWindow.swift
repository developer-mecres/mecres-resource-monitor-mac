// The main window, as in the mockup: a list of screens on the left
// (Overview, Activity, Memory, CPU, Network, Disks, Display, Settings,
// Help and support, About) and the chosen screen on the right.
// Everything here runs on the main actor.

import AppKit
import MonitorCore

/// One reading for the graphs.
struct HistPoint {
    var cpu: Double
    var mem: Double
    var down: Double
    /// Nil when not read (turned off, or the Mac doesn't say).
    var gpu: Double?
    var temp: Double?
}

/// What the number and graph screens draw.
struct ViewData {
    var snap: Snapshot?
    /// Oldest first.
    var hist: [HistPoint] = []
    /// GPU and temperature cards on Overview (their Settings switch is on
    /// and the Mac reports them).
    var showGPU = false
    var showTemp = false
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
    case overview, activity, memory, cpu, gpu, network, disks, display, settings, help, about

    var title: String {
        switch self {
        case .overview: return L("Overview")
        case .activity: return L("Activity")
        case .memory: return L("Memory")
        case .cpu: return L("CPU")
        case .gpu: return L("GPU")
        case .network: return L("Network")
        case .disks: return L("Disks")
        case .display: return L("Display modes")
        case .settings: return L("Settings")
        case .help: return L("Help and support")
        case .about: return L("About")
        }
    }

    /// Drawn by MetricsView. Memory, CPU, Network and Disks have their own panes.
    var painted: Bool { [.overview, .gpu].contains(self) }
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
    func showFeedback()
    func showSupport()
    func showTickets()
    var supportURL: String { get }
    var repoURL: String { get }
    /// Every volume found, turned-off ones included.
    var allVolumes: [Volume] { get }
    func showWelcome()
    func checkForUpdates()
    var updateNote: String { get }
    /// The Mac reports GPU use / a temperature the app can read.
    var gpuAvailable: Bool { get }
    var tempAvailable: Bool { get }
    /// The app can read folders macOS protects (Full Disk Access is on).
    var hasFullDiskAccess: Bool { get }
    func openFullDiskAccess()
    var alertsPaused: Bool { get }
    func toggleAlertPause()
    /// Notifications are turned off for the app in System Settings.
    var notificationsBlocked: Bool { get }
    func openSystemSettingsNotifications()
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
    /// The user closed the window.
    var closed: (() -> Void)?
    private weak var host: MainWindowHost?
    private var navButtons: [NavButton] = []
    private let content = NSView()
    private let pageTitle = NSTextField(labelWithString: "")
    /// On the Overview's title row, as in the mockup.
    private let refreshNote = NSTextField(labelWithString: "")
    private var displayButton = NSButton()
    private let metrics = MetricsView()
    let activity = ActivityPane()
    private let memoryPane: ProcessPane
    private let cpuPane: ProcessPane
    private let netPane: ProcessPane
    private let disksPane: DisksPane
    private var forms: [Page: NSView] = [:]
    private(set) var page: Page = .overview
    private var actions: [Action] = []
    private var checks: [String: NSButton] = [:]
    private var radios: [DisplayMode: NSButton] = [:]
    private var popups: [String: NSPopUpButton] = [:]
    private var numbers: [String: NumberBox] = [:]
    /// Display modes: the choices that belong to one mode only.
    private var showSection = NSView()
    private var widgetSection = NSView()
    private var barSection = NSView()
    private var sideSection = NSView()
    private let modePreview = PreviewView()
    private var rateText = NSTextField(wrappingLabelWithString: "")
    private var ticketsButton = NSButton()
    private var pauseButton = NSButton()
    private var blockedButton = NSButton()
    private var gpuNote = NSTextField(wrappingLabelWithString: "")
    private var tempNote = NSTextField(wrappingLabelWithString: "")
    private var readoutNote = NSTextField(wrappingLabelWithString: "")

    init(host: MainWindowHost) {
        self.host = host
        memoryPane = ProcessPane(mode: .memory, host: host)
        cpuPane = ProcessPane(mode: .cpu, host: host)
        netPane = ProcessPane(mode: .network, host: host)
        disksPane = DisksPane(host: host)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Mecres Resource Monitor"
        window.contentMinSize = NSSize(width: 860, height: 620)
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
        let section = NSTextField(labelWithString: LC("sidebar heading\u{4}Monitor"))
        section.font = .systemFont(ofSize: 11, weight: .semibold)
        section.textColor = Mock.muted
        navStack.addArrangedSubview(section)
        navStack.setCustomSpacing(6, after: section)
        // As in the mockup: Help, About and Settings sit at the bottom.
        let top: [Page] = [.overview, .activity, .memory, .cpu, .gpu, .network, .disks, .display]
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
        activity.onAction = { [weak self] a in self?.suggestionAction(a) }
        activity.hasFullDiskAccess = { [weak host] in host?.hasFullDiskAccess ?? false }
        displayButton = NSButton(title: L("Display modes"), target: self, action: #selector(openDisplay))
        displayButton.bezelStyle = .rounded
        refreshNote.font = .systemFont(ofSize: 13)
        refreshNote.textColor = Mock.muted
        refreshNote.lineBreakMode = .byTruncatingTail
        refreshNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [displayButton, refreshNote, activity.titleView] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(v)
        }
        NSLayoutConstraint.activate([
            displayButton.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -28),
            displayButton.centerYAnchor.constraint(equalTo: pageTitle.centerYAnchor),
            refreshNote.trailingAnchor.constraint(equalTo: displayButton.leadingAnchor, constant: -12),
            refreshNote.centerYAnchor.constraint(equalTo: pageTitle.centerYAnchor),
            // A long translation is cut short rather than run into the title.
            refreshNote.leadingAnchor.constraint(greaterThanOrEqualTo: pageTitle.trailingAnchor, constant: 12),
            activity.titleView.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -28),
            activity.titleView.centerYAnchor.constraint(equalTo: pageTitle.centerYAnchor),
        ])
        buildForms()
        show(.overview)
    }

    // MARK: Navigation

    @objc private func navPressed(_ sender: NavButton) { show(sender.page) }
    @objc private func openDisplay() { show(.display) }

    func show(_ p: Page) {
        var p = p
        if p == .gpu && !gpuShown { p = .overview } // Turned off, or no GPU reading.
        if page != p { stopPanes(except: p) }
        page = p
        host?.screenViewed(p)
        for b in navButtons { b.isCurrent = b.page == p }
        pageTitle.stringValue = p.title
        displayButton.isHidden = p != .overview
        refreshNote.isHidden = p != .overview
        activity.titleView.isHidden = p != .activity
        content.subviews.forEach { $0.removeFromSuperview() }
        let v: NSView
        if p.painted {
            metrics.page = p
            v = metrics
        } else if p == .activity {
            v = activity.view
        } else if p == .memory {
            v = memoryPane.view
        } else if p == .cpu {
            v = cpuPane.view
        } else if p == .network {
            v = netPane.view
        } else if p == .disks {
            v = disksPane.view
        } else {
            v = forms[p] ?? NSView()
        }
        v.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(v)
        if p.painted || [.activity, .memory, .cpu, .network, .disks].contains(p) {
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
        switch p {
        case .settings: sync() // Checks whether the Mac reports GPU use and a temperature.
        case .activity: activity.refreshGraph()
        case .memory: memoryPane.start()
        case .cpu: cpuPane.start()
        case .network: netPane.start()
        case .disks: disksPane.start()
        default: break
        }
    }

    /// The process lists read processes, and Disks adds up folders, only
    /// while their screen is showing.
    private func stopPanes(except p: Page) {
        if p != .memory { memoryPane.stop() }
        if p != .cpu { cpuPane.stop() }
        if p != .network { netPane.stop() }
        if p != .disks { disksPane.stop() }
    }

    private var gpuShown: Bool { (host?.settings.showGPU ?? false) && (host?.gpuAvailable ?? false) }

    func update(_ data: ViewData) {
        metrics.data = data
        memoryPane.update(data)
        cpuPane.update(data)
        netPane.update(data)
        disksPane.update(data)
        refreshNote.stringValue = L("Updates every {0} s", data.refreshSecs)
    }

    /// Called on every reading. Only the screen that shows does any work,
    /// and nothing at all while the window is closed or hidden.
    func tick() {
        guard window.isVisible, window.occlusionState.contains(.visible) else { return }
        switch page {
        case .memory: memoryPane.refresh()
        case .cpu: cpuPane.refresh()
        case .network: netPane.refresh()
        // A pause that ran out: the button says Pause again.
        case .settings: pauseButton.title = host?.alertsPaused == true ? L("Resume alerts") : L("Pause alerts for 1 hour")
        default: break
        }
    }

    func windowWillClose(_ notification: Notification) {
        stopPanes(except: .overview)
        closed?()
    }

    private func suggestionAction(_ a: SuggestionAction) {
        switch a {
        case .openFullDiskAccess: host?.openFullDiskAccess()
        case .openMemory: show(.memory)
        case .openCPU: show(.cpu)
        case .openDisks: show(.disks)
        case .openNetwork: show(.network)
        }
    }

    // MARK: Building the forms

    private func target(_ f: @escaping @MainActor (Any?) -> Void) -> Action {
        let a = Action(f)
        actions.append(a)
        return a
    }

    private func head(_ s: String) -> NSTextField {
        // Wraps, so a long translation stays inside the screen.
        let t = NSTextField(wrappingLabelWithString: s)
        t.font = .systemFont(ofSize: 15, weight: .semibold)
        t.textColor = Mock.text
        t.preferredMaxLayoutWidth = 560
        return t
    }

    /// A heading with an SF Symbol in front (no emoji in the interface).
    private func head(_ s: String, symbol: String) -> NSView {
        let img = NSImageView()
        img.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        img.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        img.contentTintColor = Mock.text
        let r = NSStackView(views: [img, head(s)])
        r.orientation = .horizontal
        r.spacing = 6
        r.alignment = .centerY
        return r
    }

    /// A button with an SF Symbol before its title.
    private func button(_ title: String, symbol: String, _ run: @escaping @MainActor () -> Void) -> NSButton {
        let b = button(title, run)
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        b.imagePosition = .imageLeading
        return b
    }

    private func note(_ s: String) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.textColor = Mock.muted
        t.font = .systemFont(ofSize: 13)
        t.preferredMaxLayoutWidth = 560
        return t
    }

    private func check(_ key: String, _ title: String, _ apply: @escaping (inout Settings, Bool) -> Void) -> NSButton {
        let a = target { [weak self] sender in
            guard let b = sender as? NSButton else { return }
            let on = b.state == .on
            self?.host?.change { apply(&$0, on) }
            // A refused change (the last widget number can't be turned off)
            // puts the box back.
            self?.sync()
        }
        let b = NSButton(checkboxWithTitle: title, target: a, action: #selector(Action.fire(_:)))
        // A long translation is cut short with "..." and shown whole on hover.
        b.lineBreakMode = .byTruncatingTail
        b.toolTip = title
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

    private func number(_ key: String, _ range: ClosedRange<Double>, step: Double = 1, _ apply: @escaping (inout Settings, Double) -> Void) -> NSView {
        let box = NumberBox(range: range, step: step) { [weak self] v in
            self?.host?.change { apply(&$0, v) }
            self?.sync()
        }
        numbers[key] = box
        return box.view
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
        gpuNote = note("")
        tempNote = note("")
        readoutNote = note("")
        // Display
        var modeViews: [NSView] = [head(L("How do you want to see your numbers?"))]
        let modes: [(DisplayMode, String, String)] = [
            (.widget, L("Desktop widget"), L("A small panel you can drag anywhere.")),
            (.taskbar, L("Menu bar readout"), L("One or two numbers in the menu bar.")),
            (.sidebar, L("Floating sidebar"), L("A panel along the left or right edge. It floats over windows; macOS can't reserve the space.")),
        ]
        defer { modeViews.append(button(L("See previews of each")) { [weak self] in self?.host?.showWelcome() }) }
        for (m, title, desc) in modes {
            let a = target { [weak self] _ in self?.host?.change { $0.displayMode = m; $0.displayChosen = true } }
            let r = NSButton(radioButtonWithTitle: title, target: a, action: #selector(Action.fire(_:)))
            radios[m] = r
            modeViews.append(row([r, note(desc)]))
        }
        let metricsList: [(Metric, String)] = [(.cpu, L("CPU")), (.ram, L("Memory")), (.net, L("Network")), (.disk, L("Disk")),
                                               (.gpu, L("GPU")), (.temp, L("Temperature"))]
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
        modePreview.translatesAutoresizingMaskIntoConstraints = false
        modePreview.wantsLayer = true
        modePreview.layer?.cornerRadius = 8
        modePreview.layer?.masksToBounds = true
        modePreview.widthAnchor.constraint(equalToConstant: 460).isActive = true
        modePreview.heightAnchor.constraint(equalToConstant: 240).isActive = true
        showSection = form([
            head(L("Widget and sidebar show")),
            row(showChecks),
            note(L("Network is off by default.")),
        ])
        widgetSection = form([
            head(L("Desktop widget")),
            check("ontop", L("Always on top")) { s, on in s.widgetOnTop = on },
            check("click", L("Click-through (Control-Option-Command-M turns it off)")) { s, on in s.widgetClickThrough = on },
            row([NSTextField(labelWithString: L("Opacity")), popup("opacity", ["100%", "85%", "70%", "50%"]) { s, i in s.widgetOpacity = [100, 85, 70, 50][i] }]),
        ])
        barSection = form([
            head(L("Menu bar readout shows (pick up to two)")),
            row(tbChecks),
            readoutNote,
        ])
        sideSection = form([
            head(L("Floating sidebar")),
            row([NSTextField(labelWithString: LC("screen edge\u{4}Edge")),
                 popup("edge", [LC("screen edge\u{4}Left"), LC("screen edge\u{4}Right")]) { s, i in s.sidebarEdge = i == 0 ? .left : .right },
                 NSTextField(labelWithString: L("Width")), popup("width", ["180", "240", "300", "360"]) { s, i in s.sidebarWidth = [180, 240, 300, 360][i] },
                 NSTextField(labelWithString: LC("monitor\u{4}Display")), popup("monitor", [L("Main display")]) { s, i in s.sidebarMonitor = i }]),
        ])
        forms[.display] = form(modeViews + [modePreview, gap(), widgetSection, barSection, sideSection, showSection])

        // Settings
        pauseButton = button(L("Pause alerts for 1 hour")) { [weak self] in self?.host?.toggleAlertPause() }
        blockedButton = button(L("Notifications are off in System Settings...")) { [weak self] in
            self?.host?.openSystemSettingsNotifications()
        }
        blockedButton.isHidden = true
        forms[.settings] = form([
            head(L("General")),
            // The language is the one macOS gives this app; there is no picker here.
            note(L("Language: {0}", L10n.shared.language.native)),
            note(L("Change it in System Settings > General > Language & Region > Applications")),
            row([NSTextField(labelWithString: L("Refresh every")),
                 popup("refresh", refreshChoices.map { LN("{0} second", "{0} seconds", $0) }) { s, i in s.refreshSecs = refreshChoices[i] }]),
            check("login", L("Open at login")) { s, on in s.startWithOS = on },
            row([NSTextField(labelWithString: L("Menu bar icon shows")),
                 popup("tray", MainWindow.trayChoices.map(\.1)) { s, i in s.trayShows = MainWindow.trayChoices[i].0 }]),
            check("notify", L("Show alert notifications")) { s, on in s.notifications = on },
            blockedButton,
            gap(), head(L("Alerts")),
            // The control sits inside the sentence, so the words around it are
            // translated as short pieces.
            row([check("mem", L("Memory above")) { s, on in s.memAlert = on }, number("memLimit", 10...99) { s, v in s.memLimit = Int(v) }, NSTextField(labelWithString: "%")]),
            row([check("cpu", L("CPU above")) { s, on in s.cpuAlert = on }, number("cpuLimit", 50...100) { s, v in s.cpuLimit = Int(v) }, NSTextField(labelWithString: L("% for 1 minute"))]),
            row([check("disk", L("Storage above")) { s, on in s.diskAlert = on }, number("diskLimit", 50...99) { s, v in s.diskLimit = Int(v) }, NSTextField(labelWithString: L("% full"))]),
            row([check("spike", L("Storage spike: a folder grows by")) { s, on in s.storageSpike = on },
                 number("spikeGB", 0.5...100, step: 0.5) { s, v in s.spikeGB = v }, NSTextField(labelWithString: L("GB within")),
                 popup("window", spikeWindows.map { Format.window($0) }) { s, i in s.spikeWindowSecs = spikeWindows[i] }]),
            check("memSpike", L("Memory spike (free RAM falls 3 GB in a minute)")) { s, on in s.memSpike = on },
            check("cpuSpike", L("CPU spike (jumps 50 points and stays up)")) { s, on in s.cpuSpike = on },
            note(L("There are no network alerts.")),
            pauseButton,
            gap(), head(L("Drives to monitor")),
            note(L("Choose which drives to monitor on the Disks screen: tick or untick each drive there. Turned-off drives leave the screens, the readouts and the alerts. New drives start on.")),
            button(L("Choose drives on the Disks screen"), symbol: "internaldrive") { [weak self] in self?.show(.disks) },
            gap(), head(L("More to show")),
            check("gpu", L("Show GPU")) { s, on in s.setShowGPU(on) },
            gpuNote,
            check("temp", L("Show temperature")) { s, on in s.setShowTemp(on) },
            tempNote,
            gap(), head(L("Processes")),
            check("killWarn", L("Warn before ending a process")) { s, on in s.killWarning = on },
            note(L("The warning lists the windows that may lose unsaved work. \"Don't show this again\" in it turns this off.")),
            gap(), head(L("Privacy")),
            check("share", L("Share usage and diagnostic data")) { s, on in
                s.shareData = on
                // A clear choice here also answers the EU/UK question.
                if s.consent != .unknown || on { s.consent = on ? .granted : .denied }
            },
            note(L("Never sent: file, folder or app names, anything you type, or any personal or financial information.")),
        ])

        // Help and support
        rateText.preferredMaxLayoutWidth = 520
        // The two rating buttons: small, in one row, with coloured faces.
        let rateButtons = [true, false].map { liked -> NSButton in
            let b = button(liked ? L("Happy") : L("Angry")) { [weak self] in self?.rated(liked) }
            b.image = Face.image(happy: liked)
            b.imagePosition = .imageLeading
            return b
        }
        ticketsButton = button(L("My tickets"), symbol: "tray") { [weak self] in self?.host?.showTickets() }
        forms[.help] = form([
            head(L("Get help")),
            row([button(L("Contact support"), symbol: "lifepreserver") { [weak self] in self?.host?.showSupport() },
                 note(L("Send a support request. We reply by email."))]),
            row([ticketsButton, note(L("Your requests and our replies."))]),
            row([button(L("Submit feedback"), symbol: "bubble.left") { [weak self] in self?.host?.showFeedback() },
                 note(L("Ideas, bugs, anything you'd change."))]),
            gap(), head(L("How is Mecres Resource Monitor working for you?")),
            row(rateButtons),
            rateText,
        ])

        // About
        forms[.about] = form([
            aboutHeader(),
            gap(), head(L("Updates")),
            check("autoUpdate", L("Install updates automatically")) { s, on in s.autoUpdate = on },
            check("beta", L("Get beta versions")) { s, on in s.beta = on },
            button(L("Check for updates")) { [weak self] in self?.host?.checkForUpdates() },
            note(host?.updateNote ?? ""),
            gap(), head(L("Security"), symbol: "lock.shield"),
            note(host?.scanText ?? ""),
            gap(), head(L("Open source")),
            note(L("The full code is public under the GNU AGPL 3.0, so anyone can check what the app does.")),
            button(L("View source code")) { [weak self] in if let h = self?.host { h.openLink(h.repoURL) } },
            button(L("Privacy policy")) { [weak self] in self?.host?.openLink("https://mecres.com/privacy-resource-monitor") },
            gap(),
            note("\u{a9} 2026 Mecres LLC"),
        ])
        sync()
        syncSupport()
    }

    /// About: a modest icon with the name and version beside it.
    private func aboutHeader() -> NSView {
        let name = NSTextField(labelWithString: "Mecres Resource Monitor")
        name.font = .systemFont(ofSize: 18, weight: .semibold)
        name.textColor = Mock.text
        let version = NSTextField(labelWithString: host?.versionText ?? "")
        version.textColor = Mock.muted
        let words = NSStackView(views: [name, version])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 4
        let header = NSStackView(views: [appIcon(size: 60), words])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 16
        return header
    }

    private func appIcon(size: CGFloat) -> NSImageView {
        let v = NSImageView()
        v.image = NSApp.applicationIconImage
        v.imageScaling = .scaleProportionallyUpOrDown
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: size).isActive = true
        v.heightAnchor.constraint(equalToConstant: size).isActive = true
        return v
    }

    static func ticketsTitle(_ unread: Int) -> String {
        unread > 0 ? L("My tickets ({0})", unread) : L("My tickets")
    }

    /// The unread badge, on Help and support and its My tickets button.
    func syncSupport() {
        let n = SupportData.load().unreadCount
        ticketsButton.title = MainWindow.ticketsTitle(n)
        for b in navButtons where b.page == .help { b.badge = n }
    }

    static let trayChoices: [(TrayShows, String)] = [(.cpu, L("CPU")), (.ram, L("Memory")), (.net, L("Network")), (.temp, L("Temperature")),
                                                     (.iconOnly, L("Mecres icon"))]

    private func rated(_ liked: Bool) {
        FeedbackWindow.show(liked: liked) // Nothing is sent until it closes.
        rateText.stringValue = liked
            ? L("Thank you for the feedback, and for your continued trust and support! If you're feeling generous, a review on TrustRadius or Capterra helps other people find us.")
            : L("We're sorry it isn't working well for you. Details in the feedback window help us fix it.")
    }

    /// Puts every control in step with the settings. A number box being
    /// typed in is left alone.
    func sync() {
        guard let c = host?.settings else { return }
        for (m, r) in radios { r.state = c.displayMode == m ? .on : .off }
        modePreview.mode = c.displayMode
        widgetSection.isHidden = c.displayMode != .widget
        barSection.isHidden = c.displayMode != .taskbar
        sideSection.isHidden = c.displayMode != .sidebar
        showSection.isHidden = c.displayMode == .taskbar
        pauseButton.title = host?.alertsPaused == true ? L("Resume alerts") : L("Pause alerts for 1 hour")
        if page == .settings { blockedButton.isHidden = !(host?.notificationsBlocked ?? false) }
        let on: [String: Bool] = [
            "ontop": c.widgetOnTop, "click": c.widgetClickThrough, "login": c.startWithOS, "notify": c.notifications,
            "mem": c.memAlert, "cpu": c.cpuAlert, "disk": c.diskAlert, "spike": c.storageSpike,
            "memSpike": c.memSpike, "cpuSpike": c.cpuSpike, "share": c.shareData, "autoUpdate": c.autoUpdate, "beta": c.beta,
            "gpu": c.showGPU, "temp": c.showTemp, "killWarn": c.killWarning,
        ]
        for (k, v) in on { checks[k]?.state = v ? .on : .off }
        // GPU and temperature: offered only while on and the Mac reports them.
        // Whether it reports them is checked once, only when it matters (on
        // Settings or once turned on), so nothing is read before that.
        let probe = page == .settings
        let gpuOK = (c.showGPU || probe) && (host?.gpuAvailable ?? false)
        let tempOK = (c.showTemp || probe) && (host?.tempAvailable ?? false)
        let offered: [Metric: Bool] = [.gpu: c.showGPU && gpuOK, .temp: c.showTemp && tempOK]
        for m in Metric.allCases {
            checks["ws_\(m.rawValue)"]?.state = c.widgetMetrics.contains(m) ? .on : .off
            checks["tb_\(m.rawValue)"]?.state = c.taskbarMetrics.contains(m) ? .on : .off
            checks["tb_\(m.rawValue)"]?.isEnabled = !Picks.isDisabled(c.taskbarMetrics, m)
            let hide = !(offered[m] ?? true)
            checks["ws_\(m.rawValue)"]?.isHidden = hide
            checks["tb_\(m.rawValue)"]?.isHidden = hide
        }
        checks["gpu"]?.isEnabled = gpuOK || c.showGPU
        checks["temp"]?.isEnabled = tempOK || c.showTemp
        gpuNote.stringValue = gpuOK
            ? L("Adds a GPU screen and a GPU graph on Overview, and GPU to the widget and sidebar. Off by default.")
            : L("This Mac doesn't report GPU use the app can read.")
        tempNote.stringValue = tempOK
            ? L("Adds a temperature graph on Overview, and temperature to the widget, the sidebar and the menu bar. Off by default.")
            : L("This Mac doesn't report a temperature the app can read.")
        readoutNote.stringValue = c.displayMode == .taskbar
            ? L("Changes show in the menu bar at once.")
            : L("These show in the menu bar while the display mode is Menu bar readout. Changes take effect at once.")
        if let t = popups["tray"], t.numberOfItems > 3 { t.item(at: 3)?.isHidden = !(c.showTemp && tempOK) }
        for b in navButtons where b.page == .gpu { b.isHidden = !(c.showGPU && gpuOK) }
        if page == .gpu && !(c.showGPU && gpuOK) { show(.overview) }
        popups["opacity"]?.selectItem(at: [100, 85, 70, 50].firstIndex(of: c.widgetOpacity) ?? 1)
        popups["edge"]?.selectItem(at: c.sidebarEdge == .left ? 0 : 1)
        let widths = [180, 240, 300, 360]
        popups["width"]?.selectItem(at: widths.indices.min { abs(widths[$0] - c.sidebarWidth) < abs(widths[$1] - c.sidebarWidth) } ?? 1)
        if let p = popups["monitor"] {
            let n = max(NSScreen.screens.count, 1)
            if p.numberOfItems != n {
                p.removeAllItems()
                p.addItems(withTitles: (0..<n).map { $0 == 0 ? L("Main display") : L("Display {0}", $0 + 1) })
            }
            // A display that's gone shows as the main one, where the sidebar goes.
            p.selectItem(at: c.sidebarMonitor < n ? c.sidebarMonitor : 0)
        }
        popups["refresh"]?.selectItem(at: refreshChoices.firstIndex(of: c.refreshSecs) ?? 1)
        popups["tray"]?.selectItem(at: MainWindow.trayChoices.firstIndex { $0.0 == c.trayShows } ?? 4)
        popups["window"]?.selectItem(at: spikeWindows.firstIndex(of: c.spikeWindowSecs) ?? 0)
        let nums: [String: Double] = ["memLimit": Double(c.memLimit), "cpuLimit": Double(c.cpuLimit),
                                      "diskLimit": Double(c.diskLimit), "spikeGB": c.spikeGB]
        for (k, v) in nums { numbers[k]?.show(v) }
        disksPane.sync()
        memoryPane.sync()
        cpuPane.sync()
        netPane.sync()
        numbers["memLimit"]?.isEnabled = c.memAlert
        numbers["cpuLimit"]?.isEnabled = c.cpuAlert
        numbers["diskLimit"]?.isEnabled = c.diskAlert
        numbers["spikeGB"]?.isEnabled = c.storageSpike
        popups["window"]?.isEnabled = c.storageSpike
    }
}
