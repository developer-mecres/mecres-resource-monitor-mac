import XCTest
@testable import MonitorCore

// Messages and usage events that wait for a connection (REQUESTS 73).

final class OutboxTests: XCTestCase {
    private func id(_ n: UInt8) -> String { InstallID.uuidV4([UInt8](repeating: n, count: 16)) ?? "" }
    private func item(_ n: UInt8, at: UInt64 = 1000, body: String = "{\"a\":1}") -> OutboxItem {
        OutboxItem(id: id(n), kind: .feedback, at: at, body: body)
    }

    func testAnItemSurvivesTheDisk() throws {
        let i = item(1, body: "{\"message\":\"quote \\\" and \u{1F600}\"}")
        XCTAssertEqual(OutboxItem.parse(try XCTUnwrap(i.toData())), i)
        XCTAssertEqual(i.fileName, id(1) + ".json")
    }

    func testDamagedAndForeignFilesAreRefused() throws {
        for bad in ["", "{", "[]", "{\"id\":\"x\"}"] { XCTAssertNil(OutboxItem.parse(Data(bad.utf8)), bad) }
        // An id that is a path, a body that isn't a request, and one too big.
        XCTAssertNil(OutboxItem(id: "../../x", kind: .rating, at: 1, body: "{}").toData())
        XCTAssertNil(OutboxItem.parse(try XCTUnwrap(item(1, body: "half").toData())))
        XCTAssertNil(item(1, body: String(repeating: "x", count: OutboxRules.maxFile)).toData())
        XCTAssertNil(OutboxItem.parse(Data(count: OutboxRules.maxFile + 1)))
    }

    func testLoadKeepsWhatCanStillBeSent() {
        let old = item(1, at: 1000), new = item(2, at: 5000), ahead = item(3, at: 9_000_000)
        let now = 1000 + OutboxRules.maxAgeSecs
        let files: [(name: String, data: Data?)] = [
            (name: ahead.fileName, data: ahead.toData()), (name: new.fileName, data: new.toData()), (name: old.fileName, data: old.toData()),
            (name: "big.json", data: nil), (name: "other.json", data: new.toData()), (name: ".tmp", data: Data()),
        ]
        let first = OutboxRules.load(files, now: now)
        XCTAssertEqual(first.keep, [old, new, ahead], "oldest first; a clock that was set back loses nothing")
        XCTAssertEqual(first.delete, ["big.json", "other.json", ".tmp"])
        let later = OutboxRules.load(files, now: now + 1)
        XCTAssertEqual(later.keep, [new, ahead], "7 days is the most")
        XCTAssertTrue(later.delete.contains(old.fileName))
    }

    func testLoadIsBounded() {
        let many = (0..<30 as Range<UInt8>).map { item($0, at: UInt64($0) + 1) }
        let r = OutboxRules.load(many.map { (name: $0.fileName, data: $0.toData()) }, now: 100)
        XCTAssertEqual(r.keep.count, OutboxRules.maxItems)
        XCTAssertEqual(r.delete.count, 30 - OutboxRules.maxItems)
        XCTAssertEqual(r.keep.first?.at, 1)
    }

    /// The service forgets a request after 24 hours: sent again later, it
    /// would be a second ticket.
    func testASupportRequestIsNeverSentTwice() {
        var i = OutboxItem(id: id(1), kind: .support, at: 1000, body: "{}")
        XCTAssertLessThan(OutboxRules.supportRetrySecs + RetrySchedule.maxDelay, 24 * 3600)
        XCTAssertTrue(OutboxRules.maySend(i, now: 1000))
        XCTAssertTrue(OutboxRules.maySend(i, now: 999 + OutboxRules.supportRetrySecs))
        XCTAssertFalse(OutboxRules.maySend(i, now: 1000 + OutboxRules.supportRetrySecs))
        XCTAssertFalse(OutboxRules.maySend(i, now: 999), "the clock went back")
        XCTAssertFalse(OutboxRules.expired(i, now: 1000 + OutboxRules.maxAgeSecs * 2), "its text is kept longer")
        XCTAssertTrue(OutboxRules.expired(i, now: 1001 + OutboxRules.maxSupportAgeSecs))
        i.held = true
        XCTAssertFalse(OutboxRules.maySend(i, now: 1000))
        XCTAssertTrue(OutboxRules.maySend(item(2), now: 1000 + OutboxRules.maxAgeSecs), "feedback has its own id for this")
    }

    /// A network that comes and goes can't make it try all the time.
    func testDelay() {
        XCTAssertEqual(OutboxRules.delay(next: 160, lastTry: 100, now: 100), 60)
        XCTAssertEqual(OutboxRules.delay(next: 101, lastTry: 100, now: 101), 14)
        XCTAssertEqual(OutboxRules.delay(next: 90, lastTry: nil, now: 100), 1)
        XCTAssertEqual(OutboxRules.delay(next: 100, lastTry: 9000, now: 100), 1, "the clock went back")
        XCTAssertEqual(OutboxRules.delay(next: 1_000_000, lastTry: nil, now: 100), RetrySchedule.maxDelay)
    }

