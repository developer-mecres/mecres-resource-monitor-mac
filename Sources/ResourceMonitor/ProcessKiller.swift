// Ending processes, for the process lists and the graph's X.

import AppKit
import Darwin
import MonitorCore

/// Asks, then sends the signals. Every pid is checked again right before
/// its signal, so a pid that was reused by a new process is never hit.
@MainActor
enum ProcessKiller {
    @discardableResult
    static func run(_ result: Result<KillPlan, KillRefusal>, host: MainWindowHost?, window: NSWindow?) -> Bool {
        let plan: KillPlan
        switch result {
        case .failure(let r):
            tell(KillPlanner.message(r))
            return false
        case .success(let p):
            plan = p
        }
        if host?.settings.killWarning ?? true {
            let w = KillPlanner.warning(plan, windows: ProcReader.windows(of: Set(plan.targets.map(\.pid))))
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = w.title
            a.informativeText = w.body
            a.addButton(withTitle: plan.action.title)
            a.addButton(withTitle: L("Cancel"))
            a.showsSuppressionButton = true
            a.suppressionButton?.title = L("Don't show this again")
            guard a.runModal() == .alertFirstButtonReturn else { return false }
            if a.suppressionButton?.state == .on { host?.change { $0.killWarning = false } }
        }
        let r = send(plan)
        var messages = r.messages
        if r.done == 0 && messages.isEmpty && r.changed > 0 {
            messages.append(L("The process had already ended or restarted, so nothing was done."))
        }
        if !messages.isEmpty { tell(messages.joined(separator: "\n")) }
        return r.done > 0
    }

    /// Sends the plan's signals, children first. Returns how many were
    /// sent, the error messages, and how many were skipped because the pid
    /// is now another process (or gone).
    static func send(_ plan: KillPlan) -> (done: Int, messages: [String], changed: Int) {
        let me = getpid()
        var messages: [String] = []
        var done = 0, changed = 0
        for t in plan.targets {
            // Never pid 0 or 1, never a negative pid (kill() takes that as a
            // whole process group), never this app.
            guard t.pid > 1, t.pid != me else { continue }
            guard KillPlanner.stillSame(t, ProcReader.identity(t.pid)) else {
                changed += 1
                continue
            }
            if plan.action == .endTask, let app = NSRunningApplication(processIdentifier: t.pid), app.terminate() {
                // Asked to quit like Quit in its menu, so it can offer to save.
                done += 1
                continue
            }
            if kill(t.pid, plan.action.signal) == 0 {
                done += 1
            } else if let m = KillPlanner.errorMessage(errno: errno), !messages.contains(m) {
                // EPERM: not ours. No retry, and no asking for admin rights.
                messages.append(m)
            }
        }
        return (done, messages, changed)
    }

    private static func tell(_ text: String) {
        let a = NSAlert()
        a.messageText = text
        a.addButton(withTitle: L("OK"))
        a.runModal()
    }
}
