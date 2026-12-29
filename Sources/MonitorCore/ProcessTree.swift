// The Memory and CPU screens' process lists, and ending processes from
// them (owner, 21 Dec). Pure logic: the app reads the processes with libproc
// and passes them in, so all of this is unit tested.
//
// Memory screen: processes are grouped the way people think of them. A
// browser's dozens of helpers are one "Google Chrome" row; everything macOS
// runs itself is one "Mac operating system" row; a vendor's background
// service (TeamViewer, LogMeIn and the like keep one running as root) joins
// that vendor's app. A background program (one with no window) goes under
// the app that started it, even when what started it has closed since
// (Starters.swift). What counts as macOS is in ProcessOrigin.swift. CPU
// screen: every process on its own row.
//
// Process names and paths stay on screen. They are never logged or sent.

import Foundation

public struct ProcInfo: Equatable, Sendable {
    public var pid: Int32
    public var ppid: Int32
    public var name: String
    /// Full path of the executable; nil when macOS won't say.
    public var path: String?
    /// Bundle id of the outermost .app the process is in, when known.
    public var bundleID: String?
    /// When the process started, in microseconds since 1970; 0 if unknown.
    public var start: UInt64
    /// CPU time used so far, in seconds. Nil for other users' processes.
    public var cpuSecs: Double?
    /// Memory in use (resident), in bytes. Nil for other users' processes.
    public var mem: UInt64?
    /// Who signed the program. Nil until it's checked.
    public var code: CodeFacts?
    /// The user the process runs as.
    public var uid: UInt32?
    /// It has, or had, a window of its own: an app someone uses, not a
    /// background program.
    public var windowed = false
    /// The nearest program it comes from that still runs, when `Starters`
    /// remembers it.
    public var starter: ProcID?
    /// The name of what started it, when that has closed.
    public var closedStarter: String?
    /// launchd was its parent when it was first seen: macOS started it, or
    /// what did had closed already.
    public var starterUnknown = false
    /// What a java, node or python runs: "Gradle".
    public var runs: String?

    /// "java (Gradle)".
    public var title: String { runs.map { "\(name) (\($0))" } ?? name }

    public init(pid: Int32, ppid: Int32, name: String, path: String? = nil, bundleID: String? = nil, start: UInt64 = 0,
                cpuSecs: Double? = nil, mem: UInt64? = nil, code: CodeFacts? = nil,
                uid: UInt32? = nil) {
        self.uid = uid
        self.pid = pid
        self.ppid = ppid
        self.name = name
        self.path = path
        self.bundleID = bundleID
        self.start = start
        self.cpuSecs = cpuSecs
        self.mem = mem
        self.code = code
    }

    public var sample: ProcSample { ProcSample(pid: pid, name: name, cpuSecs: cpuSecs, mem: mem) }
    public var identity: ProcIdentity { ProcIdentity(pid: pid, name: name, start: start) }
}

/// What makes a running process the one the user picked: a pid can be
/// reused by a new process the moment the old one ends.
public struct ProcIdentity: Hashable, Sendable {
    public var pid: Int32
    public var name: String
    public var start: UInt64
    public init(pid: Int32, name: String, start: UInt64) { self.pid = pid; self.name = name; self.start = start }
}

/// Where an app came from, when that's worth telling.
public enum ProcStart: Equatable, Sendable {
    /// Another app, by its row's name.
    case by(String)
    /// Something that has closed.
    case closed(String)
    /// macOS doesn't tell these two apart.
    case unknown

    public var text: String {
        switch self {
        case .by(let app): return L("started by {0}", app)
        case .closed(let name): return L("started by {0}, now closed", name)
        case .unknown: return L("started by macOS or a program that has closed")
        }
    }
}

public enum GroupKind: String, Sendable { case app, system, vendor, web, other }

public struct ProcGroup: Equatable, Sendable {
    public var key: String
    public var name: String
    public var kind: GroupKind
    /// Biggest memory first; processes macOS gives no number for last.
    public var members: [ProcInfo]
    /// Total of the members macOS gives a number for.
    public var mem: UInt64
    /// Members with no memory number (other users' processes).
    public var unreadable: Int
    /// Other programs that this app started.
    public var joined: Set<Int32> = []
    /// Where the app came from. Nil when macOS or the user started it.
    public var start: ProcStart?
    public var count: Int { members.count }
    public var pids: [Int32] { members.map(\.pid) }
}

