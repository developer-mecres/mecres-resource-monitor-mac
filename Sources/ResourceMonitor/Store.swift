// Settings, the Activity log and the usage history on disk, in
// ~/Library/Application Support/Mecres/ResourceMonitor. Settings are written
// atomically, so a crash or full disk never leaves half a file. A copy of the
// last good settings is kept beside them, for when the file gets damaged
// some other way.

import Darwin
import Foundation
import MonitorCore

enum Store {
    /// Worked out once per run (Swift runs this initializer exactly once,
    /// thread-safely); the folder is created on first use.
    static let dir: URL? = {
        guard let base = Report.attempt("The Application Support folder couldn't be found", {
            try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        }) else { return nil }
        let d = base.appendingPathComponent("Mecres/ResourceMonitor", isDirectory: true)
        _ = Report.attempt("The app's folder couldn't be made") { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return d
    }()

    /// Written whole or not at all. False when it failed, which is reported.
    private static func write(_ d: Data, to u: URL, _ what: String) -> Bool {
        Report.attempt(what) { try d.write(to: u, options: .atomic) } != nil
    }

    private static let logUnsaved = "The activity log couldn't be saved"

    static var settingsURL: URL? { dir?.appendingPathComponent("settings.json") }
    private static var settingsCopyURL: URL? { dir?.appendingPathComponent("settings.backup.json") }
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
        return write(d, to: u, "The usage history couldn't be saved")
    }

    static func loadSettings() -> Settings {
        guard let u = settingsURL else { return Settings() }
        return loadSettings(u, copy: settingsCopyURL)
    }

    /// No file: a first start, or the user deleted it to start again.
    static func loadSettings(_ u: URL, copy: URL?) -> Settings {
        let fm = FileManager.default
        guard fm.fileExists(atPath: u.path) else { return Settings() }
        if let d = Report.read(u, "The settings couldn't be read"), let s = Settings.parse(d) { return s }
        // Kept under another name: someone may have typed in it.
        let aside = u.deletingLastPathComponent().appendingPathComponent("settings.damaged.json")
        try? fm.removeItem(at: aside)
        _ = Report.attempt("The damaged settings couldn't be put aside") { try fm.moveItem(at: u, to: aside) }
        if let copy, let d = Report.read(copy, "The copy of the settings couldn't be read"), let s = Settings.parse(d) {
            Report.failed("The settings were damaged; the last good ones are used")
            return s
        }
        Report.failed("The settings were damaged and start again")
        return Settings.afterDamage()
    }

    @discardableResult
    static func save(_ s: Settings) -> Bool {
        guard let u = settingsURL else { return false }
        let d = s.toJSON()
        guard write(d, to: u, "The settings couldn't be saved") else { return false }
        if let c = settingsCopyURL { _ = write(d, to: c, "The copy of the settings couldn't be saved") }
        return true
    }

    /// Asked on every reading, so one plain call: FileManager would also
    /// look up the names of the file's owner and group.
    static func settingsModified() -> Date? {
        guard let u = settingsURL else { return nil }
        var st = stat()
        guard stat(u.path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9)
    }

    /// Load, apply retention, and rewrite the file if anything was dropped.
    static func loadActivity(now: UInt64) -> [Entry] {
        guard let u = activityURL, let d = Report.read(u, "The activity log couldn't be read") else { return [] }
        let text = String(decoding: d, as: UTF8.self)
        let parsed = ActivityLog.parse(text)
        let kept = ActivityLog.trim(parsed, now: now)
        let lines = text.split(whereSeparator: \.isNewline).count
        if kept.count != parsed.count || lines != parsed.count {
            _ = write(Data(ActivityLog.serialize(kept).utf8), to: u, logUnsaved)
        }
        return kept
    }

    /// Rewrites the whole log from memory, when appends have made the file
    /// much longer than the limit.
    @discardableResult
    static func rewriteActivity(_ entries: [Entry]) -> Bool {
        guard let u = activityURL else { return false }
        return write(Data(ActivityLog.serialize(entries).utf8), to: u, logUnsaved)
    }

    @discardableResult
    static func append(_ e: Entry) -> Bool {
        guard let u = activityURL else { return false }
        let data = Data(e.line().utf8)
        if !FileManager.default.fileExists(atPath: u.path) {
            return write(data, to: u, logUnsaved)
        }
        guard let h = Report.attempt(logUnsaved, { try FileHandle(forWritingTo: u) }) else { return false }
        defer { try? h.close() }
        do {
            try h.seekToEnd()
            try h.write(contentsOf: data)
            return true
        } catch {
            Report.failed(logUnsaved, error)
            return false
        }
    }
}
