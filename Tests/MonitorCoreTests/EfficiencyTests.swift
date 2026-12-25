import XCTest
@testable import MonitorCore

// Work done on every reading stays small (REQUESTS 73).

final class EfficiencyTests: XCTestCase {
    private func procs(_ n: Int, named: Bool = true) -> [SeenProc] {
        (0..<n).map { (i: Int) -> SeenProc in
            let name: String = named ? "p\(i)" : ""
            return SeenProc(pid: Int32(i + 2), ppid: Int32(i + 1), pgid: 0, start: UInt64(i + 1), name: name)
        }
    }

    /// Names are only needed the first time.
    func testKnownProcessesNeedNoName() {
        var st = Starters()
        XCTAssertFalse(st.knows(ProcID(pid: 2, start: 1)))
        st.note(at: 100, procs(3))
        XCTAssertTrue(st.knows(ProcID(pid: 2, start: 1)))
        XCTAssertFalse(st.knows(ProcID(pid: 2, start: 9)), "the pid was used again")
        st.note(at: 101, procs(3, named: false))
        XCTAssertEqual(st.startedBy(ProcID(pid: 4, start: 3)), "p1")
    }

    /// One ends in the same reading in which another starts: the count is
    /// the same, but it isn't "nothing changed".
    func testOneInOneOutIsNoticed() {
        var st = Starters()
        st.note(at: 100, procs(3))
        let new = SeenProc(pid: 90, ppid: 3, pgid: 0, start: 150, name: "new")
        st.note(at: 160, Array(procs(3, named: false).dropFirst()) + [new])
        XCTAssertEqual(st.startedBy(new.id), "p1")
        XCTAssertEqual(st.startedBy(ProcID(pid: 3, start: 2)), "p0, now closed")
        // A closed one that is still remembered doesn't count as running.
        st.note(at: 170, Array(procs(3, named: false).dropFirst()) + [new])
        XCTAssertEqual(st.count, 4)
        // Everything but the last ends.
        st.note(at: 180, [new])
        XCTAssertEqual(st.startedBy(new.id), "p1, now closed")
    }

    func testQuietReadingsAreCheap() {
        var st = Starters()
        st.note(at: 1000, procs(1000))
        let same = procs(1000, named: false)
        let from = Date()
        for i in 0..<200 { st.note(at: UInt64(1001 + i), same) }
        // Far above what it takes, for a slow and busy test machine.
        XCTAssertLessThan(Date().timeIntervalSince(from), 5)
        XCTAssertEqual(st.count, 1000)
    }

    /// A file that is damaged as a whole is told apart from one bad value.
    func testDamagedSettingsAreNoticed() {
        for bad in ["", "{", "{\"mem_limit\": 70", "[1]", "null"] { XCTAssertNil(Settings.parse(Data(bad.utf8)), bad) }
        XCTAssertEqual(Settings.parse(Data("{\"mem_limit\":\"x\",\"cpu_limit\":70}".utf8))?.cpuLimit, 70)
        XCTAssertFalse(Settings.afterDamage().maySendData(needsConsent: false))
    }

    // MARK: Files and volumes

    /// Hundreds of events for one download: measured once.
    func testABatchMeasuresAFileOnce() {
        var b = FileBatch(), sizes = FileSizes(), measured = 0
        for i in 0..<500 {
            for path in ["/a/b/big.iso", "/a/b/small", "/c/x"] where b.isNew(path) {
                measured += 1
                b.add(path, sizes.grew(path, size: UInt64(100 + i), created: true, renamed: false))
            }
        }
        XCTAssertEqual(measured, 3)
        XCTAssertEqual(b.folders, ["/a/b": 200, "/c": 100], "one sum per folder")
        b.add("/top", 5)
        b.add("/top2", 0)
        XCTAssertEqual(b.folders["/"], 5)
        XCTAssertEqual(b.folders.count, 3)
    }