public enum ProcessGroups {
    public static let systemName = L("Mac operating system")
    public static let webName = L("Web pages (Safari and other apps)")

    static let vendorDirs = ["/Library/Application Support/", "/Library/PrivilegedHelperTools/"]
    /// Bundle id prefixes too broad to join a vendor's service to an app.
    static let broadPrefixes: Set<String> = ["com.apple", "com.example", "org.mozilla.firefox"]

    enum Direct: Equatable {
        case group(key: String, name: String, kind: GroupKind, tokens: [String], prefix: String?)
        case system
        /// A macOS command line tool: its starter's, or else macOS's.
        case tool
        case unknown
        case other
    }

    static func isSystemPath(_ p: String) -> Bool {
        ProcessOrigin.isSystem(ProcessOrigin.normalized(p), code: nil)
    }

    /// "Google Chrome" -> "googlechrome": letters and digits only.
    static func norm(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSetASCII.isAlnum($0) || $0.value > 127 }.map(Character.init))
    }

    /// "com.teamviewer.Helper" -> "com.teamviewer".
    static func rdnsPrefix(_ id: String) -> String? {
        let parts = id.lowercased().split(separator: ".")
        guard parts.count >= 3 else { return nil }
        let p = "\(parts[0]).\(parts[1])"
        return broadPrefixes.contains(p) ? nil : p
    }

    /// The outermost .app in a path: ("/Applications/Google Chrome.app", "Google Chrome").
    static func outermostApp(_ path: String) -> (path: String, name: String)? {
        var built = ""
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            built += "/" + String(part)
            if part.count > 4, part.lowercased().hasSuffix(".app") {
                return (built, String(part.dropLast(4)))
            }
        }
        return nil
    }

    static func vendor(_ path: String) -> Direct? {
        for dir in vendorDirs where path.hasPrefix(dir) {
            let rest = path.dropFirst(dir.count)
            guard let first = rest.split(separator: "/").first, !first.isEmpty else { return nil }
            let name = String(first)
            var tokens = [norm(name)]
            var prefix: String?
            if dir.hasSuffix("PrivilegedHelperTools/") {
                // Named by bundle id: com.teamviewer.Helper.
                prefix = rdnsPrefix(name)
                let parts = name.split(separator: ".").map(String.init)
                if parts.count >= 2 { tokens = [norm(parts[1])] }
            } else if let app = outermostApp(path) {
                tokens.append(norm(app.name))
            }
            let key = "vendor:" + (prefix ?? tokens[0])
            return .group(key: key, name: name, kind: .vendor, tokens: tokens.filter { $0.count >= 4 }, prefix: prefix)
        }
        return nil
    }

    static func classify(_ p: ProcInfo) -> Direct {
        guard let raw = p.path, raw.hasPrefix("/") else { return .unknown }
        let path = ProcessOrigin.normalized(raw)
        // Safari's and other apps' web pages run as WebKit services that
        // launchd starts, so they can't be tied to one app.
        if path.contains("/WebKit.framework/"), ProcessOrigin.isSealed(path) { return .group(key: "web", name: webName, kind: .web, tokens: [], prefix: nil) }
        // Apple's own programs in /Library, by their signature.
        if !ProcessOrigin.isSealed(path), ProcessOrigin.isSystem(path, code: p.code) { return .system }
        if let v = vendor(path) { return v }
        if let app = outermostApp(path) {
            // Apps under /System that people open themselves (Mail, Notes,
            // Safari) are apps; the rest under /System (Dock, Control Centre)
            // are macOS. Finder counts as an app.
            let isSystem = ProcessOrigin.isSealed(app.path) && !app.path.contains("/Applications/")
                && app.path != "/System/Library/CoreServices/Finder.app"
            if isSystem { return .system }
            let prefix = p.bundleID.flatMap(rdnsPrefix)
            return .group(key: "app:" + app.path.lowercased(), name: app.name, kind: .app, tokens: [norm(app.name)], prefix: prefix)
        }
        if ProcessOrigin.isTool(path) { return .tool }
        if ProcessOrigin.isSealed(path) { return .system }
        return .other
    }

    /// Groups for the Memory screen, biggest first.
    public static func group(_ procs: [ProcInfo]) -> [ProcGroup] {
        var byPid: [Int32: ProcInfo] = [:]
        for p in procs where byPid[p.pid] == nil { byPid[p.pid] = p }
        var direct: [Int32: Direct] = [:]
        for p in procs { direct[p.pid] = classify(p) }

        // Apps' bundle id prefixes, to join vendor services to their app.
        var appPrefixes: [String: Set<String>] = [:]
        var appTokens: [String: String] = [:]
        var appNames: [String: String] = [:]
        // Everything a company signs has the same team id.
        var appTeams: [String: Set<String>] = [:]
        var teamVendors: [String: (key: String, name: String)] = [:]
        for p in procs {
            if case let .group(key, name, .vendor, _, _)? = direct[p.pid], let team = p.code?.team {
                // "LogMeIn" makes a better row name than "com.logmein.helper".
                func rank(_ v: (key: String, name: String)) -> (Int, String) { (v.name.contains(".") ? 1 : 0, v.key) }
                let v = (key: key, name: name)
                if let had = teamVendors[team], rank(had) <= rank(v) { continue }
                teamVendors[team] = v
            }
            if case let .group(key, name, .app, tokens, _)? = direct[p.pid] {
                appNames[key] = name
                if let team = p.code?.team { appTeams[key, default: []].insert(team) }
                if let t = tokens.first { appTokens[key] = t }
                if let pre = p.bundleID.flatMap(rdnsPrefix) { appPrefixes[key, default: []].insert(pre) }
            }
        }
        // A vendor's service joins the app whose name matches the vendor
        // folder, or else the only app with the same bundle id prefix, or
        // the only app its company signed. A name match doesn't count when
        // the signatures say it's another company's.
        func appOf(team: String?) -> String? {
            guard let team else { return nil }
            let keys = appTeams.filter { $0.value.contains(team) }.keys
            return keys.count == 1 ? keys.first : nil
        }
        func appFor(tokens: [String], prefix: String?, team: String?) -> String? {
            let byName = appTokens.filter { key, t in
                if let team, let teams = appTeams[key], !teams.contains(team) { return false }
                return t.count >= 4 && tokens.contains { $0 == t || $0.contains(t) || t.contains($0) }
            }.keys.sorted()
            if let k = byName.first { return k }
            if let pre = prefix {
                let byPrefix = appPrefixes.filter { $0.value.contains(pre) }.keys.sorted()
                if byPrefix.count == 1 { return byPrefix[0] }
            }
            return appOf(team: team)
        }

        struct Target { var key: String; var name: String; var kind: GroupKind }
        let system = Target(key: "system", name: systemName, kind: .system)
        var memo: [Int32: Target] = [:]

        var byID: [ProcID: ProcInfo] = [:]
        for p in byPid.values where p.start > 0 { byID[ProcID(pid: p.pid, start: p.start)] = p }
        /// What started a process; where that has closed, the nearest
        /// program before it that still runs. Never launchd.
        func up(_ p: ProcInfo) -> ProcInfo? {
            if p.ppid > 1, p.ppid != p.pid, let q = byPid[p.ppid] { return q }
            guard let s = p.starter, s.pid > 1, s.pid != p.pid else { return nil }
            return byID[s]
        }
        /// The app a process is part of by its own file.
        func appKey(_ p: ProcInfo) -> String? {
            if case let .group(key, _, .app, _, _)? = direct[p.pid] { return key }
            return nil
        }
        // An app with a window keeps the parts of it that lead to that window.
        var stays = Set(byPid.values.filter(\.windowed).map(\.pid))
        for p in byPid.values where p.windowed {
            guard let key = appKey(p) else { continue }
            var cur = p
            while let q = up(cur), appKey(q) == key, stays.insert(q.pid).inserted { cur = q }
        }
        var joined = Set<Int32>()

        func own(_ p: ProcInfo) -> Target? {
            switch direct[p.pid] ?? .unknown {
            case let .group(key, name, kind, tokens, prefix):
                if kind == .vendor {
                    if let app = appFor(tokens: tokens, prefix: prefix, team: p.code?.team) {
                        return Target(key: app, name: appNames[app] ?? name, kind: .app)
                    }
                    if let v = p.code?.team.flatMap({ teamVendors[$0] }) { return Target(key: v.key, name: v.name, kind: .vendor) }
                }
                return Target(key: key, name: name, kind: kind)
            case .system: return system
            case .unknown, .other, .tool: return nil
            }
        }

        // A process with no readable path, one outside any app (node,
        // python) or a macOS command line tool (zsh) joins the nearest
        // ancestor that is in an app, so a program started from Terminal or
        // VS Code counts as theirs. So does an app's own process, when
        // neither it nor the rest of its app around it has a window. With a
        // window a program keeps its row.
        func resolve(_ p: ProcInfo, depth: Int) -> Target {
            if let t = memo[p.pid] { return t }
            let mine = own(p)
            if let t = mine, t.kind != .app || appKey(p) == nil || stays.contains(p.pid) {
                memo[p.pid] = t
                return t
            }
            let alone = direct[p.pid] == .other && p.windowed
            var cur = p
            var seen: Set<Int32> = [p.pid]
            var found: Target?
            while !alone, depth < 64, let parent = up(cur), seen.insert(parent.pid).inserted {
                // Still inside the same app: go on to what started that.
                if let key = appKey(p), appKey(parent) == key {
                    if stays.contains(parent.pid) { break }
                    cur = parent
                    continue
                }
                // What macOS runs for itself starts no app's helpers.
                if mine != nil, direct[parent.pid] == .system { break }
                switch direct[parent.pid] ?? .unknown {
                case .group:
                    let t = appKey(parent) == nil ? own(parent) : resolve(parent, depth: depth + 1)
                    if let t, t.kind != .system { found = t }
                case .other:
                    found = resolve(parent, depth: depth + 1)
                case .system, .unknown, .tool:
                    break
                }
                if found != nil { break }
                cur = parent
            }
            let t: Target
            if let f = found, f.kind != .system {
                t = f
                if mine.map({ $0.key != f.key }) ?? (direct[p.pid] == .other) { joined.insert(p.pid) }
            } else if let m = mine {
                t = m
            } else if direct[p.pid] == .other, let app = appOf(team: p.code?.team) {
                t = Target(key: app, name: appNames[app] ?? p.name, kind: .app)
            } else if direct[p.pid] == .other, let v = p.code?.team.flatMap({ teamVendors[$0] }) {
                t = Target(key: v.key, name: v.name, kind: .vendor)
            } else if direct[p.pid] == .other || (direct[p.pid] == .unknown && !ProcessOrigin.knownNames.contains(p.name.lowercased())) {
                // Not proven to be macOS's: a row of its own.
                t = Target(key: "name:" + p.name.lowercased(), name: p.name, kind: .other)
            } else {
                t = system
            }
            memo[p.pid] = t
            return t
        }

        var groups: [String: ProcGroup] = [:]
        for p in byPid.values {
            let t = resolve(p, depth: 0)
            var g = groups[t.key] ?? ProcGroup(key: t.key, name: t.name, kind: t.kind, members: [], mem: 0, unreadable: 0)
            g.members.append(p)
            if let m = p.mem { g.mem &+= m } else { g.unreadable += 1 }
            if joined.contains(p.pid) { g.joined.insert(p.pid) }
            groups[t.key] = g
        }

        /// Where a process in an app's row came from. `inside`: the app
        /// started it itself, so it says nothing about the app.
        func startOf(_ p: ProcInfo, _ key: String) -> (inside: Bool, start: ProcStart?) {
            var cur = p
            var seen: Set<Int32> = [p.pid]
            while true {
                let next = up(cur).flatMap { seen.insert($0.pid).inserted ? $0 : nil }
                guard let q = next, direct[q.pid] != .system else {
                    // Starting itself again is nothing to tell.
                    if let n = cur.closedStarter { return (false, n == p.name ? nil : ProcStart.closed(n)) }
                    // An app is macOS's to start; a loose program may not be.
                    let loose = next == nil && cur.starterUnknown && direct[p.pid] == .other
                    return (false, loose ? ProcStart.unknown : nil)
                }
                let t = resolve(q, depth: 0)
                if t.key == key { return (true, nil) }
                if t.kind != .system { return (false, ProcStart.by(t.name)) }
                cur = q
            }
        }
        for (key, g) in groups where g.kind == .app || g.kind == .other {
            let from = g.members.map { startOf($0, key) }.filter { !$0.inside }.map(\.start)
            // Told only when it's true of the whole row.
            if let first = from.first, from.allSatisfy({ $0 == first }) { groups[key]?.start = first }
            // Loose programs with one name share a row.
            if g.kind == .other, let runs = g.members.first?.runs,
               g.members.allSatisfy({ $0.runs == runs || g.joined.contains($0.pid) }), let one = g.members.first(where: { !g.joined.contains($0.pid) }) {
                groups[key]?.name = one.title
            }
        }
        func memOrder(_ a: ProcInfo, _ b: ProcInfo) -> Bool {
            switch (a.mem, b.mem) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                let c = a.name.lowercased(), d = b.name.lowercased()
                return c != d ? c < d : a.pid < b.pid
            }
        }
        return groups.values.map { g -> ProcGroup in
            var g = g
            g.members.sort(by: memOrder)
            return g
        }.sorted {
            $0.mem != $1.mem ? $0.mem > $1.mem : ($0.name.lowercased(), $0.key) < ($1.name.lowercased(), $1.key)
        }
    }
}

