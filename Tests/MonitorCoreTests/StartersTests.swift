import XCTest
@testable import MonitorCore

// Who started what (rows 72): the memory of closed starters, background
// programs under the app that started them, and what a java or node runs.

final class StartersTests: XCTestCase {
    private func s(_ pid: Int32, _ ppid: Int32, _ start: UInt64, _ name: String, group: Int32 = 0) -> SeenProc {
        SeenProc(pid: pid, ppid: ppid, pgid: group, start: start, name: name)
    }
    private func told(_ st: Starters, _ x: SeenProc) -> ProcInfo {
        var v = [ProcInfo(pid: x.id.pid, ppid: x.ppid, name: x.name, start: x.id.start)]
        st.fill(&v)
        return v[0]
    }

    /// Claude runs a shell, the shell starts Gradle and closes.
    func testClosedStarterIsRemembered() {
        let claude = s(10, 1, 5, "Claude"), java = s(30, 20, 60, "java"), orphan = s(30, 1, 60, "java")
        var st = Starters()
        st.note(at: 65, [claude, s(20, 10, 50, "zsh"), java])
        XCTAssertEqual(st.startedBy(java.id), "zsh")
        for at in 70..<80 { st.note(at: UInt64(at), [claude, orphan]) }
        let p = told(st, orphan)
        XCTAssertEqual(p.starter, claude.id)
        XCTAssertEqual(p.closedStarter, "zsh")
        XCTAssertFalse(p.starterUnknown)
        XCTAssertEqual(st.startedBy(java.id), "zsh, now closed")
        XCTAssertEqual(st.count, 3)
        // Claude closes too: the shell is still known.
        st.note(at: 90, [orphan])
        XCTAssertNil(told(st, orphan).starter)
        XCTAssertEqual(told(st, orphan).closedStarter, "zsh")
        // Java ends: nothing is kept for it.
        st.note(at: 100, [s(99, 1, 95, "x")])
        XCTAssertEqual(st.count, 1)
    }

    /// The shell closed before java was ever seen: java still has its group.
    func testStarterFromTheProcessGroup() {
        let claude = s(10, 1, 5, "Claude"), java = s(30, 1, 60, "java", group: 20)
        var st = Starters()
        st.note(at: 55, [claude, s(20, 10, 50, "zsh", group: 20)])
        st.note(at: 70, [claude, java])
        XCTAssertEqual(told(st, java).starter, claude.id)
        XCTAssertEqual(told(st, java).closedStarter, "zsh")
    }

    func testUnknownAndReusedPids() {
        var st = Starters()
        let java = s(30, 1, 60, "java", group: 20)
        st.note(at: 70, [java, s(20, 1, 65, "later")])
        XCTAssertTrue(told(st, java).starterUnknown, "pid 20 is a later program")
        XCTAssertNil(st.startedBy(java.id))
        // One this memory doesn't know at all says nothing.
        XCTAssertFalse(told(st, s(77, 1, 1, "new")).starterUnknown)
        // Pid 40 closed long before the next program with that group began.
        var two = Starters()
        let kid = s(41, 40, 11, "kid"), next = s(50, 1, 500, "next", group: 40)
        two.note(at: 20, [s(40, 1, 10, "old"), kid])
        two.note(at: 30, [kid])
        two.note(at: 510, [kid, next])
        XCTAssertTrue(told(two, next).starterUnknown)
        XCTAssertEqual(told(two, kid).closedStarter, "old")
    }

    func testWindowsAreRememberedPerProcess() {
        let app = s(10, 1, 5, "app"), other = s(10, 1, 50, "other")
        var st = Starters()
        st.note(at: 6, [app])
        st.windows([10, 999])
        st.windows([])
        XCTAssertTrue(told(st, app).windowed)
        st.note(at: 60, [other])
        XCTAssertFalse(told(st, other).windowed)
        st.note(at: 70, []) // A failed reading loses nothing.
        XCTAssertEqual(st.count, 1)
    }

    func testLoopsEnd() {
        let v = [s(2, 3, 5, "a"), s(3, 2, 5, "b"), s(4, 4, 5, "c")]
        var st = Starters()
        st.note(at: 6, v)
        st.note(at: 7, [v[0]])
        XCTAssertNil(told(st, v[0]).starter)
        XCTAssertNil(told(st, v[2]).starter)
    }

