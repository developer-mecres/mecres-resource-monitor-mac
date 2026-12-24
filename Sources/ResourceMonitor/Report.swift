// Where the whole app reports what went wrong, for Sentry. Sends nothing
// itself: TelemetrySender does, and only while the user allows it.
//
// Thread safety: `lock` guards everything here and is never held while the
// sender is called.

import Foundation
import MonitorCore

enum Report {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var sender: TelemetrySender?
        /// Each kind of failure is reported once per run, so a full disk
        /// doesn't fill Sentry.
        var failed: Set<String> = []
        /// What was said before there was a sender.
        var early: [(String, String)] = []
    }

    private static let box = Box()

    /// The sender to use from now on. What was said before goes to the first.
    static func use(_ s: TelemetrySender) {
        box.lock.lock()
        box.sender = s
        let early = box.early
        box.early = []
        box.lock.unlock()
        for (l, m) in early { s.log(l, m) }
    }

    static func log(_ level: String, _ message: String) {
        box.lock.lock()
        let s = box.sender
        if s == nil, box.early.count < 20 { box.early.append((level, message)) }
        box.lock.unlock()
        s?.log(level, message)
    }

    /// Reports a failure the app could go on without. `what` is fixed text,
    /// never a name or a path from the Mac. `code`: macOS' or the server's.
    static func failed(_ what: String, code: Int = 0) {
        box.lock.lock()
        let new = box.failed.insert(what).inserted
        box.lock.unlock()
        if new { log("warn", code == 0 ? what : "\(what) (code \(code))") }
    }

    /// The same for a caught error. Only its number: its text can hold paths.
    static func failed(_ what: String, _ error: Error) {
        let e = error as NSError
        failed(what, code: (e.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? e.code)
    }

    /// Does `work`; a thrown error is reported and gives nil.
    static func attempt<T>(_ what: String, _ work: () throws -> T) -> T? {
        do { return try work() } catch {
            failed(what, error)
            return nil
        }
    }

    /// The text of a file; nil when there is none. Any other reason is reported.
    static func read(_ u: URL, _ what: String) -> Data? {
        guard FileManager.default.fileExists(atPath: u.path) else { return nil }
        return attempt(what) { try Data(contentsOf: u) }
    }
}