/// One row of the CPU screen.
public struct CPURow: Equatable, Sendable {
    public var pid: Int32
    public var name: String
    /// Percent of the whole Mac; nil while measuring or when macOS won't say.
    public var percent: Double?
    public var uid: UInt32?

    public init(pid: Int32, name: String, percent: Double?, uid: UInt32? = nil) {
        self.pid = pid
        self.name = name
        self.percent = percent
        self.uid = uid
    }
}

public enum CPUList {
    /// With "Show all processes" off, only processes above this are listed.
    public static let minPercent = 1.0

    /// Every process by CPU, not grouped. CPU % is the share of the whole
    /// Mac: CPU time used between the two readings over (elapsed x cores),
    /// as in Activity Monitor's "% CPU" divided by the number of cores.
    public static func rows(before: [ProcInfo]?, now: [ProcInfo], elapsed: Double, cores: Int, showAll: Bool) -> [CPURow] {
        var prev: [Int32: ProcInfo] = [:]
        for p in before ?? [] { prev[p.pid] = p }
        let total = elapsed * Double(max(cores, 0))
        var out: [CPURow] = []
        out.reserveCapacity(now.count)
        for p in now {
            var pct: Double?
            if total > 0, let was = prev[p.pid], was.name == p.name, was.start == p.start,
               let c0 = was.cpuSecs, let c1 = p.cpuSecs {
                pct = min(max(c1 - c0, 0) / total * 100, 100)
            }
            if showAll || (pct ?? 0) > minPercent { out.append(CPURow(pid: p.pid, name: p.name, percent: pct, uid: p.uid)) }
        }
        return out.sorted {
            switch ($0.percent, $1.percent) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                let a = $0.name.lowercased(), b = $1.name.lowercased()
                return a != b ? a < b : $0.pid < $1.pid
            }
        }
    }

    /// Whole-number percent; "-" while measuring.
    public static func text(_ pct: Double?) -> String { pct.map(Format.percent) ?? "-" }
}

