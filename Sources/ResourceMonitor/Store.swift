// Settings, the Activity log and the usage history on disk, in
// ~/Library/Application Support/Mecres/ResourceMonitor. Settings are written
// atomically, so a crash or full disk never leaves half a file.

import Foundation
import MonitorCore

enum Store {
    /// Worked out once per run (Swift runs this initializer exactly once,
    /// thread-safely); the folder is created on first use.
    static let dir: URL? = {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else { return nil }
        let d = base.appendingPathComponent("Mecres/ResourceMonitor", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static var settingsURL: URL? { dir?.appendingPathComponent("settings.json") }
    static var activityURL: URL? { dir?.appendingPathComponent("activity.jsonl") }

    static var usageURL: URL? { dir?.appendingPathComponent("usage.json") }

    /// What each app used over the last week. `damaged` when there was a
    /// file but it couldn't be read; the history then starts again.
    static func loadUsage(now: UInt64) -> (history: UsageHistory, damaged: Bool) {
        guard let u = usageURL, FileManager.default.fileExists(atPath: u.path) else { return (UsageHistory(), false) }
        let size = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int ?? 0
        guard size <= UsageHistory.maxFile, let d = try? Data(contentsOf: u), let h = UsageHistory.load(d, now: now) else {
            return (UsageHistory(), true)
        }
        return (h, false)
    }

    static func save(_ h: inout UsageHistory) -> Bool {
        guard let u = usageURL, let d = h.save() else { return false }
        return (try? d.write(to: u, options: .atomic)) != nil
    }

    static func loadSettings() -> Settings {
        guard let u = settingsURL, let d = try? Data(contentsOf: u) else { return Settings() }
        return Settings.fromJSON(d)
    }

    @discardableResult
    static func save(_ s: Settings) -> Bool {
        guard let u = settingsURL else { return false }
        return (try? s.toJSON().write(to: u, options: .atomic)) != nil
    }

    static func settingsModified() -> Date? {
        guard let u = settingsURL else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
    }

    /// Load, apply retention, and rewrite the file if anything was dropped.
    static func loadActivity(now: UInt64) -> [Entry] {
        guard let u = activityURL, let d = try? Data(contentsOf: u) else { return [] }
        let text = String(decoding: d, as: UTF8.self)
        let parsed = ActivityLog.parse(text)
        let kept = ActivityLog.trim(parsed, now: now)
        let lines = text.split(whereSeparator: \.isNewline).count
        if kept.count != parsed.count || lines != parsed.count {
            try? Data(ActivityLog.serialize(kept).utf8).write(to: u, options: .atomic)
        }
        return kept
    }

    /// Rewrites the whole log from memory, when appends have made the file
    /// much longer than the limit.
    @discardableResult
    static func rewriteActivity(_ entries: [Entry]) -> Bool {
        guard let u = activityURL else { return false }
        return (try? Data(ActivityLog.serialize(entries).utf8).write(to: u, options: .atomic)) != nil
    }

    @discardableResult
    static func append(_ e: Entry) -> Bool {
        guard let u = activityURL else { return false }
        let data = Data(e.line().utf8)
        if !FileManager.default.fileExists(atPath: u.path) {
            return (try? data.write(to: u, options: .atomic)) != nil
        }
        guard let h = try? FileHandle(forWritingTo: u) else { return false }
        defer { try? h.close() }
        do {
            try h.seekToEnd()
            try h.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }
}
