import XCTest
@testable import MonitorCore

private let MB: UInt64 = 1024 * 1024
private let GB: UInt64 = 1024 * MB
/// A round 15-minute mark.
private let T: UInt64 = 900 * 2_000_000

/// The history of what each app used, and the graphs made from it.
final class UsageChartTests: XCTestCase {
    private func p(_ pid: Int32, _ name: String, cpu: Double = 0, mem: UInt64 = 0, wrote: UInt64 = 0) -> UsageReading {
        UsageReading(pid: pid, start: UInt64(pid), name: name, cpuSecs: cpu, mem: mem, written: wrote)
    }

    private func root(_ free: UInt64, _ swap: UInt64 = 0) -> [DriveNow] { [DriveNow(id: "/", free: free, swap: swap)] }

    private func took(_ h: UsageHistory, _ b: UsageBucket?, _ app: String) -> Double {
        b?.drives.first?.took.first { h.name($0.app) == app }?.amount ?? 0
    }

    // MARK: History

    func testAMinuteAddsUpByApp() {
        var h = UsageHistory()
        XCTAssertTrue(h.record(at: T, memUsed: 9 * GB, cores: 4, drives: root(50 * GB, GB),
                               procs: [p(1, "java", mem: GB), p(2, "Java", mem: 2 * GB), p(3, "idle", mem: MB)]))
        for i in 1...6 as ClosedRange<UInt64> {
            h.cpu(40)
            // Both java processes: 60 s of CPU each in 60 s on 4 cores = 50%.
            let secs = Double(i) * 10
            let done = h.record(at: T + i * 10, memUsed: 10 * GB, cores: 4, drives: root(47 * GB, 3 * GB),
                                procs: [p(1, "java", cpu: secs, mem: GB, wrote: GB * i / 6), p(2, "Java", cpu: secs, mem: 2 * GB), p(3, "idle", mem: MB)])
            XCTAssertEqual(done, i == 6)
        }
        let m = h.fine.last
        XCTAssertEqual(m?.cpuApps.count, 1)
        XCTAssertEqual(h.name(m?.cpuApps.first?.app ?? -1), "java")
        XCTAssertEqual(m?.cpu ?? 0, 50, accuracy: 0.01, "never less than its apps")
        XCTAssertEqual(m?.memApps.map(\.amount), [Double(3 * GB)], "the small one isn't kept")
        XCTAssertEqual(took(h, m, "macOS swap files"), Double(2 * GB))
        XCTAssertEqual(took(h, m, "java"), Double(GB), accuracy: Double(MB))
    }

    func testAnAppNeverGetsMoreThanItWroteOrThanWasLost() {
        let g = Double(GB)
        var w: [Int: Double] = [1: 6 * g, 2: 2 * g]
        let a = UsageHistory.split(lost: 4 * g, swap: 0, written: &w)
        XCTAssertEqual(a.reduce(0) { $0 + $1.amount }, 4 * g)
        XCTAssertTrue(a.contains(AppUse(1, 3 * g)))
        let b = UsageHistory.split(lost: 100 * g, swap: 0, written: &w)
        XCTAssertEqual(b.reduce(0) { $0 + $1.amount }, 4 * g, "the other drive gets what is left")
        var one: [Int: Double] = [1: 9]
        XCTAssertTrue(UsageHistory.split(lost: -5, swap: 0, written: &one).isEmpty)
        XCTAssertEqual(UsageHistory.split(lost: -5, swap: -5, written: &one), [AppUse(UsageHistory.swapID, -5)])
    }

