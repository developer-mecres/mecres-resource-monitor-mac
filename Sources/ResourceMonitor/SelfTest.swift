// `ResourceMonitor --self-test`: runs the parts that talk to macOS (libproc,
// signals, readdir, IOKit) without the windows, so CI checks them on a real
// macOS machine. It also lays out the Activity screen off screen.
// Prints counts and yes/no only: no process, window or
// folder names. It starts and ends only its own /bin/sleep processes and
// writes only inside a new temporary folder, which it deletes (and pictures
// of that made-up Activity screen, when CI names a folder for them).

import AppKit
import Darwin
import MonitorCore
import os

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

        starterTest()

        // The same process, as the Activity graphs read it.
        let io = IoReader().read(ProcReader.pids()).first { $0.pid == me }
        let cpuNow = ProcReader.read(paths: false).procs.first { $0.pid == me }?.cpuSecs ?? -10
        check((io?.memory ?? 0) > 0 && abs((io?.cpuSecs ?? -20) - cpuNow) < 1, "own process has the same CPU time for the graphs")
        check(Sampler.hasDisk("/"), "the startup volume is on a disk")
        driveTest()
        activityTest()
        windowTest()

        // Ending processes: our own children only.
        killTest()

        // Folder sizes in a temporary folder.
        folderTest()
        settingsTest()

        // No network: sends fail fast and are kept; network numbers stay sane.
        offlineTest()

        // GPU and temperature: may well be missing on a virtual machine.
        let gpu = GPUReader().read()
        check(gpu.map { $0 >= 0 && $0 <= 100 } ?? true, "GPU reading: \(gpu == nil ? "none on this Mac" : "yes")")
        let temp = TempReader().read()
        check(temp.map(Thermal.plausible) ?? true, "temperature reading: \(temp == nil ? "none on this Mac" : "yes")")

        print(failures == 0 ? "All self-tests passed." : "\(failures) self-tests failed.")
        return failures == 0 ? 0 : 1
    }

    /// The Activity screen with made-up apps, at the smallest and the usual
    /// size, never shown. With MRM_SHOT_DIR set (CI) it saves a picture of
    /// each tab there.
    private static func activityTest() {
        _ = NSApplication.shared
        let gb = UInt64(1) << 30, now = UInt64(Date().timeIntervalSince1970)
        var h = UsageHistory()
        var free = 14 * gb, swap = gb, used = 16 * gb
        var procs = ["java", "ollama", "Installer"].enumerated().map {
            UsageReading(pid: Int32($0.offset + 1), start: 1, name: $0.element, mem: gb / 10)
        }
        for m in 0...60 as ClosedRange<UInt64> {
            procs[0].cpuSecs += (4...8).contains(m) ? 360 : 60
            procs[1].cpuSecs += (9...32).contains(m) ? 240 : 0
            if m == 9 { procs[1].mem = 9 * gb; used += 7 * gb; swap += 10 * gb; free -= 10 * gb }
            if m == 57 { procs[2].written += gb; free -= gb }
            let down = Double(gb) / ((12...20).contains(m) ? 4 : 256)
            h.net(down: down / 60, up: down / 600)
            h.netApps(["Installer": down * 0.9])
            _ = h.record(at: now - 3600 + m * 60, memUsed: used, cores: 8, drives: [DriveNow(id: "/", free: free, swap: swap)], procs: procs)
        }
        func entry(_ id: UInt64, _ kind: AlertKind, _ ago: UInt64, _ title: String, _ details: [Detail]) -> Entry {
            Entry(id: id, kind: kind, at: now - ago * 60, title: title, details: details)
        }
        let entries = [
            entry(4, .storageSpike, 3, "Macintosh HD grew by 1.0 GB in 5 minutes", [Detail("Likely written by", "Installer")]),
            entry(3, .memorySpike, 51, "Free RAM fell by 7.0 GB in 1 minute", [Detail("Grew most", "ollama, +8.9 GB")]),
            entry(2, .storageSpike, 51, "macOS swap files grew by 10.0 GB in 5 minutes",
                  [Detail("Because of", "Likely ollama: its memory use grew by 8.9 GB")]),
            entry(1, .cpu, 54, "CPU above 90% for 1 minute", [Detail("Used most", "java, 75%"), Detail("Now", "96%")]),
        ]
        var colors = LayerColors()
        let pane = ActivityPane()
        pane.graph = { m, r, _ in
            var c = UsageChart.make(h, colors: &colors, m, r, drive: "/", label: "Macintosh HD", now: now)
            c?.mark(ActivityLog.filter(entries, m.filter))
            return ActivityGraph(chart: c, memTotal: 32 * gb, cpuLimit: 90)
        }
        let shots = ProcessInfo.processInfo.environment["MRM_SHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let shots { try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }
        // What the pane gets in the smallest window and in the usual one.
        for (name, size) in [("smallest", NSSize(width: 564, height: 480)), ("usual", NSSize(width: 884, height: 620))] {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .aqua)
            w.backgroundColor = .white
            pane.view.frame = NSRect(origin: .zero, size: size)
            pane.view.autoresizingMask = [.width, .height]
            w.contentView?.addSubview(pane.view)
            for id in [UInt64(2), 3, 1, 0] {
                // The last one: Network, which has no alerts.
                pane.show(entries, select: id)
                if id == 0 { pane.open(.network) }
                let problem = pane.layoutProblem
                check(problem == nil, "Activity, \(pane.tab.label) tab, \(name) size: \(problem ?? "everything fits")")
                guard let shots, let rep = pane.view.bitmapImageRepForCachingDisplay(in: pane.view.bounds) else { continue }
                pane.view.cacheDisplay(in: pane.view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: shots.appendingPathComponent("\(name)-\(pane.tab.label).png"))
            }
            pane.view.removeFromSuperview()
        }
    }

    /// The quick readings between two full lists give the same volumes.
    private static func driveTest() {
        let s = Sampler()
        let first = s.sample().volumes
        let t = Date()
        let later = (0..<10).map { _ in s.sample().volumes }
        let took = Date().timeIntervalSince(t) / 10
        check(first.contains { $0.id == "/" } && later.allSatisfy { $0.map(\.id) == first.map(\.id) && $0.map(\.label) == first.map(\.label) },
              "every reading has the same \(first.count) volumes (\(String(format: "%.1f", took * 1000)) ms each)")
        check(later.allSatisfy { $0.allSatisfy { $0.total > 0 && $0.free <= $0.total } }, "free space is never more than the volume")
        check(took < 0.5, "a reading is quick")
    }

    /// The main window lets go of all its memory once it is closed for good.
    private static func windowTest() {
        let host = AppDelegate()
        weak var left: MainWindow?
        autoreleasepool {
            let w = MainWindow(host: host)
            var told = false
            w.closed = { told = true }
            left = w
            for p in [Page.memory, .cpu, .activity] { w.show(p) }
            w.windowWillClose(Notification(name: NSWindow.willCloseNotification)) // As macOS calls it.
            check(told, "closing the main window is noticed")
        }
        let end = Date().addingTimeInterval(5)
        while left != nil, Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        check(left == nil, "a closed main window gives its memory back")
    }

    private static func spawn(_ args: [String]) -> Process? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = args
        do { try p.run() } catch { return nil }
        return p
    }

    /// A shell starts a program in the background and ends: the program is
    /// still known as ours.
    private static func starterTest() {
        let me = getpid()
        check(ProcReader.arguments(me).first?.hasSuffix(Bundle.main.executableURL?.lastPathComponent ?? "?") == true, "own arguments read")
        check(ProcReader.windowed().contains(me), "this app always has a row of its own")
        guard let sh = spawn(["-c", "/bin/sleep 31 & /bin/sleep 1"]) else { return check(false, "start a test shell") }
        _ = eventually(1) { ProcReader.read(paths: false).procs.contains { $0.ppid == sh.processIdentifier } }
        ProcReader.noteStarters(windows: false)
        sh.waitUntilExit()
        let t = Date()
        let left = ProcReader.read(paths: true).procs.filter { $0.name == "sleep" && ProcReader.arguments($0.pid).last == "31" }
        let took = Date().timeIntervalSince(t)
        check(left.count == 1 && left[0].ppid == 1, "the shell's program goes on without it")
        check(left.first?.starter?.pid == me && left.first?.closedStarter != nil, "its starter is remembered after it closed")
        check(took < 3, "a full reading takes \(Int(took * 1000)) ms")
        let n = Date()
        for _ in 0..<20 { ProcReader.noteStarters(windows: false) }
        check(Date().timeIntervalSince(n) < 0.5, "noting starters takes \(String(format: "%.1f", Date().timeIntervalSince(n) * 50)) ms")
        for p in left { kill(p.pid, SIGKILL) }
        lostTest()
        costTest()
    }

    /// A program whose starter was never seen joins the app whose other
    /// program has the same settings.
    private static func lostTest() {
        let own = "MRM_A=one MRM_B=two MRM_C=three MRM_D=four"
        // Both by a shell, so only the second one's starter is gone.
        guard let beside = spawn(["-c", "exec /usr/bin/env -i \(own) '\(CommandLine.arguments[0])' --self-test-wait"]),
              let sh = spawn(["-c", "/usr/bin/env -i \(own) '\(CommandLine.arguments[0])' --self-test-wait &"]) else {
            return check(false, "start the test programs")
        }
        sh.waitUntilExit()
        func waiting() -> [pid_t] { ProcReader.pids().filter { ProcReader.arguments($0).last == "--self-test-wait" } }
        _ = eventually(3) { waiting().count == 2 }
        let mine = waiting()
        defer { for p in mine { kill(p, SIGKILL) } }
        guard let l = mine.first(where: { $0 != beside.processIdentifier }), let start = ProcReader.bsd(l)?.start else {
            return check(false, "the test programs run")
        }
        let lost = ProcID(pid: l, start: start)
        let finder = SettingsOf()
        check(finder.read(lost)?.count ?? 0 >= 4, "another program's settings are read")
        check(finder.read(ProcID(pid: l, start: start &+ 1)) == nil, "a reused pid is not read")
        // Only these three, so nothing else on this Mac matters.
        var st = Starters()
        let all = [getpid(), beside.processIdentifier, l].compactMap { pid in
            ProcReader.bsd(pid).map { SeenProc(pid: pid, ppid: $0.ppid, start: $0.start, name: "x") }
        }
        st.note(at: .max, all)
        finder.find(&st)
        check(st.trees().count == 1 && st.startedBy(lost) != nil, "a program whose starter was never seen joins its app")
    }

    /// What each part of a reading costs here, in the log for REVIEW.md, and
    /// that one reading stays cheap.
    private static func costTest() {
        func ms(_ name: String, _ rounds: Int = 20, _ work: () -> Void) -> Double {
            let t = ProcessInfo.processInfo.systemUptime
            for _ in 0..<rounds { work() }
            let each = (ProcessInfo.processInfo.systemUptime - t) * 1000 / Double(rounds)
            print("cost: \(name) \(String(format: "%.3f", each)) ms")
            return each
        }
        let io = IoReader(), sampler = Sampler()
        let pids = ProcReader.pids()
        check(io.read(pids).contains { $0.pid == getpid() }, "this app is among the processes read")
        check(io.read([]).isEmpty, "no process list, no processes")
        _ = ms("process list (\(pids.count))") { _ = ProcReader.pids() }
        _ = ms("who started what") { ProcReader.noteStarters(windows: false, pids) }
        _ = ms("disk writes per process") { _ = io.read(pids) }
        _ = ms("space with purgeable") { _ = Sampler.space("/") }
        check(Sampler.plainFree("/") ?? 0 > 0, "the plain free space is read")
        _ = ms("space without purgeable") { _ = Sampler.plainFree("/") }
        _ = sampler.sample() // Lists the volumes.
        let whole = ms("whole reading") {
            _ = sampler.sample()
            let now = ProcReader.pids()
            ProcReader.noteStarters(windows: false, now)
            _ = io.read(now)
        }
        check(whole < 100, "one reading is cheap")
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
        let s = FolderSizer(root: path, devices: devices).run(list: { try DiskLister.list($0, $1) }, cancelled: { false }, progress: { _ in })
        let names = s.rows.map(\.name)
        check(s.done && !s.rootError, "folder sizes finish")
        check(names.first == "big" && (s.rows.first?.bytes ?? 0) >= 400_000, "the biggest folder comes first")
        check(s.rows.first { $0.name == "Tool.app" }?.kind == .package, "an app counts as one item")
        check(!names.contains("link"), "a symbolic link is not followed")
        check(s.rows.first { $0.kind == .files }?.items == 1, "loose files are one row")
        // Root can read a folder with no permissions, so only check as a user.
        if getuid() != 0 { check(s.rows.first { $0.name == "locked" }?.unreadable == 1, "a folder that can't be read is marked") }
        var calls = 0
        let c = FolderSizer(root: path, devices: devices).run(list: { try DiskLister.list($0, $1) }, cancelled: { calls += 1; return calls > 1 }, progress: { _ in })
        check(c.cancelled && !c.done, "a scan can be cancelled")
    }

    /// A damaged settings file: the last good copy is used, and without one
    /// nothing is shared.
    private static func settingsTest() {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("mrm-selftest-settings-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json"), copy = dir.appendingPathComponent("settings.json.bak")
        var good = Settings()
        good.memLimit = 77
        func damage() -> Bool { (try? Data("{\"mem_limit\": 7".utf8).write(to: file)) != nil }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try good.toJSON().write(to: copy)
        } catch { return check(false, "make the settings test folder") }
        check(Store.loadSettings(file, copy: copy) == Settings(), "no settings file is a first start")
        check(damage() && Store.loadSettings(file, copy: copy) == good, "damaged settings: the last good ones are used")
        check(!fm.fileExists(atPath: file.path) && fm.fileExists(atPath: dir.appendingPathComponent("settings.bad.json").path),
              "the damaged file is put aside")
        try? Data("junk".utf8).write(to: copy)
        check(damage() && !Store.loadSettings(file, copy: copy).shareData, "with no good copy, nothing is shared")
        try? good.toJSON().write(to: file)
        check(Store.loadSettings(file, copy: copy) == good, "good settings are read")
    }

    /// Posts to a port nothing listens on and to a name that doesn't exist,
    /// so it needs no internet and sends nothing anywhere.
    private static func postStatus(_ url: String, _ session: URLSession) -> (Int?, Double) {
        let box = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let start = Date()
        Net.post(session, url, body: Data("{}".utf8), contentType: "application/json") { code in box.withLock { $0 = code } }
        _ = eventually(25) { box.withLock { $0 } != nil }
        return (box.withLock { $0 }, Date().timeIntervalSince(start))
    }

    private static func offlineTest() {
        let session = Net.session()
        check(session.configuration.timeoutIntervalForRequest == 15 && session.configuration.timeoutIntervalForResource == 15
              && !session.configuration.waitsForConnectivity && session.configuration.httpCookieStorage == nil
              && session.configuration.urlCache == nil, "the send session is ephemeral, bounded, and doesn't wait for a network")
        let (refused, t1) = postStatus("https://127.0.0.1:9/batch/", session)
        check(refused == 0 && t1 < 16, "a refused connection is a failed send (\(String(format: "%.1f", t1)) s)")
        let (dns, t2) = postStatus("https://mrm-self-test.invalid/batch/", session)
        check(dns == 0 && t2 < 16, "a name that doesn't resolve is a failed send (\(String(format: "%.1f", t2)) s)")
        let (plain, _) = postStatus("http://127.0.0.1:9/batch/", session)
        check(plain == -1, "a non-https address is never sent")

        // Network counters: read twice, sane rates.
        let a = Sampler.interfaceCounters()
        usleep(200_000)
        let b = Sampler.interfaceCounters()
        check(a != nil && b != nil, "interface counters read (\(b?.count ?? 0) counted)")
        check((b ?? [:]).keys.allSatisfy(NetCounters.counts), "loopback, tunnels and AirDrop are left out")
        let r = NetCounters.rates(prev: a ?? [:], now: b ?? [:], secs: 0.2)
        check(r.down >= 0 && r.up >= 0 && r.down.isFinite && r.up.isFinite, "network rates are finite and not negative")

        // Who uses the network, from nettop.
        let text = NetReader.run()
        let samples = text.flatMap(NetProcs.parse)
        check(samples != nil, "nettop is read (\(samples?.count ?? 0) processes, \(samples?.reduce(0) { $0 + $1.remotes.count } ?? 0) connections)")
        if samples == nil { print((text ?? "no output").prefix(300)) }

        outboxTest()
        telemetryOfflineTest()
        telemetrySendTest()
        telemetryLiveTest()
        guardTest()
    }

    /// Messages that can't be sent wait on disk, survive a restart, and go
    /// once there is an answer. The server is a stand-in: nothing leaves the Mac.
    private static func outboxTest() {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("mrm-selftest-outbox-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("outbox", isDirectory: true)
        func files() -> [String] { (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] }
        func mode(_ u: URL) -> Int { ((try? fm.attributesOfItem(atPath: u.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
        var status = 0
        var asked: [String] = []
        func outbox() -> Outbox {
            Outbox(folder: folder) { item, done in
                asked.append(item.id)
                done(status, Data())
            }
        }
        func outcome(_ box: Outbox, _ item: OutboxItem) -> String {
            let got = OSAllocatedUnfairLock(initialState: "none")
            box.submit(item) { o in
                let name: String
                switch o {
                case .sent: name = "sent"
                case .refused: name = "refused"
                case .kept: name = "kept"
                case .failed: name = "failed"
                }
                got.withLock { $0 = name }
            }
            return got.withLock { $0 }
        }

        let first = outbox()
        let item = Outbox.item(.support, "{\"message\":\"self-test\",\"email\":\"a@b.co\"}")
        check(outcome(first, item) == "kept" && files() == [item.fileName] && first.waitingSupport == 1, "offline, a message is kept")
        check(mode(folder) == 0o700 && mode(folder.appendingPathComponent(item.fileName)) == 0o600, "only this user can read it")
        try? Data("junk".utf8).write(to: folder.appendingPathComponent("junk.json"))
        let second = outbox()
        second.start()
        check(second.count == 1 && files() == [item.fileName] && second.waitingSupport == 1, "it is there after a restart, and a damaged file is deleted")
        check(second.draft() == nil, "it doesn't fill in the form while it is still sent by itself")
        status = 200
        check(outcome(second, Outbox.item(.feedback, "{}")) == "sent" && files() == [item.fileName], "a message that is sent isn't kept")
        status = 400
        check(outcome(second, Outbox.item(.feedback, "{}")) == "refused" && files() == [item.fileName], "nor is one that is refused")
        second.clearSupport()
        check(second.count == 0 && files().isEmpty, "clearing support data deletes what waits")
        status = 0
        let full = outbox()
        for _ in 0..<OutboxRules.maxItems { _ = outcome(full, Outbox.item(.rating, "{}")) }
        check(outcome(full, Outbox.item(.rating, "{}")) == "failed" && files().count == OutboxRules.maxItems, "the outbox can't grow without end")
        check(asked.count == OutboxRules.maxItems + 4, "each message is tried once at first")

        // A support request that is too old to send again keeps its text.
        full.clearAllForTest()
        let old = OutboxItem(id: Outbox.item(.support, "{}").id, kind: .support, at: TelemetrySender.now() - OutboxRules.supportRetrySecs, body: item.body)
        let before = asked.count
        full.keep(old)
        let aged = outbox()
        var told = 0
        aged.answered = { _, _ in told += 1 }
        aged.start()
        let agedEnd = Date().addingTimeInterval(20)
        while told == 0, Date() < agedEnd { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
        check(told == 1 && asked.count == before && aged.draft()?.request.message == "self-test" && aged.waitingSupport == 0,
              "an old support request isn't sent again, but its text is kept for the form")
        aged.forget(old.id)
        check(files().isEmpty, "and deleted once the form has sent it")
        for _ in 0..<2 { _ = outcome(full, Outbox.item(.rating, "{}")) }

        // By itself, some seconds later: the timer, the answer, the file.
        let third = outbox()
        third.start()
        status = 200
        var answers = 0
        third.answered = { _, _ in answers += 1 }
        let end = Date().addingTimeInterval(20)
        while answers == 0, Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
        check(answers == 1 && files().count == 1, "what waited is sent by itself after a restart")
    }

    /// The real sender with keys that point at a closed local port: crash
    /// files and events are kept for retry, bad files are deleted, quitting
    /// isn't held up, and turning sharing off clears everything.
    private static func telemetryOfflineTest() {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("mrm-selftest-net-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        guard let crashes = CrashCapture.crashDir(dir) else { return check(false, "crash folder path") }
        do {
            try fm.createDirectory(at: crashes, withIntermediateDirectories: true)
            let report = CrashReport(kind: "signal", message: "self-test", code: 11, frames: ["0x10"],
                                     release: "2026.12.21", osVersion: "14.0", at: Int64(Date().timeIntervalSince1970))
            try JSONEncoder().encode(report).write(to: crashes.appendingPathComponent("good.json"))
            try Data("not a crash report".utf8).write(to: crashes.appendingPathComponent("junk.json"))
            try Data(count: CrashReport.maxFileBytes + 1).write(to: crashes.appendingPathComponent("big.json"))
            try Data("x".utf8).write(to: crashes.appendingPathComponent("half.tmp"))
        } catch {
            return check(false, "make the crash test folder")
        }
        let keys = TelemetryKeys(sentryDSN: "https://abc123@127.0.0.1:9/1", postHogKey: "phc_selftest123", postHogHost: "https://127.0.0.1:9")
        check(keys.sentry != nil && keys.posthog != nil, "test keys parse")
        let t = TelemetrySender(dataDir: dir, keys: keys, app: TelemetrySender.appInfo())
        t.setEnabled(true)
        let passed = eventually(25) { let s = t.state(); return s.crashFailures >= 1 && s.crashPending == 0 }
        func exists(_ n: String) -> Bool { fm.fileExists(atPath: crashes.appendingPathComponent(n).path) }
        check(passed && exists("good.json"), "offline, a crash report is kept for the next try")
        check(!exists("junk.json") && !exists("big.json") && !exists("half.tmp"), "unreadable, oversized and half-written crash files are deleted")

        for _ in 0..<3 { t.track("app_opened", ["mode": .text("widget")]) }
        t.sendNowForTest()
        let failed = eventually(25) { t.state().failures >= 1 }
        check(failed && t.state().queued == 3, "offline, usage events are kept for the next try")
        t.log("error", "self-test line")
        let start = Date()
        t.flush(timeout: 2)
        let took = Date().timeIntervalSince(start)
        check(took < 0.5, "quitting while offline doesn't wait (\(String(format: "%.2f", took)) s)")
        let saved = dir.appendingPathComponent("unsent.json")
        let kept = (try? Data(contentsOf: saved)).map { Unsent.decode($0, now: TelemetrySender.now()) }
        check(kept?.events.count == 3 && kept?.logs.count == 1, "events and log lines that couldn't be sent are kept when the app quits")
        let next = TelemetrySender(dataDir: dir, keys: keys, app: TelemetrySender.appInfo(origin: .test))
        next.setEnabled(true)
        check(next.state().queued == 3 && !fm.fileExists(atPath: saved.path), "the next start takes them over")
        next.retire()
        t.flush(timeout: 1) // Written again, for the check below.

        t.setEnabled(false)
        let cleared = eventually(5) {
            ((try? fm.contentsOfDirectory(atPath: crashes.path)) ?? ["x"]).isEmpty
                && !fm.fileExists(atPath: dir.appendingPathComponent("telemetry_id").path) && !fm.fileExists(atPath: saved.path)
        }
        check(cleared && t.state().queued == 0, "turning sharing off deletes waiting reports, events and the install id")
    }

    /// What a stand-in server was sent.
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(url: String, body: String, status: Int)] = []
        func add(_ u: String, _ b: Data, _ s: Int) { lock.lock(); list.append((u, String(decoding: b, as: UTF8.self), s)); lock.unlock() }
        var all: [(url: String, body: String, status: Int)] { lock.lock(); defer { lock.unlock() }; return list }
    }

    /// A folder with one waiting hang report.
    private static func crashFolder() -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mrm-selftest-send-\(UUID().uuidString)", isDirectory: true)
        guard let crashes = CrashCapture.crashDir(dir) else { return nil }
        let r = CrashReport(kind: "hang", message: "The window stopped responding", release: "2026.12.24", osVersion: "14.0",
                            at: Int64(Date().timeIntervalSince1970))
        do {
            try FileManager.default.createDirectory(at: crashes, withIntermediateDirectories: true)
            try r.toJSON().write(to: crashes.appendingPathComponent("one.json"))
        } catch { return nil }
        return dir
    }

    /// The whole sender with a server of our own: what is sent, where to, and
    /// that nothing is sent when sharing is off or another sender took over.
    private static func telemetrySendTest() {
        guard let dir = crashFolder() else { return check(false, "make the sending test folder") }
        defer { try? FileManager.default.removeItem(at: dir) }
        let keys = TelemetryKeys(sentryDSN: "https://abc123@o1.ingest.sentry.io/42", postHogKey: "phc_selftest123", postHogHost: nil)
        let sent = Sent()
        let post: TelemetrySender.Post = { url, body, _, _, done in
            sent.add(url, body, 200)
            done(200)
        }
        func sender() -> TelemetrySender { TelemetrySender(dataDir: dir, keys: keys, app: TelemetrySender.appInfo(origin: .test), post: post) }

        let off = sender()
        off.track("app_opened")
        off.log("warn", "never sent")
        off.flush(timeout: 1)
        let old = sender()
        old.retire()
        old.setEnabled(true)
        old.track("app_opened")
        old.flush(timeout: 1)
        _ = (off.state(), old.state())
        check(sent.all.isEmpty, "nothing is sent while sharing is off, or by a sender that was replaced")

        let t = sender()
        t.setEnabled(true)
        t.track("app_opened", ["mode": .text("widget")])
        t.log("warn", "The usage history can't be saved")
        t.flush(timeout: 2)
        let all = sent.all
        check(all.count == 3 && all.allSatisfy { $0.body.contains("\"test\"") && !$0.body.contains("production") },
              "an event, a log line and a hang report are sent, marked as a test (\(all.count))")
        check(all.contains { $0.url.hasSuffix("/batch/") && $0.body.contains("app_opened") }, "the event goes to PostHog")
        check(all.filter { $0.url.hasPrefix("https://o1.ingest.sentry.io/api/42/") }.count == 2, "the log line and the report go to Sentry")
        t.setEnabled(false)
    }

    /// The same with the real servers, when CI asks for it and the build has
    /// the keys. Marked "test", so it stays off the dashboards. No answer
    /// (offline) isn't a failure; a refusal is.
    private static func telemetryLiveTest() {
        guard ProcessInfo.processInfo.environment["MRM_LIVE_TEST"] == "1" else { return }
        let keys = TelemetrySender.fromBundle(dataDir: nil).keys
        guard keys.sentry != nil, keys.posthog != nil else { return print("skip  live sending: this build has no keys") }
        guard let dir = crashFolder() else { return check(false, "make the live test folder") }
        defer { try? FileManager.default.removeItem(at: dir) }
        let sent = Sent()
        let session = Net.session()
        let t = TelemetrySender(dataDir: dir, keys: keys, app: TelemetrySender.appInfo(origin: .test), post: { url, body, type, headers, done in
            Net.post(session, url, body: body, contentType: type, headers: headers) { status in
                sent.add(url, Data(), status)
                done(status)
            }
        })
        t.setEnabled(true)
        t.track("app_opened", ["mode": .text("widget")])
        t.log("info", "self-test")
        t.flush(timeout: 15)
        _ = eventually(16) { sent.all.count == 3 }
        let codes = sent.all.map(\.status)
        check(codes.count == 3 && codes.allSatisfy { $0 == 200 || $0 == 0 || $0 >= 500 }, "Sentry and PostHog accept what is sent \(codes)")
    }

    /// A module that really hangs is replaced, and the main thread's sign of
    /// life comes only while it runs.
    private static func guardTest() {
        let hold = DispatchSemaphore(value: 0), back = DispatchSemaphore(value: 0)
        let w = Worker("self-test", limit: 5)
        var again = 0
        w.replace = { again += 1 }
        let stuck = w.renew()
        stuck.begin()
        let late = Sent()
        DispatchQueue.global().async {
            hold.wait()
            if !stuck.retired { late.add("", Data(), 0) }
            stuck.rest()
            back.signal()
        }
        for _ in 0..<20 { w.check(passed: 1) }
        check(again == 1 && stuck.retired && !w.pulse.retired, "a stuck module is given up and started again once")
        hold.signal()
        let came = back.wait(timeout: .now() + 5) == .success
        check(came && late.all.isEmpty, "the old one changes nothing when it comes back")

        let ping = MainPing()
        _ = ping.answered()
        usleep(50_000)
        check(!ping.answered(), "a main thread that is held gives no sign of life")
        let end = Date().addingTimeInterval(2)
        var alive = false
        while !alive, Date() < end {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            alive = ping.answered()
        }
        check(alive, "one that runs does")
        check(!Away.now && Away.during({ Away.now }) && !Away.now, "waiting for the user is noted")

        let f = FolderWatcher { _ in }
        f.watch([NSTemporaryDirectory()])
        let start = Date()
        f.retire()
        f.stop()
        check(Date().timeIntervalSince(start) < 1.5, "a replaced folder watcher stops")
    }
}
