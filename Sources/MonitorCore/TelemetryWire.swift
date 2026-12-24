// The pure parts of crash reports (Sentry) and usage data (PostHog): key
// parsing, crash text scrubbing, the crash file, the two wire formats, the
// send queue and the install id. No networking and no clock: callers pass
// the time in, so everything here is unit tested. See docs/TELEMETRY.md.

import Foundation

// MARK: Keys

/// A Sentry DSN of the form https://KEY@HOST/PROJECT. Anything else is
/// refused, and a refused key means crash reports are off.
public struct SentryDSN: Equatable, Sendable {
    public let publicKey: String
    /// Lowercased, with an optional :port.
    public let host: String
    public let projectID: String

    public var envelopeURL: String { "https://\(host)/api/\(projectID)/envelope/" }

    public init?(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = "https://"
        guard t.count <= 300, t.lowercased().hasPrefix(scheme) else { return nil }
        let rest = t.dropFirst(scheme.count)
        guard let at = rest.firstIndex(of: "@") else { return nil }
        let key = rest[..<at]
        let after = rest[rest.index(after: at)...]
        guard let slash = after.firstIndex(of: "/") else { return nil }
        let host = after[..<slash]
        var project = after[after.index(after: slash)...]
        if project.hasSuffix("/") { project = project.dropLast() }
        guard !key.isEmpty, key.count <= 64, key.unicodeScalars.allSatisfy(ASCII.isAlnum) else { return nil }
        guard let h = ASCII.validHost(host) else { return nil }
        guard !project.isEmpty, project.count <= 20, project.unicodeScalars.allSatisfy(ASCII.isDigit) else { return nil }
        publicKey = String(key)
        self.host = h
        projectID = String(project)
    }
}

/// A PostHog project key (always starts phc_, so a personal or secret key
/// can never be built in by mistake) and an https host with no path.
public struct PostHogConfig: Equatable, Sendable {
    public static let defaultHost = "https://us.i.posthog.com"
    public let key: String
    public let host: String

    public var batchURL: String { "\(host)/batch/" }

    public init?(key rawKey: String, host rawHost: String?) {
        let k = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.hasPrefix("phc_"), (8...120).contains(k.count),
              k.unicodeScalars.allSatisfy({ ASCII.isAlnum($0) || $0 == "_" || $0 == "-" }) else { return nil }
        var h = (rawHost ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if h.isEmpty { h = PostHogConfig.defaultHost }
        let scheme = "https://"
        guard h.count <= 300, h.lowercased().hasPrefix(scheme) else { return nil }
        var name = h.dropFirst(scheme.count)
        if name.hasSuffix("/") { name = name.dropLast() }
        guard let valid = ASCII.validHost(name) else { return nil }
        key = k
        host = scheme + valid
    }
}

/// What the build put in. A missing or malformed key turns that half off.
public struct TelemetryKeys: Equatable, Sendable {
    public let sentry: SentryDSN?
    public let posthog: PostHogConfig?

    public init(sentryDSN: String?, postHogKey: String?, postHogHost: String?) {
        sentry = sentryDSN.flatMap(SentryDSN.init)
        posthog = postHogKey.flatMap { PostHogConfig(key: $0, host: postHogHost) }
    }

    public var any: Bool { sentry != nil || posthog != nil }
}

enum ASCII {
    static func isDigit(_ c: Unicode.Scalar) -> Bool { (48...57).contains(c.value) }
    static func isAlnum(_ c: Unicode.Scalar) -> Bool { CharacterSetASCII.isAlnum(c) }

    /// "host.name" or "host.name:port", letters, digits and hyphens only.
    /// Returns it lowercased, or nil.
    static func validHost(_ s: Substring) -> String? {
        var name = s
        if let colon = s.firstIndex(of: ":") {
            name = s[..<colon]
            let port = s[s.index(after: colon)...]
            guard (1...5).contains(port.count), port.unicodeScalars.allSatisfy(isDigit),
                  let p = Int(port), (1...65535).contains(p) else { return nil }
        }
        guard !name.isEmpty, name.count <= 253 else { return nil }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return nil }
        for l in labels {
            guard !l.isEmpty, l.count <= 63, l.first != "-", l.last != "-",
                  l.unicodeScalars.allSatisfy({ isAlnum($0) || $0 == "-" }) else { return nil }
        }
        return s.lowercased()
    }
}

