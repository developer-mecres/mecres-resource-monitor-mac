// Reads who signed each running program, for the Memory screen's groups.
// What that means is decided in MonitorCore's ProcessOrigin.
//
// All of it runs on one low-priority queue, so the window never waits and at
// most one core is used. Nothing goes over the network. Only programs outside
// macOS's sealed folders are read, and only those that could still be macOS's
// own have their signature verified; the others just give their team id.
// Results stay in memory only. Paths are never logged or sent.

import Foundation
import MonitorCore
import Security

/// Safe to use from any thread: `lock` guards everything that changes.
final class CodeReader: @unchecked Sendable {
    static let shared = CodeReader()

    private struct Seen {
        var size: Int
        var modified: Date
        /// When it was checked: a process that started later may run a newer
        /// file at the same path.
        var at: UInt64
        var facts: CodeFacts
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.mecres.monitor.signatures", qos: .utility)
    private var seen: [String: Seen] = [:]
    private var waiting: Set<String> = []

    // From Security's CSCommon.h.
    private static var signingInformation: SecCSFlags { SecCSFlags(rawValue: 1 << 1) }
    private static var withoutResourcesOrNetwork: SecCSFlags { SecCSFlags(rawValue: (1 << 2) | (1 << 29)) }

    /// What is known about a running program, asking for a check when needed.
    /// `start`: when its process started, in microseconds since 1970.
    func facts(_ path: String, start: UInt64) -> CodeFacts? {
        lock.lock()
        defer { lock.unlock() }
        let known = seen[path]
        if known == nil || (known?.at ?? 0) < start, waiting.insert(path).inserted {
            queue.async { [weak self] in self?.check(path) }
        }
        return known?.facts
    }

    private func check(_ path: String) {
        let at = UInt64(max(Date().timeIntervalSince1970, 0) * 1_000_000)
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? -1
        let modified = attributes?[.modificationDate] as? Date ?? .distantPast
        lock.lock()
        let before = seen[path]
        lock.unlock()
        let facts: CodeFacts
        if let b = before, size >= 0, b.size == size, b.modified == modified {
            facts = b.facts
        } else {
            facts = Self.read(path)
        }
        lock.lock()
        // Bounded: far more programs than any Mac runs in one session.
        if seen.count > 4000 { seen.removeAll() }
        seen[path] = Seen(size: size, modified: modified, at: at, facts: facts)
        waiting.remove(path)
        lock.unlock()
    }

    private static func read(_ path: String) -> CodeFacts {
        let prove = ProcessOrigin.mustProve(path)
        var made: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, SecCSFlags(), &made) == errSecSuccess, let code = made else {
            return CodeFacts(apple: nil, team: nil)
        }
        var info: CFDictionary?
        var team: String?
        if SecCodeCopySigningInformation(code, signingInformation, &info) == errSecSuccess, let d = info as? [String: Any] {
            team = d[kSecCodeInfoTeamIdentifier as String] as? String
        }
        // Apple's own software has no team id, so a program with one needs no
        // slower check.
        guard prove, team == nil else { return CodeFacts(apple: prove ? false : nil, team: team) }
        // "anchor apple" is Apple's own software only: not App Store or
        // Developer ID apps, which Apple signs or certifies for others.
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple" as CFString, SecCSFlags(), &requirement) == errSecSuccess, let r = requirement else {
            return CodeFacts(apple: nil, team: nil)
        }
        return CodeFacts(apple: SecStaticCodeCheckValidity(code, withoutResourcesOrNetwork, r) == errSecSuccess, team: nil)
    }
}
