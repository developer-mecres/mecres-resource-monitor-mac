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
    /// Recent storage spikes by alert, so later findings and further spikes
    /// go into the alert they belong to.
    private var episodes: [Episode] = []
    private static let maxEpisodes = 16
    /// A storage spike's notification, waiting a moment for its cause: the
    /// alert, how many others came with it and when to stop waiting.
    private var spikeNote: (entry: UInt64, more: Int, until: UInt64)?
    private var last: Snapshot?
    /// What each app used over the last week, for the Activity graphs.
    private var usage = UsageHistory()
    private var usageSaved: UInt64 = 0
    /// Saving it failed; said once per run.
    private var usageUnsaved = false
    /// Which app has which colour in those graphs.
    private var colors = LayerColors()
    /// It is written to disk this often, and when the app quits.
    private static let usageSaveSecs: UInt64 = 900
    /// Another program asks the app to quit.
    private var quitAsked: DispatchSourceSignal?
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
    /// Nil until it is first opened, and again a while after it was closed.
    private var main: MainWindow?
    private var dropMain: Timer?
    /// A closed window is kept this long, for someone who opens it again.
    private static let keepMainSecs: TimeInterval = 60
    /// What the menu bar item shows now.
    private var shownStatus: String?
    private var shownTip: String?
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
    /// The activity log on disk misses something (a full disk, say). It is
    /// written again each minute until that works.
    private var logUnsaved = false
    private let updater = Updater()
    /// Crash reports and usage data; sends only while maySendData allows.
    private var telemetry: TelemetrySender
    private let telemetryWork = Worker("report", limit: 120)
    private let watcherWork = Worker("folder watcher", limit: 60)
    private let codeWork = Worker("signature", limit: 120)
    private var telemetryOn: Bool?
    private var selfUsage = SelfUsage()
    private var usageTimer: Timer?
    private var supportTimer: Timer?

    override init() {
        telemetry = TelemetrySender.fromBundle(dataDir: Store.dir, pulse: telemetryWork.pulse)
        super.init()
    }

    /// Says how each background module starts again when it hangs, and
    /// starts looking after the main thread (docs/WATCHDOG.md).
    private func startGuards() {
        telemetryWork.replace = { [weak self] in
            guard let self else { return }
            self.telemetry.retire()
            self.telemetry = TelemetrySender.fromBundle(dataDir: Store.dir, pulse: self.telemetryWork.pulse)
            Report.use(self.telemetry)
            self.telemetry.setEnabled(self.telemetryOn ?? false)
            Report.log("error", "The report work was stuck and was started again")
        }
        watcherWork.replace = { [weak self] in
            guard let self else { return }
            self.watcher.retire()
            self.watcher = self.makeWatcher() // Gets its drives at the next reading.
        }
        CodeReader.shared.watched(by: codeWork.pulse)
        codeWork.replace = { [weak self] in
            if let self { CodeReader.shared.startAgain(self.codeWork.pulse) }
        }
        MainGuard.start()
    }

    private func makeWatcher() -> FolderWatcher {
        FolderWatcher(pulse: watcherWork.pulse) { [weak self] list in
            Task { @MainActor in
                for g in list { self?.spikes.record(g) }
            }
        }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        Report.use(telemetry)
        CrashCapture.install(dataDir: Store.dir, app: telemetry.app) // Writes nothing until allowed.
        installEditMenu()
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
        let quiet = atLogin || CommandLine.arguments.contains(MainGuard.quietFlag)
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

        quitWhenAsked()
        entries = Store.loadActivity(now: nowSecs())
        nextID = ActivityLog.nextID(entries)
        let (history, damaged) = Store.loadUsage(now: nowSecs())
        usage = history
        usageSaved = nowSecs()
        if damaged { telemetry.log("warn", "The usage history was damaged and starts again") }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let menu = NSMenu()
        menu.delegate = self // Rebuilt each time it opens, so it's always current.
        menu.autoenablesItems = false
        themeMenu(menu)
        statusItem.menu = menu

        notifier = Notifier { [weak self] id in self?.alertClicked(id) }
        watcher = makeWatcher()
        startGuards()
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
        readoutHover.entered = { [weak self] in self?.readoutHovered() }
        readoutHover.moved = { [weak self] in self?.readoutHovered() }
        hoverCard.fullAccess = { [weak self] in self?.hasFullDiskAccess ?? false }
        readoutHover.exited = { [weak self] in self?.hoverCard.hide() }

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        nc.addObserver(self, selector: #selector(widgetMoved), name: NSWindow.didMoveNotification, object: readout.panel)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showActivityFromOtherCopy),
                                                            name: AppDelegate.showActivityNote, object: nil)
        if !saved {
            notifier.post(title: L("Settings can't be saved"), body: L("The app's data folder can't be written. Changes last until you quit."), entryID: nil)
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
        if !quiet { openMain(.overview) }
        startSupport()
    }

    /// In sidebar mode the card follows the section under the pointer.
    private func readoutHovered() {
        var topic = HoverTopic.all
        if cfg.displayMode == .sidebar {
            let view = readout.view
            topic = view.topic(at: view.convert(readout.panel.mouseLocationOutsideOfEventStream, from: nil))
        }
        hoverCard.hover(below: false, topic: topic)
    }

    /// Support replies: asked for at launch and every 15 minutes, and only
    /// when a ticket is unfinished.
    private func startSupport() {
        SupportData.changed = { [weak self] in
            self?.main?.syncSupport()
            TicketsWindow.reload()
        }
        Outbox.shared.changed = { TicketsWindow.reload() }
        Outbox.shared.answered = { [weak self] item, outcome in self?.supportAnswered(item, outcome) }
        Outbox.shared.start()
        let t = Timer(timeInterval: 900, repeats: true) { _ in
            MainActor.assumeIsolated { SupportClient.refresh() }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        supportTimer = t
        SupportClient.refresh()
    }

    /// A support request that had waited was sent or refused. Its form is
    /// long gone, so a notification says so; what was typed is never in it.
    private func supportAnswered(_ item: OutboxItem, _ outcome: Outbox.Outcome) {
        guard item.kind == .support else { return }
        if case .sent(let code, let data) = outcome, case .created(let c) = Support.classifyCreate(status: code, data: data),
           let request = Support.request(fromBody: item.body) {
            SupportData.add(c, request)
            notifier.post(title: OutboxText.sentTitle, body: Support.sentText(c.number), entryID: nil)
        } else {
            notifier.post(title: OutboxText.refusedTitle, body: OutboxText.refusedBody, entryID: nil)
        }
    }

    /// A menu bar app shows no main menu, but macOS only runs Command-X, C,
    /// V, A and Z in text fields through an Edit menu's key equivalents.
    private func installEditMenu() {
        let edit = NSMenu(title: L("Edit"))
        edit.addItem(withTitle: L("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("Redo"), action: Selector(("redo:")), keyEquivalent: "Z") // Capital: with Shift.
        edit.addItem(.separator())
        edit.addItem(withTitle: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let main = NSMenu()
        // The first item is where macOS puts the app's own menu.
        for submenu in [NSMenu(), edit] {
            let i = NSMenuItem()
            i.submenu = submenu
            main.addItem(i)
        }
        NSApp.mainMenu = main
    }

    /// Double-clicking the app in Finder while it runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMain(.overview)
        return false
    }

    /// `kill` and some installers send SIGTERM, which ends an app at once and
    /// unsaved. This quits it the normal way instead. The handler does nothing
    /// itself; unlike "ignore", it isn't passed on to the tools the app runs.
    private func quitWhenAsked() {
        signal(SIGTERM) { _ in }
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        s.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        s.resume()
        quitAsked = s
    }

    func applicationWillTerminate(_ note: Notification) {
        watcher?.stop()
        saveUsage()
        if logUnsaved { rewriteLog() }
        FeedbackWindow.closeForQuit() // An unsent rating still goes.
        telemetry.track("session_ended")
        telemetry.flush(timeout: 2) // Waits at most 2 seconds.
    }

    // MARK: Ticks

    private func startTimer() {
        timer?.invalidate()
        let secs = TimeInterval(max(cfg.refreshSecs, 1))
        let t = Timer(timeInterval: secs, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = max(secs / 10, 0.2) // Lets macOS batch wakeups, which saves battery.
        RunLoop.main.add(t, forMode: .common) // Keeps ticking while a menu is open.
        timer = t
    }

    private func tick() {
        WorkGuard.shared.check()
        reloadIfEdited()
        var s = sampler.sample(watched: { cfg.monitorsVolume($0) })
        // Volumes the user turned off leave everything: screens, readouts,
        // alerts and growth tracking. New volumes start on.
        let listChanged = s.volumes.map(\.id) != allVolumes.map(\.id)
        allVolumes = s.volumes
        s.volumes.removeAll { !cfg.monitorsVolume($0.id) }
        // Spikes, folder watching and the graphs are for real disks only: a
        // cloud drive repeats what happens on the startup disk.
        var disks = s
        disks.volumes.removeAll { !sampler.onDisk($0.id) }
        watcher.watch(disks.volumes.map(\.id))
        if listChanged { main?.sync() }
        readSensors(&s)
        var fired = alerts.evaluate(s, cfg)
        // Every process's totals: on each tick while spike alerts are on (to
        // name the app that most likely caused one), else every ten seconds.
        usage.cpu(s.cpuPercent)
        usage.net(down: s.netDownBps, up: s.netUpBps)
        let due = usage.due(s.at)
        let pids = ProcReader.pids() // Asked once per reading, for both.
        ProcReader.noteStarters(windows: due, pids)
        let samples = cfg.storageSpike || due ? io.read(pids) : []
        let swap = IoReader.swapBytes()
        if cfg.storageSpike {
            spikes.recordWrites(at: s.at, samples, cfg)
            spikes.recordSwap(at: s.at, ["/": swap], cfg)
        }
        let newMinute = due && recordUsage(disks, samples, swap: swap)
        var infos: [SpikeInfo] = []
        for (alert, info) in spikes.check(disks, cfg) {
            // It goes on from an alert already in the list: no new one.
            if info.continues, spikeGoesOn(info, now: s.at) { continue }
            fired.append(alert)
            infos.append(info)
        }
        // A disk that stays full alerts once a day, not at every login.
        fired.removeAll { ActivityLog.isRepeat(entries, $0) }
        if !fired.isEmpty {
            var lastID: UInt64?
            var why: String?
            for a in fired {
                var e = Entry(id: nextID, alert: a)
                why = nil
                // Memory and CPU alerts name the app behind them.
                let memory = a.kind.filter == ChartMetric.memory.filter
                if memory || a.kind.filter == ChartMetric.cpu.filter, let c = usage.cause(memory: memory, cores: AppDelegate.cores) {
                    e.details.insert(c, at: 0)
                    why = L("{0}: {1}.", AlertText.label(c.label), AlertText.value(c.value))
                }
                nextID += 1
                if a.kind == .storageSpike, let i = infos.firstIndex(where: { $0.label == a.drive }) {
                    episodes.append(Episode(entry: e.id, infos.remove(at: i)))
                    if episodes.count > AppDelegate.maxEpisodes { episodes.removeFirst() }
                }
                telemetry.track("alert_shown", ["kind": .text(a.kind.rawValue)])
                entries.insert(e, at: 0)
                // After a failed write the file may end in half a line.
                if logUnsaved || !Store.append(e) { logUnsaved = true } else { appended += 1 }
                lastID = e.id
            }
            if entries.count > ActivityLog.maxEntries { entries.removeLast(entries.count - ActivityLog.maxEntries) }
            // Keep the file near the limit too, without rewriting it often.
            if appended > ActivityLog.maxEntries / 4 && entries.count >= ActivityLog.maxEntries {
                rewriteLog()
            }
            if shouldNotify(cfg, now: s.at, pausedUntil: pausedUntil), let newest = fired.last {
                let more = fired.count - 1
                if newest.kind == .storageSpike, let id = lastID {
                    noteSpike(id, more: more, now: s.at) // Its cause is known within seconds.
                } else {
                    notifier.post(title: AlertText.title(newest.kind, newest.title), body: AppDelegate.noteText(why, more: more), entryID: lastID)
                }
            }
            main?.activity.show(entries)
        }
        settleSpikes()
        if newMinute, logUnsaved { rewriteLog() }
        if newMinute, let w = main, w.window.isVisible { w.activity.refreshGraph() }
        if let n = spikeNote, s.at >= n.until { showSpikeNote(n.entry) }
        hist.append(HistPoint(cpu: s.cpuPercent, mem: s.memPercent, down: s.netDownBps, gpu: s.gpuPercent, temp: s.tempC))
        if hist.count > AppDelegate.historyLength { hist.removeFirst(hist.count - AppDelegate.historyLength) }
        last = s
        // A closed window gets the numbers when it opens (openMain).
        if let w = main?.window, w.isVisible || w.isMiniaturized { pushView() }
        updateStatusItem()
        updateReadout()
        main?.tick() // The Memory and CPU lists, only while showing.
        DiskPreloader.shared.tick(cpu: s.cpuPercent, volumes: s.volumes) { hasFullDiskAccess }
    }

    // MARK: What each app used

    private static var cores: Int { ProcessInfo.processInfo.activeProcessorCount }

    /// Adds what each app used to the history. True when the graphs have
    /// something new to show.
    private func recordUsage(_ s: Snapshot, _ samples: [IoSample], swap: UInt64) -> Bool {
        let drives = s.volumes.map { DriveNow(id: $0.id, free: $0.free, swap: $0.id == "/" ? swap : 0) }
        let procs = samples.map {
            UsageReading(pid: $0.pid, start: $0.start, name: $0.name, cpuSecs: $0.cpuSecs, mem: $0.memory, written: $0.written)
        }
        usage.netApps(NetReader.shared.takeMoved())
        let new = usage.record(at: s.at, memUsed: s.memUsed, cores: AppDelegate.cores, drives: drives, procs: procs)
        // A clock set back counts too, or it would wait until that time.
        if s.at < usageSaved || s.at - usageSaved >= AppDelegate.usageSaveSecs {
            usageSaved = s.at
            saveUsage()
        }
        return new
    }

    private func saveUsage() {
        guard !Store.save(&usage), !usageUnsaved else { return }
        usageUnsaved = true
        telemetry.log("warn", "The usage history can't be saved")
    }

    /// The Activity graph for a tab and range. `label` is the picked drive's
    /// name; nil shows the drive that lost the most space.
    private func activityGraph(_ metric: ChartMetric, _ range: ChartRange, _ label: String?) -> ActivityGraph {
        let now = nowSecs()
        let id: String
        if let label {
            id = allVolumes.first { $0.label == label }?.id ?? ""
        } else {
            id = UsageChart.busiestDrive(usage, range, now: now) ?? "/"
        }
        let name = allVolumes.first { $0.id == id }?.label ?? label ?? id
        var c = UsageChart.make(usage, colors: &colors, metric, range, drive: id, label: name, now: now)
        c?.mark(ActivityLog.filter(entries, metric.filter, drive: name))
        return ActivityGraph(chart: c, memTotal: last?.memTotal ?? 0, cpuLimit: cfg.cpuAlert ? cfg.cpuLimit : nil)
    }

    // MARK: Storage spikes

    /// The text under a notification's title.
    private static func noteText(_ why: String?, more: Int) -> String {
        let why = why.map { "\($0) " } ?? ""
        // English always says "And 1 more"; other languages get their plural forms.
        return why + (more > 0 ? LN("And {0} more. Click to see details.", "And {0} more. Click to see details.", more)
                               : L("Click to see details."))
    }

    /// Adds a spike to the alert it goes on from. False when that alert is
    /// gone from the list.
    private func spikeGoesOn(_ info: SpikeInfo, now: UInt64) -> Bool {
        guard let i = episodes.lastIndex(where: { $0.volume == info.volume }) else { return false }
        let id = episodes[i].entry
        guard entries.contains(where: { $0.id == id }) else { return false }
        let again = episodes[i].add(info)
        saveEpisode(i)
        if again, shouldNotify(cfg, now: now, pausedUntil: pausedUntil) { noteSpike(id, more: 0, now: now) }
        return true
    }

    /// Writes what is known now into the alert's entry.
    private func saveEpisode(_ i: Int) {
        let text = episodes[i].text()
        let id = episodes[i].entry
        guard let e = entries.firstIndex(where: { $0.id == id }),
              entries[e].title != text.title || entries[e].details != text.details else { return }
        entries[e].title = text.title
        entries[e].details = text.details
        entriesChanged()
    }

    private func rewriteLog() {
        logUnsaved = !Store.rewriteActivity(entries)
        appended = 0
    }

    private func entriesChanged() {
        rewriteLog()
        main?.activity.show(entries)
    }

    /// Storage spikes whose late evidence is in: correct their alerts.
    private func settleSpikes() {
        for info in spikes.takeSettled() {
            guard let i = episodes.firstIndex(where: { $0.has(info.id) }) else { continue }
            let id = episodes[i].entry
            if info.ignored, episodes[i].remove(info.id) {
                episodes.remove(at: i)
                entries.removeAll { $0.id == id }
                if spikeNote?.entry == id { spikeNote = nil }
                entriesChanged()
                continue
            }
            if !info.ignored { episodes[i].settle(info) }
            saveEpisode(i)
            showSpikeNote(id)
        }
    }

    /// Notifies about a storage spike once its cause is known, or after
    /// waiting long enough. One already waiting for another alert goes first.
    private func noteSpike(_ id: UInt64, more: Int, now: UInt64) {
        if let n = spikeNote {
            if n.entry == id { return }
            showSpikeNote(n.entry)
        }
        spikeNote = (entry: id, more: more, until: now + WriterLimits.settleSecs * 2)
    }

    /// Shows the notification waiting for this alert, if there is one.
    private func showSpikeNote(_ id: UInt64) {
        guard let n = spikeNote, n.entry == id else { return }
        spikeNote = nil
        guard let e = entries.first(where: { $0.id == id }) else { return }
        let why = episodes.first { $0.entry == id }?.line
        notifier.post(title: AlertText.title(e.kind, e.title), body: AppDelegate.noteText(why, more: n.more), entryID: id)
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
        // Half saved, or a typing mistake: what is in use stays.
        guard let new = Settings.parse(data) else { return Report.failed("An edited settings file couldn't be read") }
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
            notifier.post(title: L("Settings can't be saved"), body: L("The app's data folder can't be written. Changes last until you quit."), entryID: nil)
        }
    }

    private func apply(_ old: Settings) {
        if cfg.hiddenVolumes != old.hiddenVolumes {
            // A volume turned off leaves the readout now, not at the next reading.
            last?.volumes.removeAll { !cfg.monitorsVolume($0.id) }
            watcher.watch((last?.volumes ?? []).map(\.id).filter { sampler.onDisk($0) })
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
        guard cfg.displayMode != .taskbar else { return readout.close() }
        readout.apply(cfg, lines: lines())
    }

    private func lines() -> [ReadoutLine] {
        guard let s = last else { return [ReadoutLine(text: L("Reading..."), level: 0), ReadoutLine(text: "", level: 0, kind: .brand)] }
        let metrics = cfg.visible(cfg.displayMode == .sidebar ? cfg.sidebarMetrics : cfg.widgetMetrics)
        // A line between each part, and the Mecres bar at the bottom.
        var out: [ReadoutLine] = []
        for m in metrics {
            if !out.isEmpty { out.append(ReadoutLine(text: "", level: 0, kind: .separator)) }
            let topic: HoverTopic
            switch m {
            case .cpu: topic = .cpu
            case .ram: topic = .memory
            case .net: topic = .network
            case .disk: topic = .storage
            case .gpu, .temp: topic = .all
            }
            out += metricLines(m, s, compact: false).map { line in
                var l = line
                l.topic = topic
                return l
            }
        }
        if metrics.isEmpty { out.append(ReadoutLine(text: L("Nothing picked. Pick under Display."), level: 0)) }
        out.append(ReadoutLine(text: "", level: 0, kind: .brand))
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
            case .cpu: return [ReadoutLine(text: L("CPU {0}", Format.percent(s.cpuPercent)), level: level(s.cpuPercent, cfg.cpuLimit, color))]
            case .ram: return [ReadoutLine(text: L("RAM {0}", Format.percent(s.memPercent)), level: level(s.memPercent, cfg.memLimit, color))]
            case .net: return [ReadoutLine(text: "\u{2193}\(Format.mbps(s.netDownBps))", level: 0)]
            case .disk:
                guard let v = s.volumes.max(by: { $0.usedPercent < $1.usedPercent }) else { return [] }
                return [ReadoutLine(text: L("Disk {0}", Format.percent(v.usedPercent)), level: level(v.usedPercent, cfg.diskLimit, color))]
            case .gpu:
                guard let g = s.gpuPercent else { return [] }
                return [ReadoutLine(text: L("GPU {0}", Format.percent(g)), level: 0)]
            case .temp:
                guard let t = s.tempC else { return [] }
                return [ReadoutLine(text: Format.temp(t), level: 0)]
            }
        }
        // The widget and the sidebar: each number on its own row with the
        // value on the right, so nothing is cut off even 180 points wide.
        switch m {
        case .cpu:
            return [ReadoutLine(text: L("CPU"), right: Format.percent(s.cpuPercent), level: level(s.cpuPercent, cfg.cpuLimit, color), kind: .label)]
        case .ram:
            return [ReadoutLine(text: L("Memory"), right: Format.percent(s.memPercent), level: level(s.memPercent, cfg.memLimit, color), kind: .label),
                    ReadoutLine(text: LC("memory\u{4}Free"), right: Format.bytes(s.memFree), level: 0, kind: .sub)]
        case .net:
            return [ReadoutLine(text: L("Network"), level: 0, kind: .label),
                    ReadoutLine(text: L("\u{2193} Down"), right: Format.mbps(s.netDownBps), level: 0),
                    ReadoutLine(text: L("\u{2191} Up"), right: Format.mbps(s.netUpBps), level: 0)]
        case .disk:
            var out = [ReadoutLine(text: L("Disks"), level: 0, kind: .label)]
            if s.volumes.isEmpty { out.append(ReadoutLine(text: L("None monitored"), level: 0, kind: .sub)) }
            for v in s.volumes {
                out.append(ReadoutLine(text: v.label, right: L("{0} used", Format.percent(v.usedPercent)), level: level(v.usedPercent, cfg.diskLimit, color)))
                out.append(ReadoutLine(text: LC("free space\u{4}Free"), right: Format.bytes(v.free), level: 0, kind: .sub))
            }
            return out
        case .gpu:
            guard let g = s.gpuPercent else { return [] }
            return [ReadoutLine(text: L("GPU"), right: Format.percent(g), level: 0, kind: .label)]
        case .temp:
            guard let t = s.tempC else { return [] }
            return [ReadoutLine(text: L("Temperature"), right: Format.temp(t), level: 0, kind: .label)]
        }
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let s = last
        if cfg.displayMode == .taskbar, let s {
            // Menu bar readout: the one or two numbers the user picked.
            let parts = cfg.visible(cfg.taskbarMetrics).flatMap { metricLines($0, s, compact: true) }
            // macOS lays the whole menu bar out again for a new title.
            let shows = "bar " + parts.map { "\($0.level) \($0.text)" }.joined(separator: "\n")
            guard shows != shownStatus else { return updateTip(button) }
            shownStatus = shows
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
            let shows = "icon " + text
            guard shows != shownStatus else { return updateTip(button) }
            shownStatus = shows
            button.image = symbol()
            button.imagePosition = text.isEmpty ? .imageOnly : .imageLeading
            button.attributedTitle = NSAttributedString(string: text.isEmpty ? "" : " \(text)")
        }
        updateTip(button)
    }

    /// The hover card replaces the plain tooltip; screen readers still get
    /// the numbers.
    private func updateTip(_ button: NSStatusBarButton) {
        guard let s = last else { return }
        var tip = "Mecres Resource Monitor\n" + L("CPU {0}  Memory {1}", Format.percent(s.cpuPercent), Format.percent(s.memPercent))
        if let p = pausedUntil, p > s.at { tip += "\n" + L("Alerts paused") }
        guard tip != shownTip else { return }
        shownTip = tip
        button.toolTip = nil
        button.setAccessibilityValue(tip)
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
        if main == nil {
            let w = MainWindow(host: self)
            w.activity.graph = { [weak self] m, r, d in self?.activityGraph(m, r, d) ?? ActivityGraph() }
            w.activity.tabViewed = { [weak self] m in
                self?.telemetry.track("screen_viewed", ["screen": .text("activity_\(m)")])
            }
            w.closed = { [weak self] in self?.mainClosed() }
            main = w
        }
        guard let w = main else { return }
        w.sync()
        w.activity.show(entries, select: select)
        w.show(page)
        pushView()
        NSApp.activate(ignoringOtherApps: true)
        w.window.makeKeyAndOrderFront(nil)
    }

    /// The window with all its lists is most of the memory the app uses. A
    /// minute after it was closed it goes; opening it makes a new one.
    private func mainClosed() {
        dropMain?.invalidate()
        let t = Timer(timeInterval: AppDelegate.keepMainSecs, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let w = self.main?.window, !w.isVisible, !w.isMiniaturized else { return }
                self.main = nil
            }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        dropMain = t
    }

    private func pushView() {
        guard let w = main else { return }
        let c = cfg
        let mode: String
        switch c.displayMode {
        case .widget: mode = L("Showing as: desktop widget.")
        case .taskbar: mode = L("Showing as: menu bar readout.")
        case .sidebar: mode = L("Showing as: floating sidebar.")
        }
        let spike = c.storageSpike
            ? L("On: alert when a folder grows by {0} GB within {1}.", LNumG(c.spikeGB), Format.window(c.spikeWindowSecs))
            : L("Off.")
        w.update(ViewData(snap: last, hist: hist, showGPU: c.showGPU && gpuAvailable, showTemp: c.showTemp && tempAvailable,
                          memLimit: c.memLimit, cpuLimit: c.cpuLimit, diskLimit: c.diskLimit,
                          modeText: mode + " " + L("Change it under Display."), spikeText: spike, refreshSecs: c.refreshSecs,
                          memOn: c.memAlert, cpuOn: c.cpuAlert, diskOn: c.diskAlert,
                          recent: entries.prefix(3).map { (AlertText.title($0.kind, $0.title), $0.at) }))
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
    func screenViewed(_ page: Page) {
        telemetry.track("screen_viewed", ["screen": .text("\(page)")])
        if page == .help { SupportClient.refresh() }
    }
    func openLink(_ s: String) { open(s) }
    func openSettingsFile() { if let u = Store.settingsURL { NSWorkspace.shared.open(u) } }
    var versionText: String { cfg.beta ? L("Version {0} (beta)", version) : L("Version {0} (stable)", version) }
    var scanText: String {
        (Bundle.main.infoDictionary?["MRMSemgrepDate"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            .map { L("Security scanned with Semgrep. This version was scanned on {0} before release. No high-risk findings.",
                     AppDelegate.localDate($0)) }
            ?? L("This copy was built on your own Mac, so it wasn't security scanned. Release builds are.")
    }

    /// The scan date the release build writes ("19 Dec 2026"), in the
    /// user's language; as written for English or when it doesn't parse.
    static func localDate(_ s: String) -> String {
        let tag = L10n.shared.language.tag
        guard tag != "en" else { return s }
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "d MMM yyyy"
        guard let d = parse.date(from: s) else { return s }
        let out = DateFormatter()
        out.locale = Locale(identifier: tag)
        out.dateStyle = .long
        out.timeStyle = .none
        return out.string(from: d)
    }
    var feedbackURL: String { "\(AppDelegate.repo)/issues/new?labels=feedback" }
    func showFeedback() { FeedbackWindow.show() }
    func showSupport() { SupportWindow.show() }
    func showTickets() { TicketsWindow.show() }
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
            return L("This copy can't update itself (it was built without the update signing key). Check for updates opens the releases page.")
        }
        return L("New versions come from GitHub Releases. Each one is checked against Mecres's signature before it's installed.")
    }

    // MARK: System events

    @objc private func screensChanged() {
        updateReadout()
        readout.resetIfOffScreen(cfg, lines: lines())
    }

    @objc private func didWake() {
        sampler.reset() // Network and CPU rates start over: no average across the sleep.
        Outbox.shared.networkBack()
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
        notifier.post(title: cfg.widgetClickThrough ? L("Click-through is on") : L("Click-through is off"),
                      body: cfg.widgetClickThrough ? L("Clicks go to the window under the widget. Press Control-Option-Command-M to turn it off.")
                                                   : L("You can drag the widget again."), entryID: nil)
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
            Report.failed("Open at login couldn't be changed", error)
        }
    }

    // MARK: Consent and About

    private func askConsent() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = L("Share usage and diagnostic data?")
        a.informativeText = L("This helps us fix crashes and see which features people use. It never sends file, folder or app names, anything you type, or any personal or financial information.\n\nThe app is open source, so anyone can check the code: {0}\n\nYou can change this later in the menu.", AppDelegate.repo)
        a.addButton(withTitle: L("Share data")) // First button: the default, picked by Return.
        a.addButton(withTitle: L("Don't share"))
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Shown on first run, and from "Help me choose..." in the menu.
    private func askDisplayMode(current: DisplayMode) -> DisplayMode? {
        WelcomeWindow.ask(current: current)
    }

    private var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? L("{0} (development build)", "2026.12.19")
    }

    private func open(_ s: String) {
        guard s.hasPrefix("https://"), let u = URL(string: s) else { return }
        NSWorkspace.shared.open(u)
    }

    // MARK: Menu

    func menuWillOpen(_ menu: NSMenu) { hoverCard.hide() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for item in buildMenu().items {
            item.menu?.removeItem(item)
            menu.addItem(item)
        }
    }

    func change(_ f: (inout Settings) -> Void) {
        let old = cfg
        f(&cfg)
        cfg.sanitize()
        guard cfg != old else { return }
        save()
        apply(old)
    }

    /// The right-click menu of the widget and sidebar, and the menu bar
    /// item's menu. Everything else is in the main window.
    func buildMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        themeMenu(m)
        let unread = SupportData.load().unreadCount
        m.addItem(themed(L("Open Mecres Resource Monitor"), "gauge") { [weak self] in self?.openMain(.overview) })
        m.addItem(themed(unread > 0 ? L("Help and support ({0})", unread) : L("Help and support"), "lifepreserver") { [weak self] in
            self?.openMain(.help)
        })
        m.addItem(themed(L("About"), "info.circle") { [weak self] in self?.openMain(.about) })
        m.addItem(.separator())
        m.addItem(themed(L("Exit"), "power") { NSApp.terminate(nil) })
        return m
    }

    /// The app's light theme, also when macOS is in dark mode.
    private func themeMenu(_ m: NSMenu) {
        if #available(macOS 14.0, *) { m.appearance = NSAppearance(named: .aqua) }
    }

    private func themed(_ title: String, _ symbol: String, _ action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let i = ClosureMenuItem(title: title, run: action)
        i.view = ThemedMenuRow(title: title, symbol: symbol)
        return i
    }

    // MARK: Alerts, from the Settings screen

    var alertsPaused: Bool { pausedUntil.map { $0 > nowSecs() } ?? false }
    func toggleAlertPause() {
        pausedUntil = alertsPaused ? nil : nowSecs() + 3600
        updateStatusItem()
        main?.sync()
    }
    var notificationsBlocked: Bool {
        notifier.refreshPermission() // The user may have changed it in System Settings.
        return notifier.isOffInSystemSettings
    }

    func openSystemSettingsNotifications() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
            NSWorkspace.shared.open(u)
        }
    }
}