// MARK: Ending processes

public enum KillAction: String, Sendable, CaseIterable {
    case endTask, kill, killTree

    public var title: String {
        switch self {
        case .endTask: return L("End task")
        case .kill: return L("Kill process")
        case .killTree: return L("Kill process tree")
        }
    }

    /// SIGTERM asks the program to quit; SIGKILL stops it at once.
    public var signal: Int32 { self == .endTask ? 15 : 9 }
}

public enum KillRefusal: Error, Equatable, Sendable {
    /// launchd, WindowServer, kernel_task, loginwindow, or pid 0 or 1.
    case protectedProcess(String)
    case ownApp
    case system
    /// The process isn't running any more.
    case gone
}

public struct KillPlan: Equatable, Sendable {
    public var action: KillAction
    /// Children before their parents, so a parent can't restart them.
    public var targets: [ProcIdentity]
    /// Of those, the other programs that the picked app started.
    public var background: [String] = []
    public init(action: KillAction, targets: [ProcIdentity], background: [String] = []) {
        self.action = action
        self.targets = targets
        self.background = background
    }
}

public struct WindowInfo: Equatable, Sendable {
    public var pid: Int32
    public var title: String
    public var owner: String
    public init(pid: Int32, title: String, owner: String) { self.pid = pid; self.title = title; self.owner = owner }
}

