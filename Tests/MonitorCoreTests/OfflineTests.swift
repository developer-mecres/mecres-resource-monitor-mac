import XCTest
@testable import MonitorCore

// Offline, flaky network, adapters coming and going, sleep (REQUESTS 56-62).

final class RetryScheduleTests: XCTestCase {
    func testDelaysDoubleUpToFifteenMinutes() {
        XCTAssertEqual((0...7).map { RetrySchedule.delay(afterFailures: $0) }, [0, 60, 120, 240, 480, 900, 900, 900])
        XCTAssertEqual(RetrySchedule.delay(afterFailures: 1_000_000), 900) // No overflow after a very long offline spell.
        XCTAssertEqual(RetrySchedule.delay(afterFailures: -3), 0)
    }

    func testFailSucceedAndNetworkBack() {
        var r = RetrySchedule(dueAt: 1000)
        XCTAssertFalse(r.isDue(now: 999))
        XCTAssertTrue(r.isDue(now: 1000))
        r.started()
        XCTAssertFalse(r.isDue(now: 5000)) // Nothing more while a try is out.
        r.failed(now: 1000)
        XCTAssertFalse(r.isDue(now: 1059))
        XCTAssertTrue(r.isDue(now: 1060))
        r.started()
        r.failed(now: 1060)
        XCTAssertEqual(r.nextAt, 1180)
        r.networkBack(now: 1100)
        XCTAssertTrue(r.isDue(now: 1100)) // Back online: no need to wait out the backoff.
        r.succeeded()
        XCTAssertEqual(r.failures, 0)
        XCTAssertFalse(r.isDue(now: 99_999))
        r.networkBack(now: 2000)
        XCTAssertFalse(r.isDue(now: 2000)) // Nothing waited, so nothing becomes due.
    }

    func testClockGoingBackDoesNotStallIt() {
        var r = RetrySchedule(dueAt: nil)
        r.failed(now: 100_000)
        XCTAssertFalse(r.isDue(now: 100_030))
        XCTAssertTrue(r.isDue(now: 1_000)) // The clock went back a day.
    }
}

final class OfflineQueueTests: XCTestCase {
    private func ev(_ i: Int) -> QueuedEvent {
        QueuedEvent(event: TelemetryEvent(name: "screen_viewed", props: ["screen": .text("s\(i)")]), at: 0)
    }

    func testFailedSendsBackOff() {
        var q = TelemetryQueue(now: 0)
        q.push(ev(0))
        var b = q.takeDue(now: 60)
        XCTAssertEqual(b.count, 1)
        q.sendFailed(b, now: 61)
        XCTAssertEqual(q.count, 1)
        XCTAssertFalse(q.isDue(now: 120))
        XCTAssertTrue(q.isDue(now: 121))
        b = q.takeDue(now: 121)
        q.sendFailed(b, now: 121)
        XCTAssertFalse(q.isDue(now: 240))
        XCTAssertTrue(q.isDue(now: 241)) // 2 minutes after the second failure.
        for _ in 0..<10 {
            let t = q.nextDue
            let batch = q.takeDue(now: t)
            q.sendFailed(batch, now: t)
        }
        XCTAssertEqual(q.failures, 12)
        let t = q.nextDue
        XCTAssertFalse(q.isDue(now: t - 1))
        XCTAssertEqual(q.count, 1) // Nothing lost.
        let last = q.takeDue(now: t)
        q.sendFailed(last, now: t)
        XCTAssertEqual(q.nextDue, t + 900) // Capped at 15 minutes.
    }

    func testNetworkBackSendsAtTheNextCheck() {
        var q = TelemetryQueue(now: 0)
        q.push(ev(0))
        let first = q.takeDue(now: 60)
        q.sendFailed(first, now: 60)
        let t = q.nextDue
        let second = q.takeDue(now: t)
        q.sendFailed(second, now: t) // Now waiting 2 minutes.
        let waiting = q.nextDue
        q.networkBack(now: waiting - 100)
        XCTAssertTrue(q.isDue(now: waiting - 100))
        let b = q.takeDue(now: waiting - 100)
        XCTAssertEqual(b.count, 1)
        q.sendSucceeded()
        XCTAssertEqual(q.failures, 0)
        q.push(ev(1))
        XCTAssertFalse(q.isDue(now: waiting - 41)) // Back to every 60 seconds.
        XCTAssertTrue(q.isDue(now: waiting - 40))
    }

    func testNetworkBackWithoutFailuresChangesNothing() {
        var q = TelemetryQueue(now: 1000)
        q.push(ev(0))
        q.networkBack(now: 1010) // Path monitor's first report, or a flap.
        XCTAssertFalse(q.isDue(now: 1010))
    }

