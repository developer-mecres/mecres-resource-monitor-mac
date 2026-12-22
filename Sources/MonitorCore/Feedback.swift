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
    /// A support request without an email: we couldn't reply.
    case needEmail

    public var text: String {
        switch self {
        case .empty: return "Please write a few words first."
        case .badEmail: return "That email address doesn't look right. Fix it or leave it empty."
        case .needEmail: return "Please add your email so we can reply."
        }
    }
}

public struct Feedback: Equatable, Sendable {
    public let message: String
    /// Empty when the person gave none.
    public let email: String
}

/// Which form the text came from. Support needs an email, feedback doesn't.
public enum FeedbackKind: Sendable {
    case feedback, support

    /// The PostHog event name.
    public var event: String { self == .support ? "support_requested" : "survey sent" }
}

public enum FeedbackForm {
    /// Mecres Resource Monitor for Mac, PostHog EU Cloud, project 410499.
    public static let token = "phc_ydh7gZydMisesPkagYFpAhJpvtixUvesCjmFeGUNyAUB"
    public static let captureURL = "https://eu.i.posthog.com/capture/"
    public static let maxMessage = 2000
    public static let maxEmail = 200

    // PostHog surveys (project 410499): feedback form and thumbs rating.
    static let feedbackSurveyID = "01a29a61-1c07-0000-52e5-108fe53eb753"
    static let ratingSurveyID = "01a29a63-f7ee-0000-22a8-63f3a34f0823"
    static let qRating = "1281fb14-d38d-4e91-836c-cd95cc186442"
    static let qMessage = "7db2e846-2fab-426e-a593-cc825af1a5f2"
    static let qEmail = "3f7f4b89-abd5-4965-b1dd-285aa74c2fa0"

    /// The two-smiley mood answer (Happy or Angry) as a "survey sent" event for the rating survey.
    public static func ratingBody(liked: Bool, distinctID: String, version: String) -> String {
        JSONOut.obj([
            ("api_key", .str(token)),
            ("event", .str("survey sent")),
            ("distinct_id", .str(distinctID)),
            ("properties", .obj([
                ("$survey_id", .str(ratingSurveyID)),
                ("$survey_submission_id", .str(distinctID)),
                ("$survey_completed", .bool(true)),
                ("$survey_questions", .arr([.obj([("id", .str(qRating)), ("question", .str("How is Resource Monitor working for you?"))])])),
                ("$survey_response_" + qRating, .str(liked ? "Happy" : "Angry")),
                ("app_version", .str(version)),
                ("platform", .str("mac")),
                ("$process_person_profile", .bool(false)),
                ("$geoip_disable", .bool(true)),
            ])),
        ]).text()
    }

    /// Trims and caps both fields. The email is optional (required for support), but if given it
    /// must look like one.
    public static func check(_ kind: FeedbackKind = .feedback, message: String, email: String) -> Result<Feedback, FeedbackProblem> {
        let m = String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxMessage))
        guard !m.isEmpty else { return .failure(.empty) }
        let e = String(email.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxEmail))
        guard !(e.isEmpty && kind == .support) else { return .failure(.needEmail) }
        guard e.isEmpty || plausibleEmail(e) else { return .failure(.badEmail) }
        return .success(Feedback(message: m, email: e))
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
    public static func body(_ kind: FeedbackKind = .feedback, _ fb: Feedback, distinctID: String, version: String) -> String {
        var props: [(String, JSONOut)] = [
            ("message", .str(fb.message)),
            ("app_version", .str(version)),
            ("platform", .str("mac")),
            ("$process_person_profile", .bool(false)),
            ("$geoip_disable", .bool(true)),
        ]
        if !fb.email.isEmpty { props.append(("email", .str(fb.email))) }
        if kind == .feedback {
            // PostHog headless survey ("api" type): one "survey sent" event per submission.
            var qs: [JSONOut] = [.obj([("id", .str(qMessage)), ("question", .str("What would you like to tell us?"))])]
            props.append(("$survey_response_" + qMessage, .str(fb.message)))
            if !fb.email.isEmpty {
                qs.append(.obj([("id", .str(qEmail)), ("question", .str("Your email (optional, only if you want a reply)"))]))
                props.append(("$survey_response_" + qEmail, .str(fb.email)))
            }
            props.append(("$survey_id", .str(feedbackSurveyID)))
            props.append(("$survey_submission_id", .str(distinctID)))
            props.append(("$survey_completed", .bool(true)))
            props.append(("$survey_questions", .arr(qs)))
        }
        return JSONOut.obj([
            ("api_key", .str(token)),
            ("event", .str(kind.event)),
            ("distinct_id", .str(distinctID)),
            ("properties", .obj(props)),
        ]).text()
    }
}
