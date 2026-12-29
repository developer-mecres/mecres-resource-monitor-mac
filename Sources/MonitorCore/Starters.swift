// Who started each program, remembered after the starter has closed.
//
// The moment a starter ends, macOS says launchd is the parent of whatever it
// started. Build tools (Gradle), scripts and command lines often do just
// that: a short-lived command starts a long-lived background program and
// closes. So the app notes every process on each reading, and keeps a closed
// one as long as something it started still runs.
//
// One that lives only a few milliseconds is never in a reading. What it
// started is "lost"; Inherited then finds the app it came from by the
// settings it got from it, and `join` keeps that.
//
// Everything here is pure: the app reads the processes. All of it stays in
// memory; names are shown on screen only, never logged or sent.

/// One process for good: its pid, and when it started (pids are reused).
public struct ProcID: Hashable, Sendable {
    public var pid: Int32
    /// Microseconds since 1970.
    public var start: UInt64
    public init(pid: Int32, start: UInt64) { self.pid = pid; self.start = start }
}

/// A process in one reading.
public struct SeenProc: Equatable, Sendable {
    public var id: ProcID
    /// Its parent now: launchd (1) once its starter has ended.
    public var ppid: Int32
    /// Its process group: the pid of the command it was started with, which
    /// stays the same after that command ends.
    public var pgid: Int32
    public var name: String

    public init(pid: Int32, ppid: Int32, pgid: Int32 = 0, start: UInt64, name: String) {
        id = ProcID(pid: pid, start: start)
        self.ppid = ppid
        self.pgid = pgid
        self.name = name
    }
}

/// Every running process and the closed ones that something running comes
/// from. Never more than that, so it can't grow without end.
public struct Starters: Sendable {
    private struct Known {
        var name: String
        var starter: ProcID?
        /// The starter was found by its settings, through one never seen.
        var joined = false
        /// It has, or once had, a window of its own.
        var windowed = false
        /// The time of the first reading without it.
        var gone: UInt64?
    }

    private var known: [ProcID: Known] = [:]
    /// How many processes ran at the last reading that changed anything.
    private var running = 0
    /// A reading had something new in it.
    private var new = false

    public init() {}

    public var count: Int { known.count }

    /// Its name was taken in before, so it needn't be read again.
    public func knows(_ id: ProcID) -> Bool { known[id] != nil }

    /// Nothing started or ended since the last reading, as on most of them:
    /// then there is nothing to do, and no memory is taken for it.
    private func unchanged(_ now: [SeenProc]) -> Bool {
        guard now.count == running else { return false }
        for s in now {
            guard let k = known[s.id], k.gone == nil else { return false }
        }
        return true
    }

    /// Takes in one reading of every process, made at `at` (microseconds
    /// since 1970). A process that is known already may come without its name.
    public mutating func note(at: UInt64, _ now: [SeenProc]) {
        guard !now.isEmpty else { return } // A failed reading says nothing about them.
        if unchanged(now) { return }
        let live = Set(now.map(\.id))
        running = live.count
        var ended = false
        for id in Array(known.keys) {
            if live.contains(id) {
                known[id]?.gone = nil
            } else if known[id]?.gone == nil {
                known[id]?.gone = at
                ended = true
            }
        }
        let added = now.filter { known[$0.id] == nil }
        if !added.isEmpty {
            new = true
            for s in added { known[s.id] = Known(name: s.name) }
            var byPid: [Int32: [ProcID]] = [:]
            for id in known.keys { byPid[id.pid, default: []].append(id) }
            // The one that had that pid when this process started: the
            // latest from before it, not closed by then.
            func had(_ pid: Int32, _ child: ProcID) -> ProcID? {
                guard pid > 1, pid != child.pid else { return nil }
                return (byPid[pid] ?? []).filter { id in
                    guard id.start <= child.start, let k = known[id] else { return false }
                    return k.gone.map { child.start <= $0 } ?? true
                }.max { $0.start < $1.start }
            }
            for s in added {
                // Its starter had closed already: the command it came with.
                let starter = had(s.ppid, s.id) ?? (s.ppid == 1 ? had(s.pgid, s.id) : nil)
                known[s.id]?.starter = starter
            }
        }
        if ended { forget() }
    }