// MARK: Scrubbing crash text

public enum Scrub {
    public static let maxLength = 300
    public static let removed = "<removed>"

    /// Replaces paths, emails, URLs and runs of 6+ digits with <removed>,
    /// then cuts the text to 300 characters. A quoted path with spaces
    /// ('/Users/x/My Files/a.txt') is removed up to its closing quote.
    public static func text(_ s: String) -> String {
        var out = ""
        var tok = ""
        var skipUntil: Character?

        func endToken() {
            defer { tok = "" }
            guard !tok.isEmpty else { return }
            if let q = skipUntil {
                // Inside a quoted path: everything up to the closing quote goes.
                if tok.contains(q) { skipUntil = nil }
                return
            }
            if let q = tok.first, q == "'" || q == "\"", tok.count > 1 {
                let inner = tok.dropFirst()
                if sensitive(inner) {
                    out += removed
                    if !inner.contains(q) { skipUntil = q }
                    return
                }
            }
            if sensitive(Substring(tok)) {
                out += removed
            } else {
                out += maskDigits(tok)
            }
        }

        for c in s {
            if c.isWhitespace {
                endToken()
                if skipUntil == nil { out.append(c) }
            } else {
                tok.append(c)
            }
        }
        endToken()
        return String(out.prefix(maxLength))
    }

    static func sensitive(_ t: Substring) -> Bool {
        t.contains("/") || t.contains("\\") || t.contains("@") || t.first == "~"
    }

    static func maskDigits(_ t: String) -> String {
        var out = ""
        var run = ""
        func endRun() {
            out += run.count >= 6 ? removed : run
            run = ""
        }
        for c in t.unicodeScalars {
            if ASCII.isDigit(c) {
                run.unicodeScalars.append(c)
            } else {
                endRun()
                out.unicodeScalars.append(c)
            }
        }
        endRun()
        return out
    }

    /// A short identifier (version, OS version) or nil.
    static func ident(_ s: String?, max: Int = 40) -> String? {
        guard let s, !s.isEmpty, s.count <= max,
              s.unicodeScalars.allSatisfy({ ASCII.isAlnum($0) || ".-_+".unicodeScalars.contains($0) }) else { return nil }
        return s
    }
}

// MARK: The crash file

/// One crash, as written to crashes/ in the data folder and sent on the
/// next launch. Same JSON on Windows and Mac.
public struct CrashReport: Codable, Equatable, Sendable {
    public static let maxFrames = 32
    /// A crash file is a few KB; anything bigger isn't one and is deleted unread.
    public static let maxFileBytes = 64 * 1024

    /// "signal", "objc_exception", "hang" (Mac); "panic", "exception" (Windows).
    public var kind: String
    public var message: String
    /// Source file and line (Windows panics only), relative to the repo.
    public var location: String?
    /// Signal number or Windows exception code.
    public var code: Int64?
    /// Fault address as an offset inside the binary, "0x..".
    public var offset: String?
    /// Return addresses as offsets inside the binary ("0x.."), or "other"
    /// for a frame in a system library.
    public var frames: [String]
    public var release: String
    public var osVersion: String
    /// Unix seconds.
    public var at: Int64

    public init(kind: String, message: String, location: String? = nil, code: Int64? = nil, offset: String? = nil,
                frames: [String] = [], release: String, osVersion: String, at: Int64) {
        self.kind = kind; self.message = message; self.location = location; self.code = code
        self.offset = offset; self.frames = frames; self.release = release; self.osVersion = osVersion; self.at = at
    }

