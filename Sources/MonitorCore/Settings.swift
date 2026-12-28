// Every user setting, with the owner's defaults. Stored as JSON. Reading is
// tolerant: each field is read on its own, so one bad or unknown value
// (a hand edit, or a file from a newer version) only resets that field.

import Foundation

public enum DisplayMode: String, Codable, Sendable, CaseIterable { case widget, taskbar, sidebar }
/// GPU and temperature are offered only while their Settings switch is on.
public enum Metric: String, Codable, Sendable, CaseIterable { case cpu, ram, net, disk, gpu, temp }
public enum Edge: String, Codable, Sendable { case left, right }
public enum TrayShows: String, Codable, Sendable { case cpu, ram, net, temp, iconOnly = "icon_only" }
public enum Consent: String, Codable, Sendable { case unknown, granted, denied }

public let refreshChoices = [1, 3, 5, 10]
public let spikeWindows = [30, 60, 300]
/// 2: network off by default in the widget and sidebar, Mecres icon in the
/// menu bar (owner, 20 Dec).
/// 3: GPU, temperature, CPU list, kill warning and memory graph settings
/// (owner, 21 Dec). Every new field has a default, so nothing to move.
public let settingsSchemaVersion = 3

public struct Point: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public struct Settings: Codable, Equatable, Sendable {
    public var schemaVersion = settingsSchemaVersion
    public var refreshSecs = 3
    public var startWithOS = true
    public var trayShows = TrayShows.iconOnly

    public var displayMode = DisplayMode.widget
    /// False until the user has been asked how to show the numbers.
    public var displayChosen = false
    public var widgetOnTop = true
    public var widgetOpacity = 85
    public var widgetClickThrough = false
    public var widgetPos: Point?
    public var widgetMetrics: [Metric] = [.cpu, .ram, .disk]
    public var taskbarMetrics: [Metric] = [.cpu, .ram]
    public var taskbarColorOnLimit = true
    public var sidebarEdge = Edge.right
    public var sidebarWidth = 240
    public var sidebarMonitor = 0
    public var sidebarMetrics: [Metric] = [.cpu, .ram, .disk]

    /// Drives the user turned off. Every other drive is monitored, so a new
    /// drive starts on.
    public var hiddenVolumes: [String] = []

    public var notifications = true
    public var memAlert = true
    public var memLimit = 80
    public var cpuAlert = true
    public var cpuLimit = 90
    public var diskAlert = true
    public var diskLimit = 90
    public var storageSpike = true
    public var spikeGB = 1.0
    public var spikeWindowSecs = 30
    public var memSpike = false
    public var cpuSpike = false
    public var ignoredFolders: [String] = []
    public var adminMode = false

    public var shareData = true
    public var consent = Consent.unknown

    public var autoUpdate = true
    public var beta = false