    /// Lets go of closed processes nothing running comes from.
    private mutating func forget() {
        var keep = Set<ProcID>()
        for (id, k) in known where k.gone == nil {
            var at: ProcID? = id
            while let i = at, keep.insert(i).inserted { at = known[i]?.starter }
        }
        known = known.filter { keep.contains($0.key) }
    }

    /// These processes have a window now. Remembered, so an app that closes
    /// its window and goes on in the menu bar stays an app of its own.
    public mutating func windows(_ pids: Set<Int32>) {
        for id in Array(known.keys) where pids.contains(id.pid) && known[id]?.gone == nil {
            known[id]?.windowed = true
        }
    }

    /// Whether anything started since this was last asked.
    public mutating func takeNew() -> Bool {
        defer { new = false }
        return new
    }

    /// The first program on the way up from `id` whose starter was never
    /// seen, when everything before `id` has closed. Apps macOS opened are
    /// such programs too: they have no settings of an app to be found by.
    private func breakOf(_ id: ProcID) -> ProcID? {
        var at = id
        var seen = Set<ProcID>()
        while seen.insert(at).inserted {
            guard let k = known[at], at == id || k.gone != nil else { return nil }
            guard let s = k.starter else { return at.pid > 1 ? at : nil }
            at = s
        }
        return nil
    }

    /// The running programs nobody running is known to have started.
    public func lost() -> [ProcID] {
        known.filter { $0.value.gone == nil && breakOf($0.key) != nil }.map { $0.key }
    }

    /// Every running app: the program macOS started (or one that is lost),
    /// with everything running that came from it.
    public func trees() -> [(root: ProcID, all: [ProcID])] {
        var out: [ProcID: [ProcID]] = [:]
        for (id, k) in known where k.gone == nil && id.pid > 1 {
            // The highest one still running.
            var root = id
            var at = k.starter
            var seen: Set<ProcID> = [id]
            while let i = at, seen.insert(i).inserted, let from = known[i] {
                if from.gone == nil { root = i }
                at = from.starter
            }
            out[root, default: []].append(id)
        }
        return out.map { (root: $0.key, all: $0.value) }
    }

    /// `lost` comes from `app`, which was running before it. False, and
    /// nothing changes, when that can't be.
    @discardableResult
    public mutating func join(_ lost: ProcID, to app: ProcID) -> Bool {
        guard let at = breakOf(lost), app.start <= at.start, let a = known[app], a.gone == nil else { return false }
        // Never in a circle.
        var up: ProcID? = app
        var seen = Set<ProcID>()
        while let i = up, seen.insert(i).inserted {
            if i == at { return false }
            up = known[i]?.starter
        }
        known[at]?.starter = app
        known[at]?.joined = true
        return true
    }

    /// Tells each process who started it.
    public func fill(_ procs: inout [ProcInfo]) {
        for i in procs.indices {
            let id = ProcID(pid: procs[i].pid, start: procs[i].start)
            guard let k = known[id] else { continue }
            procs[i].windowed = k.windowed
            procs[i].starterUnknown = k.starter == nil
            procs[i].starter = nil
            procs[i].closedStarter = nil
            var seen: Set<ProcID> = [id]
            var at = k.starter
            while let s = at, seen.insert(s).inserted, let from = known[s] {
                if from.gone == nil {
                    procs[i].starter = s
                    break
                }
                if procs[i].closedStarter == nil { procs[i].closedStarter = from.name }
                at = from.starter
            }
        }
    }