    enum CodingKeys: String, CodingKey {
        case kind, message, location, code, offset, frames, release, osVersion = "os_version", at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? ""
        location = (try? c.decodeIfPresent(String.self, forKey: .location)) ?? nil
        if let n = try? c.decodeIfPresent(Int64.self, forKey: .code) {
            code = n
        } else if let s = try? c.decodeIfPresent(String.self, forKey: .code) {
            code = s.lowercased().hasPrefix("0x") ? Int64(s.dropFirst(2), radix: 16) : Int64(s)
        } else {
            code = nil
        }
        offset = (try? c.decodeIfPresent(String.self, forKey: .offset)) ?? nil
        frames = (try? c.decodeIfPresent([String].self, forKey: .frames)) ?? []
        release = (try? c.decodeIfPresent(String.self, forKey: .release)) ?? ""
        osVersion = (try? c.decodeIfPresent(String.self, forKey: .osVersion)) ?? ""
        at = (try? c.decodeIfPresent(Int64.self, forKey: .at)) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(message, forKey: .message)
        try c.encode(location, forKey: .location) // null when absent, as in the spec
        try c.encode(code, forKey: .code)
        try c.encode(offset, forKey: .offset)
        try c.encode(frames, forKey: .frames)
        try c.encode(release, forKey: .release)
        try c.encode(osVersion, forKey: .osVersion)
        try c.encode(at, forKey: .at)
    }

    public func toJSON() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }

    /// Reads a crash file and makes it safe to send: the message is
    /// scrubbed again, frames must look like offsets, and every other
    /// field must be a short identifier. Nil when it isn't a crash file.
    public static func parse(_ data: Data) -> CrashReport? {
        guard data.count <= maxFileBytes, var r = try? JSONDecoder().decode(CrashReport.self, from: data) else { return nil }
        guard let kind = Scrub.ident(r.kind) else { return nil }
        r.kind = kind
        r.message = Scrub.text(r.message)
        r.location = r.location.flatMap(safeLocation)
        r.offset = r.offset.flatMap { isFrame($0) && $0 != "other" ? $0 : nil }
        r.frames = Array(r.frames.filter(isFrame).prefix(maxFrames))
        r.release = Scrub.ident(r.release) ?? "unknown"
        r.osVersion = Scrub.ident(r.osVersion) ?? "unknown"
        return r
    }

    /// "0x" and 1 to 16 lowercase hex digits, or "other".
    public static func isFrame(_ s: String) -> Bool {
        if s == "other" { return true }
        guard s.hasPrefix("0x") else { return false }
        let hex = s.dropFirst(2)
        return (1...16).contains(hex.count) && hex.unicodeScalars.allSatisfy {
            ASCII.isDigit($0) || (97...102).contains($0.value)
        }
    }

    /// A repo-relative source location like "app/src/win/panel.rs:120".
    static func safeLocation(_ s: String) -> String? {
        guard !s.isEmpty, s.count <= 120, s.first != "/", s.first != "~", !s.contains(".."), !s.contains("@"),
              s.unicodeScalars.allSatisfy({ ASCII.isAlnum($0) || "._-/:".unicodeScalars.contains($0) }) else { return nil }
        return s
    }
}

/// Which crash files to keep: the newest 5, none older than 30 days.
public enum CrashRetention {
    public static let maxFiles = 5
    public static let maxAgeSecs: UInt64 = 30 * 24 * 3600

    public struct File: Equatable, Sendable {
        public var name: String
        public var modified: UInt64
        public init(name: String, modified: UInt64) { self.name = name; self.modified = modified }
    }

    /// Keep is newest first.
    public static func plan(_ files: [File], now: UInt64) -> (keep: [String], delete: [String]) {
        let sorted = files.sorted { ($0.modified, $0.name) > ($1.modified, $1.name) }
        var keep: [String] = []
        var delete: [String] = []
        for f in sorted {
            let old = now > f.modified && now - f.modified > maxAgeSecs
            if old || keep.count >= maxFiles { delete.append(f.name) } else { keep.append(f.name) }
        }
        return (keep, delete)
    }
}

/// Who this copy's data comes from. Only `production` is a real user; the
/// others are kept off the main dashboards by their name.
public enum Origin: String, CaseIterable, Sendable {
    case production
    /// One of Mecres' own devices, marked with `Origin.markKey`.
    case `internal`
    /// A copy not built by the release workflow.
    case development
    /// Sent by a test.
    case test

    /// Set on Mecres' own Macs: defaults write -g MecresInternal -bool true
    public static let markKey = "MecresInternal"

    public static func of(releaseBuild: Bool, marked: Bool) -> Origin {
        marked ? .internal : releaseBuild ? .production : .development
    }