    /// A day offline: events every 10 s, the 15-second timer, every send
    /// fails. Memory stays bounded and the server sees few tries.
    func testADayOfflineIsBoundedAndQuiet() {
        var q = TelemetryQueue(now: 0)
        var tries = 0
        var now: UInt64 = 0
        var i = 0
        while now < 86_400 {
            if now % 10 == 0 { q.push(ev(i)); i += 1 }
            if now % 15 == 0 {
                let b = q.takeDue(now: now)
                if !b.isEmpty {
                    tries += 1
                    q.sendFailed(b, now: now)
                }
            }
            XCTAssertLessThanOrEqual(q.count, TelemetryQueue.cap)
            now += 5
        }
        XCTAssertEqual(q.count, TelemetryQueue.cap)
        XCTAssertGreaterThan(q.dropped, 0)
        XCTAssertLessThanOrEqual(tries, 4 + 86_400 / 900 + 1) // About 100 tries in a day, not 1,440.
        // Back online: the newest 200 go out in 4 batches.
        q.networkBack(now: now)
        var sent = 0
        for _ in 0..<4 {
            let b = q.takeDue(now: now)
            sent += b.count
            q.sendSucceeded()
            now += 60
        }
        XCTAssertEqual(sent, 200)
        XCTAssertEqual(q.count, 0)
    }
}

final class SendResultOfflineTests: XCTestCase {
    func testRedirectsAndNoAnswerAreRetried() {
        // A captive portal's redirect (never followed) means it didn't arrive.
        for s in [0, -1, 100, 101, 301, 302, 303, 307, 308, 408, 429, 500, 503] {
            XCTAssertTrue(SendResult.shouldRetry(status: s), "\(s)")
        }
        for s in [200, 202, 204, 400, 401, 403, 404, 413] { XCTAssertFalse(SendResult.shouldRetry(status: s), "\(s)") }
    }

    func testOnlyA2xxIsSuccess() {
        XCTAssertTrue(SendResult.isSuccess(status: 200))
        XCTAssertTrue(SendResult.isSuccess(status: 204))
        for s in [0, -1, 199, 302, 400, 500] { XCTAssertFalse(SendResult.isSuccess(status: s), "\(s)") }
    }

    func testAReplyFromAnotherHostIsNoAnswer() {
        XCTAssertEqual(SendResult.status(200, askedHost: "eu.i.posthog.com", answeredHost: "eu.i.posthog.com"), 200)
        XCTAssertEqual(SendResult.status(200, askedHost: "eu.i.posthog.com", answeredHost: "EU.i.PostHog.com"), 200)
        XCTAssertEqual(SendResult.status(200, askedHost: "eu.i.posthog.com", answeredHost: "portal.hotel.example"), 0)
        XCTAssertEqual(SendResult.status(200, askedHost: "eu.i.posthog.com", answeredHost: nil), 0)
        XCTAssertEqual(SendResult.status(200, askedHost: nil, answeredHost: nil), 0)
        XCTAssertEqual(SendResult.status(200, askedHost: "", answeredHost: ""), 0)
        XCTAssertEqual(SendResult.status(0, askedHost: "a.b", answeredHost: "a.b"), 0)
    }

    func testOversizedCrashFilesAreNotParsed() {
        XCTAssertNil(CrashReport.parse(Data(count: CrashReport.maxFileBytes + 1)))
        XCTAssertNil(CrashReport.parse(Data("<html>portal</html>".utf8)))
        XCTAssertNil(CrashReport.parse(Data()))
    }
}

final class NetCountersTests: XCTestCase {
    typealias P = NetCounters.Pair

    func testWhichInterfacesCount() {
        for n in ["en0", "en1", "en5", "en12"] { XCTAssertTrue(NetCounters.counts(n), n) }
        for n in ["lo0", "utun0", "utun4", "ipsec0", "awdl0", "llw0", "bridge0", "gif0", "stf0", "anpi0", "ap1", "vmenet0", ""] {
            XCTAssertFalse(NetCounters.counts(n), n)
        }
    }

    func testPlainRate() {
        let r = NetCounters.rates(prev: ["en0": P(rx: 1000, tx: 500)], now: ["en0": P(rx: 4000, tx: 800)], secs: 3)
        XCTAssertEqual(r.down, 1000)
        XCTAssertEqual(r.up, 100)
    }

    func testTwoAdaptersAddUpAndMatchByName() {
        let prev = ["en0": P(rx: 0, tx: 0), "en7": P(rx: 1_000_000, tx: 0)]
        let now = ["en7": P(rx: 1_003_000, tx: 30), "en0": P(rx: 600, tx: 3)]
        let r = NetCounters.rates(prev: prev, now: now, secs: 3)
        XCTAssertEqual(r.down, 1200)
        XCTAssertEqual(r.up, 11)
    }

    func testNewAdapterStartsFreshAndRemovedOneCountsZero() {
        // A USB Ethernet adapter plugged in with a big counter: not a spike.
        var r = NetCounters.rates(prev: ["en0": P(rx: 100, tx: 100)],
                                  now: ["en0": P(rx: 100, tx: 100), "en8": P(rx: 9_000_000_000, tx: 1)], secs: 1)
        XCTAssertEqual(r.down, 0)
        // Unplugged: gone from the list, nothing left over.
        r = NetCounters.rates(prev: ["en0": P(rx: 100, tx: 100), "en8": P(rx: 9_000_000_000, tx: 1)],
                              now: ["en0": P(rx: 400, tx: 100)], secs: 1)
        XCTAssertEqual(r.down, 300)
        XCTAssertEqual(r.up, 0)
    }

