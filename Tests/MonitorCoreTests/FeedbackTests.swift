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

    private func properties(_ body: String) throws -> [String: Any] {
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        XCTAssertEqual(o["api_key"] as? String, FeedbackForm.token)
        XCTAssertEqual(o["event"] as? String, "survey sent")
        XCTAssertEqual(o["distinct_id"] as? String, "id-1")
        return try XCTUnwrap(o["properties"] as? [String: Any])
    }

    private let category = "$survey_response_5a0c7b3e-8f1d-4c62-9b7a-2e4d6f8a1c35"
    private let message = "$survey_response_7db2e846-2fab-426e-a593-cc825af1a5f2"
    private let emailAnswer = "$survey_response_3f7f4b89-abd5-4965-b1dd-285aa74c2fa0"
    private let ratingAnswer = "$survey_response_1281fb14-d38d-4e91-836c-cd95cc186442"

    func testCategories() {
        XCTAssertEqual(FeedbackCategory.allCases.map(\.rawValue), ["Something isn't working", "Speed or battery", "Feature request",
                                                                  "Design or ease of use", "General comment", "Other"])
    }

    func testBody() throws {
        let fb = Feedback(message: "Quote \" and\nnewline", email: "a@b.com", category: .feature)
        let p = try properties(FeedbackForm.body(fb, distinctID: "id-1", version: "2026.12.22", os: "macOS 15.1", origin: .production))
        XCTAssertEqual(p["$survey_id"] as? String, "01a29e6f-566f-0000-2a2b-39638945f77d")
        XCTAssertEqual(p[category] as? String, "Feature request")
        XCTAssertEqual(p[message] as? String, "Quote \" and\nnewline")
        XCTAssertEqual(p[emailAnswer] as? String, "a@b.com")
        XCTAssertEqual(p["$survey_completed"] as? Bool, true)
        XCTAssertEqual(p["message"] as? String, "Quote \" and\nnewline")
        XCTAssertEqual(p["email"] as? String, "a@b.com")
        XCTAssertEqual(p["platform"] as? String, "mac")
        XCTAssertEqual(p["app_version"] as? String, "2026.12.22")
        XCTAssertEqual(p["os_version"] as? String, "macOS 15.1")
        XCTAssertEqual(p["$process_person_profile"] as? Bool, false)
    }

    func testRatingWithSubmittedTextHasNoEmail() throws {
        let fb = Feedback(message: "slow", email: "a@b.com", category: .speed)
        let body = FeedbackForm.ratingBody(liked: false, feedback: fb, distinctID: "id-1", version: "1", os: "macOS 14.0", origin: .production)
        XCTAssertFalse(body.contains("a@b.com"))
        let p = try properties(body)
        XCTAssertEqual(p["$survey_id"] as? String, "01a29e6f-58dd-0000-a353-6bc91eee69fe")
        XCTAssertEqual(p[ratingAnswer] as? String, "Angry")
        XCTAssertEqual(p[category] as? String, "Speed or battery")
        XCTAssertEqual(p[message] as? String, "slow")
        XCTAssertEqual(p["os_version"] as? String, "macOS 14.0")
    }

    func testRatingAloneHasNoText() throws {
        let p = try properties(FeedbackForm.ratingBody(liked: true, feedback: nil, distinctID: "id-1", version: "1", os: "macOS 14.0", origin: .production))
        XCTAssertEqual(p[ratingAnswer] as? String, "Happy")
        XCTAssertNil(p[category])
        XCTAssertNil(p[message])
        XCTAssertEqual(p["app_version"] as? String, "1")
    }

    func testBodyOmitsEmptyEmailAndCategory() throws {
        let p = try properties(FeedbackForm.body(Feedback(message: "hi", email: ""), distinctID: "id-1", version: "1", os: "macOS 14.0", origin: .production))
        XCTAssertNil(p["email"])
        XCTAssertNil(p[emailAnswer])
        XCTAssertNil(p[category])
    }

    func testOSName() {
        XCTAssertEqual(FeedbackForm.osName(major: 15, minor: 1, patch: 0), "macOS 15.1")
        XCTAssertEqual(FeedbackForm.osName(major: 14, minor: 6, patch: 1), "macOS 14.6.1")
    }

    func testTokenIsAProjectKey() {
        XCTAssertTrue(FeedbackForm.token.hasPrefix("phc_"))
        XCTAssertTrue(FeedbackForm.captureURL.hasPrefix("https://eu.i.posthog.com/"))
    }
}
