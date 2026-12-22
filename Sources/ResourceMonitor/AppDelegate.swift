// The Mac app. Everything runs on the main actor except the folder watcher,
// which has its own serial queue and only hands results back. So no state
// is shared between threads, and Swift's strict concurrency checks enforce it.

import AppKit
import Carbon
import MonitorCore
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, MainWindowHost {
    nonisolated static let showActivityNote = Notification.Name("com.mecres.ResourceMonitor.showActivity")
    static let repo = "https://github.com/developer-mecres/mecres-resource-monitor-mac"

    private var cfg = Settings()
    private var settingsDate: Date?
    private var toldSaveFailed = false
    private var needsConsent = false
    private let sampler = Sampler()
    private var alerts = AlertEngine()
    private var spikes = SpikeDetector()
    private let io = IoReader()
    private var last: Snapshot?
    /// Every volume found, turned-off ones included, for the Settings list.
    private(set) var allVolumes: [Volume] = []
    private let hoverCard = HoverCard()
    private let statusHover = HoverTracker()
    private let readoutHover = HoverTracker()
    private var pausedUntil: UInt64?
    private var entries: [Entry] = []
    private var nextID: UInt64 = 1
    private var statusItem: NSStatusItem!
    private let readout = ReadoutPanel()
    private var main: MainWindow?
    /// Recent readings for the graphs.
    private var hist: [HistPoint] = []
    /// GPU use and temperature: read only while turned on and on screen.
    private let gpuReader = GPUReader()
    private let tempReader = TempReader()
    private var gpuOK: Bool?
    private var tempOK: Bool?
    private static let historyLength = 120
    private var notifier: Notifier!
    private var watcher: FolderWatcher!
    private var hotKey: HotKey?
    private var timer: Timer?
    private var moveSave: Timer?
    private var appended = 0
    private let updater = Updater()
    /// Crash reports and usage data; sends only while maySendData allows.
    private let telemetry = TelemetrySender.fromBundle(dataDir: Store.dir)
    private var telemetryOn: Bool?
    private var selfUsage = SelfUsage()
    private var usageTimer: Timer?

    func applicationDidFinishLaunching(_ note: Notification) {
        CrashCapture.install(dataDir: Store.dir, app: telemetry.app) // Writes nothing until allowed.
        cfg = Store.loadSettings()
        let region = Locale.current.region?.identifier
        needsConsent = ConsentRules.needsConsent(region: region, timeZone: TimeZone.current.identifier)
        if needsConsent && cfg.consent == .unknown {
            let yes = askConsent()
            cfg.consent = yes ? .granted : .denied
            cfg.shareData = yes
        }
        var pickedAtFirstRun = false
        if !cfg.displayChosen {
            if let m = askDisplayMode(current: cfg.displayMode) {
                cfg.displayMode = m
                pickedAtFirstRun = true
            }
            cfg.displayChosen = true // Asked once; the menu and Display screen can change it.
        }
        // Opened as a login item at startup: stay in the menu bar. Opened by
        // the user: show the main window.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        let saved = Store.save(cfg)
        toldSaveFailed = !saved
        settingsDate = Store.settingsModified()
        syncLoginItem()
        updater.start(cfg)
        syncTelemetry()
        telemetry.track("app_opened", ["mode": .text(cfg.displayMode.rawValue)])
        telemetry.log("info", "app opened")
        if pickedAtFirstRun { telemetry.track("display_mode_chosen", ["mode": .text(cfg.displayMode.rawValue)]) }
        let hourly = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportSelfUsage() }
        }
        hourly.tolerance = 60
        RunLoop.main.add(hourly, forMode: .common)
        usageTimer = hourly

        entries = Store.loadActivity(now: nowSecs())
        nextID = ActivityLog.nextID(entries)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let menu = NSMenu()
        menu.delegate = self // Rebuilt each time it opens, so it's always current.
        statusItem.menu = menu

        notifier = Notifier { [weak self] id in self?.alertClicked(id) }
        watcher = FolderWatcher { [weak self] list in
            Task { @MainActor in
                for g in list { self?.spikes.record(g) }
            }
        }
        hotKey = HotKey { [weak self] in self?.toggleClickThrough() }
        readout.view.menuProvider = { [weak self] in self?.buildMenu() ?? NSMenu() }
        // Rest the pointer on the menu bar icon, widget or sidebar to see
        // the busiest processes.
        if let b = statusItem.button {
            statusHover.attach(to: b)
            statusHover.entered = { [weak self] in self?.hoverCard.hover(below: true) }
            statusHover.exited = { [weak self] in self?.hoverCard.hide() }
        }
        readoutHover.attach(to: readout.view)
        readoutHover.entered = { [weak self] in self?.hoverCard.hover(below: false) }
        readoutHover.exited = { [weak self] in self?.hoverCard.hide() }

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        nc.addObserver(self, selector: #selector(widgetMoved), name: NSWindow.didMoveNotification, object: readout.panel)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showActivityFromOtherCopy),
                                                            name: AppDelegate.showActivityNote, object: nil)
        if !saved {
            notifier.post(title: "Settings can't be saved", body: "The app's data folder can't be written. Changes last until you quit.", entryID: nil)
        }
        // Take a first reading now so the first numbers shown are real (CPU
        // and network need two readings), then the first tick in half a second.
        _ = sampler.sample()
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
                self?.startTimer()
            }
        }
        updateStatusItem()
        updateReadout()
        if !atLogin { openMain(.overview) }
    }

    /// Double-clicking the app in Finder while it runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMain(.overview)
        return false
    }

    func applicationWillTerminate(_ note: Notification) {
        watcher?.stop()
        telemetry.track("session_ended")
        telemetry.flush(timeout: 2) // Waits at most 2 seconds.
    }

    // MARK: Ticks

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: TimeInterval(max(cfg.refreshSecs, 1)), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.2 // Lets macOS batch wakeups, which saves battery.
        RunLoop.main.add(t, forMode: .common) // Keeps ticking while a menu is open.
        timer = t
    }

    private func tick() {
        reloadIfEdited()
        var s = sampler.sample()
        // Volumes the user turned off leave everything: screens, readouts,
        // alerts and growth tracking. New volumes start on.
        let listChanged = s.volumes.map(\.id) != allVolumes.map(\.id)
        allVolumes = s.volumes
        s.volumes.removeAll { !cfg.monitorsVolume($0.id) }
        watcher.watch(s.volumes.map(\.id))
        if listChanged { main?.sync() }
        readSensors(&s)
        var fired = alerts.evaluate(s, cfg)
        if cfg.storageSpike {
            // Write totals, to name the app that most likely caused a spike.
            // Skipped while spike alerts are off, so they cost nothing then.
            spikes.recordWrites(at: s.at, io.read(), cfg)
        }
        let spikeHits = spikes.check(s, cfg)
        let appLine = spikeHits.last?.1.appLine
        fired += spikeHits.map { $0.0 }
        // A disk that stays full alerts once a day, not at every login.
        fired.removeAll { ActivityLog.isRepeat(entries, $0) }
        if !fired.isEmpty {
            var lastID: UInt64?
            for a in fired {
                let e = Entry(id: nextID, alert: a)
                nextID += 1
                telemetry.track("alert_shown", ["kind": .text(a.kind.rawValue)])
                Store.append(e)
                appended += 1
                entries.insert(e, at: 0)
                lastID = e.id
            }
            if entries.count > ActivityLog.maxEntries { entries.removeLast(entries.count - ActivityLog.maxEntries) }
            // Keep the file near the limit too, without rewriting it often.
            if appended > ActivityLog.maxEntries / 4 && entries.count >= ActivityLog.maxEntries {
                Store.rewriteActivity(entries)
                appended = 0
            }
            if shouldNotify(cfg, now: s.at, pausedUntil: pausedUntil), let newest = fired.last {
                let more = fired.count - 1
                // The newest alert is a storage spike: say which app did it.
                let who = newest.kind == .storageSpike ? (appLine.map { "\($0) " } ?? "") : ""
                notifier.post(title: newest.title, body: more > 0 ? "\(who)And \(more) more. Click to see details." : "\(who)Click to see details.", entryID: lastID)
            }
            main?.activity.show(entries)
        }
        hist.append(HistPoint(cpu: s.cpuPercent, mem: s.memPercent, down: s.netDownBps, up: s.netUpBps, gpu: s.gpuPercent, temp: s.tempC))
        if hist.count > AppDelegate.historyLength { hist.removeFirst(hist.count - AppDelegate.historyLength) }
        last = s
        pushView()
        updateStatusItem()
        updateReadout()
        main?.tick() // The Memory and CPU lists, only while showing.
    }

    // MARK: GPU and temperature

    /// Whether a metric is on screen now: the main window is open (Overview
    /// and the GPU screen draw it), or the current readout shows it.
    private func onScreen(_ m: Metric) -> Bool {
        if main?.window.isVisible == true { return true }
        switch cfg.displayMode {
        case .widget: return cfg.widgetMetrics.contains(m)
        case .sidebar: return cfg.sidebarMetrics.contains(m)
        case .taskbar: return cfg.taskbarMetrics.contains(m)
        }
    }

    private func readSensors(_ s: inout Snapshot) {
        if cfg.showGPU, gpuAvailable, onScreen(.gpu) { s.gpuPercent = gpuReader.read() }
        let tray = cfg.trayShows == .temp && cfg.displayMode != .taskbar
        if cfg.showTemp, tempAvailable, onScreen(.temp) || tray { s.tempC = tempReader.read() }
    }

    private func nowSecs() -> UInt64 { UInt64(max(Date().timeIntervalSince1970, 0)) }

    /// Picks up hand edits to settings.json. A bad value only resets itself.
    private func reloadIfEdited() {
        let d = Store.settingsModified()
        guard let d, d != settingsDate else { return }
        settingsDate = d
        guard let u = Store.settingsURL, let data = try? Data(contentsOf: u) else { return }
        let new = Settings.fromJSON(data)
        if new != cfg {
            let old = cfg
            cfg = new
            apply(old)
        }
    }

    private func save() {
        let ok = Store.save(cfg)
        settingsDate = Store.settingsModified()
        if !ok && !toldSaveFailed {
            toldSaveFailed = true
            notifier.post(title: "Settings can't be saved", body: "The app's data folder can't be written. Changes last until you quit.", entryID: nil)
        }
    }

    private func apply(_ old: Settings) {
        if cfg.hiddenVolumes != old.hiddenVolumes {
            // A volume turned off leaves the readout now, not at the next reading.
            last?.volumes.removeAll { !cfg.monitorsVolume($0.id) }
            watcher.watch(last?.volumes.map(\.id) ?? [])
        }
        syncTelemetry()
        trackChanges(from: old)
        if cfg.refreshSecs != old.refreshSecs { startTimer() }
        if cfg.startWithOS != old.startWithOS { syncLoginItem() }
        if cfg.displayMode != old.displayMode { readout.close() }
        if cfg.autoUpdate != old.autoUpdate || cfg.beta != old.beta { updater.apply(cfg) }
        // A number just turned on shows now, not at the next reading.
        if var s = last, cfg.showGPU != old.showGPU || cfg.showTemp != old.showTemp || cfg.trayShows != old.trayShows
            || cfg.widgetMetrics != old.widgetMetrics || cfg.sidebarMetrics != old.sidebarMetrics
            || cfg.taskbarMetrics != old.taskbarMetrics || cfg.displayMode != old.displayMode {
            s.gpuPercent = nil
            s.tempC = nil
            readSensors(&s)
            last = s
        }
        updateStatusItem()
        updateReadout()
        main?.sync()
        pushView()
    }

    private func updateReadout() {
        readout.apply(cfg, lines: lines())
    }

    private func lines() -> [ReadoutLine] {
        guard let s = last else { return [ReadoutLine(text: "Reading...", level: 0)] }
        let metrics = cfg.visible(cfg.displayMode == .sidebar ? cfg.sidebarMetrics : cfg.widgetMetrics)
        // A heading with the Mecres icon, then a line between each part.
        var out = [ReadoutLine(text: "Resource Monitor", level: 0, kind: .heading)]
        for m in metrics {
            out.append(ReadoutLine(text: "", level: 0, kind: .separator))
            out += metricLines(m, s, compact: false)
        }
        if metrics.isEmpty { out.append(ReadoutLine(text: "Nothing picked. Pick under Display.", level: 0)) }
        return out
    }

    private func level(_ v: Double, _ limit: Int, _ on: Bool) -> Int {
        guard on else { return 0 }
        if v >= Double(limit) { return 2 }
        return v >= Double(limit) - 10 ? 1 : 0
    }

    private func metricLines(_ m: Metric, _ s: Snapshot, compact: Bool) -> [ReadoutLine] {
        let color = cfg.taskbarColorOnLimit || !compact
        if compact {
            // The menu bar readout: only the numbers, each with its short name.
            switch m {
            case .cpu: return [ReadoutLine(text: "CPU \(Format.percent(s.cpuPercent))", level: level(s.cpuPercent, cfg.cpuLimit, color))]
            case .ram: return [ReadoutLine(text: "RAM \(Format.percent(s.memPercent))", level: level(s.memPercent, cfg.memLimit, color))]
            case .net: return [ReadoutLine(text: "\u{2193}\(Format.mbps(s.netDownBps))", level: 0)]
            case .disk:
                guard let v = s.volumes.max(by: { $0.usedPercent < $1.usedPercent }) else { return [] }
                return [ReadoutLine(text: "Disk \(Format.percent(v.usedPercent))", level: level(v.usedPercent, cfg.diskLimit, color))]
            case .gpu:
                guard let g = s.gpuPercent else { return [] }
                return [ReadoutLine(text: "GPU \(Format.percent(g))", level: 0)]
            case .temp:
                guard let t = s.tempC else { return [] }
                return [ReadoutLine(text: Format.temp(t), level: 0)]
            }
        }
        // The widget and the sidebar: each number on its own row with the
        // value on the right, so nothing is cut off even 180 points wide.
        switch m {
        case .cpu:
            return [ReadoutLine(text: "CPU", right: Format.percent(s.cpuPercent), level: level(s.cpuPercent, cfg.cpuLimit, color), kind: .label)]
        case .ram:
            return [ReadoutLine(text: "Memory", right: Format.percent(s.memPercent), level: level(s.memPercent, cfg.memLimit, color), kind: .label),
                    ReadoutLine(text: "Free", right: Format.bytes(s.memFree), level: 0, kind: .sub)]
        case .net:
            return [ReadoutLine(text: "Network", level: 0, kind: .label),
                    ReadoutLine(text: "\u{2193} Down", right: Format.mbps(s.netDownBps), level: 0),
                    ReadoutLine(text: "\u{2191} Up", right: Format.mbps(s.netUpBps), level: 0)]
        case .disk:
            var out = [ReadoutLine(text: "Disks", level: 0, kind: .label)]
            if s.volumes.isEmpty { out.append(ReadoutLine(text: "None monitored", level: 0, kind: .sub)) }
            for v in s.volumes {
                out.append(ReadoutLine(text: v.label, right: "\(Format.percent(v.usedPercent)) used", level: level(v.usedPercent, cfg.diskLimit, color)))
                out.append(ReadoutLine(text: "Free", right: Format.bytes(v.free), level: 0, kind: .sub))
            }
            return out
        case .gpu:
            guard let g = s.gpuPercent else { return [] }
            return [ReadoutLine(text: "GPU", right: Format.percent(g), level: 0, kind: .label)]
        case .temp:
            guard let t = s.tempC else { return [] }
            return [ReadoutLine(text: "Temperature", right: Format.temp(t), level: 0, kind: .label)]
        }
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let s = last
        if cfg.displayMode == .taskbar, let s {
            // Menu bar readout: the one or two numbers the user picked.
            let parts = cfg.visible(cfg.taskbarMetrics).flatMap { metricLines($0, s, compact: true) }
            let title = NSMutableAttributedString()
            for (i, p) in parts.enumerated() {
                if i > 0 { title.append(NSAttributedString(string: "  ")) }
                var attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)]
                if p.level == 2 { attrs[.foregroundColor] = NSColor.systemRed }
                title.append(NSAttributedString(string: p.text, attributes: attrs))
            }
            button.image = parts.isEmpty ? symbol() : nil
            button.attributedTitle = title
        } else {
            var text = ""
            if let s {
                switch cfg.trayShows {
                case .cpu: text = Format.percent(s.cpuPercent)
                case .ram: text = Format.percent(s.memPercent)
                case .net: text = Format.mbps(s.netDownBps)
                case .temp: text = s.tempC.map(Format.temp) ?? ""
                case .iconOnly: text = ""
                }
            }
            button.image = symbol()
            button.imagePosition = text.isEmpty ? .imageOnly : .imageLeading
            button.attributedTitle = NSAttributedString(string: text.isEmpty ? "" : " \(text)")
        }
        if let s {
            var tip = "Mecres Resource Monitor\nCPU \(Format.percent(s.cpuPercent))  Memory \(Format.percent(s.memPercent))"
            if let p = pausedUntil, p > s.at { tip += "\nAlerts paused" }
            // The hover card replaces the plain tooltip; screen readers still get the numbers.
            button.toolTip = nil
            button.setAccessibilityValue(tip)
        }
    }

    /// The Mecres mark (the ring, the twelve segments and the hexagon from
    /// the logo) as a template image, so macOS draws it black or white to
    /// match light and dark menu bars. The full-colour icon would not read
    /// there.
    private func symbol() -> NSImage? {
        if let i = AppDelegate.mark { return i }
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY)
            let unit = r.width / 64 // The logo is drawn on 64 units.
            NSColor.black.set()
            let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 28 * unit, y: c.y - 28 * unit, width: 56 * unit, height: 56 * unit))
            ring.lineWidth = 4.5 * unit
            ring.stroke()
            for k in 0..<12 {
                let mid = CGFloat(k) * 30
                let seg = NSBezierPath()
                seg.appendArc(withCenter: c, radius: 22.5 * unit, startAngle: mid - 8, endAngle: mid + 8)
                seg.appendArc(withCenter: c, radius: 17 * unit, startAngle: mid + 8, endAngle: mid - 8, clockwise: true)
                seg.close()
                seg.fill()
            }
            let hex = NSBezierPath()
            for k in 0..<6 {
                let a = (CGFloat(k) * 60 + 90) * .pi / 180
                let p = NSPoint(x: c.x + 10.5 * unit * cos(a), y: c.y + 10.5 * unit * sin(a))
                if k == 0 { hex.move(to: p) } else { hex.line(to: p) }
            }
            hex.close()
            hex.fill()
            return true
        }
        i.isTemplate = true
        i.accessibilityDescription = "Mecres Resource Monitor"
        AppDelegate.mark = i
        return i
    }
    private static var mark: NSImage?

    // MARK: Activity

    func openMain(_ page: Page, select: UInt64? = nil) {
        if page == .activity { telemetry.track("activity_opened") }
        if main == nil { main = MainWindow(host: self) }
        guard let w = main else { return }
        w.sync()
        w.activity.show(entries, select: select)
        w.show(page)
        pushView()
        NSApp.activate(ignoringOtherApps: true)
        w.window.makeKeyAndOrderFront(nil)
    }

    private func pushView() {
        guard let w = main else { return }
        let c = cfg
        let mode: String
        switch c.displayMode {
        case .widget: mode = "Showing as: desktop widget."
        case .taskbar: mode = "Showing as: menu bar readout."
        case .sidebar: mode = "Showing as: floating sidebar."
        }
        let spike = c.storageSpike ? "On: alert when a folder grows by \(c.spikeGB) GB within \(Format.window(c.spikeWindowSecs))." : "Off."
        w.update(ViewData(snap: last, hist: hist, showGPU: c.showGPU && gpuAvailable, showTemp: c.showTemp && tempAvailable,
                          memLimit: c.memLimit, cpuLimit: c.cpuLimit, diskLimit: c.diskLimit,
                          modeText: "\(mode) Change it under Display.", spikeText: spike, refreshSecs: c.refreshSecs,
                          memOn: c.memAlert, cpuOn: c.cpuAlert, diskOn: c.diskAlert,
                          recent: entries.prefix(3).map { ($0.title, $0.at) }))
    }

    @objc private func showActivityFromOtherCopy() { openMain(.overview) }

    private func alertClicked(_ id: UInt64?) {
        if let id, let kind = entries.first(where: { $0.id == id })?.kind {
            telemetry.track("alert_clicked", ["kind": .text(kind.rawValue)])
        }
        openMain(.activity, select: id)
    }

    // MARK: Crash reports and usage data

    /// Turns sending on or off to match the settings. Runs at startup and
    /// after every change: the menu, the Settings switch and a hand edit
    /// of settings.json all go through apply().
    private func syncTelemetry() {
        let on = cfg.maySendData(needsConsent: needsConsent)
        CrashCapture.setEnabled(on && telemetry.keys.sentry != nil)
        guard on != telemetryOn else { return }
        telemetryOn = on
        telemetry.setEnabled(on)
    }

    private func trackChanges(from old: Settings) {
        if cfg.displayMode != old.displayMode {
            telemetry.track("display_mode_chosen", ["mode": .text(cfg.displayMode.rawValue)])
        }
        if cfg.refreshSecs != old.refreshSecs {
            telemetry.track("refresh_rate_set", ["refresh_secs": .num(Double(cfg.refreshSecs))])
        }
        let switches: [(AlertKind, Bool, Bool)] = [
            (.memory, old.memAlert, cfg.memAlert), (.cpu, old.cpuAlert, cfg.cpuAlert),
            (.storage, old.diskAlert, cfg.diskAlert), (.storageSpike, old.storageSpike, cfg.storageSpike),
            (.memorySpike, old.memSpike, cfg.memSpike), (.cpuSpike, old.cpuSpike, cfg.cpuSpike),
        ]
        for (kind, was, now) in switches where was != now {
            telemetry.track("alert_switch_changed", ["alert": .text(kind.rawValue), "enabled": .bool(now)])
        }
    }

    private func reportSelfUsage() {
        let u = selfUsage.sample()
        telemetry.track("self_usage", ["self_mem_mb": .num(u.memMB), "self_cpu_pct": .num(u.cpuPct)])
    }

    // MARK: MainWindowHost

    var settings: Settings { cfg }
    func screenViewed(_ page: Page) { telemetry.track("screen_viewed", ["screen": .text("\(page)")]) }
    func openLink(_ s: String) { open(s) }
    func openSettingsFile() { if let u = Store.settingsURL { NSWorkspace.shared.open(u) } }
    var versionText: String { "Version \(version) (\(cfg.beta ? "beta" : "stable"))" }
    var scanText: String {
        (Bundle.main.infoDictionary?["MRMSemgrepDate"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            .map { "Security scanned with Semgrep. This version was scanned on \($0) before release. No high-risk findings." }
            ?? "This copy was built on your own Mac, so it wasn't security scanned. Release builds are."
    }
    var feedbackURL: String { "\(AppDelegate.repo)/issues/new?labels=feedback" }
    func showFeedback() { FeedbackWindow.show() }
    func showSupport() { FeedbackWindow.show(.support) }
    var supportURL: String { "\(AppDelegate.repo)/issues/new?labels=support" }
    var repoURL: String { AppDelegate.repo }
    func showWelcome() {
        if let pick = askDisplayMode(current: cfg.displayMode) { change { $0.displayMode = pick; $0.displayChosen = true } }
    }
    func checkForUpdates() {
        if updater.canCheck { updater.checkNow() } else { open("\(AppDelegate.repo)/releases") }
    }
    var gpuAvailable: Bool {
        if let ok = gpuOK { return ok }
        let ok = gpuReader.read() != nil
        gpuOK = ok
        return ok
    }
    var tempAvailable: Bool {
        if let ok = tempOK { return ok }
        let ok = tempReader.read() != nil
        tempOK = ok
        return ok
    }
    /// Full Disk Access is on when a file only it opens can be opened.
    var hasFullDiskAccess: Bool {
        let tcc = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
        guard let h = FileHandle(forReadingAtPath: tcc) else { return false }
        try? h.close()
        return true
    }
    func openFullDiskAccess() {
        if let u = URL(string: Suggestions.fullDiskAccessURL) { NSWorkspace.shared.open(u) }
    }
    var updateNote: String {
        guard updater.isSetUp else {
            return "This copy can't update itself (it was built without the update signing key). Check for updates opens the releases page."
        }
        return "New versions come from GitHub Releases. Each one is checked against Mecres's signature before it's installed."
    }

    // MARK: System events

    @objc private func screensChanged() {
        updateReadout()
        readout.resetIfOffScreen(cfg, lines: lines())
    }

    @objc private func didWake() {
        sampler.reset() // Network and CPU rates start over: no average across the sleep.
        telemetry.networkMayBeBack() // Waiting sends try at the next check, not after the backoff.
    }

    @objc private func widgetMoved() {
        guard cfg.displayMode == .widget else { return }
        // Save once the drag settles, not on every pixel.
        moveSave?.invalidate()
        moveSave = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let o = self.readout.panel.frame.origin
                let p = Point(x: Double(o.x), y: Double(o.y))
                if self.cfg.widgetPos != p {
                    self.cfg.widgetPos = p
                    self.save()
                }
            }
        }
    }

    func toggleClickThrough() {
        guard cfg.displayMode == .widget else { return } // Only the widget has click-through.
        let old = cfg
        cfg.widgetClickThrough.toggle()
        save()
        apply(old)
        notifier.post(title: cfg.widgetClickThrough ? "Click-through is on" : "Click-through is off",
                      body: cfg.widgetClickThrough ? "Clicks go to the window under the widget. Press Control-Option-Command-M to turn it off."
                                                   : "You can drag the widget again.", entryID: nil)
    }

    private func syncLoginItem() {
        // Works only from the .app bundle; when run any other way it fails
        // quietly and the setting is simply kept for next time.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let svc = SMAppService.mainApp
        do {
            if cfg.startWithOS {
                if svc.status != .enabled { try svc.register() }
            } else if svc.status == .enabled {
                try svc.unregister()
            }
        } catch {
            NSLog("Open at login could not be changed: \(error.localizedDescription)")
        }
    }

    // MARK: Consent and About

    private func askConsent() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Share usage and diagnostic data?"
        a.informativeText = """
            This helps us fix crashes and see which features people use. It never sends file, folder or app names, \
            anything you type, or any personal or financial information.

            The app is open source, so anyone can check the code: \(AppDelegate.repo)

            You can change this later in the menu.
            """
        a.addButton(withTitle: "Share data") // First button: the default, picked by Return.
        a.addButton(withTitle: "Don't share")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Shown on first run, and from "Help me choose..." in the menu.
    private func askDisplayMode(current: DisplayMode) -> DisplayMode? {
        WelcomeWindow.ask(current: current)
    }

    private var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2026.12.19 (development build)"
    }

    private func open(_ s: String) {
        guard s.hasPrefix("https://"), let u = URL(string: s) else { return }
        NSWorkspace.shared.open(u)
    }

    // MARK: Menu

    func menuWillOpen(_ menu: NSMenu) { hoverCard.hide() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        notifier.refreshPermission() // The user may have changed it in System Settings.
        menu.removeAllItems()
        for item in buildMenu().items {
            item.menu?.removeItem(item)
            menu.addItem(item)
        }
    }

    private func item(_ title: String, _ on: Bool = false, enabled: Bool = true, _ action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let i = ClosureMenuItem(title: title, run: action)
        i.state = on ? .on : .off
        i.isEnabled = enabled
        return i
    }

    func change(_ f: (inout Settings) -> Void) {
        let old = cfg
        f(&cfg)
        cfg.sanitize()
        guard cfg != old else { return }
        save()
        apply(old)
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let m = NSMenu(title: title)
        m.autoenablesItems = false
        items.forEach { m.addItem($0) }
        i.submenu = m
        return i
    }

    func buildMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let c = cfg
        m.addItem(item("Open Mecres Resource Monitor") { [weak self] in self?.openMain(.overview) })
        m.addItem(item("Activity") { [weak self] in self?.openMain(.activity) })
        m.addItem(.separator())
        // The display choice sits at the top level, the first thing seen.
        let label = NSMenuItem(title: "Display", action: nil, keyEquivalent: "")
        label.isEnabled = false
        m.addItem(label)
        let modes: [(DisplayMode, String)] = [(.widget, "Desktop widget"), (.taskbar, "Menu bar readout"), (.sidebar, "Floating sidebar")]
        for (mode, name) in modes {
            m.addItem(item(name, c.displayMode == mode) { [weak self] in self?.change { $0.displayMode = mode; $0.displayChosen = true } })
        }
        m.addItem(item("Help me choose...") { [weak self] in
            guard let self else { return }
            if let pick = self.askDisplayMode(current: self.cfg.displayMode) { self.change { $0.displayMode = pick } }
        })
        m.addItem(.separator())
        var widget: [NSMenuItem] = [
            item("Always on top", c.widgetOnTop) { [weak self] in self?.change { $0.widgetOnTop.toggle() } },
            item("Click-through (Control-Option-Command-M)", c.widgetClickThrough) { [weak self] in self?.toggleClickThrough() },
        ]
        for o in [100, 85, 70, 50] {
            widget.append(item("Opacity \(o)%", c.widgetOpacity == o) { [weak self] in self?.change { $0.widgetOpacity = o } })
        }
        m.addItem(submenu("Widget", widget))
        var metrics: [(Metric, String)] = [(.cpu, "CPU"), (.ram, "Memory"), (.net, "Network"), (.disk, "Disk")]
        if c.showGPU && gpuAvailable { metrics.append((.gpu, "GPU")) }
        if c.showTemp && tempAvailable { metrics.append((.temp, "Temperature")) }
        m.addItem(submenu("Menu bar readout shows (pick two)", metrics.map { metric, name in
            item(name, c.taskbarMetrics.contains(metric), enabled: !Picks.isDisabled(c.taskbarMetrics, metric)) { [weak self] in
                self?.change { Picks.toggle(&$0.taskbarMetrics, metric) }
            }
        }))
        m.addItem(submenu("Sidebar", [
            item("Left edge", c.sidebarEdge == .left) { [weak self] in self?.change { $0.sidebarEdge = .left } },
            item("Right edge", c.sidebarEdge == .right) { [weak self] in self?.change { $0.sidebarEdge = .right } },
        ]))
        var shows: [(TrayShows, String)] = [(.cpu, "CPU"), (.ram, "Memory"), (.net, "Network")]
        if c.showTemp && tempAvailable { shows.append((.temp, "Temperature")) }
        shows.append((.iconOnly, "Icon only"))
        m.addItem(submenu("Menu bar icon shows", shows.map { t, name in
            item(name, c.trayShows == t) { [weak self] in self?.change { $0.trayShows = t } }
        }))
        m.addItem(submenu("Refresh", refreshChoices.map { r in
            item(r == 1 ? "Every second" : "Every \(r) seconds", c.refreshSecs == r) { [weak self] in self?.change { $0.refreshSecs = r } }
        }))
        let paused = pausedUntil.map { $0 > nowSecs() } ?? false
        var al: [NSMenuItem] = [
            item("Memory above \(c.memLimit)%", c.memAlert) { [weak self] in self?.change { $0.memAlert.toggle() } },
            item("CPU above \(c.cpuLimit)%", c.cpuAlert) { [weak self] in self?.change { $0.cpuAlert.toggle() } },
            item("Storage above \(c.diskLimit)%", c.diskAlert) { [weak self] in self?.change { $0.diskAlert.toggle() } },
            .separator(),
            item("Storage spike (\(c.spikeGB) GB in \(Format.window(c.spikeWindowSecs)))", c.storageSpike) { [weak self] in self?.change { $0.storageSpike.toggle() } },
            item("Memory spike", c.memSpike) { [weak self] in self?.change { $0.memSpike.toggle() } },
            item("CPU spike", c.cpuSpike) { [weak self] in self?.change { $0.cpuSpike.toggle() } },
            .separator(),
            item("Show alert notifications", c.notifications) { [weak self] in self?.change { $0.notifications.toggle() } },
        ]
        if paused {
            al.append(item("Resume alerts") { [weak self] in self?.pausedUntil = nil; self?.updateStatusItem() })
        } else {
            al.append(item("Pause alerts for 1 hour") { [weak self] in
                guard let self else { return }
                self.pausedUntil = self.nowSecs() + 3600
                self.updateStatusItem()
            })
        }
        if notifier.isOffInSystemSettings {
            al.append(item("Notifications are off in System Settings...") { [weak self] in
                self?.openSystemSettingsNotifications()
            })
        }
        m.addItem(submenu("Alerts", al))
        m.addItem(.separator())
        m.addItem(item("Open at login", c.startWithOS) { [weak self] in self?.change { $0.startWithOS.toggle() } })
        m.addItem(item("Share usage and diagnostic data", c.shareData) { [weak self] in
            guard let self else { return }
            let consentNeeded = self.needsConsent
            self.change {
                $0.shareData.toggle()
                if consentNeeded { $0.consent = $0.shareData ? .granted : .denied }
            }
        })
        m.addItem(item("Install updates automatically", c.autoUpdate) { [weak self] in self?.change { $0.autoUpdate.toggle() } })
        m.addItem(item("Get beta versions", c.beta) { [weak self] in self?.change { $0.beta.toggle() } })
        m.addItem(item("Open the settings file") {
            if let u = Store.settingsURL { NSWorkspace.shared.open(u) }
        })
        m.addItem(.separator())
        m.addItem(submenu("Help and support", [
            item("Contact support") { FeedbackWindow.show(.support) },
            item("Submit feedback") { FeedbackWindow.show() },
        ]))
        m.addItem(item("Check for updates") { [weak self] in self?.checkForUpdates() })
        m.addItem(item("View source code") { [weak self] in self?.open(AppDelegate.repo) })
        m.addItem(item("Settings...") { [weak self] in self?.openMain(.settings) })
        m.addItem(item("About") { [weak self] in self?.openMain(.about) })
        m.addItem(.separator())
        m.addItem(item("Quit") { NSApp.terminate(nil) })
        return m
    }

    private func openSystemSettingsNotifications() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
            NSWorkspace.shared.open(u)
        }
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
