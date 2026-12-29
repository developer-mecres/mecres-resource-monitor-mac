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
    /// Not sent again by itself: only a support request, whose text then
    /// waits for its form to be opened.
    public var held: Bool

    public init(id: String, kind: Kind, at: UInt64, body: String, held: Bool = false) {
        self.id = id
        self.kind = kind
        self.at = at
        self.body = body
        self.held = held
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
    public static let maxItems = 5
    public static let maxAgeSecs: UInt64 = 7 * 24 * 3600
    /// The text of a support request is kept longer: someone waits for help.
    public static let maxSupportAgeSecs: UInt64 = 30 * 24 * 3600
    /// The support service knows a request again for 24 hours, so one that
    /// arrived without us hearing of it can't become a second ticket. After
    /// this it is no longer sent by itself.
    public static let supportRetrySecs: UInt64 = 20 * 3600
    /// 2000 characters fit many times over.
    public static let maxFile = 256 * 1024
    /// The shortest time between two tries, however often the network
    /// comes and goes.
    public static let minGapSecs: UInt64 = 15

    /// Too old to send. A clock that was set back doesn't make it old.
    public static func expired(_ i: OutboxItem, now: UInt64) -> Bool {
        now > i.at && now - i.at > (i.kind == .support ? maxSupportAgeSecs : maxAgeSecs)
    }

    /// Whether it may be sent again by itself. When the clock was set back
    /// the age of a support request is unknown, so it is not.
    public static func maySend(_ i: OutboxItem, now: UInt64) -> Bool {
        if i.held { return false }
        return i.kind != .support || (i.at <= now && now - i.at < supportRetrySecs)
    }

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
    public static let kept = L("We can't be reached right now. It's kept on this Mac and is sent by itself once the connection is back.")
    public static let privacy = L("If it can't be sent right away, it is kept on this Mac until it is, for at most 7 days.")
    public static let supportPrivacy = L("If it can't be sent right away, it is kept on this Mac, for at most 30 days.")
    public static let draft = L("We couldn't confirm that this request reached us. Please check it and send it again.")
    public static let refusedTitle = L("Your support request couldn't be sent")
    public static let refusedBody = L("Your text is kept. Open Contact support to send it again.")
    public static let sentTitle = L("Your support request was sent")

    /// For the ticket list. Empty when nothing waits.
    public static func waiting(_ n: Int) -> String {
        n == 0 ? "" : LN("{0} request is waiting to be sent.", "{0} requests are waiting to be sent.", n)
    }
}

/// Usage events and log lines that couldn't be sent yet, for the file
/// `unsent.json`. They are the ones of docs/TELEMETRY.md, and pass the
/// allow-list and the scrubber again when read.
public enum Unsent {
    public static let maxFile = 256 * 1024
    public static let maxAgeSecs: UInt64 = 7 * 24 * 3600
    /// While offline the file is written again this often, for a crash or a
    /// power cut; at quit always.
    public static let saveSecs: UInt64 = 600

    private struct Row: Codable {
        var name: String
        var at: UInt64
        var bools: [String: Bool]
        var nums: [String: Double]
        var texts: [String: String]
    }

    private struct Line: Codable {
        var level: String
        var message: String
        var at: UInt64
    }

    private struct File: Codable {
        var events: [Row]
        var logs: [Line]
    }

    /// Nil when it would be too big.
    public static func encode(events: [QueuedEvent], logs: [LogLine]) -> Data? {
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
        let file = File(events: rows, logs: logs.map { Line(level: $0.level, message: $0.message, at: $0.at) })
        guard let d = try? JSONEncoder().encode(file), d.count <= maxFile else { return nil }
        return d
    }

    /// Nothing at all for a damaged file.
    public static func decode(_ data: Data, now: UInt64) -> (events: [QueuedEvent], logs: [LogLine]) {
        guard data.count <= maxFile, let f = try? JSONDecoder().decode(File.self, from: data) else { return (events: [], logs: []) }
        func fresh(_ at: UInt64) -> Bool { at <= now && now - at <= maxAgeSecs }
        let events = f.events.suffix(TelemetryQueue.cap).compactMap { r -> QueuedEvent? in
            guard fresh(r.at) else { return nil }
            var props: [String: TelemetryValue] = [:]
            for (k, v) in r.bools { props[k] = .bool(v) }
            for (k, v) in r.nums { props[k] = .num(v) }
            for (k, v) in r.texts { props[k] = .text(v) }
            return Telemetry.filter(TelemetryEvent(name: r.name, props: props)).map { QueuedEvent(event: $0, at: r.at) }
        }
        let logs = f.logs.suffix(SentryLogs.queueCap).compactMap { l -> LogLine? in
            fresh(l.at) ? SentryLogs.clean(level: l.level, message: l.message, at: l.at) : nil
        }
        return (events: events, logs: logs)
    }

    /// Whether the file is due for another save. `last`: the last one.
    public static func isDue(last: UInt64?, now: UInt64) -> Bool {
        guard let l = last else { return true }
        return now < l || now - l >= saveSecs
    }
}