    /// Days of short commands: memory stays with what runs.
    func testStaysSmall() {
        var st = Starters()
        let base = (1...300).map { s(Int32($0) * 4 + 4, 1, UInt64($0), "svc") }
        for i in 0..<500 {
            let at = UInt64(10_000 + i * 10)
            st.note(at: at + 5, base + [s(9000 + Int32(i % 50), 400, at, "short")])
        }
        XCTAssertLessThanOrEqual(st.count, 301)
    }

    func testWhatARuntimeRuns() {
        func of(_ name: String, _ args: String...) -> String? { ProgramName.of(name, arguments: [name] + args) }
        XCTAssertEqual(of("java", "--add-opens=java.base/java.lang=ALL-UNNAMED", "-Dkey=secret", "-cp", "/g/gradle.jar",
                          "org.gradle.launcher.daemon.bootstrap.GradleDaemon", "9.6.0"), "Gradle")
        XCTAssertEqual(of("java", "-jar", "/My Apps/server one.jar", "--token", "abc"), "server one")
        XCTAssertEqual(of("java", "com.acme.Main"), "Acme")
        XCTAssertEqual(of("java", "-m", "mod/org.x.Tool"), "Tool")
        XCTAssertEqual(of("node", "--max-old-space-size=4", "/x/server.mjs"), "server.mjs")
        XCTAssertEqual(of("Python", "-X", "utf8", "-m", "http.server", "80"), "http.server")
        XCTAssertNil(of("node", "-e", "steal('password')"))
        XCTAssertNil(of("python3.12", "-c", "print(1)"))
        XCTAssertNil(of("java"))
        XCTAssertNil(of("java", "-jar"))
        XCTAssertNil(of("java", "@args"))
        XCTAssertNil(of("java", "..."))
        XCTAssertNil(of("Safari", "x"))
        XCTAssertNil(ProgramName.of("java", arguments: []))
        XCTAssertEqual(of("node", String(repeating: "é", count: 500))?.count, 40)
    }

    func testArgumentsNeverReachTheEnvironment() {
        let raw: [UInt8] = [2, 0, 0, 0] + Array("/usr/bin/node".utf8) + [0, 0, 0] + Array("node".utf8) + [0] + Array("a b.js".utf8) + [0]
            + Array("SECRET=1".utf8) + [0]
        XCTAssertEqual(ProgramName.arguments(raw), ["node", "a b.js"])
        XCTAssertEqual(ProgramName.arguments([1, 0, 0]), [])
        XCTAssertEqual(ProgramName.arguments([255, 255, 255, 255, 65]), [])
        XCTAssertEqual(ProgramName.arguments([9, 0, 0, 0, 65, 0, 66]), ["B"])
    }
}

final class BackgroundProgramTests: XCTestCase {
    private func p(_ pid: Int32, _ ppid: Int32, _ name: String, _ path: String, mem: UInt64 = 100, window: Bool = false) -> ProcInfo {
        var p = ProcInfo(pid: pid, ppid: ppid, name: name, path: path, start: UInt64(pid) * 10, cpuSecs: 1, mem: mem)
        p.windowed = window
        return p
    }
    private func row(_ gs: [ProcGroup], _ pid: Int32) -> ProcGroup? { gs.first { $0.pids.contains(pid) } }

    /// Claude (with a window) runs a shell that starts node; another shell
    /// started Gradle and has closed.
    private func startedByClaude() -> [ProcInfo] {
        var java = p(130, 1, "java", "/opt/homebrew/opt/openjdk/bin/java", mem: 900)
        java.starter = ProcID(pid: 100, start: 1000)
        java.closedStarter = "zsh"
        java.runs = "Gradle"
        return [p(100, 1, "Claude", "/Applications/Claude.app/Contents/MacOS/Claude", mem: 500, window: true),
                p(110, 100, "zsh", "/bin/zsh"),
                p(120, 110, "node", "/opt/homebrew/bin/node", mem: 50),
                java]
    }

    func testBackgroundProgramsJoinTheirApp() {
        let gs = ProcessGroups.group(startedByClaude())
        XCTAssertEqual(gs.count, 1)
        XCTAssertEqual(gs[0].name, "Claude")
        XCTAssertEqual(gs[0].joined, [120, 130])
        XCTAssertNil(gs[0].start)
    }