    func testFileSizes() {
        var s = FileSizes()
        XCTAssertEqual(s.grew("/a/New", size: 50, created: true, renamed: false), 50)
        XCTAssertEqual(s.grew("/A/new", size: 70, created: true, renamed: false), 20, "the same file")
        XCTAssertEqual(s.grew("/a/new", size: 10, created: false, renamed: false), 0)
        XCTAssertEqual(s.grew("/a/moved", size: 90, created: true, renamed: true), 0)
        XCTAssertEqual(s.grew("/a/old", size: 90, created: false, renamed: false), 0)
        XCTAssertEqual(s.grew("/a/old", size: 95, created: false, renamed: false), 5)
        XCTAssertEqual(s.count, 3)
        XCTAssertEqual(s.grew("/a/new", size: nil, created: false, renamed: false), 0)
        XCTAssertEqual(s.count, 2)
        s.forgetAll()
        XCTAssertEqual(s.grew("/a/old", size: 99, created: false, renamed: false), 0)
    }

    func testVolumePace() {
        XCTAssertTrue(DrivePace.isDue(onDisk: true, watched: true, since: 0))
        for (disk, on) in [(true, false), (false, true), (false, false)] {
            XCTAssertFalse(DrivePace.isDue(onDisk: disk, watched: on, since: 29))
            XCTAssertTrue(DrivePace.isDue(onDisk: disk, watched: on, since: 30))
        }
        XCTAssertTrue(DrivePace.listIsDue(since: nil))
        XCTAssertFalse(DrivePace.listIsDue(since: 59))
        XCTAssertTrue(DrivePace.listIsDue(since: 60))
    }

    func testFullSpaceIsAskedOnlyWhenThePlainOneMoved() {
        let gb: UInt64 = 1 << 30, step = DrivePace.sameBytes
        XCTAssertFalse(DrivePace.fullIsDue(plain: gb, plainThen: gb, since: 2))
        XCTAssertFalse(DrivePace.fullIsDue(plain: gb - step + 1, plainThen: gb, since: 2))
        XCTAssertTrue(DrivePace.fullIsDue(plain: gb - step, plainThen: gb, since: 0), "filling up")
        XCTAssertTrue(DrivePace.fullIsDue(plain: gb + step, plainThen: gb, since: 0), "cleared")
        XCTAssertTrue(DrivePace.fullIsDue(plain: 0, plainThen: .max, since: 0))
        XCTAssertTrue(DrivePace.fullIsDue(plain: gb, plainThen: gb, since: 30))
        XCTAssertTrue(DrivePace.fullIsDue(plain: gb, plainThen: gb, since: -1), "the clock went back")
        XCTAssertTrue(DrivePace.fullIsDue(plain: nil, plainThen: gb, since: 1))
        XCTAssertTrue(DrivePace.fullIsDue(plain: gb, plainThen: nil, since: 1))
    }

    /// Small steps add up: they are compared with the last full answer.
    func testSlowGrowthIsNotMissed() {
        var then: UInt64 = 1 << 40, asked = 0
        for i in 1...100 {
            let now: UInt64 = (1 << 40) - (UInt64(i) << 20)
            if DrivePace.fullIsDue(plain: now, plainThen: then, since: 1) { then = now; asked += 1 }
            XCTAssertLessThan(then - now, DrivePace.sameBytes)
        }
        XCTAssertEqual(asked, 6)
    }

    func testSystemWriters() {
        for n in ["kernel_task", "Launchd", "SYSTEM", "idle"] { XCTAssertTrue(WriteTracker.isSystem(n), n) }
        for n in ["", "java", "Safari", "Dropbox", "WindowServe", "launchd2"] { XCTAssertFalse(WriteTracker.isSystem(n), n) }
    }

    /// The disk isn't read every hour when nobody looks.
    func testPreloadWaitsLongerWhenUnused() {
        XCTAssertEqual((0...7).map { PreloadRules.wait(unused: $0) / 3600 }, [1, 1, 2, 4, 8, 16, 24, 24])
        XCTAssertEqual(PreloadRules.wait(unused: .max), PreloadRules.maxWait)
        XCTAssertEqual(PreloadRules.wait(unused: -1), PreloadRules.maxAge)
    }

    func testFullDiskAccessIsAskedAtMostOnceAMinute() {
        XCTAssertTrue(PreloadRules.mayAsk(since: nil))
        XCTAssertFalse(PreloadRules.mayAsk(since: 0))
        XCTAssertFalse(PreloadRules.mayAsk(since: 59.9))
        XCTAssertTrue(PreloadRules.mayAsk(since: 60))
        XCTAssertTrue(PreloadRules.mayAsk(since: -1))
    }
}