    /// The two PostHog properties that say so.
    var postHog: [(String, JSONOut)] {
        [("environment", .str(rawValue)), ("$internal_or_test_user", .bool(self != .production))]
    }
}

// MARK: Wire formats

/// Fixed facts about this build, sent with every event and report.
public struct AppInfo: Equatable, Sendable {
    public var lib: String
    public var version: String
    public var postHogOS: String
    public var sentryOS: String
    public var osVersion: String
    public var releasePrefix: String
    public var origin: Origin

    public init(lib: String, version: String, postHogOS: String, sentryOS: String, osVersion: String, releasePrefix: String, origin: Origin) {
        self.origin = origin
        self.lib = lib; self.version = version; self.postHogOS = postHogOS; self.sentryOS = sentryOS
        self.osVersion = osVersion; self.releasePrefix = releasePrefix
    }

    public static func mac(version: String?, osVersion: String, origin: Origin) -> AppInfo {
        AppInfo(lib: "mecres-rm-mac", version: Scrub.ident(version) ?? "dev", postHogOS: "Mac OS X", sentryOS: "macOS",
                osVersion: Scrub.ident(osVersion) ?? "unknown", releasePrefix: "mecres-resource-monitor-mac", origin: origin)
    }
}

public enum SentryEnvelope {
    public static func authHeader(key: String, version: String) -> String {
        "Sentry sentry_version=7, sentry_key=\(key), sentry_client=mecres-rm/\(version)"
    }

    /// Three lines: envelope header, item header, event. Never sets user,
    /// server_name or an IP.
    public static func build(report r: CrashReport, eventID: String, sentAt: UInt64, app: AppInfo) -> String {
        let header = JSONOut.obj([("event_id", .str(eventID)), ("sent_at", .str(ISOTime.utc(sentAt)))])
        let item = JSONOut.obj([("type", .str("event"))])
        var extra: [(String, JSONOut)] = [("frames", .arr(r.frames.map { JSONOut.str($0) }))]
        if let c = r.code { extra.append(("code", .int(c))) }
        if let o = r.offset { extra.append(("offset", .str(o))) }
        var tags: [(String, JSONOut)] = []
        if let l = r.location { tags.append(("location", .str(l))) }
        let exception = JSONOut.obj([
            ("type", .str(r.kind)),
            ("value", .str(r.message)),
            ("mechanism", .obj([("type", .str(r.kind)), ("handled", .bool(false))])),
        ])
        let event = JSONOut.obj([
            ("event_id", .str(eventID)),
            ("timestamp", .int(r.at)),
            ("platform", .str("native")),
            ("level", .str("fatal")),
            ("release", .str("\(app.releasePrefix)@\(r.release)")),
            ("environment", .str(app.origin.rawValue)),
            ("contexts", .obj([("os", .obj([("name", .str(app.sentryOS)), ("version", .str(r.osVersion))]))])),
            ("exception", .obj([("values", .arr([exception]))])),
            ("tags", .obj(tags)),
            ("extra", .obj(extra)),
        ])
        return [header, item, event].map { $0.text() }.joined(separator: "\n")
    }
}

/// One Sentry log line. Always built through `SentryLogs.clean`.
public struct LogLine: Equatable, Sendable {
    public var level: String
    public var message: String
    public var at: UInt64
}

public enum SentryLogs {
    public static let queueCap = 100
    public static let textMax = 200
    static let levels: Set<String> = ["trace", "debug", "info", "warn", "error", "fatal"]

    /// Unknown level or empty text gives nil. Text is scrubbed (paths, emails,
    /// links, long numbers) and cut to 200 characters.
    public static func clean(level: String, message: String, at: UInt64) -> LogLine? {
        let l = level.trimmingCharacters(in: .whitespaces).lowercased()
        guard levels.contains(l) else { return nil }
        let m = String(Scrub.text(message).prefix(textMax))
        guard !m.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return LogLine(level: l, message: m, at: at)
    }

