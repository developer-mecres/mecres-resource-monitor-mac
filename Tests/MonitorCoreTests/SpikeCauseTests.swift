import XCTest
@testable import MonitorCore

private let GB: UInt64 = 1024 * 1024 * 1024

/// Naming what caused a storage spike, and one alert for spikes in a row
/// (24 Dec: 33 of 55 spikes had no app, 35 came within 10 minutes of the last).
final class SpikeCauseTests: XCTestCase {
    private func snap(_ at: UInt64, _ freeGB: Double) -> Snapshot {
        Snapshot(at: at, volumes: [Volume(id: "/", label: "Macintosh HD", free: UInt64(freeGB * Double(GB)), total: 500 * GB)])
    }

    private func io(_ name: String, wrote: UInt64 = 0, memory: UInt64 = 0) -> [IoSample] {
        [IoSample(pid: 1, start: 1, name: name, written: wrote * GB, memory: memory * GB)]
    }

    private func info(_ id: UInt64, tenths: UInt64, folder: String? = nil) -> SpikeInfo {
        SpikeInfo(id: id, volume: "/", label: "Macintosh HD", from: id * 300, at: id * 300 + 300, folder: folder,
                  grew: tenths * GB / 10, windowSecs: 300, freeNow: 2 * GB)
    }

    private func value(_ d: [Detail], _ label: String) -> String? { d.first { $0.label == label }?.value }

