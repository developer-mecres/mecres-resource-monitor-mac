import XCTest
@testable import MonitorCore

// Work done on every reading stays small (REQUESTS 73).

final class EfficiencyTests: XCTestCase {
    private func procs(_ n: Int, named: Bool = true) -> [SeenProc] {
        (0..<n).map { SeenProc(pid: Int32($0 + 2), ppid: Int32($0 + 1), pgid: 0, start: UInt64($0 + 1), name: named ? "p\($0)" : "") }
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