public enum KillPlanner {
    /// Ending any of these logs the user out or stops the Mac.
    public static let protectedNames: Set<String> = ["launchd", "windowserver", "kernel_task", "loginwindow"]

    public static func isProtected(pid: Int32, name: String, selfPID: Int32) -> Bool {
        pid <= 1 || pid == selfPID || protectedNames.contains(name.lowercased())
    }

    /// Plans an action on the picked processes (one row, or every process
    /// of a group). For a tree, every descendant too. Refuses if any picked
    /// process is protected or is this app; protected descendants are
    /// left running.
    public static func plan(_ action: KillAction, pids: [Int32], procs: [ProcInfo], selfPID: Int32) -> Result<KillPlan, KillRefusal> {
        var byPid: [Int32: ProcInfo] = [:]
        var children: [Int32: [Int32]] = [:]
        for p in procs where byPid[p.pid] == nil {
            byPid[p.pid] = p
            if p.ppid != p.pid { children[p.ppid, default: []].append(p.pid) }
        }
        var picked: [ProcInfo] = []
        var seen = Set<Int32>()
        for pid in pids where seen.insert(pid).inserted {
            if let p = byPid[pid] { picked.append(p) }
        }
        guard !picked.isEmpty else { return .failure(.gone) }
        for p in picked {
            if p.pid == selfPID { return .failure(.ownApp) }
            if isProtected(pid: p.pid, name: p.name, selfPID: selfPID) { return .failure(.protectedProcess(p.name)) }
        }
        var chosen = Set(picked.map(\.pid))
        if action == .killTree {
            var stack = picked.map(\.pid)
            while let pid = stack.popLast() {
                for c in children[pid] ?? [] {
                    guard let cp = byPid[c], !isProtected(pid: c, name: cp.name, selfPID: selfPID) else { continue }
                    if chosen.insert(c).inserted { stack.append(c) }
                }
            }
        }
        // Depth in the process tree, so the deepest go first.
        func depth(_ pid: Int32) -> Int {
            var d = 0, cur = pid
            var visited: Set<Int32> = [pid]
            while let p = byPid[cur], p.ppid > 0, visited.insert(p.ppid).inserted, d < 256 {
                d += 1
                cur = p.ppid
            }
            return d
        }
        let ordered = chosen.compactMap { byPid[$0] }.map { ($0, depth($0.pid)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.pid > $1.0.pid }
            .map { $0.0.identity }
        return .success(KillPlan(action: action, targets: ordered))
    }

    /// The same for a Memory screen group: macOS's own group is refused.
    /// Kill acts on the whole tree. End task asks only the group's top
    /// processes (the app, a vendor's service) to quit, so an app closes its
    /// own helpers and can still offer to save.
    public static func plan(_ action: KillAction, group: ProcGroup, procs: [ProcInfo], selfPID: Int32) -> Result<KillPlan, KillRefusal> {
        if group.kind == .system { return .failure(.system) }
        func named(_ r: Result<KillPlan, KillRefusal>) -> Result<KillPlan, KillRefusal> {
            r.map { plan in
                var plan = plan
                let ending = Set(plan.targets.map(\.pid)).intersection(group.joined)
                plan.background = group.members.filter { ending.contains($0.pid) }.map(\.title)
                return plan
            }
        }
        if action == .endTask {
            let inGroup = Set(group.pids)
            let tops = group.members.filter { !inGroup.contains($0.ppid) || $0.ppid == $0.pid }.map(\.pid)
            return named(plan(.endTask, pids: tops.isEmpty ? group.pids : tops, procs: procs, selfPID: selfPID))
        }
        return named(plan(.killTree, pids: group.pids, procs: procs, selfPID: selfPID))
    }

    public static func message(_ r: KillRefusal) -> String {
        switch r {
        case .protectedProcess(let n):
            return L("{0} is part of macOS. Ending it would log you out or stop your Mac, so the app doesn't do it.", n)
        case .ownApp: return L("This is Mecres Resource Monitor itself. To close it, choose Quit from its menu.")
        case .system: return L("These are parts of macOS. Ending them could make your Mac stop working, so the app doesn't do it.")
        case .gone: return L("This process isn't running any more.")
        }
    }

    /// What to tell the user when kill() fails; nil when it already ended.
    public static func errorMessage(errno e: Int32) -> String? {
        switch e {
        case 0, 3: return nil // ESRCH: it already ended.
        case 1: return L("Mac needs admin rights to end this process.")
        default: return L("macOS couldn't end this process (error {0}).", e)
        }
    }

    /// True only if the running process is still the one that was picked.
    public static func stillSame(_ want: ProcIdentity, _ now: ProcIdentity?) -> Bool {
        guard let n = now, want.start != 0 else { return false }
        return n.pid == want.pid && n.start == want.start && n.name == want.name
    }

    /// The warning shown before acting: every window that may lose unsaved
    /// work as "Window title - process name" (the name alone when macOS
    /// hides the title), or the process names when there are no windows.
    public static func warning(_ plan: KillPlan, windows: [WindowInfo], maxLines: Int = 12) -> (title: String, body: String) {
        let pids = Set(plan.targets.map(\.pid))
        var lines: [String] = []
        var seen = Set<String>()
        func add(_ s: String) { if !s.isEmpty, seen.insert(s).inserted { lines.append(s) } }
        for w in windows where pids.contains(w.pid) {
            let t = w.title.trimmingCharacters(in: .whitespacesAndNewlines)
            add(t.isEmpty ? w.owner : "\(t) - \(w.owner)")
        }
        if lines.isEmpty { for t in plan.targets { add(t.name) } }
        var shown = Array(lines.prefix(maxLines))
        // English always says "and 1 more"; other languages get their plural forms.
        if lines.count > maxLines { shown.append(LN("and {0} more", "and {0} more", lines.count - maxLines)) }
        let lead: String
        switch plan.action {
        case .endTask: lead = L("The app is asked to quit. Unsaved work may be lost in:")
        case .kill: lead = L("The process stops at once. All unsaved work may be lost in:")
        case .killTree: lead = L("The process and every process it started stop at once. All unsaved work may be lost in:")
        }
        let n = plan.targets.count
        let title = plan.action == .endTask
            ? (n == 1 ? L("End this task?") : LN("End these {0} tasks?", "End these {0} tasks?", n))
            : (n == 1 ? L("Kill this process?") : LN("Kill these {0} processes?", "Kill these {0} processes?", n))
        var body = lead + "\n\n" + shown.joined(separator: "\n")
        var also: [(name: String, count: Int)] = []
        for n in plan.background {
            if let i = also.firstIndex(where: { $0.name == n }) { also[i].count += 1 } else { also.append((n, 1)) }
        }
        if !also.isEmpty {
            var more = also.prefix(maxLines).map { $0.count > 1 ? "\($0.name), \(LN("{0} process", "{0} processes", $0.count))" : $0.name }
            if also.count > maxLines { more.append(LN("and {0} more", "and {0} more", also.count - maxLines)) }
            body += "\n\n" + L("This also ends the programs it started:") + "\n" + more.joined(separator: "\n")
        }
        return (title, body)
    }
}
