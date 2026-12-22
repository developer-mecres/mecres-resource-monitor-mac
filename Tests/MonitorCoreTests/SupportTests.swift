import XCTest
@testable import MonitorCore

final class SupportTests: XCTestCase {
    /// Copied from the relay's test/fixtures.
    private func fixture(_ name: String) throws -> Data {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures")
        return try Data(contentsOf: dir.appendingPathComponent(name + ".json"))
    }

    private let created = SupportCreated(ticketID: "t-1", number: 7, token: "tok", createdAt: "2026-12-22T10:00:00Z")

    private func object(_ s: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any])
    }

    func testCheck() {
        XCTAssertEqual(Support.check(message: "  hi \n", email: " a@b.co "), .success(SupportRequest(message: "hi", email: "a@b.co")))
        XCTAssertEqual(Support.check(message: " \n", email: "a@b.co"), .failure(.empty))
        XCTAssertEqual(Support.check(message: "hi", email: " "), .failure(.needEmail))
        XCTAssertEqual(Support.check(message: String(repeating: "x", count: 2001), email: "a@b.co"), .failure(.tooLong))
        for bad in ["a", "a@b", "@b.co", "a@@b.co", "a b@c.co", "a@.co", "a@b.", "a@b..co", String(repeating: "a", count: 200) + "@b.co"] {
            XCTAssertEqual(Support.check(message: "hi", email: bad), .failure(.badEmail), bad)
        }
    }

    func testCreateBody() throws {
        let body = Support.createBody(SupportRequest(message: "a \"b\"\nc", email: "a@b.co"), version: "1.2",
                                      os: "macOS " + String(repeating: "9", count: 100), requestID: "rid")
        let o = try object(body)
        XCTAssertEqual(o["app"] as? String, "mac")
        XCTAssertEqual(o["platform"] as? String, "mac")
        XCTAssertEqual(o["message"] as? String, "a \"b\"\nc")
        XCTAssertEqual(o["email"] as? String, "a@b.co")
        XCTAssertEqual(o["version"] as? String, "1.2")
        XCTAssertEqual((o["os"] as? String)?.count, 80)
        XCTAssertEqual(o["request_id"] as? String, "rid")
        XCTAssertNil(o["role"])
    }

    func testCreateAnswers() throws {
        let c = try XCTUnwrap(Support.parseCreate(fixture("create")))
        XCTAssertEqual(c.number, 123)
        XCTAssertEqual(c.ticketID, "3f2b8c1e-5a47-4d0e-9b6a-1c2d3e4f5a6b")
        XCTAssertEqual(Support.classifyCreate(status: 200, data: try fixture("create")), .created(c))
        XCTAssertEqual(Support.classifyCreate(status: 200, data: Data("{}".utf8)), .failed)
        XCTAssertEqual(Support.classifyCreate(status: 429, data: Data(#"{"ok":false,"retry_after":300}"#.utf8)), .wait(300))
        XCTAssertEqual(Support.classifyCreate(status: 429, data: Data()), .wait(120))
        XCTAssertEqual(Support.classifyCreate(status: 400, data: Data(#"{"error":"bad_email"}"#.utf8)), .field(.badEmail))
        XCTAssertEqual(Support.classifyCreate(status: 502, data: Data()), .failed)
        XCTAssertEqual(Support.classifyCreate(status: 0, data: Data()), .failed)
    }

    func testListAnswer() throws {
        let items = try XCTUnwrap(Support.parseList(fixture("tickets")))
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[0].update, SupportUpdate(status: .waiting, lastReplyAt: "2026-12-22T11:00:00Z"))
        XCTAssertNil(items[1].update)
        XCTAssertEqual(items[1].error, "invalid")
        XCTAssertNil(Support.parseList(Data("{}".utf8)))
    }

    func testMessagesAnswer() throws {
        let m = try XCTUnwrap(Support.parseMessages(fixture("messages")))
        XCTAssertEqual(m.count, 2)
        XCTAssertTrue(m[0].fromYou)
        XCTAssertFalse(m[1].fromYou)
        XCTAssertEqual(m[1].text, "Fixed in 1.2.")
        XCTAssertNil(Support.parseMessages(Data(#"{"ok":false}"#.utf8)))
    }

    func testStoreRoundTripAndCap() {
        var s = SupportStore()
        s.email = "a@b.co"
        s.add(created, message: "  Hello\n  there ")
        XCTAssertEqual(s.tickets.first?.preview, "Hello there")
        XCTAssertEqual(SupportStore.fromJSON(Data(s.toJSON().utf8)), s)
        for i in 0..<60 {
            s.add(SupportCreated(ticketID: "id\(i)", number: i, token: "t", createdAt: ""), message: "x")
        }
        XCTAssertEqual(s.tickets.count, SupportStore.maxTickets)
        XCTAssertEqual(s.tickets.first?.number, 59)
    }

    func testBadOrForeignDataIsEmpty() {
        for bad in ["", "null", "[]", "{", #"{"schema":2,"owner":"local"}"#, #"{"schema":1,"owner":"member:3","email":"a@b.co"}"#] {
            XCTAssertEqual(SupportStore.fromJSON(Data(bad.utf8)), SupportStore(), bad)
        }
    }

    func testUnreadSeenAndApply() {
        var s = SupportStore()
        s.add(created, message: "x")
        XCTAssertEqual(s.unreadCount, 0)
        s.apply([SupportListItem(id: "t-1", update: SupportUpdate(status: .waiting, lastReplyAt: "2026-12-23T08:00:00Z"), error: nil)])
        XCTAssertEqual(s.unreadCount, 1)
        s.markSeen("t-1")
        XCTAssertEqual(s.unreadCount, 0)
        s.apply([SupportListItem(id: "t-1", update: nil, error: "unavailable")])
        XCTAssertEqual(s.tickets[0].status, .waiting)
    }

    func testRefreshRule() throws {
        let now = try XCTUnwrap(SupportStore.parseISO("2026-12-22T10:00:00Z"))
        var s = SupportStore()
        XCTAssertTrue(s.refreshSet(now: now).isEmpty)
        s.add(created, message: "x")
        XCTAssertEqual(s.refreshSet(now: now).count, 1)
        s.tickets[0].status = .resolved
        XCTAssertEqual(s.refreshSet(now: now + 6 * 86_400).count, 1)
        XCTAssertEqual(s.refreshSet(now: now + 8 * 86_400).count, 0)
        s.tickets[0].status = .open
        XCTAssertEqual(s.refreshSet(now: now + 91 * 86_400).count, 0)
    }

    func testTimesAndTexts() {
        XCTAssertEqual(SupportStore.parseISO("1970-01-01T00:00:00Z"), 0)
        XCTAssertEqual(SupportStore.parseISO("2026-12-22T10:00:00.123+00:00"), 1_797_933_600)
        XCTAssertNil(SupportStore.parseISO("junk"))
        XCTAssertEqual(Support.waitText(61), "You can send another request in 2 min.")
        XCTAssertEqual(Support.waitText(1), "You can send another request in 1 min.")
        XCTAssertEqual(Support.sentText(42), "Sent. Your ticket number is 42.")
    }
}
