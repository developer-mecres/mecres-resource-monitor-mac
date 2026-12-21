// `ResourceMonitor --self-test`: runs the parts that talk to macOS (libproc,
// signals, readdir, IOKit) without the windows, so CI checks them on a real
// macOS machine. Prints counts and yes/no only: no process, window or
// folder names. It starts and ends only its own /bin/sleep processes and
// writes only inside a new temporary folder, which it deletes.

import AppKit
import Darwin
import MonitorCore

@MainActor
enum SelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ what: String) {
        print((ok ? "ok    " : "FAIL  ") + what)
        if !ok { failures += 1 }
    }

    /// Polls up to `secs` seconds.
    private static func eventually(_ secs: Double, _ test: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(secs)
        while Date() < end {
            if test() { return true }
            usleep(50_000)
        }
        return test()
    }

    private static func gone(_ pid: Int32) -> Bool {
        // Gone, or a zombie waiting for its parent (it can't run any more).
        guard kill(pid, 0) == 0 else { return true }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status == 5 // SZOMB
    }

    static func run() -> Int32 {
        print("Mecres Resource Monitor self-test")
        let me = getpid()

        // Processes
        let (procs, hidden) = ProcReader.read(paths: true)
        check(procs.count > 10, "read \(procs.count) processes (\(hidden) without numbers)")
        let mine = procs.first { $0.pid == me }
        check(mine?.mem != nil && mine?.cpuSecs != nil, "own process has memory and CPU numbers")
        check((mine?.start ?? 0) > 0 && mine?.path != nil && (mine?.ppid ?? 0) > 0, "own process has a start time, a path and a parent")
        if let m = mine { check(KillPlanner.stillSame(m.identity, ProcReader.identity(me)), "own identity reads the same twice") }
        let groups = ProcessGroups.group(procs)
        check(groups.contains { $0.kind == .system }, "a Mac operating system group (\(groups.count) groups)")
        check(groups.reduce(0) { $0 + $1.count } == Set(procs.map(\.pid)).count, "every process is in exactly one group")
        usleep(300_000)
        let (after, _) = ProcReader.read(paths: false)
        let rows = CPUList.rows(before: procs, now: after, elapsed: 0.3, cores: ProcessInfo.processInfo.activeProcessorCount, showAll: true)
        check(rows.count == after.count, "the CPU list has every process (\(rows.filter { $0.percent != nil }.count) measured)")
        check(rows.allSatisfy { ($0.percent ?? 0) >= 0 && ($0.percent ?? 0) <= 100 }, "CPU percents are between 0 and 100")
        let pid1: Bool = { if case .failure = KillPlanner.plan(.kill, pids: [1], procs: procs, selfPID: me) { return true }; return false }()
        check(pid1, "launchd (pid 1) is refused")
        check(KillPlanner.plan(.kill, pids: [me], procs: procs, selfPID: me) == .failure(.ownApp), "this app is refused")
        _ = ProcReader.windows(of: [me])
        check(true, "window list read")

        // Ending processes: our own children only.
        killTest()

        // Folder sizes in a temporary folder.
        folderTest()

        // GPU and temperature: may well be missing on a virtual machine.
        let gpu = GPUReader().read()
        check(gpu.map { $0 >= 0 && $0 <= 100 } ?? true, "GPU reading: \(gpu == nil ? "none on this Mac" : "yes")")
        let temp = TempReader().read()
        check(temp.map(Thermal.plausible) ?? true, "temperature reading: \(temp == nil ? "none on this Mac" : "yes")")

        print(failures == 0 ? "All self-tests passed." : "\(failures) self-tests failed.")
        return failures == 0 ? 0 : 1
    }

    private static func spawn(_ args: [String]) -> Process? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = args
        do { try p.run() } catch { return nil }
        return p
    }

    private static func killTest() {
        let me = getpid()
        // One process: Kill process.
        guard let one = spawn(["-c", "exec /bin/sleep 30"]) else { return check(false, "start a test process") }
        let onePid = one.processIdentifier
        _ = eventually(2) { ProcReader.identity(onePid)?.name == "sleep" }
        // A pid that is now another process is left alone.
        if var fake = ProcReader.identity(onePid) {
            fake.start &+= 1
            let r = ProcessKiller.send(KillPlan(action: .kill, targets: [fake]))
            check(r.done == 0 && r.changed == 1 && !gone(onePid), "a reused pid is not signalled")
        }
        let procs = ProcReader.read(paths: false).procs
        if case .success(let plan) = KillPlanner.plan(.kill, pids: [onePid], procs: procs, selfPID: me) {
            let r = ProcessKiller.send(plan)
            check(r.done == 1 && eventually(3) { gone(onePid) }, "Kill process ends it")
        } else {
            check(false, "plan Kill process")
        }
        one.waitUntilExit()

        // A tree: a shell with two children. Kill process tree, children first.
        guard let tree = spawn(["-c", "/bin/sleep 30 & /bin/sleep 30 & wait"]) else { return check(false, "start a test tree") }
        let root = tree.processIdentifier
        var kids: [Int32] = []
        _ = eventually(3) {
            kids = ProcReader.read(paths: false).procs.filter { $0.ppid == root }.map(\.pid)
            return kids.count == 2
        }
        check(kids.count == 2, "the test tree has two children")
        let all = ProcReader.read(paths: false).procs
        if case .success(let plan) = KillPlanner.plan(.killTree, pids: [root], procs: all, selfPID: me) {
            check(plan.targets.count == 3 && plan.targets.last?.pid == root, "the tree plan has the shell last")
            let r = ProcessKiller.send(plan)
            // The shell may end by itself the moment its children do.
            check(r.done + r.changed == 3 && r.done >= 2 && eventually(3) { kids.allSatisfy(gone) && gone(root) },
                  "Kill process tree ends all three")
        } else {
            check(false, "plan Kill process tree")
        }
        tree.waitUntilExit()

        // End task: SIGTERM.
        guard let term = spawn(["-c", "exec /bin/sleep 30"]) else { return check(false, "start a test process") }
        let termPid = term.processIdentifier
        _ = eventually(2) { ProcReader.identity(termPid)?.name == "sleep" }
        if case .success(let plan) = KillPlanner.plan(.endTask, pids: [termPid], procs: ProcReader.read(paths: false).procs, selfPID: me) {
            _ = ProcessKiller.send(plan)
            term.waitUntilExit()
            check(term.terminationReason == .uncaughtSignal && term.terminationStatus == 15, "End task sends SIGTERM")
        } else {
            check(false, "plan End task")
        }
    }

    private static func folderTest() {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("mrm-selftest-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.appendingPathComponent("locked").path)
            try? fm.removeItem(at: dir)
        }
        do {
            try fm.createDirectory(at: dir.appendingPathComponent("big/inner"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dir.appendingPathComponent("Tool.app/Contents"), withIntermediateDirectories: true)
            try fm.createDirectory(at: dir.appendingPathComponent("locked"), withIntermediateDirectories: true)
            try Data(count: 300_000).write(to: dir.appendingPathComponent("big/inner/a.bin"))
            try Data(count: 100_000).write(to: dir.appendingPathComponent("big/b.bin"))
            try Data(count: 50_000).write(to: dir.appendingPathComponent("Tool.app/Contents/x"))
            try Data(count: 10_000).write(to: dir.appendingPathComponent("loose.bin"))
            try Data(count: 1_000).write(to: dir.appendingPathComponent("locked/secret"))
            try fm.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("big"))
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: dir.appendingPathComponent("locked").path)
        } catch {
            return check(false, "make the test folder")
        }
        let path = dir.resolvingSymlinksInPath().path
        let devices = Set([DiskLister.device(path)].compactMap { $0 })
        let s = FolderSizer(root: path, devices: devices).run(list: DiskLister.list, cancelled: { false }, progress: { _ in })
        let names = s.rows.map(\.name)
        check(s.done && !s.rootError, "folder sizes finish")
        check(names.first == "big" && (s.rows.first?.bytes ?? 0) >= 400_000, "the biggest folder comes first")
        check(s.rows.first { $0.name == "Tool.app" }?.kind == .package, "an app counts as one item")
        check(!names.contains("link"), "a symbolic link is not followed")
        check(s.rows.first { $0.kind == .files }?.items == 1, "loose files are one row")
        // Root can read a folder with no permissions, so only check as a user.
        if getuid() != 0 { check(s.rows.first { $0.name == "locked" }?.unreadable == 1, "a folder that can't be read is marked") }
        var calls = 0
        let c = FolderSizer(root: path, devices: devices).run(list: DiskLister.list, cancelled: { calls += 1; return calls > 1 }, progress: { _ in })
        check(c.cancelled && !c.done, "a scan can be cancelled")
    }
}
