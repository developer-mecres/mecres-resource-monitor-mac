import XCTest
@testable import MonitorCore

final class FeedbackTests: XCTestCase {
    func testEmptyMessageIsRefused() {
        XCTAssertEqual(FeedbackForm.check(message: "  \n ", email: ""), .failure(.empty))
    }

    func testTrimsAndKeepsOptionalEmail() {
        let r = FeedbackForm.check(message: "  Love it \n", email: " a@b.com ")
        XCTAssertEqual(r, .success(Feedback(message: "Love it", email: "a@b.com")))
        XCTAssertEqual(FeedbackForm.check(message: "hi", email: ""), .success(Feedback(message: "hi", email: "")))
    }

    func testBadEmailsAreRefused() {
        for e in ["abc", "a@b", "@b.com", "a@@b.com", "a b@c.com", "a@.com", "a@b.", "a@b..com"] {
            XCTAssertEqual(FeedbackForm.check(message: "hi", email: e), .failure(.badEmail), e)
        }
    }

    func testMessageIsCapped() {
        let long = String(repeating: "x", count: 5000)
        guard case .success(let fb) = FeedbackForm.check(message: long, email: "") else { return XCTFail("refused") }
        XCTAssertEqual(fb.message.count, FeedbackForm.maxMessage)
    }

    func testBody() throws {
        let fb = Feedback(message: "Quote \" and\nnewline", email: "a@b.com")
        let data = Data(FeedbackForm.body(.feedback, fb, distinctID: "fb-1", version: "2026.12.21").utf8)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(o["api_key"] as? String, FeedbackForm.token)
        XCTAssertEqual(o["event"] as? String, "feedback_sent")
        XCTAssertEqual(o["distinct_id"] as? String, "fb-1")
        let p = try XCTUnwrap(o["properties"] as? [String: Any])
        XCTAssertEqual(p["message"] as? String, "Quote \" and\nnewline")
        XCTAssertEqual(p["email"] as? String, "a@b.com")
        XCTAssertEqual(p["platform"] as? String, "mac")
        XCTAssertEqual(p["app_version"] as? String, "2026.12.21")
        XCTAssertEqual(p["$process_person_profile"] as? Bool, false)
    }

    func testBodyOmitsEmptyEmail() throws {
        let data = Data(FeedbackForm.body(.feedback, Feedback(message: "hi", email: ""), distinctID: "fb-1", version: "1").utf8)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let p = try XCTUnwrap(o["properties"] as? [String: Any])
        XCTAssertNil(p["email"])
    }

    func testSupportNeedsAnEmailAndHasItsOwnEvent() throws {
        XCTAssertEqual(FeedbackForm.check(.support, message: "help", email: ""), .failure(.needEmail))
        XCTAssertEqual(FeedbackForm.check(.support, message: "help", email: "nope"), .failure(.badEmail))
        guard case .success(let fb) = FeedbackForm.check(.support, message: "help", email: "a@b.com") else { return XCTFail("refused") }
        let data = Data(FeedbackForm.body(.support, fb, distinctID: "fb-1", version: "1").utf8)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(o["event"] as? String, "support_requested")
    }

    func testTokenIsAProjectKey() {
        XCTAssertTrue(FeedbackForm.token.hasPrefix("phc_"))
        XCTAssertTrue(FeedbackForm.captureURL.hasPrefix("https://eu.i.posthog.com/"))
    }
}