    /// What started this process, for the tip over its row: "zsh", or
    /// "zsh, now closed". Nil when it isn't known.
    public func startedBy(_ id: ProcID) -> String? {
        guard let k = known[id], let s = k.starter, let from = known[s] else { return nil }
        if k.joined { return L("{0}, through a program that has closed", from.name) }
        return from.gone == nil ? from.name : L("{0}, now closed", from.name)
    }
}

/// What a program that only runs other programs is running.
public enum ProgramName {
    /// Their own name says little.
    public static func isRuntime(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["java", "node", "deno", "bun", "ruby", "perl", "php", "dotnet"].contains(n) || n.hasPrefix("python")
    }

    /// "Gradle" for Gradle's background java, "server.mjs" for node. Only
    /// that one name is taken from the arguments; the rest can hold secrets
    /// and is never kept.
    public static func of(_ name: String, arguments: [String]) -> String? {
        guard isRuntime(name) else { return nil }
        let java = name.lowercased() == "java"
        // Options whose value is the next word.
        let takes: Set<String> = java
            ? ["-cp", "-classpath", "--class-path", "-p", "--module-path", "--add-opens", "--add-exports", "--add-modules", "--add-reads"]
            : ["-r", "--require", "--import", "--loader", "-W", "-X", "-I"]
        var rest = arguments.dropFirst()
        var found: String?
        while found == nil {
            guard let a = rest.popFirst() else { return nil }
            if java, a == "-jar" {
                guard let jar = rest.popFirst() else { return nil }
                let f = file(jar)
                found = f.lowercased().hasSuffix(".jar") ? String(f.dropLast(4)) : f
            } else if java, a == "-m" || a == "--module" {
                guard let m = rest.popFirst() else { return nil }
                found = mainClass(file(m))
            } else if !java, a == "-m" {
                guard let m = rest.popFirst() else { return nil }
                found = m
            } else if !java, ["-c", "-e", "-p", "--eval", "--print", "-"].contains(a) {
                return nil // Code typed right on the command line.
            } else if takes.contains(a) {
                if rest.popFirst() == nil { return nil }
            } else if !a.hasPrefix("-"), !a.hasPrefix("@") {
                found = java ? mainClass(a) : file(a)
            }
        }
        let clean = String((found ?? "").unicodeScalars.filter { $0.value >= 32 && !(127...159).contains($0.value) }.map(Character.init).prefix(40))
        let short = clean.trimmingSpaces()
        return short.isEmpty ? nil : short
    }

    /// "org.gradle.launcher.daemon.bootstrap.GradleDaemon" -> "Gradle".
    static func mainClass(_ name: String) -> String {
        let parts = name.split(separator: ".").map(String.init)
        guard let last = parts.last else { return "" }
        var short = last
        for end in ["Daemon", "Main", "Launcher", "Bootstrap"] where short.hasSuffix(end) {
            short = String(short.dropLast(end.count))
        }
        if !short.isEmpty { return short }
        // Only "Main": the company or project says more.
        let project = parts.count > 2 ? parts[1] : parts[0]
        return project.prefix(1).uppercased() + String(project.dropFirst())
    }

    private static func file(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The arguments in what macOS gives for a process (KERN_PROCARGS2): how
    /// many there are, the program's path, zeros, the arguments, and then
    /// the environment, which is never read.
    public static func arguments(_ bytes: [UInt8]) -> [String] {
        guard bytes.count > 4 else { return [] }
        let count = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        var i = 4
        while i < bytes.count, bytes[i] != 0 { i += 1 }
        while i < bytes.count, bytes[i] == 0 { i += 1 }
        var out: [String] = []
        // What we look for is near the start.
        while i < bytes.count, out.count < min(count, 2000) {
            let end = bytes[i...].firstIndex(of: 0) ?? bytes.count
            out.append(String(decoding: bytes[i..<end], as: UTF8.self))
            i = end + 1
        }
        return out
    }
}

private extension String {
    func trimmingSpaces() -> String {
        var s = Substring(self)
        while s.first == " " { s.removeFirst() }
        while s.last == " " { s.removeLast() }
        return String(s)
    }
}