    func testWiFiOffAndBackOn() {
        // en0 is up, goes down (left out of the reading), comes back with
        // its counters reset by the driver.
        let seq: [[String: P]] = [
            ["en0": P(rx: 50_000, tx: 5_000)],
            ["en0": P(rx: 53_000, tx: 5_300)],
            [:],
            ["en0": P(rx: 200, tx: 20)],
            ["en0": P(rx: 3_200, tx: 320)],
        ]
        var out: [Double] = []
        for i in 1..<seq.count { out.append(NetCounters.rates(prev: seq[i - 1], now: seq[i], secs: 3).down) }
        XCTAssertEqual(out, [1000, 0, 0, 1000])
    }

    func testResetOrWrapCountsZeroForThatInterval() {
        // Counter reset while the adapter stayed in the list.
        XCTAssertEqual(NetCounters.rates(prev: ["en0": P(rx: 10_000, tx: 10)], now: ["en0": P(rx: 50, tx: 20)], secs: 3).down, 0)
        // What a 32-bit wrap would look like: also 0, never a 4 GB burst.
        XCTAssertEqual(NetCounters.rates(prev: ["en0": P(rx: 4_294_967_000, tx: 0)], now: ["en0": P(rx: 100, tx: 0)], secs: 3).down, 0)
        // 64-bit counters past 4 GB keep working.
        XCTAssertEqual(NetCounters.rates(prev: ["en0": P(rx: 5_000_000_000, tx: 0)], now: ["en0": P(rx: 5_000_003_000, tx: 0)], secs: 3).down, 1000)
    }

    func testBadTimesGiveZero() {
        let prev = ["en0": P(rx: 0, tx: 0)]
        let now = ["en0": P(rx: 3000, tx: 3000)]
        for secs in [0, -5, .nan, .infinity, NetCounters.maxGapSecs + 0.1, 8 * 3600] as [Double] {
            let r = NetCounters.rates(prev: prev, now: now, secs: secs)
            XCTAssertEqual(r.down, 0, "\(secs)")
            XCTAssertEqual(r.up, 0, "\(secs)")
        }
        XCTAssertEqual(NetCounters.rates(prev: prev, now: now, secs: NetCounters.maxGapSecs).down, 50)
    }

    func testAbsurdRateIsDropped() {
        // 100 GB in a tenth of a second: a bad counter, not traffic.
        let r = NetCounters.rates(prev: ["en0": P(rx: 0, tx: 0), "en1": P(rx: 0, tx: 0)],
                                  now: ["en0": P(rx: 100_000_000_000, tx: 0), "en1": P(rx: 100, tx: 0)], secs: 0.1)
        XCTAssertEqual(r.down, 1000) // Only the sane one counts.
    }

    func testAfterWakeTheFirstReadingIsZero() {
        // didWake clears the baseline: an empty previous reading.
        let r = NetCounters.rates(prev: [:], now: ["en0": P(rx: 7_000_000_000, tx: 1)], secs: 0)
        XCTAssertEqual(r.down, 0)
        XCTAssertEqual(r.up, 0)
    }
}

final class UpdateOfflineTests: XCTestCase {
    /// scripts/Info.plist, read from the source tree.
    private func infoPlist() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/Info.plist")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    func testInfoPlistFeedMatchesThePinnedFeed() throws {
        let info = try infoPlist()
        XCTAssertEqual(info["SUFeedURL"] as? String, UpdatePolicy.feedURL)
        // The placeholder isn't a key: a build without the real key never starts the updater.
        XCTAssertEqual(info["SUPublicEDKey"] as? String, "__SPARKLE_PUBLIC_KEY__")
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: info["SUPublicEDKey"] as? String, feedURL: info["SUFeedURL"] as? String))
    }

    func testScheduledChecksAreDailyNotARetryLoop() throws {
        let info = try infoPlist()
        XCTAssertEqual(info["SUScheduledCheckInterval"] as? Int, 86_400)
        XCTAssertEqual(info["SUEnableAutomaticChecks"] as? Bool, true)
        // Nothing that would turn off Sparkle's signature check.
        for k in ["SUVerifyUpdateBeforeExtraction", "SUAllowsDowngrades"] { XCTAssertNil(info[k], k) }
    }

    func testFeedHostIsPinned() {
        let key = Data(repeating: 7, count: 32).base64EncodedString()
        XCTAssertEqual(URL(string: UpdatePolicy.feedURL)?.host, "raw.githubusercontent.com")
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: key, feedURL: "https://captive.portal/appcast.xml"))
        XCTAssertFalse(UpdatePolicy.isConfigured(publicKey: key, feedURL: "not a url"))
    }
}
