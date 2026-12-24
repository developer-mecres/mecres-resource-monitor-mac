import XCTest
@testable import MonitorCore

final class WatchdogTests: XCTestCase {
    /// Checks once a second; the seconds at which something was said.
    private func run(_ m: inout Minder, _ p: Pulse, seconds: Int, each: (Int) -> Void = { _ in }) -> [(Int, Verdict)] {
        var out: [(Int, Verdict)] = []
        for s in 1...seconds {
            each(s)
            let v = m.check(p, passed: 1)
            if v != .fine { out.append((s, v)) }
        }
        return out
    }

    func testRestingIsNeverStuck() {
        var m = Minder(limit: 10)
        let p = Pulse()
        XCTAssertTrue(run(&m, p, seconds: 5000).isEmpty)
        p.begin()
        p.rest()
        XCTAssertTrue(run(&m, p, seconds: 5000).isEmpty)
    }

    func testSlowWorkThatBeatsIsNotStuck() {
        var m = Minder(limit: 10)
        let p = Pulse()
        p.begin()
        XCTAssertTrue(run(&m, p, seconds: 1000) { if $0 % 9 == 0 { p.beat() } }.isEmpty)
    }

    func testAHangIsNotedThenReplaced() {
        var m = Minder(limit: 10)
        let p = Pulse()
        p.begin()
        let said = run(&m, p, seconds: 40)
        XCTAssertEqual(said.map(\.1), [.nudge, .replace, .nudge])
        XCTAssertEqual(said.map(\.0), [11, 21, 31])
    }

    func testWorkThatGoesOnIsNotReplaced() {
        var m = Minder(limit: 10)
        let p = Pulse()
        p.begin()
        XCTAssertEqual(run(&m, p, seconds: 100) { if $0 >= 13 { p.beat() } }.map(\.1), [.nudge])
    }

    func testANightAsleepIsNotAHang() {
        var m = Minder(limit: 60)
        let p = Pulse()
        p.begin()
        _ = m.check(p, passed: 1)
        XCTAssertEqual(m.check(p, passed: 9 * 3600), .fine)
        for odd in [Double.nan, .infinity, -5] { XCTAssertEqual(m.check(p, passed: odd), .fine) }
    }

    func testWhatHangsEveryTimeIsReplacedLessAndLess() {
        var m = Minder(limit: 10)
        var at: [Int] = []
        var p = Pulse()
        p.begin()
        for s in 1...(7 * 86_400) where m.check(p, passed: 1) == .replace {
            at.append(s)
            p.retire()
            p = Pulse()
            p.begin()
        }
        XCTAssertLessThan(at.count, 20, "left behind in a week")
        for (a, b) in zip(at, at.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 300) }
    }

    func testRetiredIsSeenFromAnotherThread() {
        let p = Pulse()
        XCTAssertFalse(p.retired)
        let done = expectation(description: "seen")
        DispatchQueue.global().async {
            while !p.retired { usleep(1000) }
            done.fulfill()
        }
        p.retire()
        wait(for: [done], timeout: 10)
    }

    func testManyThreadsBeatAtOnce() {
        let p = Pulse()
        p.begin()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in for _ in 0..<10_000 { p.beat() } }
        XCTAssertEqual(p.now.beats, 80_001)
        XCTAssertTrue(p.now.working)
    }

    /// A folder scan beats for each folder, and every reading checks ten
    /// modules: neither may be felt.
    func testWatchingCostsNothing() {
        var m = Minder(limit: 10)
        let p = Pulse()
        let start = Date()
        for _ in 0..<200_000 {
            p.beat()
            _ = m.check(p, passed: 0.001)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    /// The step at which the hang was called, and what was done.
    private func hang(from: Int, to: Int, away: Bool = false) -> [HangStep] {
        var w = HangWatch()
        var out: [HangStep] = []
        for s in stride(from: 15, through: 3000, by: 15) {
            let r = w.check(answered: !(from..<to).contains(s), away: away, passed: 15)
            if r != .none { out.append(r) }
            if r == .reportAndRestart { break }
        }
        return out
    }

    func testTheMainThreadIsWatched() {
        XCTAssertEqual(hang(from: 0, to: 0), [])
        XCTAssertEqual(hang(from: 900, to: 990), [], "a short wait is left alone")
        XCTAssertEqual(hang(from: 900, to: 3000), [.reportAndRestart])
        XCTAssertEqual(hang(from: 60, to: 300), [.report], "never in circles right after a start")
        XCTAssertEqual(hang(from: 900, to: 3000, away: true), [], "waiting for the user isn't a hang")
    }
}