    func testReusedPidsGapsAndAClockSetBack() {
        var h = UsageHistory()
        _ = h.record(at: T, memUsed: GB, cores: 1, drives: root(9 * GB), procs: [p(1, "old", cpu: 500, wrote: 90 * GB)])
        var new = p(1, "setup", cpu: 6, wrote: 2 * GB)
        new.start = 77
        _ = h.record(at: T + 10, memUsed: GB, cores: 1, drives: root(7 * GB), procs: [new])
        for i in 2...6 as ClosedRange<UInt64> { _ = h.record(at: T + i * 10, memUsed: GB, cores: 1, drives: root(7 * GB), procs: []) }
        XCTAssertEqual(took(h, h.fine.last, "setup"), Double(2 * GB))
        XCTAssertEqual(took(h, h.fine.last, "old"), 0)
        XCTAssertEqual(h.fine.last?.cpuApps.first?.amount ?? 0, 10, accuracy: 0.01)
        // Asleep for an hour: nobody is blamed for what happened then.
        XCTAssertTrue(h.record(at: T + 3660, memUsed: GB, cores: 1, drives: root(GB), procs: [p(1, "old", cpu: 900, wrote: 99 * GB)]))
        XCTAssertEqual(h.fine.last?.drives.first?.took, [])
        XCTAssertEqual(h.fine.last?.cpuApps, [])
        // The clock is set back: what would be in the future goes.
        _ = h.record(at: T + 65, memUsed: GB, cores: 1, drives: root(GB), procs: [])
        XCTAssertEqual(h.fine.map(\.at), [T, T + 60, T + 65])
        XCTAssertTrue(zip(h.coarse, h.coarse.dropFirst()).allSatisfy { $0.at < $1.at })
    }

    func testAWeekStaysSmallAndKeepsThePeaks() throws {
        var h = UsageHistory()
        for i in 0..<(9 * 24 * 60) as Range<UInt64> {
            let mem = i % 15 == 7 ? 9 * GB : GB
            _ = h.record(at: T + i * 60, memUsed: mem, cores: 4, drives: root(50 * GB), procs: [p(1, "app\(i / 500)", cpu: Double(i), mem: mem)])
        }
        XCTAssertEqual(h.fine.count, UsageHistory.fineKeep)
        XCTAssertEqual(h.coarse.count, UsageHistory.coarseKeep)
        XCTAssertTrue(h.coarse.dropLast().allSatisfy { $0.mem == Double(9 * GB) }, "a short peak isn't averaged away")
        let data = try XCTUnwrap(h.save())
        XCTAssertLessThan(data.count, 400_000)
        XCTAssertLessThanOrEqual(h.names.count, 24, "old names are forgotten")
        XCTAssertEqual(h.name(h.fine.last?.memApps.first?.app ?? -1), "app25", "still right after the names moved")
    }

    func testFileRoundTripAndDamage() throws {
        var h = UsageHistory()
        _ = h.record(at: T, memUsed: GB, cores: 1, drives: root(9 * GB), procs: [p(1, "a", mem: GB)])
        _ = h.record(at: T + 60, memUsed: GB, cores: 1, drives: root(8 * GB), procs: [p(1, "a", cpu: 30, mem: GB, wrote: GB)])
        let data = try XCTUnwrap(h.save())
        let back = try XCTUnwrap(UsageHistory.load(data, now: T + 100))
        XCTAssertEqual(back.fine, h.fine)
        XCTAssertEqual(back.coarse, h.coarse)
        XCTAssertEqual(back.names, h.names)
        XCTAssertEqual(UsageHistory.load(data, now: T + 30 * 24 * 3600)?.coarse, [], "too old")
        XCTAssertEqual(UsageHistory.load(data, now: T - 5)?.fine, [], "from the future")
        for bad in ["", "{", "[]", "{\"version\":9,\"names\":[],\"fine\":[],\"coarse\":[]}"] {
            XCTAssertNil(UsageHistory.load(Data(bad.utf8), now: T))
        }
        XCTAssertNil(UsageHistory.load(data.prefix(data.count / 2), now: T))
        // A name number that isn't in the table.
        let text = String(decoding: data, as: UTF8.self)
        let bad = text.replacingOccurrences(of: "\"memApps\":[[1,", with: "\"memApps\":[[99,")
        XCTAssertNotEqual(bad, text)
        XCTAssertEqual(UsageHistory.load(Data(bad.utf8), now: T + 100)?.fine, [])
    }