    func testLateEvidenceNamesTheAppAndFolder() {
        let c = Settings()
        var d = SpikeDetector()
        d.recordWrites(at: 0, io("Ollama"), c)
        _ = d.check(snap(0, 162), c)
        d.recordWrites(at: 20, io("Ollama"), c)
        let hit = d.check(snap(20, 160.7), c)
        XCTAssertEqual(hit.count, 1)
        XCTAssertNil(hit.first?.1.likely)
        XCTAssertTrue(d.takeSettled().isEmpty)
        d.record(Growth(at: 22, volume: "/", folder: "/Users/a/updates", bytes: 2 * GB))
        d.recordWrites(at: 24, io("Ollama", wrote: 2), c)
        XCTAssertTrue(d.check(snap(24, 160), c).isEmpty, "the rest of it isn't a new spike")
        d.recordWrites(at: 30, io("Ollama", wrote: 2), c)
        XCTAssertTrue(d.check(snap(30, 160), c).isEmpty)
        let s = d.takeSettled()
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s.first?.id, hit.first?.1.id)
        XCTAssertEqual(s.first?.grew, 2 * GB)
        XCTAssertEqual(s.first?.likely?.name, "Ollama")
        XCTAssertEqual(s.first?.folder, "/Users/a/updates")
        XCTAssertTrue(d.takeSettled().isEmpty)
    }

    func testGrowingSwapFilesAreTheCause() {
        let c = Settings()
        var d = SpikeDetector()
        d.recordWrites(at: 0, io("ollama"), c)
        d.recordSwap(at: 0, ["/": 4 * GB], c)
        _ = d.check(snap(0, 20), c)
        d.recordWrites(at: 20, io("ollama", memory: 9), c)
        d.recordSwap(at: 20, ["/": 12 * GB], c)
        let hit = d.check(snap(20, 12), c).first
        XCTAssertEqual(hit?.0.title, "macOS swap files grew by 8.0 GB in 30 seconds")
        XCTAssertEqual(hit?.1.swap, SwapGrowth(bytes: 8 * GB, by: MemoryGrowth(name: "ollama", grew: 9 * GB)))
        let rows = hit?.0.details ?? []
        XCTAssertEqual(value(rows, "Because of"), "Likely ollama: its memory use grew by 9.0 GB")
        XCTAssertNil(value(rows, "Written by"))
        XCTAssertFalse(Suggestions.lacksSource(Entry(id: 1, kind: .storageSpike, at: 1, title: "s", details: rows)))
    }

    func testSpikesInARowContinueTheFirst() {
        let c = Settings()
        var d = SpikeDetector()
        var found: [SpikeInfo] = []
        // 1.5 GB lost every 5 minutes, for 3 hours.
        for t in stride(from: UInt64(0), to: 3 * 3600, by: 5) {
            found += d.check(snap(t, 400 - Double(t / 300) * 1.5), c).map { $0.1 }
        }
        XCTAssertEqual(found.count, 35)
        XCTAssertEqual(found.filter { !$0.continues }.count, 2, "a new alert only after two hours")
        XCTAssertTrue(found.allSatisfy { $0.grew == 3 * GB / 2 })
        XCTAssertEqual(d.takeSettled().map(\.id), found.map(\.id))
    }

    func testSpaceThatCameBackStartsANewAlert() {
        let c = Settings()
        var d = SpikeDetector()
        var found: [Bool] = []
        for (from, to, free) in [(UInt64(0), UInt64(60), 50.0), (60, 200, 40), (200, 900, 60), (900, 950, 55)] {
            for t in stride(from: from, to: to, by: 5) { found += d.check(snap(t, free), c).map { $0.1.continues } }
        }
        XCTAssertEqual(found, [false, false])
    }

    func testAFolderKnownLaterCanStillBeIgnored() {
        var c = Settings()
        c.ignoredFolders = ["/cache"]
        var d = SpikeDetector()
        _ = d.check(snap(0, 162), c)
        XCTAssertEqual(d.check(snap(20, 160), c).count, 1)
        d.record(Growth(at: 22, volume: "/", folder: "/cache/x", bytes: 2 * GB))
        _ = d.check(snap(30, 160), c)
        XCTAssertEqual(d.takeSettled().first?.ignored, true)
    }

    func testOneEntryWithARunningTotal() {
        var e = Episode(entry: 7, info(1, tenths: 10, folder: "/Games"))
        XCTAssertTrue(e.add(info(2, tenths: 10, folder: "/Games")), "twice as much as the user was told")
        XCTAssertFalse(e.add(info(3, tenths: 10, folder: "/Games")))
        XCTAssertTrue(e.add(info(4, tenths: 10, folder: "/Games")))
        let t = e.text()
        XCTAssertEqual(t.title, "Games grew by 4.0 GB in 20 minutes")
        XCTAssertEqual(t.details.map(\.label), ["Folder", "Written by", "Spikes", "Volume"])
        XCTAssertEqual(value(t.details, "Spikes"), "4 in a row")
        XCTAssertTrue(e.has(4))
        XCTAssertFalse(e.has(5))
    }

    func testDifferentCausesInARowAreAllListed() {
        var first = info(1, tenths: 20)
        first.swap = SwapGrowth(bytes: 2 * GB, by: nil)
        var second = info(2, tenths: 20, folder: "/up")
        second.likely = LikelyWriter(name: "Ollama", count: 1, written: 2 * GB, also: nil)
        var e = Episode(entry: 1, first)
        _ = e.add(second)
        let t = e.text()
        XCTAssertTrue(t.title.hasPrefix("Macintosh HD grew by 4.0 GB"))
        XCTAssertEqual(value(t.details, "Cause"), "macOS swap files, grew by 2.0 GB")
        XCTAssertEqual(value(t.details, "Folder"), "/up")
        XCTAssertEqual(value(t.details, "Likely written by"), "Ollama, wrote 2.0 GB in this time")
    }

    func testNothingKnownIsSaidOnceAndALateAnswerReplacesIt() {
        var e = Episode(entry: 1, info(1, tenths: 10))
        XCTAssertEqual(e.text().details.map(\.label), ["Cause", "Volume"])
        XCTAssertNil(e.line)
        var late = info(1, tenths: 13, folder: "/up")
        late.app = "Safari"
        e.settle(late)
        XCTAssertEqual(e.text().title, "up grew by 1.3 GB in 5 minutes")
        XCTAssertEqual(e.line, "Written by Safari.")
        e.settle(info(9, tenths: 99)) // Not one of its own.
        XCTAssertEqual(e.total, 13 * GB / 10)
        XCTAssertTrue(e.remove(1))
    }

    func testACloudDriveIsNotADisk() {
        XCTAssertTrue(Volume.isOnDisk(device: "/dev/disk3s1s1"))
        XCTAssertTrue(Volume.isOnDisk(device: "msdos://disk4s1/USB")) // A user-space file system.
        XCTAssertTrue(Volume.isOnDisk(device: "")) // No answer: keep alerting.
        XCTAssertFalse(Volume.isOnDisk(device: "drivefs"))
        XCTAssertFalse(Volume.isOnDisk(device: "GoogleDrive"))
    }
}
