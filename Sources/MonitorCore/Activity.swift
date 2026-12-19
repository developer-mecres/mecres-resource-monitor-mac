// The Activity log: one JSON object per line, appended as alerts fire.
// Reading skips broken lines so one bad write never hides the rest.

import Foundation

public struct Entry: Codable, Equatable, Sendable {
    public var id: UInt64
    public var kind: AlertKind
    public var at: UInt64
    public var title: String
    public var details: [Detail]

    public init(id: UInt64, alert a: Alert) {
        self.id = id; kind = a.kind; at = a.at; title = a.title; details = a.details
    }

    public init(id: UInt64, kind: AlertKind, at: UInt64, title: String, details: [Detail]) {
        self.id = id; self.kind = kind; self.at = at; self.title = title; self.details = details
    }

    /// One line, ending in a newline. JSONEncoder escapes newlines inside
    /// strings, so an entry can never span two lines.
    public func line() -> String {
        guard let d = try? JSONEncoder().encode(self), let s = String(data: d, encoding: .utf8) else { return "" }
        return s + "\n"
    }
}

public enum ActivityLog {
    public static let maxEntries = 2000
    public static let maxAgeSecs: UInt64 = 90 * 24 * 3600

    /// Newest first; lines that don't parse are skipped.
    public static func parse(_ text: String) -> [Entry] {
        let dec = JSONDecoder()
        return text.split(whereSeparator: \.isNewline)
            .compactMap { try? dec.decode(Entry.self, from: Data($0.utf8)) }
            .sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }

    public static func trim(_ entries: [Entry], now: UInt64) -> [Entry] {
        let oldest = sub(now, maxAgeSecs)
        return Array(entries.filter { $0.at >= oldest }.prefix(maxEntries))
    }

    /// Oldest line first, as the file is appended.
    public static func serialize(_ entries: [Entry]) -> String {
        entries.reversed().map { $0.line() }.joined()
    }

    public static func filter(_ entries: [Entry], _ f: String) -> [Entry] {
        entries.filter { f == "all" || $0.kind.filter == f }
    }

    public static func nextID(_ entries: [Entry]) -> UInt64 {
        (entries.map(\.id).max() ?? 0) + 1
    }
}