    func testNetworkUseAddsUpByApp() throws {
        let mb = Double(MB)
        var h = UsageHistory()
        h.net(down: 9e9, up: 9e9) // Before the start: not counted.
        h.netApps(["Safari": 5e9])
        _ = h.record(at: T, memUsed: GB, cores: 1, drives: [], procs: [])
        XCTAssertEqual(h.fine.first?.net, NetMoved())
        for i in 1...6 as ClosedRange<UInt64> {
            h.net(down: 3 * mb, up: mb)
            h.net(down: .nan, up: 1)
            h.netApps(["Safari": 20 * mb, "tiny": 100, "odd": .infinity])
            _ = h.record(at: T + i * 10, memUsed: GB, cores: 1, drives: [], procs: [])
        }
        let n = try XCTUnwrap(h.fine.last?.net)
        XCTAssertEqual([n.down, n.up], [180 * mb, 60 * mb])
        XCTAssertEqual(n.apps.map(\.amount), [120 * mb], "the small one isn't kept")
        XCTAssertEqual(h.name(n.apps.first?.app ?? -1), "Safari")
        // The next minute adds up in the 15-minute bucket. The apps never
        // get more than went over the network.
        h.net(down: mb, up: 0)
        h.netApps(["Safari": 900 * mb])
        _ = h.record(at: T + 120, memUsed: GB, cores: 1, drives: [], procs: [])
        let c = try XCTUnwrap(h.coarse.last?.net)
        XCTAssertEqual([c.down, c.up], [240 * mb, 60 * mb])
        XCTAssertEqual(c.apps.first?.amount ?? 0, 180 * mb, accuracy: 1)
        // After a gap nothing is counted.
        h.net(down: mb, up: 0)
        h.netApps(["Safari": 900 * mb])
        _ = h.record(at: T + 4000, memUsed: GB, cores: 1, drives: [], procs: [])
        XCTAssertEqual(h.fine.last?.net, NetMoved())
        // The file gives it all back; a wrong name number is dropped.
        let data = try XCTUnwrap(h.save())
        let back = try XCTUnwrap(UsageHistory.load(data, now: T + 4000))
        XCTAssertEqual(back.fine, h.fine)
        XCTAssertEqual(back.coarse, h.coarse)
        let text = String(decoding: data, as: UTF8.self)
        let bad = text.replacingOccurrences(of: "\"apps\":[[1,", with: "\"apps\":[[99,")
        XCTAssertNotEqual(bad, text)
        XCTAssertLessThan(UsageHistory.load(Data(bad.utf8), now: T + 4000)?.fine.count ?? 99, h.fine.count)
    }

    /// A file from before the network was recorded still loads.
    func testAnOlderFileHasNoNetworkUse() throws {
        let old = "{\"version\":1,\"names\":[\"macOS swap files\"],\"coarse\":[],\"fine\":["
            + "{\"at\":\(T),\"cpu\":1,\"cpuApps\":[],\"mem\":5,\"memApps\":[],\"drives\":[]},"
            + "{\"at\":\(T + 60),\"cpu\":1,\"cpuApps\":[],\"mem\":5,\"memApps\":[],\"drives\":[]}]}"
        let h = try XCTUnwrap(UsageHistory.load(Data(old.utf8), now: T + 60))
        XCTAssertEqual(h.fine.count, 2)
        XCTAssertNil(h.fine[0].net)
        var colors = LayerColors()
        XCTAssertNil(UsageChart.make(h, colors: &colors, .network, .hour, now: T + 60), "not shown as zero use")
        XCTAssertNotNil(UsageChart.make(h, colors: &colors, .cpu, .hour, now: T + 60))
    }

    func testWhatEachProcessMovedBetweenTwoReadings() {
        func s(_ pid: Int32, _ name: String, _ down: UInt64, _ up: UInt64) -> NetSample { NetSample(pid: pid, name: name, bytesIn: down, bytesOut: up) }
        let before = [s(1, "a", 100, 100), s(2, "b", 500, 0), s(3, "old", 5, 5)]
        let now = [s(1, "a", 300, 50), s(2, "b", 500, 0), s(3, "new", 900, 900), s(4, "c", 70, 0)]
        XCTAssertEqual(NetProcs.moved(before: before, now: now), [1: 200], "new ones count from when they were first seen")
        XCTAssertEqual(NetProcs.moved(before: [], now: now), [:])
        XCTAssertEqual(NetProcs.moved(before: [s(1, "a", 0, 0)], now: [s(1, "a", .max, .max)])[1] ?? 0, 2 * Double(UInt64.max), accuracy: 1e6, "no overflow")
    }

