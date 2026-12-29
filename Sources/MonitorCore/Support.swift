// Contact support, the pure parts: the texts, checking what was typed, the
// bodies sent to the Mecres support relay and how its answers are read.
// No networking, Keychain or AppKit, so it is unit tested. The list of
// tickets kept on the Mac is SupportStore.swift.
//
// The email, message, ticket id and token are never logged or reported.

import Foundation

public enum SupportProblem: Error, Equatable, Sendable {
    case empty, tooLong, needEmail, badEmail

    public var text: String {
        switch self {
        case .empty: return L("Please write your message first.")
        case .tooLong: return L("That message is too long. Please shorten it.")
        case .needEmail: return L("Please add your email so we can reply.")
        case .badEmail: return L("That email address doesn't look right.")
        }
    }
}

public struct SupportRequest: Equatable, Sendable {
    public let message: String
    public let email: String
}

public struct SupportCreated: Equatable, Sendable {
    public let ticketID: String
    public let number: Int
    public let token: String
    public let createdAt: String
}

/// What the relay said to a create request.
public enum SupportOutcome: Equatable, Sendable {
    case created(SupportCreated)
    /// 429: wait this many seconds.
    case wait(UInt64)
    /// 400 about a field: show it next to the form.
    case field(SupportProblem)
    case failed
}

public struct SupportMessage: Equatable, Sendable {
    public let fromYou: Bool
    public let text: String
    public let at: String
}

public enum Support {
    /// The relay's address. The one place it is written.
    public static let relayBase = "https://support-api.mecres.com"
    public static let maxMessage = 2000
    public static let maxEmail = 200
    /// The wait between two requests from this Mac.
    public static let cooldownSecs: UInt64 = 120

    // The texts (shared client contract 3.7), in the user's language.
    public static let emailReason = L("We need your email because our replies go there. They also appear in My tickets.")
    public static let privacyLine = L("Pressing Send sends your message, email, app version and macOS version to Mecres.")
    public static let failed = L("Couldn't send it. Check your internet connection and try again.")
    public static let replyByEmail = L("To answer, reply to our email.")
    public static let ticketsEmpty = L("You have no support tickets yet.")
    public static let clear = L("Clear my support data")
    public static let clearConfirm = L("This removes your email and ticket list from this device. Tickets already sent are not deleted.")
    public static let sender = L("Mecres Support")
    public static let loadFailed = L("Couldn't load this ticket. Try again later.")

    public static func sentText(_ number: Int) -> String {
        L("Sent. Your ticket number is {0}.", number)
    }

    /// Rounded up to whole minutes, at least 1.
    public static func waitText(_ secs: UInt64) -> String {
        L("You can send another request in {0} min.", max((secs + 59) / 60, 1))
    }

    /// Trims both and checks them (contract 3.1). Lengths are counted as the
    /// relay counts them (UTF-16 units).
    public static func check(message: String, email: String) -> Result<SupportRequest, SupportProblem> {
        let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty else { return .failure(.empty) }
        guard m.utf16.count <= maxMessage else { return .failure(.tooLong) }
        guard !e.isEmpty else { return .failure(.needEmail) }
        guard e.utf16.count <= maxEmail, FeedbackForm.plausibleEmail(e) else { return .failure(.badEmail) }
        return .success(SupportRequest(message: m, email: e))
    }

    // MARK: Bodies

    /// The body of POST /v1/support.
    public static func createBody(_ r: SupportRequest, version: String, os: String, requestID: String) -> String {
        JSONOut.obj([
            ("app", .str("mac")),
            ("message", .str(r.message)),
            ("email", .str(r.email)),
            ("version", .str(String(version.prefix(40)))),
            ("platform", .str("mac")),
            ("os", .str(String(os.prefix(80)))),
            ("request_id", .str(requestID)),
        ]).text()
    }

    /// What was typed, read back from such a body: a request that waited
    /// becomes a ticket once it is sent.
    public static func request(fromBody body: String) -> SupportRequest? {
        guard let o = object(Data(body.utf8)), let m = o["message"] as? String, let e = o["email"] as? String else { return nil }
        return SupportRequest(message: m, email: e)
    }

    /// The body of POST /v1/tickets (at most 20 tickets).
    public static func listBody(_ tickets: [SupportTicket]) -> String {
        JSONOut.obj([("tickets", .arr(tickets.prefix(SupportStore.maxList).map {
            JSONOut.obj([("id", .str($0.id)), ("token", .str($0.token)), ("number", .int(Int64($0.number)))])
        }))]).text()
    }

    /// The body of POST /v1/tickets/messages.
    public static func messagesBody(id: String, token: String) -> String {
        JSONOut.obj([("id", .str(id)), ("token", .str(token))]).text()
    }

    // MARK: Answers

    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static func parseCreate(_ data: Data) -> SupportCreated? {
        guard let o = object(data), o["ok"] as? Bool == true,
              let id = o["ticket_id"] as? String, !id.isEmpty,
              let token = o["token"] as? String, !token.isEmpty,
              let number = o["number"] as? Int else { return nil }
        return SupportCreated(ticketID: id, number: number, token: token, createdAt: o["created_at"] as? String ?? "")
    }

    public static func classifyCreate(status: Int, data: Data) -> SupportOutcome {
        switch status {
        case 200, 201:
            if let c = parseCreate(data) { return .created(c) }
            return .failed
        case 429:
            let secs = object(data)?["retry_after"] as? Int ?? Int(cooldownSecs)
            // Never less than a second, never more than a day.
            return .wait(UInt64(min(max(secs, 1), 86_400)))
        case 400:
            switch object(data)?["error"] as? String {
            case "empty_message": return .field(.empty)
            case "bad_email": return .field(.badEmail)
            default: return .failed
            }
        default:
            return .failed
        }
    }

    public static func parseList(_ data: Data) -> [SupportListItem]? {
        guard let o = object(data), o["ok"] as? Bool == true, let list = o["tickets"] as? [Any] else { return nil }
        return list.compactMap { any -> SupportListItem? in
            guard let t = any as? [String: Any], let id = t["id"] as? String else { return nil }
            guard t["ok"] as? Bool == true, let status = (t["status"] as? String).flatMap({ TicketStatus(rawValue: $0) }) else {
                return SupportListItem(id: id, update: nil, error: t["error"] as? String ?? "invalid")
            }
            return SupportListItem(id: id, update: SupportUpdate(status: status, lastReplyAt: t["last_reply_at"] as? String), error: nil)
        }
    }

    public static func parseMessages(_ data: Data) -> [SupportMessage]? {
        guard let o = object(data), o["ok"] as? Bool == true, let list = o["messages"] as? [Any] else { return nil }
        return list.compactMap { any -> SupportMessage? in
            guard let m = any as? [String: Any], let text = m["text"] as? String else { return nil }
            return SupportMessage(fromYou: m["from"] as? String == "you", text: text, at: m["at"] as? String ?? "")
        }
    }
}
