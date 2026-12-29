// The support tickets kept on this Mac (shared client contract 3.3 to 3.5).
// Pure logic: the Keychain is in the app, and time is passed in as Unix
// seconds.

import Foundation

public enum TicketStatus: String, Sendable {
    case open, waiting, resolved

    public var text: String {
        switch self {
        case .open: return LC("ticket status\u{4}Open")
        case .waiting: return L("Waiting for you")
        case .resolved: return L("Resolved")
        }
    }
}

public struct SupportTicket: Equatable, Sendable {
    public var id: String
    public var token: String
    public var number: Int
    public var createdAt: String
    /// The first 80 characters of the message.
    public var preview: String
    public var lastReplyAt: String?
    public var seenAt: String?
    public var status: TicketStatus
    public var synced: Bool

    /// Contract 3.4: a reply the person hasn't opened yet.
    public var unread: Bool {
        guard let reply = lastReplyAt else { return false }
        guard let seen = seenAt else { return true }
        if let r = SupportStore.parseISO(reply), let s = SupportStore.parseISO(seen) { return r > s }
        return reply > seen
    }

    /// Contract 3.5: created in the last 90 days, and not resolved or with
    /// activity in the last 7 days.
    public func shouldRefresh(now: UInt64) -> Bool {
        let day: UInt64 = 86_400
        func age(_ iso: String) -> UInt64? {
            SupportStore.parseISO(iso).map { now > $0 ? now - $0 : 0 }
        }
        // An unreadable creation time counts as new, so nothing is dropped by mistake.
        if let a = age(createdAt), a > 90 * day { return false }
        if status != .resolved { return true }
        guard let last = lastReplyAt.flatMap({ age($0) }) ?? age(createdAt) else { return false }
        return last <= 7 * day
    }
}

public struct SupportUpdate: Equatable, Sendable {
    public let status: TicketStatus
    public let lastReplyAt: String?
}

public struct SupportListItem: Equatable, Sendable {
    public let id: String
    /// Nil when the relay gave an error for this ticket.
    public let update: SupportUpdate?
    public let error: String?
}

public struct SupportStore: Equatable, Sendable {
    public static let owner = "local"
    /// Newest first.
    public static let maxTickets = 50
    /// Tickets asked about in one status call.
    public static let maxList = 20

    public var email = ""
    public var tickets: [SupportTicket] = []

    public init() {}

    public var unreadCount: Int { tickets.filter { $0.unread }.count }

    public static func preview(of message: String) -> String {
        String(message.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(80))
    }

    /// A new ticket goes first; the list keeps the newest 50.
    public mutating func add(_ c: SupportCreated, message: String) {
        tickets.removeAll { $0.id == c.ticketID }
        tickets.insert(SupportTicket(id: c.ticketID, token: c.token, number: c.number, createdAt: c.createdAt,
                                     preview: SupportStore.preview(of: message), lastReplyAt: nil, seenAt: nil,
                                     status: .open, synced: true), at: 0)
        if tickets.count > SupportStore.maxTickets { tickets.removeLast(tickets.count - SupportStore.maxTickets) }
    }

    /// Opening a ticket marks its latest reply as seen.
    public mutating func markSeen(_ id: String) {
        guard let i = tickets.firstIndex(where: { $0.id == id }) else { return }
        tickets[i].seenAt = tickets[i].lastReplyAt
    }

    /// The tickets to ask about now. Empty means no network call.
    public func refreshSet(now: UInt64) -> [SupportTicket] {
        Array(tickets.filter { $0.shouldRefresh(now: now) }.prefix(SupportStore.maxList))
    }

    /// Applies a status answer. A failed item leaves its ticket as it was.
    public mutating func apply(_ items: [SupportListItem]) {
        for item in items {
            guard let u = item.update, let i = tickets.firstIndex(where: { $0.id == item.id }) else { continue }
            tickets[i].status = u.status
            tickets[i].lastReplyAt = u.lastReplyAt
        }
    }

    // MARK: JSON

    public func toJSON() -> String {
        func opt(_ s: String?) -> JSONOut { s.map { JSONOut.str($0) } ?? JSONOut.null }
        let list: [JSONOut] = tickets.map { t in
            JSONOut.obj([
                ("id", .str(t.id)), ("token", .str(t.token)), ("number", .int(Int64(t.number))),
                ("created_at", .str(t.createdAt)), ("preview", .str(t.preview)),
                ("last_reply_at", opt(t.lastReplyAt)), ("seen_at", opt(t.seenAt)),
                ("status", .str(t.status.rawValue)), ("synced", .bool(t.synced)),
            ])
        }
        return JSONOut.obj([("schema", .int(1)), ("email", .str(email)), ("owner", .str(SupportStore.owner)),
                            ("tickets", .arr(list))]).text()
    }

    /// Anything unreadable, or kept for another owner, is an empty store.
    public static func fromJSON(_ data: Data) -> SupportStore {
        var s = SupportStore()
        guard let o = Support.object(data), o["schema"] as? Int == 1, o["owner"] as? String == owner else { return s }
        s.email = String((o["email"] as? String ?? "").prefix(Support.maxEmail))
        for any in o["tickets"] as? [Any] ?? [] {
            guard s.tickets.count < maxTickets, let t = any as? [String: Any],
                  let id = t["id"] as? String, let token = t["token"] as? String,
                  let number = t["number"] as? Int else { continue }
            s.tickets.append(SupportTicket(
                id: id, token: token, number: number,
                createdAt: t["created_at"] as? String ?? "",
                preview: String((t["preview"] as? String ?? "").prefix(80)),
                lastReplyAt: t["last_reply_at"] as? String,
                seenAt: t["seen_at"] as? String,
                status: (t["status"] as? String).flatMap { TicketStatus(rawValue: $0) } ?? .open,
                synced: t["synced"] as? Bool ?? true))
        }
        return s
    }

    /// Unix seconds for "YYYY-MM-DDTHH:MM:SS..." (read as UTC; a fraction or
    /// offset after the seconds is ignored).
    public static func parseISO(_ s: String) -> UInt64? {
        let b = Array(s.utf8)
        guard b.count >= 19, b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"),
              b[10] == UInt8(ascii: "T") || b[10] == UInt8(ascii: " "),
              b[13] == UInt8(ascii: ":"), b[16] == UInt8(ascii: ":") else { return nil }
        func num(_ from: Int, _ to: Int) -> Int? {
            var v = 0
            for c in b[from..<to] {
                guard c >= 48, c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            return v
        }
        guard let y = num(0, 4), let m = num(5, 7), let d = num(8, 10),
              let h = num(11, 13), let mi = num(14, 16), let se = num(17, 19),
              y >= 1970, m >= 1, m <= 12, d >= 1, d <= 31, h <= 23, mi <= 59, se <= 60 else { return nil }
        // Days from civil (Howard Hinnant).
        let y2 = m <= 2 ? y - 1 : y
        let era = y2 / 400
        let yoe = y2 - era * 400
        let mp = m > 2 ? m - 3 : m + 9
        let doy = (153 * mp + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let secs = days * 86_400 + h * 3600 + mi * 60 + se
        return secs >= 0 ? UInt64(secs) : nil
    }
}