    func testAlertsNameTheAppBehindThem() {
        var h = UsageHistory()
        XCTAssertNil(h.cause(memory: true, cores: 4))
        XCTAssertNil(h.cause(memory: false, cores: 4))
        let a = [p(1, "Safari", mem: 3 * GB), p(2, "ollama", mem: GB)]
        _ = h.record(at: T, memUsed: GB, cores: 4, drives: [], procs: a)
        _ = h.record(at: T + 60, memUsed: GB, cores: 4, drives: [], procs: a)
        XCTAssertEqual(h.cause(memory: true, cores: 4), Detail("Uses most", "Safari, 3.0 GB"))
        _ = h.record(at: T + 70, memUsed: GB, cores: 4, drives: [], procs: [a[0], p(2, "ollama", cpu: 20, mem: 10 * GB)])
        XCTAssertEqual(h.cause(memory: true, cores: 4), Detail("Grew most", "ollama, +9.0 GB"))
        XCTAssertNil(h.cause(memory: false, cores: 4), "ten seconds say nothing yet")
        _ = h.record(at: T + 90, memUsed: GB, cores: 4, drives: [], procs: [p(2, "ollama", cpu: 100, mem: 10 * GB)])
        XCTAssertEqual(h.cause(memory: false, cores: 4), Detail("Used most", "ollama, 83%"))
    }

    func testReadingsAreTakenEveryTenSeconds() {
        var h = UsageHistory()
        XCTAssertTrue(h.due(T))
        h.cpu(30)
        h.cpu(.nan)
        _ = h.record(at: T, memUsed: GB, cores: 0, drives: [], procs: [])
        XCTAssertEqual(h.fine.first?.cpu, 30, "no dip to zero at the start")
        XCTAssertFalse(h.due(T + 9))
        XCTAssertTrue(h.due(T + 10))
        XCTAssertTrue(h.due(T - 1))
    }

