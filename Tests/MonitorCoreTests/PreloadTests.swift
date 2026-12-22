import XCTest
@testable import MonitorCore

// The Disks preload: pause at 65% CPU, work at most a quarter of the time.

final class PreloadTests: XCTestCase {
    func testPausesAtTheCeiling() {
        XCTAssertTrue(PreloadRules.cpuAllows(0))
        XCTAssertTrue(PreloadRules.cpuAllows(64.9))
        XCTAssertFalse(PreloadRules.cpuAllows(65))
        XCTAssertFalse(PreloadRules.cpuAllows(100))
        XCTAssertFalse(PreloadRules.cpuAllows(nil))
        XCTAssertFalse(PreloadRules.cpuAllows(Double.nan))
    }

    func testRestKeepsWorkToAQuarter() {
        XCTAssertEqual(PreloadRules.rest(afterWorking: 1), 3, accuracy: 1e-9)
        XCTAssertEqual(PreloadRules.rest(afterWorking: 0), 0)
        XCTAssertEqual(PreloadRules.rest(afterWorking: -1), 0) // The clock was set back.
        XCTAssertEqual(PreloadRules.rest(afterWorking: Double.infinity), 0)
    }

    func testShortRestsAreCollected() {
        var d = DutyCycle()
        XCTAssertEqual(d.worked(0.004), 0) // 0.012 owed.
        XCTAssertEqual(d.worked(0.004), 0.024, accuracy: 1e-9)
        XCTAssertEqual(d.worked(0.004), 0) // Paid, so it starts again.
        XCTAssertEqual(d.worked(100), DutyCycle.maxSleep)
    }

    func testFreshness() {
        XCTAssertTrue(PreloadRules.isFresh(age: 0))
        XCTAssertTrue(PreloadRules.isFresh(age: 3599))
        XCTAssertFalse(PreloadRules.isFresh(age: 3600))
        XCTAssertFalse(PreloadRules.isFresh(age: -5))
    }
}
