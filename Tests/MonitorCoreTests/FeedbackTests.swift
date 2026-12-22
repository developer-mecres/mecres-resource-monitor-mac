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
        XCTAssertEqual(o["event"] as? String, "survey sent")
        XCTAssertEqual(o["distinct_id"] as? String, "fb-1")
        let p = try XCTUnwrap(o["properties"] as? [String: Any])
        XCTAssertEqual(p["$survey_id"] as? String, "01a29a61-1c07-0000-52e5-108fe53eb753")
        XCTAssertEqual(p["$survey_response_7db2e846-2fab-426e-a593-cc825af1a5f2"] as? String, "Quote \" and\nnewline")
        XCTAssertEqual(p["$survey_response_3f7f4b89-abd5-4965-b1dd-285aa74c2fa0"] as? String, "a@b.com")
        XCTAssertEqual(p["$survey_completed"] as? Bool, true)
        XCTAssertEqual(p["message"] as? String, "Quote \" and\nnewline")
        XCTAssertEqual(p["email"] as? String, "a@b.com")
        XCTAssertEqual(p["platform"] as? String, "mac")
        XCTAssertEqual(p["app_version"] as? String, "2026.12.21")
        XCTAssertEqual(p["$process_person_profile"] as? Bool, false)
    }

    func testMoodGoesToTheRatingSurvey() throws {
        let data = Data(FeedbackForm.ratingBody(liked: false, distinctID: "rt-1", version: "1").utf8)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(o["event"] as? String, "survey sent")
        let p = try XCTUnwrap(o["properties"] as? [String: Any])
        XCTAssertEqual(p["$survey_id"] as? String, "01a29a63-f7ee-0000-22a8-63f3a34f0823")
        XCTAssertEqual(p["$survey_response_1281fb14-d38d-4e91-836c-cd95cc186442"] as? String, "Angry")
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