    /// The work of a busy Mac's reading must not be felt.
    func testRecordingIsQuick() {
        var h = UsageHistory()
        let procs = (0..<500).map { p(Int32($0), "app\($0 % 120)", cpu: 1, mem: 200 * MB, wrote: 5) }
        let start = Date()
        for i in 0..<600 as Range<UInt64> { _ = h.record(at: T + i * 10, memUsed: GB, cores: 8, drives: root(GB), procs: procs) }
        // 100 minutes of readings; generous for slow debug builds.
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    // MARK: Graphs

    /// A Mac with six apps, one minute per step.
    private struct Mac {
        var h = UsageHistory()
        var at = T
        var free = 50 * GB
        var swap = GB
        var used = 10 * GB
        var procs = ["java", "ollama", "Safari", "Xcode", "installer", "tiny"].enumerated().map {
            UsageReading(pid: Int32($0.offset + 1), start: 1, name: $0.element, mem: GB)
        }

        init() { step() }

        mutating func step() {
            _ = h.record(at: at, memUsed: used, cores: 1, drives: [DriveNow(id: "/", free: free, swap: swap)], procs: procs)
            at += 60
        }

        mutating func write(_ i: Int, _ gb: UInt64) {
            procs[i].written += gb * GB
            free -= gb * GB
        }

        func chart(_ m: ChartMetric, _ r: ChartRange = .hour) throws -> UsageChart {
            var c = LayerColors()
            return try XCTUnwrap(UsageChart.make(h, colors: &c, m, r, drive: "/", label: "Macintosh HD", now: at - 60))
        }
    }

    private func end(_ c: UsageChart, _ name: String) -> Double {
        ((c.layers.first { $0.name == name }?.end ?? 0) / Double(GB) * 10).rounded() / 10
    }

    /// The layers less what was freed is always the change of the total.
    private func addsUp(_ c: UsageChart, line: UInt = #line) {
        let sum = c.layers.reduce(0) { $0 + $1.end } - c.freed
        let net = c.metric == .disk ? c.first - c.last : c.last - c.first
        XCTAssertEqual(sum / Double(GB), net / Double(GB), accuracy: 0.06, line: line)
        XCTAssertTrue(c.layers.allSatisfy { $0.values.count == c.times.count && $0.values.allSatisfy { $0 >= 0 } }, line: line)
    }

    func testDiskStacksUpWhoTookTheSpace() throws {
        var mac = Mac()
        mac.step()
        mac.swap += 10 * GB
        mac.free -= 10 * GB
        mac.write(4, 2)
        mac.step()
        mac.free -= GB // Nobody wrote it.
        mac.step()
        for r in ChartRange.allCases {
            let c = try mac.chart(.disk, r)
            XCTAssertTrue(c.layers.allSatisfy { $0.values.first == 0 })
            XCTAssertEqual([end(c, "macOS swap files"), end(c, "installer"), end(c, "Everything else")], [10, 2, 1])
            XCTAssertEqual(c.layers.first?.color, LayerColors.swap)
            addsUp(c)
            let t = c.title(total: 0) { _ in "11:00 AM" }
            XCTAssertEqual(t.title, "Free space shrank by 13.0 GB")
            XCTAssertEqual(t.sub, "Macintosh HD since 11:00 AM. 50.0 GB free then, 37.0 GB now")
            XCTAssertEqual(c.legend().first, LegendRow(color: 0, name: "macOS swap files", value: "+10.0 GB"))
            XCTAssertEqual(c.legend().last?.name, "Everything else")
        }
    }

    func testFreedSpaceComesOff() throws {
        var mac = Mac()
        mac.write(4, 4)
        mac.step()
        mac.free += GB
        mac.step()
        var c = try mac.chart(.disk)
        XCTAssertEqual(end(c, "installer"), 3)
        XCTAssertEqual(c.freed, 0)
        addsUp(c)
        mac.free += 20 * GB
        mac.step()
        mac.write(0, 1)
        mac.step()
        c = try mac.chart(.disk)
        addsUp(c)
        XCTAssertEqual(c.title(total: 0) { _ in "" }.title, "Free space grew by 16.0 GB")
        XCTAssertTrue(c.legend().contains(LegendRow(color: nil, name: "Space freed", value: "\u{2212}17.0 GB")))
        XCTAssertTrue(c.legend().contains { $0.name == "installer" && $0.value == "peak 4.0 GB" })
    }

    func testShrinkingSwapFilesComeOffTheirOwnLayer() throws {
        var mac = Mac()
        mac.swap += 8 * GB; mac.free -= 8 * GB; mac.step()
        addsUp(try mac.chart(.disk))
        mac.swap -= 3 * GB; mac.free += 3 * GB; mac.step()
        addsUp(try mac.chart(.disk))
        mac.swap -= 6 * GB; mac.free += 6 * GB; mac.step()
        let c = try mac.chart(.disk)
        XCTAssertEqual(end(c, "macOS swap files"), 0)
        XCTAssertEqual(c.freed, Double(GB), "one more than they grew here")
        addsUp(c)
    }

    func testMemoryShowsWhatEachAppAdded() throws {
        var mac = Mac()
        mac.procs[1].mem = 10 * GB
        mac.procs[2].mem = 0
        mac.used += 7 * GB // One more GB was given back than Safari's.
        mac.step()
        let c = try mac.chart(.memory)
        XCTAssertEqual(end(c, "ollama"), 9)
        XCTAssertEqual(c.freed, Double(2 * GB))
        addsUp(c)
        let t = c.title(total: 32 * GB) { _ in "9:00 AM" }
        XCTAssertEqual(t.title, "Memory use grew by 7.0 GB")
        XCTAssertEqual(t.sub, "Since 9:00 AM. 10.0 GB in use then, 17.0 GB of 32.0 GB now")
        XCTAssertEqual(c.legend().last?.name, "Other apps freed")
    }

    func testADayOfMemoryEndsAtWhatIsUsedNow() throws {
        var mac = Mac()
        for i in 0..<40 {
            mac.procs[1].mem = i == 20 ? 9 * GB : GB
            mac.used = i == 20 ? 18 * GB : 10 * GB
            mac.step()
        }
        let c = try mac.chart(.memory, .day)
        XCTAssertEqual(c.last, Double(10 * GB))
        XCTAssertEqual(c.layers.first?.peak, Double(8 * GB), "the short spike still shows")
        XCTAssertEqual(c.legend().first?.value, "peak 8.0 GB")
        addsUp(c)
    }

    func testCPUStacksFullUseAndNamesThePeak() throws {
        var mac = Mac()
        for secs in [6.0, 48, 12] {
            mac.procs[0].cpuSecs += secs
            mac.h.cpu(secs / 60 * 100 + 10)
            mac.step()
        }
        let c = try mac.chart(.cpu)
        XCTAssertEqual(c.top, 100)
        XCTAssertEqual(c.tickLabel(50), "50%")
        let t = c.title(total: 0) { "\($0)" }
        XCTAssertEqual(t.title, "CPU peaked at 90%")
        XCTAssertEqual(t.sub, "Mostly java, at \(T + 120)")
        XCTAssertEqual(c.legend().map(\.name), ["java", "Everything else"])
        XCTAssertEqual(c.legend().first?.value, "80%")
    }

    func testNetworkStacksUpWhoMovedTheData() throws {
        var mac = Mac()
        mac.step()
        for (safari, down) in [(2.0, 3.0), (0, 0), (1, 1)] {
            mac.h.netApps(["Safari": safari * Double(GB)])
            mac.h.net(down: down * Double(GB) / 60, up: Double(GB) / 60)
            mac.step()
        }
        for r in ChartRange.allCases {
            let c = try mac.chart(.network, r)
            for l in c.layers {
                XCTAssertEqual(l.values.first, 0)
                XCTAssertEqual(l.values, l.values.sorted(), "it only grows")
            }
            XCTAssertEqual([end(c, "Safari"), end(c, "Everything else")], [3, 4])
            let t = c.title(total: 0) { _ in "9:00 AM" }
            XCTAssertEqual(t.title, "7.0 GB moved over the network")
            XCTAssertEqual(t.sub, "Since 9:00 AM. 4.0 GB downloaded, 3.0 GB uploaded")
            XCTAssertEqual(c.legend().map(\.value), ["3.0 GB", "4.0 GB"])
        }
    }

    func testNetworkWithoutTheAppsOrWithoutAnyUse() throws {
        var mac = Mac()
        mac.step()
        var c = try mac.chart(.network)
        XCTAssertTrue(c.legend().isEmpty)
        XCTAssertEqual(c.title(total: 0) { _ in "" }.title, "No network use")
        XCTAssertEqual([c.tickLabel(0), c.tickLabel(c.top)], ["0 MB", "1 MB"])
        mac.h.net(down: 3 * Double(MB) / 60, up: 0)
        mac.step()
        c = try mac.chart(.network)
        XCTAssertEqual(c.legend().map(\.name), ["All apps together"])
        let top = { (m: Double) in (UsageChart.netTicks(m * Double(MB)).last ?? 0) / Double(MB) }
        XCTAssertEqual([0, 3, 9, 70, 700, 900].map(top), [1, 3, 10, 80, 800, 1024])
        XCTAssertEqual(Suggestions.network.action, .openNetwork)
    }

    func testOnlyTheBiggestGetANameAndColoursStay() throws {
        var mac = Mac()
        for (i, gb) in [5, 4, 3, 2, 1].enumerated() { mac.write(i, UInt64(gb)) }
        mac.step()
        var colors = LayerColors()
        let c = try XCTUnwrap(UsageChart.make(mac.h, colors: &colors, .disk, .hour, drive: "/", now: mac.at - 60))
        XCTAssertEqual(end(c, "Everything else"), 1)
        XCTAssertEqual(c.layers.map(\.color).sorted(), [0, 1, 2, 3, UsageChart.rest])
        // The same app keeps its colour on another tab, whatever its rank.
        mac.procs[2].mem = 9 * GB
        mac.used += 8 * GB
        mac.step()
        let m = try XCTUnwrap(UsageChart.make(mac.h, colors: &colors, .memory, .hour, now: mac.at - 60))
        let of = { (c: UsageChart) in c.layers.first { $0.name == "Safari" }?.color }
        XCTAssertNotNil(of(m))
        XCTAssertEqual(of(m), of(c))
        // And makes way for the swap files.
        XCTAssertEqual(colors.pick([(name: "Xcode", swap: false), (name: "macOS swap files", swap: true)])[1], LayerColors.swap)
    }

    func testNothingYetAMissingDriveAndGaps() throws {
        var mac = Mac()
        var colors = LayerColors()
        XCTAssertNil(UsageChart.make(mac.h, colors: &colors, .cpu, .hour, now: T))
        mac.step()
        XCTAssertNil(UsageChart.make(mac.h, colors: &colors, .disk, .hour, drive: "/Volumes/Gone", now: T + 60))
        XCTAssertNil(UsageChart.make(mac.h, colors: &colors, .cpu, .hour, now: T + 9000), "too old")
        mac.at += 1200
        mac.step()
        mac.step()
        let c = try mac.chart(.cpu)
        XCTAssertEqual(c.breaks, [2])
        XCTAssertEqual(c.title(total: 0) { _ in "x" }.sub, "At x", "no app to name")
        XCTAssertEqual(UsageChart.busiestDrive(mac.h, .hour, now: mac.at), "/")
        XCTAssertNil(UsageChart.busiestDrive(UsageHistory(), .hour, now: T))
    }

    func testAxisMarksAreRoundAndFew() throws {
        let g = Double(GB)
        let marks = { (m: Double) in UsageChart.ticks(m * g).map { $0 / g } }
        XCTAssertEqual(marks(0), [0, 0.25])
        XCTAssertEqual(marks(1.4), [0, 0.5, 1, 1.5])
        XCTAssertEqual(marks(11.8), [0, 5, 10, 15])
        XCTAssertEqual(marks(35), [0, 10, 20, 30, 40])
        for m in [0.1, 3, 7, 21, 99, 450, 9999] {
            XCTAssertLessThanOrEqual(marks(m).count, 5)
            XCTAssertGreaterThanOrEqual(marks(m).last ?? 0, m)
        }
        var mac = Mac()
        mac.step()
        let c = try mac.chart(.disk)
        XCTAssertEqual([0, 0.25, 0.5].map { c.tickLabel($0 * g) }, ["0 GB", "0.25 GB", "0.5 GB"])
    }

    // MARK: The list

    func testAlertsHaveAnAmountAShortTitleAndAReason() throws {
        func e(_ id: UInt64, _ kind: AlertKind, _ title: String, at: UInt64 = T + 30, _ details: [Detail] = []) -> Entry {
            Entry(id: id, kind: kind, at: at, title: title, details: details)
        }
        let now = [Detail("Now", "96%")]
        let all = [
            e(1, .storageSpike, "macOS swap files grew by 9.8 GB in 5 minutes"),
            e(2, .memorySpike, "Free RAM fell by 3.4 GB in 1 minute"),
            e(3, .memory, "Memory use is 84%, over your 80% limit"),
            e(4, .storage, "Macintosh HD is 91% full"),
            e(5, .cpu, "CPU above 90% for 1 minute", now),
            e(6, .storageSpike, "changed by hand"),
            e(7, .cpuSpike, "CPU jumped by 50 points and stayed up", at: T - 9999, now),
        ]
        XCTAssertEqual(all.map(ActivityLog.amount), ["+9.8 GB", "+3.4 GB", "84%", "91%", "96%", nil, "96%"])
        XCTAssertEqual(all.map(ActivityLog.shortTitle), ["macOS swap files grew", "Free RAM fell", "Memory over your 80% limit",
                                                         "Macintosh HD is nearly full", "CPU above 90%", "changed by hand", "CPU jumped by 50 points"])
        var mac = Mac()
        mac.step()
        var c = try mac.chart(.disk)
        c.mark(all)
        XCTAssertEqual(c.marks.map(\.entry), [1, 2, 3, 4, 5])
        XCTAssertEqual(ChartMetric.of(.memorySpike), .memory)
        XCTAssertEqual(ChartMetric.of(.storage), .disk)
        XCTAssertEqual(ChartMetric.of(.network), .network)

        let spike = e(8, .storageSpike, "x", [Detail("Folder", "/Users/a/Downloads"), Detail("Written by", "Unknown app")])
        XCTAssertEqual(ActivityLog.reason(spike), "/Users/a/Downloads")
        XCTAssertEqual(ActivityLog.reason(e(9, .storageSpike, "x", [Detail("Cause", "macOS swap files"), Detail("Because of", "Likely ollama")])), "Likely ollama")
        XCTAssertEqual(ActivityLog.reason(e(10, .storageSpike, "x")), "Cause not found")
        XCTAssertEqual(ActivityLog.reason(e(11, .memory, "x", [Detail("Free RAM", "2.0 GB")])), "2.0 GB of memory was free")
        XCTAssertEqual(ActivityLog.reason(e(12, .storage, "x", [Detail("Free", "9.0 GB")])), "9.0 GB free")
        XCTAssertEqual(ActivityLog.reason(e(13, .cpu, "x")), "")
    }
}