    /// Envelope with one log item. Only release, environment and OS name are
    /// attached: no user, host name, IP or custom attributes.
    public static func envelope(_ lines: [LogLine], traceID: String, sentAt: UInt64, app: AppInfo) -> String {
        func attr(_ v: String) -> JSONOut { .obj([("value", .str(v)), ("type", .str("string"))]) }
        let items: [JSONOut] = lines.map {
            .obj([
                ("timestamp", .int(Int64($0.at))),
                ("trace_id", .str(traceID)),
                ("level", .str($0.level)),
                ("body", .str($0.message)),
                ("attributes", .obj([
                    ("sentry.release", attr("\(app.releasePrefix)@\(app.version)")),
                    ("sentry.environment", attr(app.origin.rawValue)),
                    ("os.name", attr(app.sentryOS)),
                ])),
            ])
        }
        let header = JSONOut.obj([("sent_at", .str(ISOTime.utc(sentAt)))])
        let item = JSONOut.obj([("type", .str("log")), ("item_count", .int(Int64(items.count))),
                                ("content_type", .str("application/vnd.sentry.items.log+json"))])
        return [header, item, JSONOut.obj([("items", .arr(items))])].map { $0.text() }.joined(separator: "\n")
    }
}

/// An event waiting to be sent, with the time it happened.
public struct QueuedEvent: Equatable, Sendable {
    public var event: TelemetryEvent
    public var at: UInt64
    public init(event: TelemetryEvent, at: UInt64) { self.event = event; self.at = at }
}

public enum PostHogBatch {
    /// The body of POST {host}/batch/. Every event passes the allow-list
    /// again here; one that doesn't is left out.
    public static func build(apiKey: String, distinctID: String, events: [QueuedEvent], app: AppInfo) -> String {
        var batch: [JSONOut] = []
        for q in events {
            guard let ev = Telemetry.filter(q.event) else { continue }
            var props: [(String, JSONOut)] = [("distinct_id", .str(distinctID))]
            for k in ev.props.keys.sorted() {
                switch ev.props[k] {
                case .bool(let b)?: props.append((k, .bool(b)))
                case .num(let n)?: props.append((k, .num(n)))
                case .text(let t)?: props.append((k, .str(t)))
                case nil: break
                }
            }
            props += [
                ("$lib", .str(app.lib)), ("$lib_version", .str(app.version)),
                ("$os", .str(app.postHogOS)), ("$os_version", .str(app.osVersion)),
                ("$process_person_profile", .bool(false)), ("$geoip_disable", .bool(true)),
            ]
            props += app.origin.postHog
            batch.append(.obj([("event", .str(ev.name)), ("timestamp", .str(ISOTime.utc(q.at))), ("properties", .obj(props))]))
        }
        return JSONOut.obj([("api_key", .str(apiKey)), ("batch", .arr(batch))]).text()
    }
}

/// Whether a send is finished (sent, or refused for good) or should be
/// tried again. 0 means no answer (offline, DNS failure, timeout, TLS error).
/// Redirects are never followed (a captive portal answers with one), so a
/// 3xx means the send didn't arrive and is tried again, like 1xx.
public enum SendResult {
    public static func shouldRetry(status: Int) -> Bool {
        status < 200 || (300..<400).contains(status) || status == 408 || status == 429 || status >= 500
    }

    public static func isSuccess(status: Int) -> Bool { (200..<300).contains(status) }

    /// The status to act on: 0 (no answer) unless the reply came from the
    /// host that was asked. A reply from anywhere else (a portal, a proxy
    /// page) is not taken as "sent".
    public static func status(_ code: Int, askedHost: String?, answeredHost: String?) -> Int {
        guard let a = askedHost?.lowercased(), !a.isEmpty, a == answeredHost?.lowercased() else { return 0 }
        return code
    }
}

// MARK: Time and ids

public enum ISOTime {
    /// "2026-12-20T09:00:00Z" from Unix seconds, in UTC.
    public static func utc(_ secs: UInt64) -> String {
        let days = Int64(secs / 86400)
        let rem = Int64(secs % 86400)
        // Days to civil date (Howard Hinnant's algorithm).
        let z = days + 719_468
        let era = z / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        return "\(pad(y, 4))-\(pad(m, 2))-\(pad(d, 2))T\(pad(rem / 3600, 2)):\(pad(rem / 60 % 60, 2)):\(pad(rem % 60, 2))Z"
    }

