import XCTest
@testable import MonitorCore

// Programs whose starter was never seen, found by the settings they got
// (row 78).

final class InheritedTests: XCTestCase {
    private let prints = Fingerprints()

    /// What macOS gives for KERN_PROCARGS2.
    private func block(_ settings: [String], args: [String] = ["java", "", "-x"]) -> [UInt8] {
        let n = UInt32(args.count)
        var b: [UInt8] = (0..<4).map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) }
        b += Array("/bin/java".utf8) + [0, 0, 0, 0]
        for a in args + settings { b += Array(a.utf8) + [0] }
        return b + [0] + Array("ptr_munge=1".utf8) + [0]
    }
    private func of(_ parts: [String]...) -> SettingPrints {
        let b = block(parts.flatMap { $0 })
        return prints.of(b, count: b.count) ?? SettingPrints()
    }
    private func app(_ name: String, _ n: Int) -> [String] { (0..<n).map { "\(name)_\($0)=value \($0)" } }
    private func tree(_ root: SettingPrints, _ kids: SettingPrints...) -> AppTree { AppTree(root: root, all: [root] + kids) }

    func testWhatEveryoneHasDoesntCount() {
        XCTAssertEqual(of(["PATH=/bin", "home=/x", "SHLVL=2", "nothing", "=x"]).count, 0)
        XCTAssertEqual(of(["A=1", "a=1", "B=", "C=x=y"]).count, 3)
        XCTAssertEqual(of(["A=1"]).alike(of(["A=2"])), 0)
        // Another run of the app makes other fingerprints.
        let b = block(["A=1"])
        XCTAssertNotEqual(prints.of(b, count: b.count), Fingerprints().of(b, count: b.count))
    }

    /// Cut anywhere, or nonsense: never a crash.
    func testDamagedBlocks() {
        let b = block(["A=1", "B=2"])
        for n in 0...b.count { _ = prints.of(b, count: n) }
        _ = prints.of(b, count: b.count + 100)
        XCTAssertNil(prints.of([], count: 5))
        XCTAssertNil(prints.of([255, 255, 255, 255, 47, 0, 65], count: 7))
        XCTAssertNil(prints.of(block([]), count: block([]).count), "macOS left them out")
    }

    func testTheAppItCameFromIsFound() {
        let none = SettingPrints(), claude = app("CLAUDE", 30), tab = app("TAB", 4)
        let node = of(claude, app("NODE", 2)), editor = of(app("EDIT", 8))
        let lost = of(claude, tab, app("GRADLE", 5))
        // A phone tool that also lost its starter only got the settings.
        let adb = of(claude, tab)
        let trees = [tree(none, editor), tree(adb), tree(none, node)]
        XCTAssertEqual(Inherited.source(of: lost, among: trees), 2)
        XCTAssertNil(Inherited.source(of: lost, among: Array(trees[..<2])))
        XCTAssertNil(Inherited.source(of: lost, among: []))
    }

    func testNeverAGuess() {
        let none = SettingPrints(), shell = app("TOOL", 5)
        // What they share is a small part of Claude's, or of the lost one's.
        XCTAssertNil(Inherited.source(of: of(shell), among: [tree(none, of(app("CLAUDE", 30), shell))]))
        XCTAssertNil(Inherited.source(of: of(shell, app("X", 9)), among: [tree(none, of(shell))]))
        // Two apps fit alike.
        XCTAssertNil(Inherited.source(of: of(shell), among: [tree(none, of(shell)), tree(none, of(shell))]))
        // Nothing of its own, or two alike by chance.
        XCTAssertNil(Inherited.source(of: none, among: [tree(none, none)]))
        XCTAssertNil(Inherited.source(of: of(app("T", 2)), among: [tree(none, of(app("T", 2)))]))
    }

    /// A shell's helper lived a few milliseconds: java's client was seen,
    /// its starter not.
    func testALostOneJoinsItsAppForGood() {
        func s(_ pid: Int32, _ ppid: Int32, _ start: UInt64, _ name: String) -> SeenProc {
            SeenProc(pid: pid, ppid: ppid, start: start, name: name)
        }
        let claude = s(10, 1, 5, "Claude"), node = s(11, 10, 6, "node")
        let client = s(20, 1, 50, "java"), java = s(30, 20, 60, "java"), kid = s(31, 30, 61, "helper")
        var st = Starters()
        st.note(at: 65, [claude, node, client, java, kid])
        XCTAssertTrue(st.takeNew())
        XCTAssertFalse(st.takeNew())
        let after = [claude, node, java, kid]
        st.note(at: 70, after)
        XCTAssertEqual(Set(st.lost()), [claude.id, java.id])
        XCTAssertEqual(st.trees().first { $0.root == claude.id }.map { Set($0.all) }, [claude.id, node.id])
        // Not from what isn't there, started later or came from it.
        for no in [ProcID(pid: 99, start: 1), kid.id, java.id] { XCTAssertFalse(st.join(java.id, to: no)) }
        XCTAssertTrue(st.join(java.id, to: claude.id))
        XCTAssertFalse(st.join(java.id, to: claude.id), "known now")
        st.note(at: 80, after)
        var p = [ProcInfo(pid: 30, ppid: 1, name: "java", start: 60)]
        st.fill(&p)
        XCTAssertEqual(p[0].starter, claude.id)
        XCTAssertEqual(st.startedBy(client.id), "Claude, through a program that has closed")
        XCTAssertEqual(st.trees().count, 1)
        st.note(at: 90, [s(99, 1, 85, "x")])
        XCTAssertEqual(st.count, 1)
    }

    func testQuickEnoughForAReading() {
        let b = block(app("SETTING", 100)), t = Date()
        let all = (0..<300).compactMap { _ in prints.of(b, count: b.count) }
        let trees = stride(from: 0, to: 300, by: 10).map { AppTree(root: SettingPrints(), all: Array(all[$0..<($0 + 10)])) }
        for s in all.prefix(30) { _ = Inherited.source(of: s, among: trees) }
        XCTAssertLessThan(Date().timeIntervalSince(t), 10)
    }
}
