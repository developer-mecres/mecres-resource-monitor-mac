// The feedback form's pure parts: checking what was typed and building the
// PostHog event. No networking and no AppKit, so it is unit tested. The form
// itself is Sources/ResourceMonitor/FeedbackWindow.swift.
//
// Unlike usage events this is NOT passed through the Telemetry allow-list and
// does not depend on the "Share usage data" setting: the person typed the
// text and pressed Send, which is their own choice to send it. The project
// key is a write-only public key (it can only add events), so it is safe to
// ship in the app.

import Foundation

public enum FeedbackProblem: Error, Equatable, Sendable {
    case empty, badEmail

    public var text: String {
        switch self {
        case .empty: return L("Please write a few words first.")
        case .badEmail: return L("That email address doesn't look right. Fix it or leave it empty.")
        }
    }
}

/// The same list in every Mecres app. The English text is what is sent.
public enum FeedbackCategory: String, CaseIterable, Sendable {
    case notWorking = "Something isn't working"
    case speed = "Speed or battery"
    case feature = "Feature request"
    case design = "Design or ease of use"
    case general = "General comment"
    case other = "Other"

    /// What the form shows, in the user's language (rawValue is what is sent).
    public var label: String {
        switch self {
        case .notWorking: return L("Something isn't working")
        case .speed: return L("Speed or battery")
        case .feature: return L("Feature request")
        case .design: return L("Design or ease of use")
        case .general: return L("General comment")
        case .other: return LC("feedback category\u{4}Other")
        }
    }
}

public struct Feedback: Equatable, Sendable {
    public let message: String
    /// Empty when the person gave none.
    public let email: String
    public let category: FeedbackCategory?

    public init(message: String, email: String, category: FeedbackCategory? = nil) {
        self.message = message
        self.email = email
        self.category = category
    }
}

public enum FeedbackForm {
    /// PostHog EU Cloud, project 410479 (shared with the Windows app; the
    /// Mac app has its own surveys and sends `platform: mac`).
    public static let token = "phc_pMnQ23jFdwk4jb6p8CiqHiqjQEoDNoobCuAFtX7jux92"
    public static let captureURL = "https://eu.i.posthog.com/capture/"
    public static let maxMessage = 2000
    public static let maxEmail = 200

    // The Mac's headless surveys: feedback form and Happy/Angry rating.
    static let feedbackSurveyID = "01a29e6f-566f-0000-2a2b-39638945f77d"
    static let ratingSurveyID = "01a29e6f-58dd-0000-a353-6bc91eee69fe"
    static let qRating = "1281fb14-d38d-4e91-836c-cd95cc186442"
    static let qCategory = "5a0c7b3e-8f1d-4c62-9b7a-2e4d6f8a1c35"
    static let qMessage = "7db2e846-2fab-426e-a593-cc825af1a5f2"
    static let qEmail = "3f7f4b89-abd5-4965-b1dd-285aa74c2fa0"

    /// "macOS 15.1" or "macOS 14.6.1".
    public static func osName(major: Int, minor: Int, patch: Int) -> String {
        patch > 0 ? "macOS \(major).\(minor).\(patch)" : "macOS \(major).\(minor)"
    }

    private static func question(_ id: String, _ text: String) -> JSONOut {
        .obj([("id", .str(id)), ("question", .str(text))])
    }

    private static let categoryQuestion = "What is your feedback about?"
    private static let messageQuestion = "What would you like to tell us?"

    /// One "survey sent" event.
    private static func event(survey: String, distinctID: String, version: String, os: String, origin: Origin,
                              questions: [JSONOut], answers: [(String, JSONOut)]) -> String {
        var props: [(String, JSONOut)] = [
            ("$survey_id", .str(survey)),
            ("$survey_submission_id", .str(distinctID)),
            ("$survey_completed", .bool(true)),
            ("$survey_questions", .arr(questions)),
        ]
        props += answers
        let common: [(String, JSONOut)] = [
            ("app_version", .str(version)),
            ("os_version", .str(os)),
            ("platform", .str("mac")),
            ("$process_person_profile", .bool(false)),
            ("$geoip_disable", .bool(true)),
        ]
        props += common + origin.postHog
        return JSONOut.obj([
            ("api_key", .str(token)),
            ("event", .str("survey sent")),
            ("distinct_id", .str(distinctID)),
            ("properties", .obj(props)),
        ]).text()
    }

    /// The Happy or Angry answer for the rating survey. `feedback` is what
    /// was submitted with it (nil: the form was closed). Never the email.
    public static func ratingBody(liked: Bool, feedback: Feedback?, distinctID: String, version: String, os: String, origin: Origin) -> String {
        var answers: [(String, JSONOut)] = [("$survey_response_" + qRating, .str(liked ? "Happy" : "Angry"))]
        if let c = feedback?.category { answers.append(("$survey_response_" + qCategory, .str(c.rawValue))) }
        if let m = feedback?.message { answers.append(("$survey_response_" + qMessage, .str(m))) }
        let questions = [question(qRating, "How is Mecres Resource Monitor working for you?"),
                         question(qCategory, categoryQuestion), question(qMessage, messageQuestion)]
        return event(survey: ratingSurveyID, distinctID: distinctID, version: version, os: os, origin: origin,
                     questions: questions, answers: answers)
    }

    /// Trims and caps both fields. The email is optional, but if given it
    /// must look like one. (Contact support is Support.swift.)
    public static func check(message: String, email: String,
                             category: FeedbackCategory? = nil) -> Result<Feedback, FeedbackProblem> {
        let m = String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxMessage))
        guard !m.isEmpty else { return .failure(.empty) }
        let e = String(email.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxEmail))
        guard e.isEmpty || plausibleEmail(e) else { return .failure(.badEmail) }
        return .success(Feedback(message: m, email: e, category: category))
    }

    static func plausibleEmail(_ e: String) -> Bool {
        let parts = e.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let domain = parts[1]
        guard domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix("."), !domain.contains("..") else { return false }
        return !e.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    /// The body of POST {captureURL}. The distinct id is random per send and
    /// not tied to the install id, so feedback can't be linked to usage data.
    public static func body(_ fb: Feedback, distinctID: String, version: String, os: String, origin: Origin) -> String {
        var answers: [(String, JSONOut)] = []
        if let c = fb.category { answers.append(("$survey_response_" + qCategory, .str(c.rawValue))) }
        answers.append(("$survey_response_" + qMessage, .str(fb.message)))
        answers.append(("message", .str(fb.message)))
        if !fb.email.isEmpty {
            answers.append(("$survey_response_" + qEmail, .str(fb.email)))
            answers.append(("email", .str(fb.email)))
        }
        let questions = [question(qCategory, categoryQuestion), question(qMessage, messageQuestion),
                         question(qEmail, "Your email (optional, only if you want a reply)")]
        return event(survey: feedbackSurveyID, distinctID: distinctID, version: version, os: os, origin: origin,
                     questions: questions, answers: answers)
    }
}