    static func pad(_ v: Int64, _ width: Int) -> String {
        let s = String(v)
        return s.count >= width ? s : String(repeating: "0", count: width - s.count) + s
    }
}

public enum InstallID {
    /// A version 4 UUID, lowercase, from 16 random bytes. Nil for any
    /// other number of bytes.
    public static func uuidV4(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 16 else { return nil }
        var b = bytes
        b[6] = (b[6] & 0x0f) | 0x40
        b[8] = (b[8] & 0x3f) | 0x80
        let hex = b.map(hexByte)
        return [hex[0..<4], hex[4..<6], hex[6..<8], hex[8..<10], hex[10..<16]].map { $0.joined() }.joined(separator: "-")
    }

    /// 32 lowercase hex digits, for a Sentry event_id.
    public static func eventID(_ bytes: [UInt8]) -> String? {
        uuidV4(bytes).map { $0.replacingOccurrences(of: "-", with: "") }
    }

    public static func isValid(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [8, 4, 4, 4, 12] else { return false }
        let ok = s.unicodeScalars.allSatisfy { $0 == "-" || ASCII.isDigit($0) || (97...102).contains($0.value) }
        guard ok else { return false }
        let p2 = parts[2], p3 = parts[3]
        return p2.first == "4" && p3.first.map { "89ab".contains($0) } == true
    }

    static func hexByte(_ v: UInt8) -> String {
        let d = Array("0123456789abcdef")
        return String([d[Int(v >> 4)], d[Int(v & 15)]])
    }
}

// MARK: The send queue

/// Usage events wait here, in memory only: at most 200 (the oldest are
/// dropped), sent 50 at a time every 60 seconds. A batch that fails goes
/// back to the front.
public struct TelemetryQueue: Sendable {
    public static let cap = 200
    public static let batchSize = 50
    public static let intervalSecs: UInt64 = 60

    public private(set) var items: [QueuedEvent] = []
    public private(set) var dropped = 0
    /// Failed sends in a row; the wait grows with it (RetrySchedule.delay).
    public private(set) var failures = 0
    public private(set) var nextDue: UInt64

    public init(now: UInt64) { nextDue = now &+ TelemetryQueue.intervalSecs }

    public var count: Int { items.count }

    public mutating func push(_ e: QueuedEvent) {
        items.append(e)
        trim()
    }

    /// True when there is something to send and the wait is over: 60
    /// seconds, longer after failed sends (or the clock went back by more
    /// than the longest wait).
    public func isDue(now: UInt64) -> Bool {
        !items.isEmpty && (now >= nextDue || nextDue > now &+ RetrySchedule.maxDelay)
    }

    /// The next batch if one is due, else empty. Starts the next 60 s wait.
    public mutating func takeDue(now: UInt64) -> [QueuedEvent] {
        guard isDue(now: now) else { return [] }
        nextDue = now &+ TelemetryQueue.intervalSecs
        return takeBatch()
    }

    /// Up to 50 of the oldest events, removed from the queue.
    public mutating func takeBatch() -> [QueuedEvent] {
        let n = min(TelemetryQueue.batchSize, items.count)
        let b = Array(items.prefix(n))
        items.removeFirst(n)
        return b
    }

    /// A batch that failed goes back in front of newer events. If that
    /// makes more than 200, the oldest go.
    public mutating func putBack(_ batch: [QueuedEvent]) {
        items = batch + items
        trim()
    }

    /// A send failed (offline, timeout, server error): the batch goes back
    /// in front and the next try waits 1, 2, 4, 8, then 15 minutes.
    public mutating func sendFailed(_ batch: [QueuedEvent], now: UInt64) {
        putBack(batch)
        failures += 1
        nextDue = now &+ max(TelemetryQueue.intervalSecs, RetrySchedule.delay(afterFailures: failures))
    }

    /// A send arrived (or was refused for good): back to every 60 seconds.
    public mutating func sendSucceeded() { failures = 0 }

    /// The network came back: after failed sends, try at the next check
    /// instead of waiting out the backoff. The 15-second check timer keeps
    /// this from turning into a tight loop.
    public mutating func networkBack(now: UInt64) {
        if failures > 0 { nextDue = min(nextDue, now) }
    }