    func testAServerCanAskForMoreTime() {
        var r = RetrySchedule(dueAt: nil)
        r.failed(now: 1000, atLeast: 300)
        XCTAssertEqual(r.nextAt, 1300)
        r.failed(now: 1000, atLeast: 10)
        XCTAssertEqual(r.nextAt, 1120)
        r.failed(now: 1000, atLeast: 86_400)
        XCTAssertEqual(r.nextAt, 1000 + RetrySchedule.maxDelay)
        XCTAssertFalse(r.isDue(now: 1001))
    }

    func testASentRequestBecomesATicket() throws {
        let typed = try Support.check(message: " It \"broke\"\nagain ", email: "a@b.com").get()
        let body = Support.createBody(typed, version: "1", os: "macOS 15", requestID: "r")
        XCTAssertEqual(Support.request(fromBody: body), typed)
        XCTAssertNil(Support.request(fromBody: "{}"))
    }

    func testTexts() {
        XCTAssertEqual(OutboxText.waiting(0), "")
        XCTAssertEqual(OutboxText.waiting(1), "1 request is waiting to be sent.")
        XCTAssertEqual(OutboxText.waiting(2), "2 requests are waiting to be sent.")
    }

    // MARK: Usage events and log lines (unsent.json)

    func testUnsentSurvivesTheDisk() throws {
        let events = [
            QueuedEvent(event: TelemetryEvent(name: "alert_switch_changed", props: ["alert": .text("cpu"), "enabled": .bool(true)]), at: 100),
            QueuedEvent(event: TelemetryEvent(name: "self_usage", props: ["self_mem_mb": .num(41.5), "self_cpu_pct": .num(1)]), at: 200),
            QueuedEvent(event: TelemetryEvent(name: "session_ended", props: [:]), at: 300),
        ]
        let line = try XCTUnwrap(SentryLogs.clean(level: "error", message: "The log couldn't be saved", at: 150))
        let d = try XCTUnwrap(Unsent.encode(events: events, logs: [line]))
        let back = Unsent.decode(d, now: 300)
        XCTAssertEqual(back.events, events)
        XCTAssertEqual(back.logs, [line])
        // From the future, or older than a week.
        XCTAssertEqual(Unsent.decode(d, now: 250).events.count, 2)
        let later = Unsent.decode(d, now: 201 + Unsent.maxAgeSecs)
        XCTAssertEqual(later.events.count, 1)
        XCTAssertEqual(later.logs, [])
    }

    /// Someone who changes the file can't make the app send other things.
    func testUnsentPassesTheAllowListAgain() throws {
        let bad = QueuedEvent(event: TelemetryEvent(name: "file_opened", props: [:]), at: 1)
        XCTAssertEqual(Unsent.decode(try XCTUnwrap(Unsent.encode(events: [bad], logs: [])), now: 1).events, [])
        let row = "{\"events\":[{\"name\":\"app_opened\",\"at\":1,\"bools\":{},\"nums\":{},\"texts\":{\"mode\":\"/Users/me\",\"path\":\"x\"}},"
            + "{\"name\":\"evil\",\"at\":1,\"bools\":{},\"nums\":{},\"texts\":{}}],"
            + "\"logs\":[{\"level\":\"shout\",\"message\":\"x\",\"at\":1},{\"level\":\"error\",\"message\":\"me@example.com\",\"at\":1}]}"
        let back = Unsent.decode(Data(row.utf8), now: 1)
        XCTAssertEqual(back.events, [QueuedEvent(event: TelemetryEvent(name: "app_opened", props: [:]), at: 1)])
        XCTAssertFalse(back.logs.contains { $0.message.contains("example.com") || $0.level == "shout" })
        for junk in ["", "{", "{}", "[1]"] {
            let r = Unsent.decode(Data(junk.utf8), now: 1)
            XCTAssertTrue(r.events.isEmpty && r.logs.isEmpty, junk)
        }
        XCTAssertTrue(Unsent.decode(Data(count: Unsent.maxFile + 1), now: 1).events.isEmpty)
    }

    func testUnsentIsBoundedAndPaced() throws {
        let e = QueuedEvent(event: TelemetryEvent(name: "app_opened", props: [:]), at: 1)
        let d = try XCTUnwrap(Unsent.encode(events: Array(repeating: e, count: 500), logs: []))
        XCTAssertEqual(Unsent.decode(d, now: 1).events.count, TelemetryQueue.cap)
        XCTAssertTrue(Unsent.isDue(last: nil, now: 5))
        XCTAssertFalse(Unsent.isDue(last: 1000, now: 1599))
        XCTAssertTrue(Unsent.isDue(last: 1000, now: 1600))
        XCTAssertTrue(Unsent.isDue(last: 1000, now: 900), "the clock went back")
    }
}