    /// GPU screen, Overview card and readout choice. Off until ticked.
    public var showGPU = false
    /// Temperature on Overview and in the readouts. Off until ticked.
    public var showTemp = false
    /// CPU screen: list every process, not only those above 1%.
    public var cpuShowAll = false
    /// Ask before ending a process ("Don't show this again" turns it off).
    public var killWarning = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", refreshSecs = "refresh_secs", startWithOS = "start_with_os"
        case trayShows = "tray_shows", displayMode = "display_mode", displayChosen = "display_chosen", widgetOnTop = "widget_on_top"
        case widgetOpacity = "widget_opacity", widgetClickThrough = "widget_click_through", widgetPos = "widget_pos"
        case widgetMetrics = "widget_metrics", taskbarMetrics = "taskbar_metrics"
        case taskbarColorOnLimit = "taskbar_color_on_limit", sidebarEdge = "sidebar_edge"
        case sidebarWidth = "sidebar_width", sidebarMonitor = "sidebar_monitor", sidebarMetrics = "sidebar_metrics"
        case hiddenVolumes = "hidden_volumes"
        case notifications, memAlert = "mem_alert", memLimit = "mem_limit", cpuAlert = "cpu_alert"
        case cpuLimit = "cpu_limit", diskAlert = "disk_alert", diskLimit = "disk_limit"
        case storageSpike = "storage_spike", spikeGB = "spike_gb", spikeWindowSecs = "spike_window_secs"
        case memSpike = "mem_spike", cpuSpike = "cpu_spike", ignoredFolders = "ignored_folders"
        case adminMode = "admin_mode", shareData = "share_data", consent, autoUpdate = "auto_update", beta
        case showGPU = "show_gpu", showTemp = "show_temp", cpuShowAll = "cpu_show_all", killWarning = "kill_warning"
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ cur: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: k)) ?? cur
        }
        // A metric this version doesn't know (from a newer version) drops
        // out on its own instead of resetting the whole list.
        func metrics(_ k: CodingKeys, _ cur: [Metric]) -> [Metric] {
            guard let raw = try? c.decodeIfPresent([String].self, forKey: k) else { return cur }
            return raw.compactMap(Metric.init(rawValue:))
        }
        // A file with no version is older than versioning.
        schemaVersion = get(.schemaVersion, 0)
        refreshSecs = get(.refreshSecs, refreshSecs)
        startWithOS = get(.startWithOS, startWithOS)
        trayShows = get(.trayShows, trayShows)
        displayMode = get(.displayMode, displayMode)
        displayChosen = get(.displayChosen, displayChosen)
        widgetOnTop = get(.widgetOnTop, widgetOnTop)
        widgetOpacity = get(.widgetOpacity, widgetOpacity)
        widgetClickThrough = get(.widgetClickThrough, widgetClickThrough)
        widgetPos = (try? c.decodeIfPresent(Point.self, forKey: .widgetPos)) ?? nil
        widgetMetrics = metrics(.widgetMetrics, widgetMetrics)
        taskbarMetrics = metrics(.taskbarMetrics, taskbarMetrics)
        taskbarColorOnLimit = get(.taskbarColorOnLimit, taskbarColorOnLimit)
        sidebarEdge = get(.sidebarEdge, sidebarEdge)
        sidebarWidth = get(.sidebarWidth, sidebarWidth)
        sidebarMonitor = get(.sidebarMonitor, sidebarMonitor)
        sidebarMetrics = metrics(.sidebarMetrics, sidebarMetrics)
        hiddenVolumes = get(.hiddenVolumes, hiddenVolumes)
        notifications = get(.notifications, notifications)
        memAlert = get(.memAlert, memAlert)
        memLimit = get(.memLimit, memLimit)
        cpuAlert = get(.cpuAlert, cpuAlert)
        cpuLimit = get(.cpuLimit, cpuLimit)
        diskAlert = get(.diskAlert, diskAlert)
        diskLimit = get(.diskLimit, diskLimit)
        storageSpike = get(.storageSpike, storageSpike)
        spikeGB = get(.spikeGB, spikeGB)
        spikeWindowSecs = get(.spikeWindowSecs, spikeWindowSecs)
        memSpike = get(.memSpike, memSpike)
        cpuSpike = get(.cpuSpike, cpuSpike)
        ignoredFolders = get(.ignoredFolders, ignoredFolders)
        adminMode = get(.adminMode, adminMode)
        shareData = get(.shareData, shareData)
        consent = get(.consent, consent)
        autoUpdate = get(.autoUpdate, autoUpdate)
        beta = get(.beta, beta)
        showGPU = get(.showGPU, showGPU)
        showTemp = get(.showTemp, showTemp)
        cpuShowAll = get(.cpuShowAll, cpuShowAll)
        killWarning = get(.killWarning, killWarning)
    }

    /// Parse stored JSON; anything unreadable falls back to defaults.
    public static func fromJSON(_ data: Data) -> Settings { parse(data) ?? Settings() }

    /// Nil when the text as a whole can't be read (half a file, a typing
    /// mistake). One bad value only resets itself.
    public static func parse(_ data: Data) -> Settings? {
        guard var s = try? JSONDecoder().decode(Settings.self, from: data) else { return nil }
        s.migrate()
        s.sanitize()
        return s
    }

    /// Where to start when the file and its copy are both damaged. What the
    /// user had chosen about sharing is lost, so nothing is shared.
    public static func afterDamage() -> Settings {
        var s = Settings()
        s.shareData = false
        return s
    }

    public func toJSON() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(self)) ?? Data("{}".utf8)
    }

    public mutating func migrate() {
        if schemaVersion < 2 {
            // Network was on by default; it can be turned back on under Display.
            widgetMetrics.removeAll { $0 == .net }
            sidebarMetrics.removeAll { $0 == .net }
            if widgetMetrics.isEmpty { widgetMetrics = [.cpu, .ram, .disk] }
            if sidebarMetrics.isEmpty { sidebarMetrics = [.cpu, .ram, .disk] }
            if trayShows == .cpu { trayShows = .iconOnly }
            // The new welcome window with previews is shown once after the update.
            displayChosen = false
        }
        if schemaVersion < settingsSchemaVersion { schemaVersion = settingsSchemaVersion }
    }

    public func monitorsVolume(_ id: String) -> Bool {
        !hiddenVolumes.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
    }

    public mutating func setVolumeMonitored(_ id: String, _ on: Bool) {
        hiddenVolumes.removeAll { $0.caseInsensitiveCompare(id) == .orderedSame }
        if !on { hiddenVolumes.append(id) }
    }

    /// Clamp every number a user can type and repair impossible states.
    public mutating func sanitize() {
        if !refreshChoices.contains(refreshSecs) { refreshSecs = 3 }
        if !spikeWindows.contains(spikeWindowSecs) { spikeWindowSecs = 30 }
        widgetOpacity = min(max(widgetOpacity, 20), 100)
        sidebarWidth = min(max(sidebarWidth, 160), 360)
        sidebarMonitor = max(sidebarMonitor, 0)
        memLimit = min(max(memLimit, 10), 99)
        cpuLimit = min(max(cpuLimit, 50), 100)
        diskLimit = min(max(diskLimit, 50), 99)
        // Halves of a GB.
        spikeGB = spikeGB.isFinite ? min(max((spikeGB * 2).rounded() / 2, 0.5), 100) : 1
        if let p = widgetPos, !(p.x.isFinite && p.y.isFinite) { widgetPos = nil }
        // GPU and temperature show only while their switch is on.
        for (m, on) in [(Metric.gpu, showGPU), (.temp, showTemp)] where !on {
            widgetMetrics.removeAll { $0 == m }
            sidebarMetrics.removeAll { $0 == m }
            taskbarMetrics.removeAll { $0 == m }
        }
        if !showTemp && trayShows == .temp { trayShows = .iconOnly }
        widgetMetrics = Settings.dedup(widgetMetrics)
        sidebarMetrics = Settings.dedup(sidebarMetrics)
        // The widget and sidebar always show something.
        if widgetMetrics.isEmpty { widgetMetrics = Settings().widgetMetrics }
        if sidebarMetrics.isEmpty { sidebarMetrics = Settings().sidebarMetrics }
        taskbarMetrics = Array(Settings.dedup(taskbarMetrics).prefix(Picks.taskbarMax))
    }

    /// The Settings switch "Show GPU": on adds GPU to the widget and sidebar
    /// (and the menu bar readout if it has room); off takes it out everywhere.
    public mutating func setShowGPU(_ on: Bool) {
        showGPU = on
        setExtra(.gpu, on)
    }

    /// The Settings switch "Show temperature", the same way.
    public mutating func setShowTemp(_ on: Bool) {
        showTemp = on
        setExtra(.temp, on)
        if !on && trayShows == .temp { trayShows = .iconOnly }
    }

    private mutating func setExtra(_ m: Metric, _ on: Bool) {
        widgetMetrics.removeAll { $0 == m }
        sidebarMetrics.removeAll { $0 == m }
        taskbarMetrics.removeAll { $0 == m }
        guard on else { return }
        widgetMetrics.append(m)
        sidebarMetrics.append(m)
        if taskbarMetrics.count < Picks.taskbarMax { taskbarMetrics.append(m) }
    }

    /// The metrics a readout list may show: GPU and temperature only while on.
    public func visible(_ list: [Metric]) -> [Metric] {
        list.filter { ($0 != .gpu || showGPU) && ($0 != .temp || showTemp) }
    }

    /// Whether usage data and crash reports may be sent right now.
    public func maySendData(needsConsent: Bool) -> Bool {
        guard shareData else { return false }
        return !needsConsent || consent == .granted
    }

    static func dedup(_ v: [Metric]) -> [Metric] {
        var seen: [Metric] = []
        for m in v where !seen.contains(m) { seen.append(m) }
        return seen
    }
}

/// The menu bar readout shows at most two numbers.
public enum Picks {
    public static let taskbarMax = 2

    /// Returns false when refused because two are already picked.
    @discardableResult
    public static func toggle(_ list: inout [Metric], _ m: Metric) -> Bool {
        if let i = list.firstIndex(of: m) {
            list.remove(at: i)
            return true
        }
        guard list.count < taskbarMax else { return false }
        list.append(m)
        return true
    }

    public static func isDisabled(_ list: [Metric], _ m: Metric) -> Bool {
        !list.contains(m) && list.count >= taskbarMax
    }
}