    public mutating func clear() { items.removeAll() }

    private mutating func trim() {
        if items.count > TelemetryQueue.cap {
            let extra = items.count - TelemetryQueue.cap
            items.removeFirst(extra)
            dropped += extra
        }
    }
}

// MARK: JSON out

/// A tiny JSON writer, so key order is fixed and nothing but what is built
/// here can end up in a body.
indirect enum JSONOut {
    case null, bool(Bool), int(Int64), num(Double), str(String), arr([JSONOut]), obj([(String, JSONOut)])

    func text() -> String {
        var s = ""
        write(&s)
        return s
    }

    func write(_ s: inout String) {
        switch self {
        case .null: s += "null"
        case .bool(let b): s += b ? "true" : "false"
        case .int(let i): s += String(i)
        case .num(let d):
            if !d.isFinite {
                s += "null"
            } else if d == d.rounded(), abs(d) < 1e15 {
                s += String(Int64(d))
            } else {
                s += "\(d)"
            }
        case .str(let t): JSONOut.quote(t, &s)
        case .arr(let a):
            s += "["
            for (i, v) in a.enumerated() {
                if i > 0 { s += "," }
                v.write(&s)
            }
            s += "]"
        case .obj(let o):
            s += "{"
            for (i, kv) in o.enumerated() {
                if i > 0 { s += "," }
                JSONOut.quote(kv.0, &s)
                s += ":"
                kv.1.write(&s)
            }
            s += "}"
        }
    }

    static func quote(_ t: String, _ s: inout String) {
        s += "\""
        for c in t.unicodeScalars {
            switch c {
            case "\"": s += "\\\""
            case "\\": s += "\\\\"
            case "\n": s += "\\n"
            case "\r": s += "\\r"
            case "\t": s += "\\t"
            default:
                if c.value < 0x20 || c.value == 0x2028 || c.value == 0x2029 {
                    let hex = String(c.value, radix: 16)
                    s += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                } else {
                    s.unicodeScalars.append(c)
                }
            }
        }
        s += "\""
    }
}

// MARK: Writing from a crash signal handler

/// Writes text into a fixed buffer with no allocation and no locks, so a
/// crash signal handler can build its file with it. Text past the end of
/// the buffer is dropped and `overflowed` is set.
public struct FixedWriter {
    public let buf: UnsafeMutablePointer<UInt8>
    public let cap: Int
    public private(set) var count = 0
    public private(set) var overflowed = false

    public init(_ buf: UnsafeMutablePointer<UInt8>, cap: Int) {
        self.buf = buf
        self.cap = cap
    }

    public mutating func byte(_ b: UInt8) {
        if count < cap {
            buf[count] = b
            count += 1
        } else {
            overflowed = true
        }
    }

    public mutating func put(_ s: StaticString) {
        s.withUTF8Buffer { p in
            for b in p { byte(b) }
        }
    }

    public mutating func put(_ p: UnsafePointer<UInt8>, _ n: Int) {
        var i = 0
        while i < n {
            byte(p[i])
            i += 1
        }
    }

    /// "0x" and lowercase hex with no leading zeros ("0x0" for zero).
    public mutating func hex(_ v: UInt64) {
        byte(48) // 0
        byte(120) // x
        var digits = 1
        var t = v >> 4
        while t != 0 {
            digits += 1
            t >>= 4
        }
        var shift = (digits - 1) * 4
        while shift >= 0 {
            let d = UInt8((v >> UInt64(shift)) & 15)
            byte(d < 10 ? 48 + d : 87 + d)
            shift -= 4
        }
    }

    public mutating func decimal(_ v: Int64) {
        if v < 0 { byte(45) } // -
        let m = v.magnitude
        var div: UInt64 = 1
        while m / div >= 10 { div *= 10 }
        while div > 0 {
            byte(UInt8((m / div) % 10) + 48)
            div /= 10
        }
    }

    /// A return address as an offset inside the main binary, or nil when
    /// it lies outside it (a system library).
    public static func offset(of addr: UInt, base: UInt, size: UInt) -> UInt? {
        guard size > 0, addr >= base, addr - base < size else { return nil }
        return addr - base
    }
}
