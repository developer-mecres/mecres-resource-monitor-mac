// Reads every running process with libproc, for the Memory and CPU screens
// and the hover card. Runs on the main actor, only while one of those is
// showing. Without admin rights macOS gives the memory and CPU numbers of
// your own processes only; other users' processes keep their name, parent
// and path.
//
// Names and paths stay on screen. They are never logged or sent.

import AppKit
import Darwin
import MonitorCore

@MainActor
enum ProcReader {
    /// Bundle ids of the apps seen, by the .app's path, so each Info.plist
    /// is read once.
    private static var bundleIDs: [String: String] = [:]
    private static var noBundleID: Set<String> = []
    private static let pathMax = 4096 // PROC_PIDPATHINFO_MAXSIZE

    /// Nanoseconds in one unit of macOS' CPU times.
    static let tick: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        // CPU times come in mach ticks on Apple silicon and nanoseconds on
        // Intel, where numer / denom is 1.
        return tb.denom == 0 ? 1 : Double(tb.numer) / Double(tb.denom)
    }()

    static func pids() -> [pid_t] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        // Room for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }
        return Array(pids.prefix(min(Int(got), pids.count))).filter { $0 >= 0 }
    }

    static func name(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let s = String(cString: buf)
        return s.isEmpty ? nil : s
    }

    /// Parent pid and start time (microseconds since 1970).
    static func bsd(_ pid: pid_t) -> (ppid: Int32, start: UInt64, uid: UInt32)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let start = info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
        return (Int32(bitPattern: info.pbi_ppid), start, info.pbi_uid)
    }

    static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: pathMax)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let s = String(cString: buf)
        return s.isEmpty ? nil : s
    }

    /// Who a pid is right now, to check it before sending a signal.
    static func identity(_ pid: pid_t) -> ProcIdentity? {
        guard pid > 0, let n = name(pid), let b = bsd(pid) else { return nil }
        return ProcIdentity(pid: pid, name: n, start: b.start)
    }

    private static var userNames: [UInt32: String] = [:]

    /// The short name of a user id, for the User column.
    static func userName(_ uid: UInt32?) -> String {
        guard let uid else { return "-" }
        if let n = userNames[uid] { return n }
        let n = getpwuid(uid).map { String(cString: $0.pointee.pw_name) } ?? String(uid)
        userNames[uid] = n
        return n
    }

    // MARK: Who started what

    /// Who started each program, kept after the starter closes.
    private(set) static var starters = Starters()
    private static let settingsOf = SettingsOf()
    /// What each java, node or python runs.
    private static var runs: [ProcID: String?] = [:]

    /// Remembers who started what: one macOS call per process, about a
    /// millisecond in all. `windows` also notes which programs have one.
    static func noteStarters(windows: Bool, _ pids: [pid_t] = pids()) {
        let at = UInt64(max(Date().timeIntervalSince1970, 0) * 1e6)
        starters.note(at: at, pids.compactMap { seen($0) })
        settingsOf.find(&starters)
        if windows { starters.windows(windowed()) }
    }

    private static func seen(_ pid: pid_t) -> SeenProc? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let start = info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
        let id = ProcID(pid: pid, start: start)
        let ppid = Int32(bitPattern: info.pbi_ppid), pgid = Int32(bitPattern: info.pbi_pgid)
        // Making the name costs more than all the rest: only for a new one.
        if starters.knows(id) { return SeenProc(pid: pid, ppid: ppid, pgid: pgid, start: start, name: "") }
        func text<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let long = text(info.pbi_name)
        return SeenProc(pid: pid, ppid: ppid, pgid: pgid, start: start, name: long.isEmpty ? text(info.pbi_comm) : long)
    }

    /// The programs with a window someone can see or an icon in the Dock.
    /// This app always counts, so it's never listed under what started it.
    static func windowed() -> Set<Int32> {
        var out: Set<Int32> = [getpid()]
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular { out.insert(a.processIdentifier) }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {
            // Layer 0 is ordinary windows; the menu bar and the like are higher.
            guard (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            out.insert(pid)
        }
        return out
    }

    /// A process's arguments; none for other users' processes.
    static func arguments(_ pid: pid_t) -> [String] {
        var limit: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.argmax", &limit, &size, nil, 0) == 0, limit > 0, limit <= 4 << 20 else { return [] }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var buf = [UInt8](repeating: 0, count: Int(limit))
        size = buf.count
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return [] }
        return ProgramName.arguments(Array(buf.prefix(min(size, buf.count))))
    }

    /// Every process now. `paths` also reads each executable's path, its
    /// app's bundle id and who started it (the Memory screen groups by
    /// them). The second value
    /// counts processes macOS gives no numbers for.
    static func read(paths: Bool) -> (procs: [ProcInfo], hidden: Int) {
        var out: [ProcInfo] = []
        var hidden = 0
        let list = pids()
        out.reserveCapacity(list.count)
        for pid in list {
            guard let n = name(pid) ?? (pid == 0 ? "kernel_task" : nil) else { continue }
            let b = bsd(pid)
            var p = ProcInfo(pid: pid, ppid: b?.ppid ?? 0, name: n, start: b?.start ?? 0)
            p.uid = b?.uid
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size {
                p.cpuSecs = Double(info.pti_total_user &+ info.pti_total_system) * tick / 1e9
                p.mem = info.pti_resident_size
            } else {
                hidden += 1
            }
            if paths {
                p.path = path(pid)
                p.bundleID = p.path.flatMap(bundleID)
                p.code = p.path.flatMap { ProcessOrigin.needsCheck($0) ? CodeReader.shared.facts($0, start: p.start) : nil }
                if ProgramName.isRuntime(n) {
                    let id = ProcID(pid: pid, start: p.start)
                    let known = runs[id] ?? ProgramName.of(n, arguments: arguments(pid))
                    runs[id] = .some(known)
                    p.runs = known
                }
            }
            out.append(p)
        }
        if paths {
            let live = Set(out.map { ProcID(pid: $0.pid, start: $0.start) })
            runs = runs.filter { live.contains($0.key) }
            noteStarters(windows: true)
            starters.fill(&out)
        }
        return (out, hidden)
    }

    /// The bundle id of the outermost .app holding this executable.
    private static func bundleID(_ exe: String) -> String? {
        guard let r = exe.range(of: ".app/", options: .caseInsensitive) else { return nil }
        let app = String(exe[..<r.lowerBound]) + ".app"
        if let id = bundleIDs[app] { return id }
        if noBundleID.contains(app) { return nil }
        // Bounded: an app path is added once, and the list is cleared if a
        // very long session ever sees this many apps.
        if bundleIDs.count + noBundleID.count > 2000 {
            bundleIDs.removeAll()
            noBundleID.removeAll()
        }
        let plist = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")
        guard let id = plist?["CFBundleIdentifier"] as? String, !id.isEmpty else {
            noBundleID.insert(app)
            return nil
        }
        bundleIDs[app] = id
        return id
    }

    /// Every window of these processes that may hold unsaved work. Window
    /// titles need Screen Recording permission; without it the title is
    /// empty and the warning names the process alone.
    static func windows(of pids: Set<Int32>) -> [WindowInfo] {
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var out: [WindowInfo] = []
        for w in list {
            guard let pidNum = w[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pidNum.int32Value
            guard pids.contains(pid) else { continue }
            // Layer 0 is ordinary windows; menus, panels and the like are higher.
            if let layer = w[kCGWindowLayer as String] as? NSNumber, layer.intValue != 0 { continue }
            let title = w[kCGWindowName as String] as? String ?? ""
            let owner = w[kCGWindowOwnerName as String] as? String ?? name(pid) ?? L("Process {0}", pid)
            out.append(WindowInfo(pid: pid, title: title, owner: owner))
        }
        return out
    }
}
