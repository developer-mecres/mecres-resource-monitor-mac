import XCTest
@testable import MonitorCore

private let GB: UInt64 = 1024 * 1024 * 1024

final class SettingsTests: XCTestCase {
    func testDefaultsMatchDecisions() {
        let s = Settings()
        XCTAssertEqual(s.refreshSecs, 3)
        XCTAssertTrue(s.memAlert); XCTAssertEqual(s.memLimit, 80)
        XCTAssertTrue(s.cpuAlert); XCTAssertEqual(s.cpuLimit, 90)
        XCTAssertTrue(s.diskAlert); XCTAssertEqual(s.diskLimit, 90)
        XCTAssertTrue(s.storageSpike); XCTAssertFalse(s.memSpike); XCTAssertFalse(s.cpuSpike)
        XCTAssertTrue(s.autoUpdate); XCTAssertFalse(s.beta)
        XCTAssertTrue(s.shareData)
        XCTAssertEqual(s.taskbarMetrics, [.cpu, .ram])
    }

    func testDisplayChoiceAskedOnce() {
        XCTAssertFalse(Settings().displayChosen)
        XCTAssertFalse(Settings.fromJSON(Data(#"{"display_mode":"sidebar"}"#.utf8)).displayChosen)
        var s = Settings()
        s.displayChosen = true
        XCTAssertTrue(Settings.fromJSON(s.toJSON()).displayChosen)
        // Files from before the welcome window ask once more.
        XCTAssertFalse(Settings.fromJSON(Data(#"{"schema_version":1,"display_chosen":true}"#.utf8)).displayChosen)
    }

    func testNetworkOffByDefaultAndForOldFiles() {
        XCTAssertFalse(Settings().widgetMetrics.contains(.net))
        XCTAssertFalse(Settings().sidebarMetrics.contains(.net))
        let old = Settings.fromJSON(Data(#"{"schema_version":1,"widget_metrics":["cpu","ram","net","disk"],"sidebar_metrics":["net"]}"#.utf8))
        XCTAssertEqual(old.widgetMetrics, [.cpu, .ram, .disk])
        XCTAssertEqual(old.sidebarMetrics, [.cpu, .ram, .disk])
        XCTAssertEqual(Settings.fromJSON(Data(#"{"widget_metrics":["net","cpu"]}"#.utf8)).widgetMetrics, [.cpu])
        // Turned back on after the change, it stays on.
        let new = Settings.fromJSON(Data(#"{"schema_version":2,"widget_metrics":["net"]}"#.utf8))
        XCTAssertEqual(new.widgetMetrics, [.net])
    }

    func testMenuBarShowsTheMecresIconByDefault() {
        XCTAssertEqual(Settings().trayShows, .iconOnly)
        XCTAssertEqual(Settings.fromJSON(Data(#"{"schema_version":1,"tray_shows":"cpu"}"#.utf8)).trayShows, .iconOnly)
        XCTAssertEqual(Settings.fromJSON(Data(#"{"schema_version":1,"tray_shows":"ram"}"#.utf8)).trayShows, .ram)
        XCTAssertEqual(Settings.fromJSON(Data(#"{"schema_version":2,"tray_shows":"cpu"}"#.utf8)).trayShows, .cpu)
    }

    func testDrivesOnByDefaultAndCanBeTurnedOff() {
        var s = Settings()
        XCTAssertTrue(s.monitorsVolume("/"))
        s.setVolumeMonitored("/Volumes/GoogleDrive", false)
        XCTAssertFalse(s.monitorsVolume("/volumes/googledrive"))
        XCTAssertTrue(s.monitorsVolume("/Volumes/Backup"))
        let back = Settings.fromJSON(s.toJSON())
        XCTAssertFalse(back.monitorsVolume("/Volumes/GoogleDrive"))
        s.setVolumeMonitored("/Volumes/GoogleDrive", true)
        XCTAssertTrue(s.hiddenVolumes.isEmpty)
    }

    func testCorruptJSONGivesDefaults() {
        XCTAssertEqual(Settings.fromJSON(Data("{not json".utf8)), Settings())
        XCTAssertEqual(Settings.fromJSON(Data()), Settings())
        XCTAssertEqual(Settings.fromJSON(Data("[1,2]".utf8)), Settings())
    }

    func testOneBadFieldKeepsTheOthers() {
        let s = Settings.fromJSON(Data(#"{"refresh_secs":5,"display_mode":"bogus","beta":true,"future":1}"#.utf8))
        XCTAssertEqual(s.refreshSecs, 5)
        XCTAssertTrue(s.beta)
        XCTAssertEqual(s.displayMode, .widget)
    }

    func testValuesAreClamped() {
        let s = Settings.fromJSON(Data(#"{"refresh_secs":7,"mem_limit":500,"cpu_limit":1,"spike_gb":0,"widget_opacity":5,"spike_window_secs":45}"#.utf8))
        XCTAssertEqual(s.refreshSecs, 3)
        XCTAssertEqual(s.memLimit, 99)
        XCTAssertEqual(s.cpuLimit, 50)
        XCTAssertEqual(s.spikeGB, 0.5)
        XCTAssertEqual(s.widgetOpacity, 20)
        XCTAssertEqual(s.spikeWindowSecs, 30)
    }

    func testTaskbarNeverMoreThanTwoAndNoDuplicates() {
        let s = Settings.fromJSON(Data(#"{"taskbar_metrics":["cpu","cpu","ram","net"]}"#.utf8))
        XCTAssertEqual(s.taskbarMetrics, [.cpu, .ram])
    }

    func testRoundTrip() {
        var s = Settings()
        s.beta = true
        s.widgetPos = Point(x: 10, y: 20)
        XCTAssertEqual(Settings.fromJSON(s.toJSON()), s)
    }

    func testDataSendingRules() {
        var s = Settings()
        XCTAssertTrue(s.maySendData(needsConsent: false))
        XCTAssertFalse(s.maySendData(needsConsent: true))
        s.consent = .granted
        XCTAssertTrue(s.maySendData(needsConsent: true))
        s.shareData = false
        XCTAssertFalse(s.maySendData(needsConsent: false))
    }

    func testPicks() {
        var l: [Metric] = [.cpu, .ram]
        XCTAssertFalse(Picks.toggle(&l, .net))
        XCTAssertTrue(Picks.isDisabled(l, .net))
        XCTAssertTrue(Picks.toggle(&l, .cpu))
        XCTAssertEqual(l, [.ram])
        XCTAssertTrue(Picks.toggle(&l, .net))
        XCTAssertEqual(l, [.ram, .net])
    }
}

final class AlertTests: XCTestCase {
    func snap(_ at: UInt64, cpu: Double = 10, memUsedGB: Double = 4) -> Snapshot {
        Snapshot(at: at, cpuPercent: cpu, memUsed: UInt64(memUsedGB * Double(GB)), memTotal: 16 * GB)
    }

    func testMemoryFiresOnceAndRearms() {
        var e = AlertEngine()
        let c = Settings()
        XCTAssertTrue(e.evaluate(snap(0, memUsedGB: 14), c).contains { $0.kind == .memory })
        XCTAssertTrue(e.evaluate(snap(3, memUsedGB: 14), c).isEmpty)
        XCTAssertTrue(e.evaluate(snap(6, memUsedGB: 4), c).isEmpty)
        // Re-armed, but the cool-down still holds.
        XCTAssertTrue(e.evaluate(snap(9, memUsedGB: 14), c).isEmpty)
        _ = e.evaluate(snap(12, memUsedGB: 4), c)
        XCTAssertTrue(e.evaluate(snap(15 + AlertLimits.cooldownSecs, memUsedGB: 14), c).isEmpty == false)
    }

    func testExactlyAtLimitDoesNotFire() {
        var e = AlertEngine()
        XCTAssertTrue(e.evaluate(snap(0, memUsedGB: 12.8), Settings()).isEmpty)
    }

    func testCPUNeedsOneMinute() {
        var e = AlertEngine()
        let c = Settings()
        var fired = false
        for t in stride(from: UInt64(0), through: 57, by: 3) {
            fired = fired || !e.evaluate(snap(t, cpu: 95), c).isEmpty
        }
        XCTAssertFalse(fired)
        XCTAssertTrue(e.evaluate(snap(60, cpu: 95), c).contains { $0.kind == .cpu })
    }

    func testSleepGapResetsSustain() {
        var e = AlertEngine()
        let c = Settings()
        _ = e.evaluate(snap(0, cpu: 95), c)
        // Woke up 10 minutes later: the gap must not count as sustained load.
        XCTAssertTrue(e.evaluate(snap(600, cpu: 95), c).isEmpty)
    }

    func testSpikesOffByDefault() {
        var e = AlertEngine()
        let c = Settings()
        _ = e.evaluate(snap(0, memUsedGB: 2), c)
        XCTAssertFalse(e.evaluate(snap(30, memUsedGB: 9), c).contains { $0.kind == .memorySpike })
    }

    func testMemorySpikeWhenOn() {
        var e = AlertEngine()
        var c = Settings()
        c.memSpike = true
        c.memAlert = false
        _ = e.evaluate(snap(0, memUsedGB: 2), c)
        XCTAssertTrue(e.evaluate(snap(30, memUsedGB: 6), c).contains { $0.kind == .memorySpike })
    }

    func testShouldNotify() {
        var c = Settings()
        XCTAssertTrue(shouldNotify(c, now: 10, pausedUntil: nil))
        XCTAssertFalse(shouldNotify(c, now: 10, pausedUntil: 20))
        XCTAssertTrue(shouldNotify(c, now: 20, pausedUntil: 20))
        c.notifications = false
        XCTAssertFalse(shouldNotify(c, now: 10, pausedUntil: nil))
    }

    func testZeroTotalsAreSafe() {
        XCTAssertEqual(Snapshot().memPercent, 0)
        XCTAssertEqual(Volume(id: "/", label: "x", free: 5, total: 0).usedPercent, 0)
        XCTAssertEqual(Volume(id: "/", label: "x", free: 10, total: 5).usedPercent, 0)
    }
}

final class SpikeTests: XCTestCase {
    func snap(_ at: UInt64, freeGB: Double) -> Snapshot {
        Snapshot(at: at, volumes: [Volume(id: "/", label: "Macintosh HD", free: UInt64(freeGB * Double(GB)), total: 500 * GB)])
    }

    func testNamesTheFolder() {
        var d = SpikeDetector()
        let c = Settings()
        _ = d.check(snap(0, freeGB: 100), c)
        d.record(Growth(at: 10, volume: "/", folder: "/Users/arif/Downloads", bytes: 900_000_000))
        d.record(Growth(at: 12, volume: "/", folder: "/Users/arif/Downloads/sub", bytes: 300_000_000))
        let r = d.check(snap(15, freeGB: 98.8), c)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r.first?.1.folder, "/Users/arif/Downloads")
        XCTAssertTrue(r.first?.0.title.hasPrefix("Downloads grew by") ?? false)
        // Same drop doesn't fire twice.
        XCTAssertTrue(d.check(snap(18, freeGB: 98.8), c).isEmpty)
    }

    func testBelowLimitNoAlert() {
        var d = SpikeDetector()
        _ = d.check(snap(0, freeGB: 100), Settings())
        XCTAssertTrue(d.check(snap(10, freeGB: 99.5), Settings()).isEmpty)
    }

    func testNoGrowthRecordsMeansNoFolder() {
        var d = SpikeDetector()
        _ = d.check(snap(0, freeGB: 100), Settings())
        let r = d.check(snap(10, freeGB: 97), Settings())
        XCTAssertNil(r.first?.1.folder)
    }

    func testIgnoredFolderIsCaseInsensitive() {
        var d = SpikeDetector()
        var c = Settings()
        c.ignoredFolders = ["/users/ARIF/downloads"]
        _ = d.check(snap(0, freeGB: 100), c)
        d.record(Growth(at: 5, volume: "/", folder: "/Users/arif/Downloads", bytes: 2 * GB))
        XCTAssertTrue(d.check(snap(10, freeGB: 98), c).isEmpty)
    }

    func testOldDropOutsideWindowIgnored() {
        var d = SpikeDetector()
        let c = Settings()
        _ = d.check(snap(0, freeGB: 100), c)
        _ = d.check(snap(30, freeGB: 99.4), c)
        XCTAssertTrue(d.check(snap(60, freeGB: 98.8), c).isEmpty)
    }

    func testOffSwitch() {
        var d = SpikeDetector()
        var c = Settings()
        c.storageSpike = false
        _ = d.check(snap(0, freeGB: 100), c)
        XCTAssertTrue(d.check(snap(10, freeGB: 90), c).isEmpty)
    }

    func testPathHelpers() {
        XCTAssertTrue(PathUtil.isWithin("/a/b/c", "/a/b"))
        XCTAssertFalse(PathUtil.isWithin("/a/bc", "/a/b"))
        XCTAssertEqual(PathUtil.ancestors("/a/b"), ["/a", "/a/b"])
        XCTAssertEqual(PathUtil.lastSegment("/a/b/"), "b")
    }
}

final class OtherTests: XCTestCase {
    func testConsent() {
        XCTAssertFalse(ConsentRules.needsConsent(region: "IN", timeZone: "Asia/Kolkata"))
        XCTAssertTrue(ConsentRules.needsConsent(region: "de", timeZone: "Asia/Kolkata"))
        XCTAssertTrue(ConsentRules.needsConsent(region: "US", timeZone: "Europe/London"))
        XCTAssertTrue(ConsentRules.needsConsent(region: "UK", timeZone: nil))
        XCTAssertFalse(ConsentRules.needsConsent(region: nil, timeZone: nil))
        XCTAssertFalse(ConsentRules.needsConsent(region: "CH", timeZone: "Europe/Zurich"))
    }

    func testVersionParsing() {
        XCTAssertEqual(Version("v2026.12.19")?.display, "2026.12.19")
        XCTAssertEqual(Version("2026.12.19.3")?.build, 3)
        XCTAssertEqual(Version("2026.12.19-beta")?.build, 0)
        XCTAssertNil(Version("2026.13.01"))
        XCTAssertNil(Version("1.2"))
        XCTAssertNil(Version("2026..19"))
        XCTAssertEqual(Version("2026.12.19.3")?.bundleVersion, "2026121903")
    }

    func testChooseUpdate() {
        let cur = Version("2026.12.19")!
        let rels = [Release(tag: "v2026.12.20", prerelease: true), Release(tag: "v2026.12.18", prerelease: false),
                    Release(tag: "v2026.12.21", prerelease: false, draft: true), Release(tag: "garbage", prerelease: false)]
        XCTAssertNil(chooseUpdate(current: cur, releases: rels, beta: false))
        XCTAssertEqual(chooseUpdate(current: cur, releases: rels, beta: true)?.tag, "v2026.12.20")
    }

    func testActivityLog() {
        let a = Entry(id: 1, kind: .cpu, at: 10, title: "t", details: [Detail("k", "line1\nline2")])
        let b = Entry(id: 2, kind: .storageSpike, at: 20, title: "s", details: [])
        let text = ActivityLog.serialize([b, a]) + "broken line\n"
        let back = ActivityLog.parse(text)
        XCTAssertEqual(back, [b, a])
        XCTAssertEqual(ActivityLog.filter(back, "storage"), [b])
        XCTAssertEqual(ActivityLog.nextID(back), 3)
        XCTAssertEqual(ActivityLog.nextID([]), 1)
        XCTAssertEqual(ActivityLog.trim(back, now: ActivityLog.maxAgeSecs + 15), [b])
    }

    func testFutureEntriesDropped() {
        let now: UInt64 = 1_000_000
        let v = [Entry(id: 2, kind: .cpu, at: now + ActivityLog.maxFutureSecs + 1, title: "f", details: []),
                 Entry(id: 1, kind: .cpu, at: now - 5, title: "p", details: [])]
        XCTAssertEqual(ActivityLog.trim(v, now: now).map(\.id), [1])
        XCTAssertTrue(ActivityLog.trim([Entry(id: 3, kind: .cpu, at: .max, title: "x", details: [])], now: .max).count == 1)
    }

    func testStorageRepeatWithinADay() {
        func full(_ at: UInt64, _ vol: String) -> Alert {
            Alert(kind: .storage, at: at, title: "x", details: [Detail("Volume", vol)])
        }
        let log = [Entry(id: 1, alert: full(1000, "Macintosh HD"))]
        XCTAssertTrue(ActivityLog.isRepeat(log, full(5000, "Macintosh HD")))
        XCTAssertFalse(ActivityLog.isRepeat(log, full(5000, "Backup")))
        XCTAssertFalse(ActivityLog.isRepeat(log, full(1000 + ActivityLog.storageRepeatSecs + 1, "Macintosh HD")))
        var cpu = full(5000, "Macintosh HD")
        cpu.kind = .cpu
        XCTAssertFalse(ActivityLog.isRepeat(log, cpu))
    }

    func testTelemetryFilter() {
        let ev = TelemetryEvent(name: "alert_shown", props: [
            "kind": .text("storage_spike"),
            "folder": .text("/Users/arif"),
            "answer": .text("/Users/arif"),
            "site": .text("4111111111111111"),
            "self_mem_mb": .num(.nan),
            "enabled": .bool(true),
        ])
        let f = Telemetry.filter(ev)
        XCTAssertEqual(f?.props, ["kind": .text("storage_spike"), "enabled": .bool(true)])
        XCTAssertNil(Telemetry.filter(TelemetryEvent(name: "file_opened", props: [:])))
        XCTAssertTrue(Telemetry.safeText("2026.12.19"))
    }

    func testRatesAndFormat() {
        XCTAssertEqual(Rates.perSecond(prev: 10, now: 5, secs: 3), 0)
        XCTAssertEqual(Rates.perSecond(prev: 0, now: 300, secs: 3), 100)
        XCTAssertEqual(Rates.cpuPercent(idlePrev: 0, totalPrev: 0, idleNow: 25, totalNow: 100), 75)
        XCTAssertEqual(Rates.cpuPercent(idlePrev: 5, totalPrev: 100, idleNow: 5, totalNow: 100), 0)
        XCTAssertEqual(Format.bytes(512), "512 B")
        XCTAssertEqual(Format.window(30), "30 seconds")
        XCTAssertEqual(Format.window(60), "1 minute")
        XCTAssertEqual(Format.percent(.nan), "0%")
    }
}

final class ProcessTests: XCTestCase {
    private func p(_ pid: Int32, _ name: String, _ cpu: Double, _ mem: UInt64) -> ProcSample {
        ProcSample(pid: pid, name: name, cpuSecs: cpu, mem: mem)
    }

    func testMemoryGroupsByNameAndKeepsFive() {
        let now = [p(1, "Safari", 0, 300), p(2, "safari", 0, 400), p(3, "Xcode", 0, 500),
                   p(4, "a", 0, 10), p(5, "b", 0, 20), p(6, "c", 0, 30), p(7, "d", 0, 40),
                   ProcSample(pid: 8, name: "WindowServer", cpuSecs: nil, mem: nil)]
        let t = Processes.topMemory(now, 5)
        XCTAssertEqual(t.count, 5)
        XCTAssertEqual(t[0].name, "Safari"); XCTAssertEqual(t[0].count, 2); XCTAssertEqual(t[0].value, 700)
        XCTAssertEqual(Processes.label(t[0]), "Safari (2)")
        XCTAssertFalse(t.contains { $0.name == "WindowServer" })
    }

    func testCPUIsShareOfTheWholeMac() {
        let before = [p(1, "game", 10, 0), p(2, "idle", 5, 0), p(3, "x", 1, 0)]
        let now = [p(1, "game", 12, 0), p(2, "idle", 5, 0), p(3, "x", 1.4, 0)]
        let t = Processes.topCPU(before: before, now: now, elapsed: 1, cores: 4, 3)
        XCTAssertEqual(t.map(\.name), ["game", "x"])
        XCTAssertEqual(t[0].value, 50, accuracy: 1e-9)
        XCTAssertEqual(t[1].value, 10, accuracy: 1e-9)
    }

    func testCPUSkipsNewReusedAndUnreadable() {
        let before = [p(1, "old", 1, 0), p(2, "keep", 1, 0)]
        let now = [p(1, "new", 9, 0), p(2, "keep", 2, 0), p(3, "started", 5, 0), ProcSample(pid: 4, name: "root", cpuSecs: nil, mem: nil)]
        XCTAssertEqual(Processes.topCPU(before: before, now: now, elapsed: 1, cores: 1, 3).map(\.name), ["keep"])
        XCTAssertTrue(Processes.topCPU(before: before, now: now, elapsed: 0, cores: 1, 3).isEmpty)
        XCTAssertTrue(Processes.topCPU(before: [p(1, "a", 5, 0)], now: [p(1, "a", 4, 0)], elapsed: 1, cores: 1, 3).isEmpty)
    }
}

final class SpikeRepeatTests: XCTestCase {
    private func snap(_ at: UInt64, _ freeGB: UInt64) -> Snapshot {
        Snapshot(at: at, volumes: [Volume(id: "/Volumes/GoogleDrive", label: "Google Drive", free: freeGB * GB, total: 100 * GB)])
    }

    func testCloudCacheWavesAlertOnce() {
        let cfg = Settings()
        var d = SpikeDetector()
        XCTAssertTrue(d.check(snap(0, 50), cfg).isEmpty)
        XCTAssertEqual(d.check(snap(3, 48), cfg).count, 1)
        var t: UInt64 = 6
        for _ in 0..<3 {
            XCTAssertTrue(d.check(snap(t, 50), cfg).isEmpty)
            XCTAssertTrue(d.check(snap(t + 3, 48), cfg).isEmpty)
            t += 6
        }
        XCTAssertEqual(d.check(snap(t, 46), cfg).count, 1)
        let later = t + SpikeLimits.repeatSecs + 3
        XCTAssertTrue(d.check(snap(later, 48), cfg).isEmpty)
        XCTAssertEqual(d.check(snap(later + 3, 45), cfg).count, 1)
    }
}

final class WriterTests: XCTestCase {
    func s(_ pid: Int32, _ name: String, _ written: UInt64) -> IoSample {
        IoSample(pid: pid, start: UInt64(pid) * 10, name: name, written: written)
    }

    func testNamesTheBiggestWriterInTheWindow() {
        var t = WriteTracker()
        t.record(at: 0, [s(1, "Safari", 5 * GB), s(2, "Xcode", GB)], windowSecs: 30)
        t.record(at: 10, [s(1, "Safari", 6 * GB), s(2, "Xcode", GB)], windowSecs: 30)
        t.record(at: 20, [s(1, "Safari", 7 * GB), s(2, "Xcode", GB + 100)], windowSecs: 30)
        let w = t.likely(from: 0, drop: 2 * GB)
        XCTAssertEqual(w?.name, "Safari")
        XCTAssertEqual(w?.written, 2 * GB)
        XCTAssertNil(w?.also)
    }

    func testWritesBeforeTheWindowDontCount() {
        var t = WriteTracker()
        t.record(at: 0, [s(1, "a", 0), s(2, "b", 0)], windowSecs: 30)
        t.record(at: 10, [s(1, "a", 10 * GB), s(2, "b", 0)], windowSecs: 30)
        t.record(at: 40, [s(1, "a", 10 * GB), s(2, "b", 2 * GB)], windowSecs: 30)
        XCTAssertEqual(t.likely(from: 10, drop: 2 * GB)?.name, "b")
    }

    func testTooLittleNamesNobody() {
        var t = WriteTracker()
        t.record(at: 0, [s(1, "a", 0)], windowSecs: 30)
        t.record(at: 20, [s(1, "a", GB / 4)], windowSecs: 30)
        XCTAssertNil(t.likely(from: 0, drop: 2 * GB))
    }

    func testHelpersAddUpAndSecondIsMentioned() {
        var t = WriteTracker()
        t.record(at: 0, [s(1, "Google Chrome Helper", 0), s(2, "google chrome helper", 0), s(3, "x", 0)], windowSecs: 30)
        t.record(at: 20, [s(1, "Google Chrome Helper", GB), s(2, "google chrome helper", GB / 2), s(3, "x", GB)], windowSecs: 30)
        let w = t.likely(from: 0, drop: 2 * GB)
        XCTAssertEqual(w?.name, "Google Chrome Helper")
        XCTAssertEqual(w?.count, 2)
        XCTAssertEqual(w?.written, GB + GB / 2)
        XCTAssertEqual(w?.also?.name, "x")
    }

    func testStartedInWindowCountsFromZeroAndQuitStillCounts() {
        var t = WriteTracker()
        t.record(at: 0, [s(1, "a", 3 * GB)], windowSecs: 30)
        t.record(at: 10, [s(1, "a", 3 * GB), s(9, "installer", 2 * GB)], windowSecs: 30)
        t.record(at: 20, [s(1, "a", 3 * GB)], windowSecs: 30)
        XCTAssertEqual(t.likely(from: 0, drop: 2 * GB)?.name, "installer")
    }

    func testReusedPidIsANewProcess() {
        var t = WriteTracker()
        t.record(at: 0, [IoSample(pid: 5, start: 1, name: "old", written: 50 * GB)], windowSecs: 30)
        t.record(at: 20, [IoSample(pid: 5, start: 2, name: "new", written: 2 * GB)], windowSecs: 30)
        XCTAssertEqual(t.likely(from: 0, drop: 2 * GB)?.name, "new")
    }

    func testKernelIsNeverNamed() {
        var t = WriteTracker()
        t.record(at: 0, [s(0, "kernel_task", 0), s(1, "app", 0)], windowSecs: 30)
        t.record(at: 20, [s(0, "kernel_task", 9 * GB), s(1, "app", 2 * GB)], windowSecs: 30)
        XCTAssertEqual(t.likely(from: 0, drop: 2 * GB)?.name, "app")
    }

    func testNeedsTwoReadingsAndCounterBackwards() {
        var t = WriteTracker()
        XCTAssertNil(t.likely(from: 0, drop: GB))
        t.record(at: 0, [s(1, "a", 5 * GB)], windowSecs: 30)
        XCTAssertNil(t.likely(from: 0, drop: GB))
        t.record(at: 20, [s(1, "a", GB)], windowSecs: 30)
        XCTAssertNil(t.likely(from: 0, drop: GB))
    }

    func testMemoryBoundedForLongWindows() {
        var t = WriteTracker()
        for i in UInt64(0)..<1000 { t.record(at: i * 3, [s(1, "a", i * GB)], windowSecs: 300) }
        XCTAssertLessThanOrEqual(t.count, Int(WriterLimits.readingsPerWindow) + 3)
        let w = t.likely(from: 999 * 3 - 300, drop: GB)
        XCTAssertNotNil(w)
        XCTAssertGreaterThanOrEqual(w?.written ?? 0, 100 * GB)
        XCTAssertLessThanOrEqual(w?.written ?? 0, 112 * GB)
    }

    func testShortWindowKeepsEveryTick() {
        var t = WriteTracker()
        for i in UInt64(0)..<20 { t.record(at: i * 3, [s(1, "a", i * GB)], windowSecs: 30) }
        XCTAssertEqual(t.likely(from: 27, drop: GB)?.written, 10 * GB)
    }

    func testClockBackwardsStartsOver() {
        var t = WriteTracker()
        t.record(at: 100, [s(1, "a", 0)], windowSecs: 30)
        t.record(at: 50, [s(1, "a", 5 * GB)], windowSecs: 30)
        XCTAssertEqual(t.count, 1)
    }
}

final class SpikeAppTests: XCTestCase {
    func snap(_ at: UInt64, freeGB: Double) -> Snapshot {
        Snapshot(at: at, volumes: [Volume(id: "/", label: "Macintosh HD", free: UInt64(freeGB * Double(GB)), total: 500 * GB)])
    }

    func io(_ pid: Int32, _ name: String, _ gb: Double) -> IoSample {
        IoSample(pid: pid, start: 1, name: name, written: UInt64(gb * Double(GB)))
    }

    func testLikelyAppNamed() {
        var d = SpikeDetector()
        let c = Settings()
        d.recordWrites(at: 0, [io(1, "Steam", 10), io(2, "Xcode", 1)], c)
        _ = d.check(snap(0, freeGB: 100), c)
        d.record(Growth(at: 10, volume: "/", folder: "/Users/arif/Library/Steam", bytes: 2 * GB))
        d.recordWrites(at: 20, [io(1, "Steam", 12.1), io(2, "Xcode", 1)], c)
        let r = d.check(snap(20, freeGB: 98), c)
        XCTAssertEqual(r.count, 1)
        XCTAssertNil(r.first?.1.app)
        XCTAssertEqual(r.first?.1.likely?.name, "Steam")
        XCTAssertEqual(r.first?.1.appLine, "Likely Steam.")
        let details = r.first?.0.details ?? []
        XCTAssertEqual(details.first { $0.label == "Likely written by" }?.value, "Steam, wrote 2.1 GB in this time")
        XCTAssertTrue(details.contains { $0.label == "How we know" })
        XCTAssertFalse(details.contains { $0.label == "Written by" })
    }

    func testLikelyAppEvenWithoutFolder() {
        var d = SpikeDetector()
        let c = Settings()
        d.recordWrites(at: 0, [io(1, "Time Machine", 0)], c)
        _ = d.check(snap(0, freeGB: 100), c)
        d.recordWrites(at: 20, [io(1, "Time Machine", 3)], c)
        let r = d.check(snap(20, freeGB: 97), c)
        XCTAssertNil(r.first?.1.folder)
        XCTAssertEqual(r.first?.1.likely?.name, "Time Machine")
    }

    func testExactAppWins() {
        var d = SpikeDetector()
        let c = Settings()
        d.recordWrites(at: 0, [io(1, "other", 0)], c)
        _ = d.check(snap(0, freeGB: 100), c)
        d.record(Growth(at: 5, volume: "/", folder: "/Users/arif/Downloads", bytes: 2 * GB, app: "Safari"))
        d.recordWrites(at: 20, [io(1, "other", 5)], c)
        let r = d.check(snap(20, freeGB: 98), c)
        XCTAssertNil(r.first?.1.likely)
        XCTAssertEqual(r.first?.1.appLine, "Written by Safari.")
        XCTAssertTrue(r.first?.0.details.contains(Detail("Written by", "Safari")) ?? false)
    }

    func testSmallWritersFallBackToFolderOnly() {
        var d = SpikeDetector()
        let c = Settings()
        d.recordWrites(at: 0, [io(1, "a", 0)], c)
        _ = d.check(snap(0, freeGB: 100), c)
        d.record(Growth(at: 5, volume: "/", folder: "/Users/arif/Downloads", bytes: 2 * GB))
        d.recordWrites(at: 20, [io(1, "a", 0.3)], c)
        let r = d.check(snap(20, freeGB: 98), c)
        XCTAssertEqual(r.first?.1.folder, "/Users/arif/Downloads")
        XCTAssertNil(r.first?.1.likely)
        XCTAssertNil(r.first?.1.appLine)
        XCTAssertTrue(r.first?.0.details.contains(Detail("Written by", "Unknown app")) ?? false)
    }

    func testSleepGapForgetsWriteTotals() {
        var d = SpikeDetector()
        let c = Settings()
        d.recordWrites(at: 0, [io(1, "a", 0)], c)
        _ = d.check(snap(0, freeGB: 100), c)
        d.recordWrites(at: 3600, [io(1, "a", 50)], c)
        _ = d.check(snap(3600, freeGB: 100), c)
        XCTAssertLessThanOrEqual(d.writes.count, 1)
    }
}