    func testProgramsWithAWindowKeepTheirRow() {
        let py = "/opt/homebrew/Frameworks/Python.framework/Versions/3/Resources/Python.app/Contents/MacOS/Python"
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        let gs = ProcessGroups.group(startedByClaude() + [
            // The Android emulator, and a helper it started.
            p(200, 110, "qemu-system-aarch64", "/Users/a/Library/Android/sdk/emulator/qemu/qemu-system-aarch64", mem: 2000, window: true),
            p(201, 200, "netsimd", "/Users/a/Library/Android/sdk/emulator/netsimd"),
            // A browser run by a script: its own row, helpers and all.
            p(210, 110, "Google Chrome", chrome, window: true),
            p(211, 210, "Google Chrome", chrome),
            // Homebrew's python is an .app without a window: Claude's.
            p(220, 110, "Python", py),
        ])
        XCTAssertEqual(row(gs, 200)?.pids.sorted(), [200, 201])
        XCTAssertEqual(row(gs, 200)?.start, .by("Claude"))
        XCTAssertEqual(row(gs, 200)?.start?.text, "started by Claude")
        XCTAssertEqual(row(gs, 210)?.count, 2)
        XCTAssertEqual(row(gs, 210)?.start, .by("Claude"))
        XCTAssertEqual(row(gs, 220)?.name, "Claude")
    }

    /// The part of an app that opens its window has none itself.
    func testAnAppIsNotSplitFromItsLauncher() {
        let app = "/Applications/Tool.app/Contents/MacOS/"
        let gs = ProcessGroups.group(startedByClaude() + [
            p(300, 110, "launcher", app + "launcher"), p(301, 300, "Tool", app + "Tool", window: true), p(302, 300, "helper", app + "helper"),
        ])
        XCTAssertEqual(row(gs, 301)?.pids.sorted(), [300, 301, 302])
    }

    func testUnknownStarterIsSaidNotGuessed() {
        var java = p(400, 1, "java", "/opt/homebrew/opt/openjdk/bin/java")
        java.runs = "Gradle"
        java.starterUnknown = true
        var g = ProcessGroups.group([java])[0]
        XCTAssertEqual(g.name, "java (Gradle)")
        XCTAssertEqual(g.start, .unknown)
        java.starterUnknown = false
        java.closedStarter = "zsh"
        g = ProcessGroups.group([java])[0]
        XCTAssertEqual(g.start?.text, "started by zsh, now closed")
        java.closedStarter = "java" // It started itself again.
        XCTAssertNil(ProcessGroups.group([java])[0].start)
        // An app that macOS opened says nothing.
        var app = p(410, 1, "Notes", "/System/Applications/Notes.app/Contents/MacOS/Notes")
        app.starterUnknown = true
        XCTAssertNil(ProcessGroups.group([app])[0].start)
        // Two that came from different places: the row says neither.
        java.closedStarter = "zsh"
        var other = p(420, 1, "java", "/opt/x/java")
        other.starterUnknown = true
        g = ProcessGroups.group([java, other])[0]
        XCTAssertEqual(g.name, "java")
        XCTAssertNil(g.start)
    }

    func testLoopsEnd() {
        var a = p(500, 501, "A", "/Applications/A.app/Contents/MacOS/A"), b = p(501, 500, "B", "/Applications/B.app/Contents/MacOS/B")
        a.starter = ProcID(pid: 501, start: 5010)
        b.starter = ProcID(pid: 500, start: 5000)
        XCTAssertEqual(ProcessGroups.group([a, b]).reduce(0) { $0 + $1.count }, 2)
    }

    func testWarningNamesWhatGoesWithTheApp() throws {
        let procs = startedByClaude() + [p(121, 110, "node", "/opt/homebrew/bin/node")]
        let g = ProcessGroups.group(procs)[0]
        let win = [WindowInfo(pid: 100, title: "Chat", owner: "Claude")]
        let kill = try KillPlanner.plan(.kill, group: g, procs: procs, selfPID: 999).get()
        XCTAssertEqual(kill.targets.count, 5)
        XCTAssertTrue(KillPlanner.warning(kill, windows: win).body.hasSuffix("This also ends the programs it started:\njava (Gradle)\nnode, 2 processes"))
        // End task asks the app and what goes on without its starter.
        let end = try KillPlanner.plan(.endTask, group: g, procs: procs, selfPID: 999).get()
        XCTAssertEqual(Set(end.targets.map(\.pid)), [100, 130])
        XCTAssertEqual(end.background, ["java (Gradle)"])
        // One process picked on its own has nothing more to warn about.
        let one = try KillPlanner.plan(.kill, pids: [130], procs: procs, selfPID: 999).get()
        XCTAssertFalse(KillPlanner.warning(one, windows: []).body.contains("also ends"))
    }
}
