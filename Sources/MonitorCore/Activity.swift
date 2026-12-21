// The Activity log: one JSON object per line, appended as alerts fire.
// Reading skips broken lines so one bad write never hides the rest.

import Foundation

public struct Entry: Codable, Equatable, Sendable {
    public var id: UInt64
    public var kind: AlertKind
    public var at: UInt64
    public var title: String
    public var details: [Detail]
    /// The drive's name for storage alerts. Missing in lines written before
    /// 21 Dec; `ActivityLog.drive(of:)` then reads it from the details.
    public var drive: String?

    public init(id: UInt64, alert a: Alert) {
        self.id = id; kind = a.kind; at = a.at; title = a.title; details = a.details; drive = a.drive
    }

    public init(id: UInt64, kind: AlertKind, at: UInt64, title: String, details: [Detail], drive: String? = nil) {
        self.id = id; self.kind = kind; self.at = at; self.title = title; self.details = details; self.drive = drive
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
    /// Entries dated further ahead than this are from a clock that was wrong.
    public static let maxFutureSecs: UInt64 = 24 * 3600
    /// A storage-full alert for the same volume inside this window is not
    /// shown again, so a disk that stays full doesn't alert at every login.
    public static let storageRepeatSecs: UInt64 = 24 * 3600

    /// Newest first; lines that don't parse are skipped.
    public static func parse(_ text: String) -> [Entry] {
        let dec = JSONDecoder()
        return text.split(whereSeparator: \.isNewline)
            .compactMap { try? dec.decode(Entry.self, from: Data($0.utf8)) }
            .sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }

    public static func trim(_ entries: [Entry], now: UInt64) -> [Entry] {
        let oldest = sub(now, maxAgeSecs)
        let newest = now > UInt64.max - maxFutureSecs ? UInt64.max : now + maxFutureSecs
        return Array(entries.filter { $0.at >= oldest && $0.at <= newest }.prefix(maxEntries))
    }

    /// Oldest line first, as the file is appended.
    public static func serialize(_ entries: [Entry]) -> String {
        entries.reversed().map { $0.line() }.joined()
    }

    public static func filter(_ entries: [Entry], _ f: String) -> [Entry] {
        entries.filter { f == "all" || $0.kind.filter == f }
    }

    /// The kind filter, then (for Storage) one drive; nil means all drives.
    public static func filter(_ entries: [Entry], _ f: String, drive: String?) -> [Entry] {
        let byKind = filter(entries, f)
        guard f == "storage", let d = drive else { return byKind }
        return byKind.filter { self.drive(of: $0) == d }
    }

    /// The drive a storage alert is about. Older lines have no `drive`
    /// field: a full-drive alert has the name as its Volume detail, a spike
    /// has "Name, 12 GB free".
    public static func drive(of e: Entry) -> String? {
        guard e.kind.filter == "storage" else { return nil }
        if let d = e.drive, !d.isEmpty { return d }
        guard let v = e.details.first(where: { $0.label == "Volume" })?.value, !v.isEmpty else { return nil }
        if e.kind == .storageSpike, let r = v.range(of: ", ", options: .backwards), v[r.upperBound...].hasSuffix(" free") {
            let name = String(v[..<r.lowerBound])
            return name.isEmpty ? nil : name
        }
        return v
    }

    /// Every drive named by a storage alert, sorted as Finder sorts names.
    public static func drives(_ entries: [Entry]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for e in entries {
            if let d = drive(of: e), seen.insert(d).inserted { out.append(d) }
        }
        return out.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// True when this repeats a storage-full alert for the same volume from
    /// the last day. Other kinds already have their own cool-down.
    public static func isRepeat(_ entries: [Entry], _ a: Alert) -> Bool {
        guard a.kind == .storage, let vol = a.details.first(where: { $0.label == "Volume" })?.value else { return false }
        let from = sub(a.at, storageRepeatSecs)
        return entries.contains { e in
            e.kind == .storage && e.at >= from && e.at <= a.at && e.details.first(where: { $0.label == "Volume" })?.value == vol
        }
    }

    public static func nextID(_ entries: [Entry]) -> UInt64 {
        (entries.map(\.id).max() ?? 0) + 1
    }
}
