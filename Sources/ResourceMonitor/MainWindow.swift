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
        case .display: return "Display"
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
final class MainWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    let window: NSWindow
    private weak var host: MainWindowHost?
    private let nav = NSTableView()
    private let content = NSView()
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
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Mecres Resource Monitor"
        window.contentMinSize = NSSize(width: 760, height: 480)
        window.isReleasedWhenClosed = false
        window.delegate = self
        // Never bigger than the screen it opens on (a 13-inch MacBook, say).
        if let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            window.setContentSize(NSSize(width: min(1000, vf.width - 40), height: min(680, vf.height - 60)))
        }
        window.center()
        window.setFrameAutosaveName("MecresMainWindow")

        let root = NSView()
        window.contentView = root

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("page"))
        nav.addTableColumn(col)
        nav.headerView = nil
        nav.style = .sourceList
        nav.rowHeight = 28
        nav.dataSource = self
        nav.delegate = self
        let navScroll = NSScrollView()
        navScroll.documentView = nav
        navScroll.drawsBackground = false
        navScroll.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(navScroll)
        root.addSubview(content)
        NSLayoutConstraint.activate([
            navScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            navScroll.topAnchor.constraint(equalTo: root.topAnchor),
            navScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            navScroll.widthAnchor.constraint(equalToConstant: 190),
            content.leadingAnchor.constraint(equalTo: navScroll.trailingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
        ])
        buildForms()
        show(.overview)
    }

    // MARK: Navigation

    func numberOfRows(in tableView: NSTableView) -> Int { Page.allCases.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let t = NSTextField(labelWithString: Page(rawValue: row)?.title ?? "")
        t.font = .systemFont(ofSize: 13)
        return t
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if let p = Page(rawValue: nav.selectedRow), p != page { show(p) }
    }

    func show(_ p: Page) {
        page = p
        if nav.selectedRow != p.rawValue {
            nav.selectRowIndexes(IndexSet(integer: p.rawValue), byExtendingSelection: false)
        }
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
    }

    // MARK: Building the forms

    private func target(_ f: @escaping @MainActor (Any?) -> Void) -> Action {
        let a = Action(f)
        actions.append(a)
        return a
    }

    private func head(_ s: String) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = .boldSystemFont(ofSize: 15)
        return t
    }

    private func note(_ s: String) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.textColor = .secondaryLabelColor
        t.preferredMaxLayoutWidth = 520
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
            head("Help and support"),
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

    override var isFlipped: Bool { true }

    private func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                      color: NSColor = .labelColor) {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: para,
        ]
        (s as NSString).draw(with: NSRect(x: x, y: y, width: max(w, 1), height: size * 1.5), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }

    private func card(_ r: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        let p = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        p.fill()
        NSColor.separatorColor.setStroke()
        p.stroke()
    }

    private func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ pct: Double, _ limit: Int) {
        NSColor.separatorColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: 8), xRadius: 4, yRadius: 4).fill()
        let l = Double(limit)
        let color: NSColor = pct >= l ? .systemRed : (pct >= l - 10 ? .systemOrange : .systemBlue)
        color.setFill()
        let f = w * CGFloat(min(max(pct, 0), 100) / 100)
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: f, height: 8), xRadius: 4, yRadius: 4).fill()
    }

    /// A line graph, oldest on the left. A nil max scales to the largest value.
    private func graph(_ r: NSRect, _ values: [Double], max top: Double?, _ color: NSColor) {
        NSColor.textBackgroundColor.setFill()
        r.fill()
        NSColor.separatorColor.setStroke()
        for i in 1..<4 {
            let y = r.minY + r.height * CGFloat(i) / 4
            let p = NSBezierPath()
            p.move(to: NSPoint(x: r.minX, y: y))
            p.line(to: NSPoint(x: r.maxX, y: y))
            p.lineWidth = 0.5
            p.stroke()
        }
        guard values.count >= 2 else { return }
        let m = Swift.max(top ?? (values.max() ?? 0), 1e-9)
        let p = NSBezierPath()
        for (i, v) in values.enumerated() {
            let x = r.minX + r.width * CGFloat(i) / CGFloat(values.count - 1)
            let y = r.maxY - 1 - (r.height - 2) * CGFloat(Swift.min(Swift.max(v / m, 0), 1))
            if i == 0 { p.move(to: NSPoint(x: x, y: y)) } else { p.line(to: NSPoint(x: x, y: y)) }
        }
        color.setStroke()
        p.lineWidth = 2
        p.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width
        text(page.title, 0, 0, w, size: 20, weight: .semibold)
        guard let s = data.snap else {
            text("Reading your Mac...", 0, 40, w, color: .secondaryLabelColor)
            return
        }
        let y0: CGFloat = 44
        let cpu = data.hist.map { $0.0 }, mem = data.hist.map { $0.1 }
        let down = data.hist.map { $0.2 }, up = data.hist.map { $0.3 }
        let h = bounds.height
        switch page {
        case .overview:
            let gap: CGFloat = 14
            let cw = (w - gap) / 2
            let ch = Swift.max((h - y0 - 30 - gap) / 2, 150)
            for i in 0..<4 {
                let r = NSRect(x: CGFloat(i % 2) * (cw + gap), y: y0 + CGFloat(i / 2) * (ch + gap), width: cw, height: ch)
                card(r)
                let ix = r.minX + 14, iw = cw - 28
                let g = NSRect(x: ix, y: r.minY + 84, width: iw, height: Swift.max(r.height - 98, 20))
                switch i {
                case 0:
                    text("CPU", ix, r.minY + 12, iw, color: .secondaryLabelColor)
                    text(Format.percent(s.cpuPercent), ix, r.minY + 30, iw, size: 28, weight: .semibold)
                    graph(g, cpu, max: 100, .systemBlue)
                case 1:
                    text("Memory", ix, r.minY + 12, iw, color: .secondaryLabelColor)
                    text(Format.percent(s.memPercent), ix, r.minY + 30, 100, size: 28, weight: .semibold)
                    text("\(Format.bytes(s.memFree)) free of \(Format.bytes(s.memTotal))", ix + 100, r.minY + 44, iw - 100, color: .secondaryLabelColor)
                    graph(g, mem, max: 100, .systemGreen)
                case 2:
                    text("Network", ix, r.minY + 12, iw, color: .secondaryLabelColor)
                    text("\u{2193} \(Format.mbps(s.netDownBps))   \u{2191} \(Format.mbps(s.netUpBps))", ix, r.minY + 36, iw, size: 18, weight: .semibold)
                    graph(g, down, max: nil, .systemBlue)
                default:
                    text("Disks", ix, r.minY + 12, iw, color: .secondaryLabelColor)
                    var y = r.minY + 38
                    for v in s.volumes where y + 30 < r.maxY {
                        text("\(v.label)   \(Format.percent(v.usedPercent)) used, \(Format.bytes(v.free)) free", ix, y, iw)
                        bar(ix, y + 22, iw, v.usedPercent, data.diskLimit)
                        y += 38
                    }
                    if s.volumes.isEmpty { text("No disks found.", ix, y, iw, color: .secondaryLabelColor) }
                }
            }
            text("\(data.modeText)   Graphs show the last \(data.hist.count) readings.", 0, y0 + 2 * (ch + gap), w, size: 11, color: .secondaryLabelColor)
        case .memory:
            text(Format.percent(s.memPercent), 0, y0, 120, size: 28, weight: .semibold)
            text("\(Format.bytes(s.memUsed)) in use, \(Format.bytes(s.memFree)) free, \(Format.bytes(s.memTotal)) in total", 130, y0 + 12, w - 130, color: .secondaryLabelColor)
            bar(0, y0 + 52, w, s.memPercent, data.memLimit)
            text("Alert above \(data.memLimit)%", 0, y0 + 66, w, size: 11, color: .secondaryLabelColor)
            graph(NSRect(x: 0, y: y0 + 96, width: w, height: Swift.max(h - y0 - 96, 40)), mem, max: 100, .systemGreen)
        case .cpu:
            text(Format.percent(s.cpuPercent), 0, y0, 120, size: 28, weight: .semibold)
            text("of all processor cores together", 130, y0 + 12, w - 130, color: .secondaryLabelColor)
            bar(0, y0 + 52, w, s.cpuPercent, data.cpuLimit)
            text("Alert above \(data.cpuLimit)% for 1 minute", 0, y0 + 66, w, size: 11, color: .secondaryLabelColor)
            graph(NSRect(x: 0, y: y0 + 96, width: w, height: Swift.max(h - y0 - 96, 40)), cpu, max: 100, .systemBlue)
        case .network:
            text("\u{2193} \(Format.mbps(s.netDownBps))  download", 0, y0, w, size: 18, weight: .semibold)
            text("\u{2191} \(Format.mbps(s.netUpBps))  upload", 0, y0 + 30, w, size: 18, weight: .semibold)
            let gh = Swift.max((h - y0 - 80) / 2 - 24, 40)
            let g1 = y0 + 80
            text("Download", 0, g1, w, size: 11, color: .secondaryLabelColor)
            graph(NSRect(x: 0, y: g1 + 18, width: w, height: gh), down, max: nil, .systemBlue)
            let g2 = g1 + 26 + gh
            text("Upload", 0, g2, w, size: 11, color: .secondaryLabelColor)
            graph(NSRect(x: 0, y: g2 + 18, width: w, height: gh), up, max: nil, .systemOrange)
        case .disks:
            var y = y0
            for v in s.volumes where y < h - 120 {
                text("\(v.label)   \(Format.percent(v.usedPercent)) used   \(Format.bytes(v.free)) free of \(Format.bytes(v.total))", 0, y, w)
                bar(0, y + 24, w, v.usedPercent, data.diskLimit)
                y += 46
            }
            if s.volumes.isEmpty {
                text("No disks found.", 0, y, w, color: .secondaryLabelColor)
                y += 30
            }
            text("Alert when a disk is above \(data.diskLimit)% full.", 0, y, w, size: 11, color: .secondaryLabelColor)
            text("Sudden growth alerts", 0, y + 34, w, size: 18, weight: .semibold)
            text(data.spikeText, 0, y + 64, w, color: .secondaryLabelColor)
            text("Change these in Settings.", 0, y + 88, w, size: 11, color: .secondaryLabelColor)
        default:
            break
        }
    }
}
