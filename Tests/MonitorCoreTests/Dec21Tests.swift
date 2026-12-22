// Tests for Arif's 21 Dec requests (REQUESTS.md rows 37 to 55).

import XCTest
@testable import MonitorCore

private let GB: UInt64 = 1024 * 1024 * 1024

// MARK: Settings (rows 49, 50, 52, 53, 54)

final class Dec21SettingsTests: XCTestCase {
    func testNewDefaults() {
        let s = Settings()
        XCTAssertFalse(s.showGPU)
        XCTAssertFalse(s.showTemp)
        XCTAssertFalse(s.cpuShowAll)
        XCTAssertTrue(s.killWarning)
        XCTAssertTrue(s.memGraphShown)
        XCTAssertEqual(s.schemaVersion, 3)
        XCTAssertFalse(s.widgetMetrics.contains(.gpu))
        XCTAssertFalse(s.taskbarMetrics.contains(.temp))
    }

    func testOldFilesGetTheNewDefaults() {
        let v2 = Settings.fromJSON(Data(#"{"schema_version":2,"display_chosen":true,"widget_metrics":["cpu","net"],"tray_shows":"ram"}"#.utf8))
        XCTAssertEqual(v2.schemaVersion, 3)
        XCTAssertTrue(v2.displayChosen) // Not asked again for version 2 files.
        XCTAssertEqual(v2.widgetMetrics, [.cpu, .net])
        XCTAssertEqual(v2.trayShows, .ram)
        XCTAssertFalse(v2.showGPU); XCTAssertFalse(v2.showTemp); XCTAssertFalse(v2.cpuShowAll)
        XCTAssertTrue(v2.killWarning); XCTAssertTrue(v2.memGraphShown)
        let none = Settings.fromJSON(Data("{}".utf8))
        XCTAssertEqual(none.schemaVersion, 3)
        XCTAssertTrue(none.killWarning)
    }

    func testNewFieldsRoundTrip() {
        var s = Settings()
        s.setShowGPU(true)
        s.setShowTemp(true)
        s.cpuShowAll = true
        s.killWarning = false
        s.memGraphShown = false
        s.trayShows = .temp
        let back = Settings.fromJSON(s.toJSON())
        XCTAssertEqual(back, s)
        let json = String(decoding: s.toJSON(), as: UTF8.self)
        for k in ["show_gpu", "show_temp", "cpu_show_all", "kill_warning", "mem_graph_shown"] { XCTAssertTrue(json.contains(k), k) }
    }

    func testGPUAndTempMetricsDecode() {
        let s = Settings.fromJSON(Data(#"{"show_gpu":true,"show_temp":true,"widget_metrics":["cpu","gpu","temp"],"taskbar_metrics":["gpu","temp"]}"#.utf8))
        XCTAssertEqual(s.widgetMetrics, [.cpu, .gpu, .temp])
        XCTAssertEqual(s.taskbarMetrics, [.gpu, .temp])
        XCTAssertEqual(Metric(rawValue: "gpu"), .gpu)
        XCTAssertEqual(Metric(rawValue: "temp"), .temp)
    }

    func testUnknownMetricOnlyDropsItself() {
        let s = Settings.fromJSON(Data(#"{"schema_version":3,"widget_metrics":["cpu","fan","disk"],"taskbar_metrics":["fan","ram"]}"#.utf8))
        XCTAssertEqual(s.widgetMetrics, [.cpu, .disk])
        XCTAssertEqual(s.taskbarMetrics, [.ram])
        // Not a list at all: the default.
        XCTAssertEqual(Settings.fromJSON(Data(#"{"widget_metrics":5}"#.utf8)).widgetMetrics, Settings().widgetMetrics)
        // Nothing left: the widget still shows something.
        XCTAssertEqual(Settings.fromJSON(Data(#"{"schema_version":3,"widget_metrics":["fan"]}"#.utf8)).widgetMetrics, Settings().widgetMetrics)
    }

    func testGPUAndTempNeedTheirSwitch() {
        // A hand edit asking for GPU without the switch shows no GPU.
        let s = Settings.fromJSON(Data(#"{"widget_metrics":["cpu","gpu"],"taskbar_metrics":["temp"],"tray_shows":"temp"}"#.utf8))
        XCTAssertEqual(s.widgetMetrics, [.cpu])
        XCTAssertEqual(s.taskbarMetrics, [])
        XCTAssertEqual(s.trayShows, .iconOnly)
    }

    func testShowGPUAddsAndRemoves() {
        var s = Settings()
        s.setShowGPU(true)
        XCTAssertTrue(s.showGPU)
        XCTAssertEqual(s.widgetMetrics.last, .gpu)
        XCTAssertEqual(s.sidebarMetrics.last, .gpu)
        XCTAssertEqual(s.taskbarMetrics, [.cpu, .ram]) // Already two: not added.
        s.setShowGPU(false)
        XCTAssertEqual(s.widgetMetrics, Settings().widgetMetrics)
        XCTAssertFalse(s.sidebarMetrics.contains(.gpu))
        s.taskbarMetrics = [.cpu]
        s.setShowGPU(true)
        XCTAssertEqual(s.taskbarMetrics, [.cpu, .gpu])
        s.setShowGPU(true) // Twice: still once.
        XCTAssertEqual(s.widgetMetrics.filter { $0 == .gpu }.count, 1)
        s.sanitize()
        XCTAssertEqual(s.taskbarMetrics.count, 2)
    }

    func testShowTempAndTray() {
        var s = Settings()
        s.setShowTemp(true)
        s.trayShows = .temp
        s.sanitize()
        XCTAssertEqual(s.trayShows, .temp)
        s.setShowTemp(false)
        XCTAssertEqual(s.trayShows, .iconOnly)
        XCTAssertFalse(s.widgetMetrics.contains(.temp))
        XCTAssertEqual(s.visible([.cpu, .temp, .gpu]), [.cpu])
        s.setShowGPU(true)
        XCTAssertEqual(s.visible([.cpu, .temp, .gpu]), [.cpu, .gpu])
    }

    func testPicksStillAtMostTwoWithGPU() {
        var l: [Metric] = [.gpu, .temp]
        XCTAssertFalse(Picks.toggle(&l, .cpu))
        XCTAssertTrue(Picks.isDisabled(l, .cpu))
        let s = Settings.fromJSON(Data(#"{"show_gpu":true,"show_temp":true,"taskbar_metrics":["gpu","temp","cpu"]}"#.utf8))
        XCTAssertEqual(s.taskbarMetrics, [.gpu, .temp])
    }

    func testFormatTemp() {
        XCTAssertEqual(Format.temp(61.6), "62\u{00B0}C")
        XCTAssertEqual(Format.temp(.nan), "-")
    }
}

// MARK: Activity drive filter and suggestions (rows 39, 45, 46)

final class Dec21ActivityTests: XCTestCase {
    private func full(_ id: UInt64, _ drive: String?, volume: String) -> Entry {
        Entry(id: id, kind: .storage, at: id, title: "full", details: [Detail("Volume", volume)], drive: drive)
    }

    func testDriveOfNewAndOldLines() {
        XCTAssertEqual(ActivityLog.drive(of: full(1, "Backup", volume: "Backup")), "Backup")
        XCTAssertEqual(ActivityLog.drive(of: full(2, nil, volume: "Macintosh HD")), "Macintosh HD")
        let oldSpike = Entry(id: 3, kind: .storageSpike, at: 3, title: "s", details: [Detail("Volume", "Data, Part 2, 12 GB free")])
        XCTAssertEqual(ActivityLog.drive(of: oldSpike), "Data, Part 2")
        let odd = Entry(id: 4, kind: .storageSpike, at: 4, title: "s", details: [Detail("Volume", "Odd name")])
        XCTAssertEqual(ActivityLog.drive(of: odd), "Odd name")
        XCTAssertNil(ActivityLog.drive(of: Entry(id: 5, kind: .cpu, at: 5, title: "c", details: [Detail("Volume", "x")])))
        XCTAssertNil(ActivityLog.drive(of: Entry(id: 6, kind: .storage, at: 6, title: "c", details: [])))
    }

    func testOldLinesWithoutDriveStillParse() {
        let line = #"{"id":7,"kind":"storage","at":10,"title":"t","details":[{"label":"Volume","value":"Backup"}]}"#
        let e = ActivityLog.parse(line + "\n")
        XCTAssertEqual(e.count, 1)
        XCTAssertNil(e[0].drive)
        XCTAssertEqual(ActivityLog.drive(of: e[0]), "Backup")
        // New lines carry the drive; nil isn't written at all.
        XCTAssertTrue(full(1, "Backup", volume: "Backup").line().contains(#""drive":"Backup""#))
        XCTAssertFalse(Entry(id: 1, kind: .cpu, at: 1, title: "c", details: []).line().contains("drive"))
        // An old network alert line reads too.
        let net = ActivityLog.parse(#"{"id":8,"kind":"network","at":10,"title":"n","details":[]}"# + "\n")
        XCTAssertEqual(net.first?.kind, .network)
        XCTAssertEqual(ActivityLog.filter(net, "storage"), [])
        XCTAssertEqual(ActivityLog.filter(net, "all").count, 1)
    }

    func testDrivesAndFilter() {
        let cpu = Entry(id: 9, kind: .cpu, at: 9, title: "c", details: [])
        let spike = Entry(id: 4, kind: .storageSpike, at: 4, title: "s", details: [Detail("Volume", "Backup, 3 GB free")])
        let v = [full(1, "Macintosh HD", volume: "Macintosh HD"), full(2, nil, volume: "backup 2"), spike, cpu]
        XCTAssertEqual(ActivityLog.drives(v), ["Backup", "backup 2", "Macintosh HD"])
        XCTAssertEqual(ActivityLog.filter(v, "storage", drive: "Backup").map(\.id), [4])
        XCTAssertEqual(ActivityLog.filter(v, "storage", drive: nil).map(\.id), [1, 2, 4])
        XCTAssertEqual(ActivityLog.filter(v, "cpu", drive: "Backup").map(\.id), [9]) // Drive only applies to Storage.
        XCTAssertEqual(ActivityLog.filter(v, "storage", drive: "Gone").count, 0)
        XCTAssertEqual(ActivityLog.drives([cpu]), [])
    }

    func testAlertsCarryTheDrive() {
        var e = AlertEngine()
        var cfg = Settings()
        cfg.diskLimit = 90
        let s = Snapshot(at: 100, memUsed: 1, memTotal: 100, volumes: [Volume(id: "/Volumes/B", label: "Backup", free: 1, total: 100)])
        let a = e.evaluate(s, cfg)
        XCTAssertEqual(a.first?.drive, "Backup")
        XCTAssertEqual(Entry(id: 1, alert: a[0]).drive, "Backup")

        var d = SpikeDetector()
        var c2 = Settings()
        c2.spikeGB = 1
        let v1 = Volume(id: "/", label: "Macintosh HD", free: 10 * GB, total: 100 * GB)
        _ = d.check(Snapshot(at: 1000, volumes: [v1]), c2)
        var v2 = v1
        v2.free = 8 * GB
        let hits = d.check(Snapshot(at: 1010, volumes: [v2]), c2)
        XCTAssertEqual(hits.first?.0.drive, "Macintosh HD")
    }

    func testStorageSuggestionNeedsFullDiskAccessOnlyWhenLacking() {
        let noFolder = Entry(id: 1, kind: .storageSpike, at: 1, title: "s",
                             details: [Detail("Folder", "Couldn't name the folder"), Detail("Written by", "Unknown app")])
        XCTAssertTrue(Suggestions.lacksSource(noFolder))
        let s = Suggestions.forEntry(noFolder, hasFullDiskAccess: false)
        XCTAssertEqual(s.action, .openFullDiskAccess)
        XCTAssertTrue(s.text.contains("Full Disk Access"))
        XCTAssertTrue(s.text.contains("never changes any setting"))
        XCTAssertTrue(s.text.contains(Suggestions.repo))
        XCTAssertTrue(s.text.contains("Semgrep"))
        XCTAssertEqual(Suggestions.forEntry(noFolder, hasFullDiskAccess: true).action, .openDisks)

        let likely = Entry(id: 2, kind: .storageSpike, at: 2, title: "s",
                           details: [Detail("Folder", "/Users/a/Downloads"), Detail("Likely written by", "Safari, wrote 2 GB")])
        XCTAssertTrue(Suggestions.lacksSource(likely)) // The folder, but not the exact app.

        let named = Entry(id: 3, kind: .storageSpike, at: 3, title: "s",
                          details: [Detail("Folder", "/Users/a/Downloads"), Detail("Written by", "Safari")])
        XCTAssertFalse(Suggestions.lacksSource(named))
        XCTAssertEqual(Suggestions.forEntry(named, hasFullDiskAccess: false).action, .openDisks)
        XCTAssertFalse(Suggestions.lacksSource(full(4, "B", volume: "B")))
        XCTAssertEqual(Suggestions.forEntry(full(4, "B", volume: "B"), hasFullDiskAccess: false).action, .openDisks)
    }

    func testSuggestionPerKind() {
        func e(_ k: AlertKind) -> Entry { Entry(id: 1, kind: k, at: 1, title: "t", details: []) }
        XCTAssertEqual(Suggestions.forEntry(e(.memory), hasFullDiskAccess: false).action, .openMemory)
        XCTAssertEqual(Suggestions.forEntry(e(.memorySpike), hasFullDiskAccess: false).action, .openMemory)
        XCTAssertTrue(Suggestions.forEntry(e(.memory), hasFullDiskAccess: false).text.contains("frees memory"))
        XCTAssertEqual(Suggestions.forEntry(e(.cpu), hasFullDiskAccess: false).action, .openCPU)
        XCTAssertEqual(Suggestions.forEntry(e(.cpuSpike), hasFullDiskAccess: true).action, .openCPU)
        XCTAssertEqual(Suggestions.forEntry(e(.network), hasFullDiskAccess: false).action, .openNetwork)
        XCTAssertTrue(Suggestions.forEntry(e(.network), hasFullDiskAccess: false).text.contains("no longer gives network alerts"))
        for k in [AlertKind.memory, .cpu, .storage, .network] { XCTAssertNotNil(Suggestions.forEntry(e(k), hasFullDiskAccess: false).button) }
    }
}

// MARK: Memory grouping (rows 47, 48)

final class Dec21GroupingTests: XCTestCase {
    private func p(_ pid: Int32, _ ppid: Int32, _ name: String, _ path: String?, mem: UInt64? = 100, bundle: String? = nil) -> ProcInfo {
        ProcInfo(pid: pid, ppid: ppid, name: name, path: path, bundleID: bundle, start: UInt64(pid) * 10, cpuSecs: 1, mem: mem)
    }
    private func group(_ gs: [ProcGroup], _ name: String) -> ProcGroup? { gs.first { $0.name == name } }

    func testBrowserHelpersJoinTheirApp() {
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        let gs = ProcessGroups.group([p(100, 1, "Google Chrome", chrome, mem: 500), p(101, 100, "Google Chrome Helper (Renderer)", helper, mem: 900),
                                      p(102, 100, "Google Chrome Helper", helper, mem: 300)])
        XCTAssertEqual(gs.count, 1)
        XCTAssertEqual(gs[0].name, "Google Chrome")
        XCTAssertEqual(gs[0].kind, .app)
        XCTAssertEqual(gs[0].count, 3)
        XCTAssertEqual(gs[0].mem, 1700)
        XCTAssertEqual(gs[0].members.map(\.pid), [101, 100, 102]) // Biggest first.
    }

    func testSystemProcessesAreOneRow() {
        let gs = ProcessGroups.group([
            p(1, 0, "launchd", "/sbin/launchd", mem: nil),
            p(90, 1, "WindowServer", "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer", mem: nil),
            p(91, 1, "Dock", "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", mem: 50),
            p(92, 1, "mds", "/System/Library/Frameworks/CoreServices.framework/mds", mem: nil),
            p(93, 1, "syslogd", "/usr/sbin/syslogd", mem: nil),
            p(94, 1, "syspolicyd", nil, mem: nil), // No path, but a name macOS uses.
            p(99, 1, "secret", nil, mem: nil), // No path and no known name: not shown as macOS.
            p(95, 1, "Mail", "/System/Applications/Mail.app/Contents/MacOS/Mail", mem: 10),
            p(96, 1, "Finder", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", mem: 20),
            p(97, 1, "Safari", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari", mem: 30),
            p(98, 1, "brew-thing", "/usr/local/bin/thing", mem: 5),
        ])
        let os = group(gs, ProcessGroups.systemName)
        XCTAssertEqual(os?.kind, .system)
        XCTAssertEqual(Set(os?.pids ?? []), [1, 90, 91, 92, 93, 94])
        XCTAssertEqual(os?.mem, 50)
        XCTAssertEqual(os?.unreadable, 5)
        XCTAssertEqual(group(gs, "secret")?.kind, .other)
        XCTAssertEqual(group(gs, "Mail")?.kind, .app)
        XCTAssertEqual(group(gs, "Finder")?.kind, .app)
        XCTAssertEqual(group(gs, "Safari")?.kind, .app)
        XCTAssertEqual(group(gs, "brew-thing")?.kind, .other) // /usr/local isn't macOS.
    }

    func testWebKitPagesAreOneRow() {
        let wk = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"
        let gs = ProcessGroups.group([p(10, 1, "com.apple.WebKit.WebContent", wk, mem: 700), p(11, 1, "com.apple.WebKit.WebContent", wk, mem: 300)])
        XCTAssertEqual(gs.count, 1)
        XCTAssertEqual(gs[0].name, ProcessGroups.webName)
        XCTAssertEqual(gs[0].mem, 1000)
    }

    func testVendorServiceJoinsItsAppByName() {
        let gs = ProcessGroups.group([
            p(200, 1, "TeamViewer", "/Applications/TeamViewer.app/Contents/MacOS/TeamViewer", mem: 100),
            p(201, 1, "TeamViewer_Service", "/Library/Application Support/TeamViewer/TeamViewer_Service", mem: nil),
            p(202, 1, "com.teamviewer.Helper", "/Library/PrivilegedHelperTools/com.teamviewer.Helper", mem: nil),
        ])
        XCTAssertEqual(gs.count, 1)
        XCTAssertEqual(gs[0].name, "TeamViewer")
        XCTAssertEqual(gs[0].count, 3)
        XCTAssertEqual(gs[0].unreadable, 2)
    }

    func testVendorServiceJoinsByBundlePrefixAndStandsAloneOtherwise() {
        let app = p(300, 1, "GoTo Resolve", "/Applications/GoTo Resolve.app/Contents/MacOS/GoTo Resolve", mem: 100, bundle: "com.logmein.resolve")
        let helper = p(301, 1, "com.logmein.resolve.daemon", "/Library/PrivilegedHelperTools/com.logmein.resolve.daemon", mem: nil)
        let gs = ProcessGroups.group([app, helper])
        XCTAssertEqual(gs.count, 1)
        XCTAssertEqual(gs[0].name, "GoTo Resolve")
        // No app running: the service is its vendor's own row.
        let alone = ProcessGroups.group([p(400, 1, "LMIGuardian", "/Library/Application Support/LogMeIn/LMIGuardian", mem: 40),
                                         p(401, 1, "LogMeIn", "/Library/Application Support/LogMeIn/LogMeIn.app/Contents/MacOS/LogMeIn", mem: 60)])
        XCTAssertEqual(alone.count, 1)
        XCTAssertEqual(alone[0].kind, .vendor)
        XCTAssertEqual(alone[0].name, "LogMeIn")
        XCTAssertEqual(alone[0].mem, 100)
        // com.apple is too broad to join anything.
        let a2 = ProcessGroups.group([p(500, 1, "Xcode", "/Applications/Xcode.app/Contents/MacOS/Xcode", bundle: "com.apple.dt.Xcode"),
                                      p(501, 1, "com.apple.something", "/Library/PrivilegedHelperTools/com.apple.something")])
        XCTAssertEqual(a2.count, 2)
    }

    func testChildrenWithoutAPathJoinTheirParentsApp() {
        let gs = ProcessGroups.group([
            p(600, 1, "Code", "/Applications/Visual Studio Code.app/Contents/MacOS/Electron", mem: 100),
            p(601, 600, "node", "/opt/homebrew/bin/node", mem: 50),    // Outside any app, started by VS Code.
            p(602, 601, "hidden", nil, mem: nil),                      // No path, under node.
            p(603, 1, "node", "/opt/homebrew/bin/node", mem: 10),      // Started by launchd: its own row.
            p(604, 1, "orphan", nil, mem: nil),                        // No path, no app above, no known name: its own row.
        ])
        XCTAssertEqual(Set(group(gs, "Visual Studio Code")?.pids ?? []), [600, 601, 602])
        XCTAssertEqual(group(gs, "node")?.pids, [603])
        XCTAssertEqual(group(gs, "orphan")?.pids, [604])
        XCTAssertNil(group(gs, ProcessGroups.systemName))
    }

    func testTerminalChildrenThroughShellJoinTerminal() {
        let gs = ProcessGroups.group([
            p(700, 1, "Terminal", "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            p(701, 700, "login", "/usr/bin/login"),
            p(702, 701, "zsh", "/bin/zsh"),
            p(703, 702, "python3", "/opt/homebrew/bin/python3"),
        ])
        // The shell is Terminal's too, not a part of macOS running on its own.
        XCTAssertEqual(Set(group(gs, "Terminal")?.pids ?? []), [700, 701, 702, 703])
    }

    func testCyclesAndDuplicatesAreSafe() {
        // A pid that is its own parent, and two that point at each other.
        let gs = ProcessGroups.group([p(800, 800, "self", nil), p(801, 802, "a", "/opt/a"), p(802, 801, "b", "/opt/b"),
                                      p(800, 1, "dup", nil)])
        XCTAssertEqual(gs.reduce(0) { $0 + $1.count }, 3)
        XCTAssertTrue(ProcessGroups.group([]).isEmpty)
    }

    func testGroupsSortBiggestFirstAndStable() {
        let gs = ProcessGroups.group([p(1, 1, "b", "/opt/b", mem: 10), p(2, 1, "a", "/opt/a", mem: 10), p(3, 1, "c", "/opt/c", mem: 90)])
        XCTAssertEqual(gs.map(\.name), ["c", "a", "b"])
    }

    func testHelpers() {
        XCTAssertEqual(ProcessGroups.outermostApp("/Applications/A.app/Contents/B.app/x")?.name, "A")
        XCTAssertNil(ProcessGroups.outermostApp("/usr/bin/.app"))
        XCTAssertEqual(ProcessGroups.rdnsPrefix("com.TeamViewer.Helper"), "com.teamviewer")
        XCTAssertNil(ProcessGroups.rdnsPrefix("com.apple.x"))
        XCTAssertNil(ProcessGroups.rdnsPrefix("helper"))
        XCTAssertEqual(ProcessGroups.norm("Google Chrome!"), "googlechrome")
        XCTAssertTrue(ProcessGroups.isSystemPath("/usr/libexec/x"))
        XCTAssertFalse(ProcessGroups.isSystemPath("/usr/local/bin/x"))
    }
}

// MARK: CPU list (row 49)

final class Dec21CPUListTests: XCTestCase {
    private func p(_ pid: Int32, _ name: String, _ cpu: Double?, start: UInt64 = 1) -> ProcInfo {
        ProcInfo(pid: pid, ppid: 1, name: name, start: start, cpuSecs: cpu, mem: 1)
    }

    func testSortedByCPUAndOnlyAboveOnePercent() {
        let before = [p(1, "game", 10), p(2, "idle", 5), p(3, "small", 1)]
        let now = [p(1, "game", 12), p(2, "idle", 5), p(3, "small", 1.2)]
        // 4 cores, 1 second: 4 CPU-seconds is 100%.
        let rows = CPUList.rows(before: before, now: now, elapsed: 1, cores: 4, showAll: false)
        XCTAssertEqual(rows.map(\.name), ["game", "small"])
        XCTAssertEqual(rows[0].percent ?? 0, 50, accuracy: 1e-9)
        XCTAssertEqual(rows[1].percent ?? 0, 5, accuracy: 1e-9)
        // 1 CPU-second of 100 is 1% exactly: not above 1%, so not listed.
        XCTAssertTrue(CPUList.rows(before: [p(1, "exact", 0)], now: [p(1, "exact", 1)], elapsed: 1, cores: 100, showAll: false).isEmpty)
        XCTAssertEqual(CPUList.rows(before: [p(1, "more", 0)], now: [p(1, "more", 2)], elapsed: 1, cores: 100, showAll: false).count, 1)
    }

    func testShowAllListsEveryProcessNotGrouped() {
        let before = [p(1, "Helper", 1), p(2, "Helper", 1)]
        let now = [p(1, "Helper", 1.5), p(2, "Helper", 1), p(3, "new", 4), p(4, "root", nil)]
        let rows = CPUList.rows(before: before, now: now, elapsed: 1, cores: 1, showAll: true)
        XCTAssertEqual(rows.map(\.pid), [1, 2, 3, 4]) // Same name: still two rows.
        XCTAssertEqual(rows[1].percent, 0)
        XCTAssertNil(rows[2].percent) // Started since the last reading: measuring.
        XCTAssertNil(rows[3].percent)
        XCTAssertEqual(CPUList.text(rows[0].percent), "50%")
        XCTAssertEqual(CPUList.text(nil), "-")
    }

    func testReusedPidAndFirstReading() {
        let before = [p(1, "old", 1, start: 5)]
        XCTAssertNil(CPUList.rows(before: before, now: [p(1, "old", 3, start: 6)], elapsed: 1, cores: 1, showAll: true)[0].percent)
        XCTAssertNil(CPUList.rows(before: before, now: [p(1, "new", 3, start: 5)], elapsed: 1, cores: 1, showAll: true)[0].percent)
        XCTAssertTrue(CPUList.rows(before: nil, now: [p(1, "a", 3)], elapsed: 1, cores: 1, showAll: false).isEmpty)
        XCTAssertNil(CPUList.rows(before: before, now: [p(1, "old", 3, start: 5)], elapsed: 0, cores: 1, showAll: true)[0].percent)
        XCTAssertNil(CPUList.rows(before: before, now: [p(1, "old", 3, start: 5)], elapsed: 1, cores: 0, showAll: true)[0].percent)
    }

    func testClampedAndWholeNumbers() {
        let rows = CPUList.rows(before: [p(1, "x", 0), p(2, "y", 5)], now: [p(1, "x", 50), p(2, "y", 4)], elapsed: 1, cores: 2, showAll: true)
        XCTAssertEqual(rows[0].percent, 100)
        XCTAssertEqual(rows[1].percent, 0) // CPU time can't go backwards.
        XCTAssertEqual(CPUList.text(12.6), "13%")
        XCTAssertEqual(CPUList.text(0.4), "0%")
    }
}

// MARK: Ending processes (row 52)

final class Dec21KillTests: XCTestCase {
    private func p(_ pid: Int32, _ ppid: Int32, _ name: String) -> ProcInfo {
        ProcInfo(pid: pid, ppid: ppid, name: name, path: "/opt/\(name)", start: UInt64(pid) + 1000, cpuSecs: 1, mem: 1)
    }
    private let me: Int32 = 999
    private lazy var procs = [p(1, 0, "launchd"), p(10, 1, "app"), p(11, 10, "child"), p(12, 11, "grandchild"), p(13, 10, "child2"),
                              p(20, 1, "WindowServer"), p(21, 10, "loginwindow"), p(me, 1, "Mecres Resource Monitor"), p(30, 10, "kid-of-app")]

    func testKillTreeIsChildrenFirst() throws {
        let plan = try KillPlanner.plan(.killTree, pids: [10], procs: procs, selfPID: me).get()
        let pids = plan.targets.map(\.pid)
        XCTAssertEqual(Set(pids), [10, 11, 12, 13, 30]) // loginwindow under it is left alone.
        XCTAssertEqual(pids.last, 10)
        XCTAssertLessThan(pids.firstIndex(of: 12)!, pids.firstIndex(of: 11)!)
        XCTAssertEqual(KillAction.killTree.signal, 9)
    }

    func testKillAndEndTaskAreOneProcess() throws {
        XCTAssertEqual(try KillPlanner.plan(.kill, pids: [11], procs: procs, selfPID: me).get().targets.map(\.pid), [11])
        let end = try KillPlanner.plan(.endTask, pids: [11], procs: procs, selfPID: me).get()
        XCTAssertEqual(end.targets.map(\.pid), [11])
        XCTAssertEqual(KillAction.endTask.signal, 15)
        XCTAssertEqual(KillAction.kill.signal, 9)
    }

    func testRefusals() {
        XCTAssertEqual(KillPlanner.plan(.kill, pids: [1], procs: procs, selfPID: me), .failure(.protectedProcess("launchd")))
        XCTAssertEqual(KillPlanner.plan(.kill, pids: [20], procs: procs, selfPID: me), .failure(.protectedProcess("WindowServer")))
        XCTAssertEqual(KillPlanner.plan(.endTask, pids: [21], procs: procs, selfPID: me), .failure(.protectedProcess("loginwindow")))
        XCTAssertEqual(KillPlanner.plan(.kill, pids: [me], procs: procs, selfPID: me), .failure(.ownApp))
        XCTAssertEqual(KillPlanner.plan(.kill, pids: [12345], procs: procs, selfPID: me), .failure(.gone))
        XCTAssertEqual(KillPlanner.plan(.kill, pids: [], procs: procs, selfPID: me), .failure(.gone))
        let kt = [p(0, 0, "kernel_task")]
        XCTAssertEqual(KillPlanner.plan(.kill, pids: [0], procs: kt, selfPID: me), .failure(.protectedProcess("kernel_task")))
        // One protected process among the picked ones refuses them all.
        XCTAssertEqual(KillPlanner.plan(.kill, pids: [11, 20], procs: procs, selfPID: me), .failure(.protectedProcess("WindowServer")))
        XCTAssertTrue(KillPlanner.isProtected(pid: -1, name: "x", selfPID: me))
        XCTAssertTrue(KillPlanner.isProtected(pid: 5, name: "KERNEL_TASK", selfPID: me))
        for r in [KillRefusal.protectedProcess("launchd"), .ownApp, .system, .gone] { XCTAssertFalse(KillPlanner.message(r).isEmpty) }
    }

    func testOwnAppIsNeverInATree() throws {
        let ps = [p(50, 1, "Terminal"), p(me, 50, "Mecres Resource Monitor"), p(51, 50, "zsh")]
        let plan = try KillPlanner.plan(.killTree, pids: [50], procs: ps, selfPID: me).get()
        XCTAssertEqual(Set(plan.targets.map(\.pid)), [50, 51])
    }

    func testGroupActsOnEveryProcessAndSystemIsRefused() throws {
        let groups = ProcessGroups.group(procs)
        let os = ProcGroup(key: "system", name: ProcessGroups.systemName, kind: .system, members: [p(40, 1, "x")], mem: 0, unreadable: 0)
        XCTAssertEqual(KillPlanner.plan(.kill, group: os, procs: procs, selfPID: me), .failure(.system))
        let app = ProcGroup(key: "app", name: "App", kind: .app, members: [procs[1], procs[4]], mem: 0, unreadable: 0)
        let plan = try KillPlanner.plan(.kill, group: app, procs: procs, selfPID: me).get()
        XCTAssertEqual(plan.action, .killTree)
        XCTAssertEqual(Set(plan.targets.map(\.pid)), [10, 11, 12, 13, 30])
        // End task asks only the app's top process; it closes its own helpers.
        XCTAssertEqual(try KillPlanner.plan(.endTask, group: app, procs: procs, selfPID: me).get().targets.map(\.pid), [10])
        let two = ProcGroup(key: "v", name: "V", kind: .vendor, members: [procs[1], procs[8]], mem: 0, unreadable: 0) // 30 is a child of 10.
        XCTAssertEqual(try KillPlanner.plan(.endTask, group: two, procs: procs, selfPID: me).get().targets.map(\.pid), [10])
        let loop = ProcGroup(key: "l", name: "L", kind: .app, members: [p(60, 61, "a"), p(61, 60, "b")], mem: 0, unreadable: 0)
        XCTAssertEqual(try KillPlanner.plan(.endTask, group: loop, procs: loop.members, selfPID: me).get().targets.count, 2)
        XCTAssertFalse(groups.isEmpty)
    }

    func testStillSame() {
        let want = ProcIdentity(pid: 10, name: "app", start: 1010)
        XCTAssertTrue(KillPlanner.stillSame(want, ProcIdentity(pid: 10, name: "app", start: 1010)))
        XCTAssertFalse(KillPlanner.stillSame(want, ProcIdentity(pid: 10, name: "app", start: 2000))) // Reused pid.
        XCTAssertFalse(KillPlanner.stillSame(want, ProcIdentity(pid: 10, name: "other", start: 1010)))
        XCTAssertFalse(KillPlanner.stillSame(want, nil)) // Gone.
        XCTAssertFalse(KillPlanner.stillSame(ProcIdentity(pid: 10, name: "app", start: 0), ProcIdentity(pid: 10, name: "app", start: 0)))
    }

    func testErrorMessages() {
        XCTAssertEqual(KillPlanner.errorMessage(errno: 1), "Mac needs admin rights to end this process.")
        XCTAssertNil(KillPlanner.errorMessage(errno: 3))
        XCTAssertNil(KillPlanner.errorMessage(errno: 0))
        XCTAssertNotNil(KillPlanner.errorMessage(errno: 22))
    }

    func testWarningListsWindowsThenNames() throws {
        let plan = try KillPlanner.plan(.killTree, pids: [10], procs: procs, selfPID: me).get()
        let w = KillPlanner.warning(plan, windows: [WindowInfo(pid: 10, title: "Report.docx", owner: "app"),
                                                    WindowInfo(pid: 10, title: "  ", owner: "app"),
                                                    WindowInfo(pid: 11, title: "Report.docx", owner: "app"),
                                                    WindowInfo(pid: 77, title: "Other", owner: "elsewhere")])
        XCTAssertTrue(w.body.contains("Report.docx - app"))
        XCTAssertTrue(w.body.contains("\napp"))
        XCTAssertFalse(w.body.contains("Other"))
        XCTAssertEqual(w.body.components(separatedBy: "Report.docx - app").count, 2) // Listed once.
        XCTAssertTrue(w.title.contains("5"))
        let noWindows = KillPlanner.warning(plan, windows: [])
        XCTAssertTrue(noWindows.body.contains("grandchild"))
        let one = try KillPlanner.plan(.endTask, pids: [11], procs: procs, selfPID: me).get()
        XCTAssertEqual(KillPlanner.warning(one, windows: []).title, "End this task?")
        XCTAssertTrue(KillPlanner.warning(one, windows: []).body.contains("asked to quit"))
    }

    func testWarningIsCapped() {
        let many = KillPlan(action: .kill, targets: (100..<130).map { ProcIdentity(pid: $0, name: "p\($0)", start: 1) })
        let w = KillPlanner.warning(many, windows: [], maxLines: 5)
        XCTAssertTrue(w.body.hasSuffix("and 25 more"))
        XCTAssertEqual(w.title, "Kill these 30 processes?")
    }
}

// MARK: Folder sizes (row 38)

final class Dec21FolderSizeTests: XCTestCase {
    /// A fake disk: path -> entries; paths in `denied` can't be read.
    struct FakeDisk {
        var tree: [String: [FSNode]]
        var denied: Set<String> = []
        func list(_ path: String, _ root: Bool) throws -> [FSNode] {
            if denied.contains(path) { throw CocoaError(.fileReadNoPermission) }
            guard let v = tree[path] else { throw CocoaError(.fileNoSuchFile) }
            return v
        }
    }

    private func file(_ n: String, _ b: UInt64) -> FSNode { FSNode(name: n, bytes: b) }
    private func dir(_ n: String, dev: UInt64 = 1, pkg: Bool = false) -> FSNode { FSNode(name: n, isDir: true, isPackage: pkg, device: dev, bytes: 0) }

    private var disk: FakeDisk {
        FakeDisk(tree: [
            "/": [dir("Users"), dir("Applications"), file("big.dmg", 50), FSNode(name: "link", isSymlink: true, bytes: 9), dir("Volumes"),
                  dir("System"), file("small", 1)],
            "/Users": [dir("a"), dir("locked")],
            "/Users/a": [file("x", 100), dir("deep")],
            "/Users/a/deep": [file("y", 200), FSNode(name: "loop", isDir: true, isSymlink: true, bytes: 0)],
            "/Applications": [dir("Big.app", pkg: true), dir("Tiny.app", pkg: true)],
            "/Applications/Big.app": [dir("Contents")],
            "/Applications/Big.app/Contents": [file("bin", 400)],
            "/Applications/Tiny.app": [file("bin", 2)],
            "/Volumes": [dir("USB", dev: 2)],
            "/Volumes/USB": [file("huge", 1_000_000)],
            "/System": [dir("Volumes"), file("kernel", 30)],
            "/System/Volumes": [dir("Data")],
            "/System/Volumes/Data": [file("again", 5000)],
        ], denied: ["/Users/locked"])
    }

    private func scan(_ root: String = "/", skip: Set<String> = FolderSizer.skipPaths(mount: "/"), max: Int = 1000,
                     cancelAfter: Int? = nil, progress: ((FolderScan) -> Void)? = nil) -> FolderScan {
        var checks = 0
        let d = disk
        return FolderSizer(root: root, devices: [1], skip: skip, maxItems: max, progressEvery: 1)
            .run(list: d.list, cancelled: {
                checks += 1
                return cancelAfter.map { checks > $0 } ?? false
            }, progress: progress ?? { _ in })
    }

    func testRowsSortedBiggestFirstWithPackagesAndLooseFiles() {
        let s = scan()
        XCTAssertTrue(s.done)
        XCTAssertFalse(s.cancelled)
        XCTAssertEqual(s.rows.map(\.name), ["Applications", "Users", FolderSizer.looseFilesName, "System", "Volumes"])
        XCTAssertEqual(s.rows[0].bytes, 402)
        XCTAssertEqual(s.rows[1].bytes, 300)
        XCTAssertEqual(s.rows[2].bytes, 51) // big.dmg + small; the symlink isn't counted.
        XCTAssertEqual(s.rows[2].kind, .files)
        XCTAssertFalse(s.rows[2].canOpen)
        XCTAssertEqual(s.rows[3].bytes, 30) // /System/Volumes (the Data volume again) is skipped.
        XCTAssertEqual(s.rows[4].bytes, 0)  // The USB drive mounted inside isn't counted.
        XCTAssertEqual(s.total, 783)
    }

    func testUnreadableFolderIsMarkedAndTheRestCounted() {
        let s = scan()
        let users = s.rows.first { $0.name == "Users" }
        XCTAssertEqual(users?.unreadable, 1)
        XCTAssertEqual(users?.bytes, 300)
        XCTAssertEqual(s.unreadable, 1)
    }

    func testPackagesAreOneItemInTheirParent() {
        let s = scan("/Applications", skip: [])
        XCTAssertEqual(s.rows.map(\.name), ["Big.app", "Tiny.app"])
        XCTAssertEqual(s.rows[0].kind, .package)
        XCTAssertFalse(s.rows[0].canOpen)
        XCTAssertEqual(s.rows[0].bytes, 400)
    }

    func testDrillInAndParent() {
        let s = scan("/Users/a", skip: [])
        XCTAssertEqual(s.rows.map(\.name), ["deep", FolderSizer.looseFilesName])
        XCTAssertEqual(s.rows[0].path, "/Users/a/deep")
        XCTAssertTrue(s.rows[0].canOpen)
        XCTAssertEqual(FolderSizer.parent("/Users/a/deep", root: "/"), "/Users/a")
        XCTAssertEqual(FolderSizer.parent("/Users", root: "/"), "/")
        XCTAssertNil(FolderSizer.parent("/", root: "/"))
        XCTAssertEqual(FolderSizer.parent("/Volumes/USB/x", root: "/Volumes/USB"), "/Volumes/USB")
        XCTAssertNil(FolderSizer.parent("/Volumes/USB", root: "/Volumes/USB"))
        XCTAssertEqual(FolderSizer.join("/", "a"), "/a")
        XCTAssertEqual(FolderSizer.join("/a", "b"), "/a/b")
    }

    func testRootThatCantBeRead() {
        let s = scan("/Users/locked", skip: [])
        XCTAssertTrue(s.rootError)
        XCTAssertTrue(s.done)
        XCTAssertTrue(s.rows.isEmpty)
    }

    func testCancelGivesPartialResults() {
        let s = scan(cancelAfter: 2)
        XCTAssertTrue(s.cancelled)
        XCTAssertFalse(s.done)
    }

    func testStopsAtTheItemCap() {
        let s = scan(max: 4)
        XCTAssertTrue(s.stoppedEarly)
        XCTAssertTrue(s.done)
        XCTAssertLessThanOrEqual(s.items, 6)
    }

    func testProgressHasPartialSortedRows() {
        var seen: [FolderScan] = []
        _ = scan(progress: { seen.append($0) })
        XCTAssertFalse(seen.isEmpty)
        for s in seen {
            XCTAssertFalse(s.done)
            XCTAssertEqual(s.rows, FolderSizer.sorted(s.rows))
            XCTAssertNotNil(s.current)
        }
    }

    func testFilesReadAsOneEntryCountEveryFile() {
        let d = FakeDisk(tree: ["/r": [FSNode(name: "", bytes: 5000, count: 1000), dir("a")],
                                "/r/a": [FSNode(name: "", bytes: 300, count: 30)]])
        let s = FolderSizer(root: "/r", devices: [], progressEvery: 10).run(list: d.list, cancelled: { false }, progress: { _ in })
        XCTAssertEqual(s.items, 1031)
        XCTAssertEqual(s.rows.first { $0.kind == .files }?.items, 1000)
        XCTAssertEqual(s.rows.first { $0.name == "a" }?.items, 31)
        XCTAssertEqual(s.total, 5300)
        XCTAssertEqual(FSNode(name: "x", count: -5).count, 0)
    }

    func testSkipPathsOnlyForTheStartupDisk() {
        XCTAssertEqual(FolderSizer.skipPaths(mount: "/"), ["/System/Volumes"])
        XCTAssertEqual(FolderSizer.skipPaths(mount: "/Volumes/USB"), [])
    }
}

// MARK: GPU and temperature parsing (rows 53, 54)

final class Dec21SensorTests: XCTestCase {
    func testGPUUtilization() {
        XCTAssertEqual(GPUStats.utilization(["Device Utilization %": 37]), 37)
        XCTAssertEqual(GPUStats.utilization(["GPU Activity(%)": 12.5]), 12.5)
        XCTAssertEqual(GPUStats.utilization(["Device Utilization %": NSNumber(value: 150)]), 100)
        XCTAssertEqual(GPUStats.utilization(["Device Utilization %": "x", "GPU Activity(%)": 4]), 4)
        XCTAssertNil(GPUStats.utilization(["Device Utilization %": -1]))
        XCTAssertNil(GPUStats.utilization(["Device Utilization %": Double.nan]))
        XCTAssertNil(GPUStats.utilization([:]))
        XCTAssertEqual(GPUStats.combine([10, 60]), 60)
        XCTAssertNil(GPUStats.combine([]))
    }

    func testTemperatureAverageOfCPUDieSensors() {
        let v: [(name: String, celsius: Double)] = [("PMU tdie1", 50), ("PMU tdie2", 60), ("SOC MTR Temp Sensor0", 55),
                                                    ("NAND CH0 temp", 30), ("PMU tdie3", -127), ("PMU tdie4", 300)]
        XCTAssertEqual(Thermal.cpuAverage(v) ?? 0, 55, accuracy: 1e-9)
        XCTAssertNil(Thermal.cpuAverage([("gas gauge battery", 30)]))
        XCTAssertNil(Thermal.cpuAverage([]))
    }

    func testSMCNumbers() {
        XCTAssertEqual(Thermal.sp78(0x3C, 0x80), 60.5)
        XCTAssertEqual(Thermal.sp78(0xFF, 0x00), -1)
        XCTAssertEqual(Thermal.fourCC("TC0P"), 0x5443_3050)
        XCTAssertTrue(Thermal.plausible(45))
        XCTAssertFalse(Thermal.plausible(0))
        XCTAssertFalse(Thermal.plausible(.infinity))
    }
}
