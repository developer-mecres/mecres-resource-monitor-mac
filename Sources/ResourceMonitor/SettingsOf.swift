// Finds the app a program came from by the settings (environment variables)
// it was started with, when its starter closed too fast to be seen. The
// rules are in MonitorCore's Inherited.swift.
//
// macOS lets a program read these of the same user's other programs, except
// protected ones. They can hold passwords: they are turned into fingerprints
// right where they were read, wiped, and never logged, shown, saved or sent.
// Only done while some program is lost, once per program.

import Darwin
import MonitorCore

@MainActor
final class SettingsOf {
    private struct Read {
        var tries = 0
        var settings: SettingPrints?
    }

    private static let maxTries = 3
    /// Programs asked about in one reading: the first look at a whole Mac is
    /// spread over a few, so the window never waits for it.
    private static let perReading = 60

    private let prints = Fingerprints()
    private var known: [ProcID: Read] = [:]
    private var buffer: [UInt8] = []
    /// Not all were looked at: go on at the next reading.
    private(set) var again = false

    /// Joins what is lost to the app it came from. Call after a reading.
    func find(_ starters: inout Starters) {
        guard starters.takeNew() || again else { return }
        again = false
        defer { buffer = [] }
        let trees = starters.trees()
        let running = Set(trees.flatMap { $0.all })
        known = known.filter { running.contains($0.key) }
        var asked = 0
        for id in running where known[id]?.settings == nil && (known[id]?.tries ?? 0) < SettingsOf.maxTries {
            if asked == SettingsOf.perReading {
                // Compared once all are known, or a better fit is missed.
                again = true
                return
            }
            asked += 1
            known[id, default: Read()].tries += 1
            known[id]?.settings = read(id)
        }
        var found: [(lost: ProcID, app: ProcID)] = []
        for id in starters.lost() {
            guard let mine = known[id]?.settings, mine.count > 0 else { continue }
            var roots: [ProcID] = [], apps: [AppTree] = []
            for t in trees where t.root.start <= id.start && !t.all.contains(id) {
                // A root that can't be read could be one that is lost too.
                guard let root = known[t.root]?.settings else { continue }
                roots.append(t.root)
                apps.append(AppTree(root: root, all: t.all.compactMap { known[$0]?.settings }))
            }
            if let i = Inherited.source(of: mine, among: apps) { found.append((lost: id, app: roots[i])) }
        }
        for f in found { starters.join(f.lost, to: f.app) }
    }

    /// One program's settings as fingerprints; nil when macOS won't tell.
    func read(_ id: ProcID) -> SettingPrints? {
        if buffer.isEmpty {
            var limit: Int32 = 0
            var size = MemoryLayout<Int32>.size
            guard sysctlbyname("kern.argmax", &limit, &size, nil, 0) == 0, limit > 0, limit <= 4 << 20 else { return nil }
            buffer = [UInt8](repeating: 0, count: Int(limit))
        }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, id.pid]
        var size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let used = min(size, buffer.count)
        defer { _ = buffer.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, used) } }
        // Still the same program after the reading, not a later one with its pid.
        guard ProcReader.bsd(id.pid)?.start == id.start else { return nil }
        return prints.of(buffer, count: used)
    }
}
