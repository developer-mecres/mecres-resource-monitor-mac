// Messages the user sent that couldn't go out yet: the rules and the file
// format. The app's part, which keeps and sends them, is
// Sources/ResourceMonitor/Outbox.swift.
//
// Only what someone chose to send gets here: after they pressed Send, or a
// Happy or Angry tap. Pure logic, unit tested. Nothing in a message is ever
// logged.

import Foundation

public struct OutboxItem: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case feedback, rating, support }

    /// A UUID, also the file's name.
    public var id: String
    public var kind: Kind
    /// When it was written, in seconds since 1970.
    public var at: UInt64
    /// The request exactly as it is sent. It has an id of its own, so one
    /// that arrives twice counts once.
    public var body: String

    public init(id: String, kind: Kind, at: UInt64, body: String) {
        self.id = id
        self.kind = kind
        self.at = at
        self.body = body
    }

    public var fileName: String { id + ".json" }

    public func toData() -> Data? {
        guard InstallID.isValid(id), let d = try? JSONEncoder().encode(self), d.count <= OutboxRules.maxFile else { return nil }
        return d
    }

    /// Nil for anything that isn't a whole, sane message.
    public static func parse(_ data: Data) -> OutboxItem? {
        guard data.count <= OutboxRules.maxFile, let i = try? JSONDecoder().decode(OutboxItem.self, from: data),
              InstallID.isValid(i.id), Support.object(Data(i.body.utf8)) != nil else { return nil }
        return i
    }
}

public enum OutboxRules {
    /// More than this many waiting is not kept: the form then says it
    /// couldn't send, as without an outbox.
    public static let maxItems = 20
    public static let maxAgeSecs: UInt64 = 14 * 24 * 3600
    /// 2000 characters fit many times over.
    public static let maxFile = 256 * 1024
    /// The shortest time between two tries, however often the network
    /// comes and goes.
    public static let minGapSecs: UInt64 = 15

    /// Too old to send. A clock that was set back doesn't make it old.
    public static func expired(_ i: OutboxItem, now: UInt64) -> Bool { now > i.at && now - i.at > maxAgeSecs }

    /// The messages to send, oldest first, and the files to delete.
    /// `files`: name and content; nil content when it is too big to read.
    public static func load(_ files: [(name: String, data: Data?)], now: UInt64) -> (keep: [OutboxItem], delete: [String]) {
        var keep: [OutboxItem] = []
        var delete: [String] = []
        for f in files {
            if let i = f.data.flatMap(OutboxItem.parse), i.fileName == f.name, !expired(i, now: now) {
                keep.append(i)
            } else {
                delete.append(f.name)
            }
        }
        keep.sort { $0.at != $1.at ? $0.at < $1.at : $0.id < $1.id }
        if keep.count > maxItems {
            delete += keep[maxItems...].map(\.fileName)
            keep.removeLast(keep.count - maxItems)
        }
        return (keep, delete)
    }

    /// Seconds until the next look, never sooner than `minGapSecs` after the
    /// last try and never later than the longest backoff.
    public static func delay(next: UInt64, lastTry: UInt64?, now: UInt64) -> UInt64 {
        var at = next
        if let l = lastTry, l <= now { at = max(at, l + minGapSecs) }
        return min(max(at > now ? at - now : 0, 1), RetrySchedule.maxDelay)
    }
}

public enum OutboxText {
    public static let kept = "We can't be reached right now. It's kept on this Mac and is sent by itself once the connection is back."
    public static let privacy = "If it can't be sent right away, it is kept on this Mac until it is, for at most 14 days."
    public static let refusedTitle = "Your support request couldn't be sent"
    public static let refusedBody = "Please send it again from Help and support."
    public static let sentTitle = "Your support request was sent"

    /// For the ticket list. Empty when nothing waits.
    public static func waiting(_ n: Int) -> String {
        n == 0 ? "" : n == 1 ? "1 request is waiting to be sent." : "\(n) requests are waiting to be sent."
    }
}

/// Usage events that couldn't be sent before the app quit. They are the
/// events of docs/TELEMETRY.md and pass the allow-list again when read.
public enum SavedEvents {
    public static let maxFile = 256 * 1024
    public static let maxAgeSecs: UInt64 = 7 * 24 * 3600

    private struct Row: Codable {
        var name: String
        var at: UInt64
        var bools: [String: Bool]
        var nums: [String: Double]
        var texts: [String: String]
    }

    public static func encode(_ events: [QueuedEvent]) -> Data? {
        let rows = events.compactMap { q -> Row? in
            guard let e = Telemetry.filter(q.event) else { return nil }
            var r = Row(name: e.name, at: q.at, bools: [:], nums: [:], texts: [:])
            for (k, v) in e.props {
                switch v {
                case .bool(let b): r.bools[k] = b
                case .num(let n): r.nums[k] = n
                case .text(let t): r.texts[k] = t
                }
            }
            return r
        }
        return try? JSONEncoder().encode(rows)
    }

    public static func decode(_ data: Data, now: UInt64) -> [QueuedEvent] {
        guard data.count <= maxFile, let rows = try? JSONDecoder().decode([Row].self, from: data) else { return [] }
        return rows.suffix(TelemetryQueue.cap).compactMap { r -> QueuedEvent? in
            guard r.at <= now, now - r.at <= maxAgeSecs else { return nil }
            var props: [String: TelemetryValue] = [:]
            for (k, v) in r.bools { props[k] = .bool(v) }
            for (k, v) in r.nums { props[k] = .num(v) }
            for (k, v) in r.texts { props[k] = .text(v) }
            return Telemetry.filter(TelemetryEvent(name: r.name, props: props)).map { QueuedEvent(event: $0, at: r.at) }
        }
    }
}
