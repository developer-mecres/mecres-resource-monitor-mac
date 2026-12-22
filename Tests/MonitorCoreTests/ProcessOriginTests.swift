import XCTest
@testable import MonitorCore

final class ProcessOriginTests: XCTestCase {
    private let apple = CodeFacts(apple: true, team: nil)
    private func vendor(_ team: String) -> CodeFacts { CodeFacts(apple: false, team: team) }
    private func p(_ pid: Int32, _ ppid: Int32, _ name: String, _ path: String?, bundle: String? = nil, code: CodeFacts? = nil) -> ProcInfo {
        ProcInfo(pid: pid, ppid: ppid, name: name, path: path, bundleID: bundle, start: UInt64(pid), cpuSecs: 1, mem: 10, code: code)
    }
    private func groupOf(_ pid: Int32, _ gs: [ProcGroup]) -> ProcGroup? { gs.first { $0.pids.contains(pid) } }

    func testPlaces() {
        XCTAssertTrue(ProcessOrigin.isSystem("/usr/libexec/mds", code: nil))
        XCTAssertTrue(ProcessOrigin.isSystem("/System/Library/CoreServices/x", code: nil))
        XCTAssertFalse(ProcessOrigin.isSystem("/usr/local/bin/x", code: apple))
        XCTAssertFalse(ProcessOrigin.isSystem("/Applications/Xcode.app/Contents/MacOS/Xcode", code: apple))
        XCTAssertFalse(ProcessOrigin.isSystem("/Library/Developer/x", code: apple))
        // The data volume isn't macOS, though its path starts with /System.
        XCTAssertEqual(ProcessOrigin.normalized("/System/Volumes/Data/Library/x"), "/Library/x")
        XCTAssertEqual(ProcessOrigin.normalized("/System/Volumes/Database/x"), "/System/Volumes/Database/x")
        XCTAssertFalse(ProcessGroups.isSystemPath("/System/Volumes/Data/Library/Application Support/LogMeIn/x"))
        XCTAssertFalse(ProcessOrigin.needsCheck("/usr/sbin/x"))
        XCTAssertTrue(ProcessOrigin.needsCheck("/System/Volumes/Data/opt/x"))
        XCTAssertFalse(ProcessOrigin.needsCheck("kernel_task"))
    }

    func testAppleHasToSignOutsideTheSealedFolders() {
        for path in ["/Library/Apple/System/x", "/private/var/db/x"] {
            XCTAssertTrue(ProcessOrigin.isSystem(path, code: nil), "until checked")
            XCTAssertTrue(ProcessOrigin.isSystem(path, code: apple))
            XCTAssertFalse(ProcessOrigin.isSystem(path, code: vendor("T")))
        }
        // Couldn't be checked: only in the folder macOS protects.
        let unknown = CodeFacts(apple: nil, team: nil)
        XCTAssertTrue(ProcessOrigin.isSystem("/Library/Apple/System/x", code: unknown))
        XCTAssertFalse(ProcessOrigin.isSystem("/private/var/db/x", code: unknown))
        XCTAssertFalse(ProcessOrigin.isSystem("/Library/x", code: unknown))
        XCTAssertFalse(ProcessOrigin.isSystem("/Library/x", code: nil))
        XCTAssertTrue(ProcessOrigin.isSystem("/Library/x", code: apple))
    }

    func testKnownNamesAreLowerCase() {
        XCTAssertTrue(ProcessOrigin.knownNames.allSatisfy { $0 == $0.lowercased() && !$0.isEmpty })
    }

    func testANameIsNotEnough() {
        let gs = ProcessGroups.group([
            p(10, 1, "mds", "/Users/arif/Library/mds", code: vendor("BAD")),
            p(11, 1, "launchd", "/private/var/db/x/launchd", code: vendor("BAD")),
            p(12, 1, "mds", "/System/Library/Frameworks/CoreServices.framework/mds"),
        ])
        XCTAssertEqual(groupOf(10, gs)?.kind, .other)
        XCTAssertEqual(groupOf(11, gs)?.kind, .other)
        XCTAssertEqual(groupOf(12, gs)?.kind, .system)
    }

    func testServicesJoinTheirCompanysApp() {
        // A service whose folder, name and bundle id say nothing about its app.
        let app = p(20, 1, "Remote", "/Applications/Remote.app/Contents/MacOS/Remote", bundle: "com.remote.app", code: CodeFacts(apple: nil, team: "TEAM1"))
        let ext = p(21, 1, "netfilter", "/Library/SystemExtensions/AAAA/com.x.netfilter.systemextension/Contents/MacOS/netfilter", code: vendor("TEAM1"))
        let helper = p(22, 1, "xyzd", "/Library/PrivilegedHelperTools/xyzd", code: vendor("TEAM1"))
        let gs = ProcessGroups.group([app, ext, helper])
        XCTAssertEqual(gs.count, 1)
        XCTAssertEqual(gs[0].name, "Remote")
        // Two apps of that company: no telling which, but still one vendor row.
        let app2 = p(23, 1, "Meet", "/Applications/Meet.app/Contents/MacOS/Meet", bundle: "com.remote.meet", code: CodeFacts(apple: nil, team: "TEAM1"))
        let two = ProcessGroups.group([app, app2, ext, helper])
        XCTAssertEqual(groupOf(21, two)?.kind, .vendor)
        XCTAssertEqual(groupOf(21, two)?.key, groupOf(22, two)?.key)
    }

    func testOneCompanysServicesAreOneRow() {
        let gs = ProcessGroups.group([
            p(30, 1, "com.logmein.helper", "/Library/PrivilegedHelperTools/com.logmein.helper", code: vendor("LMI")),
            p(31, 1, "LMIGuardian", "/Library/Application Support/LogMeIn/LMIGuardian", code: vendor("LMI")),
        ])
        XCTAssertEqual(gs.map(\.name), ["LogMeIn"])
        XCTAssertEqual(gs[0].count, 2)
    }

    func testANameMatchFromAnotherCompanyDoesNotJoin() {
        let gs = ProcessGroups.group([
            p(40, 1, "Teleport", "/Applications/Teleport.app/Contents/MacOS/Teleport", code: CodeFacts(apple: nil, team: "ONE")),
            p(41, 1, "agent", "/Library/Application Support/Teleport/agent", code: vendor("TWO")),
        ])
        XCTAssertEqual(gs.count, 2)
    }

    func testApplesOwnProgramsInLibrary() {
        let gs = ProcessGroups.group([p(50, 1, "agent", "/Library/Application Support/Apple/agent", code: apple)])
        XCTAssertEqual(gs[0].kind, .system)
    }

    func testToolsBelongToWhoStartedThem() {
        let gs = ProcessGroups.group([
            p(60, 1, "Backup", "/Applications/Backup.app/Contents/MacOS/Backup"),
            p(61, 60, "rsync", "/usr/bin/rsync"),
            p(62, 1, "ssh-agent", "/usr/bin/ssh-agent"),
        ])
        XCTAssertEqual(groupOf(61, gs)?.name, "Backup")
        XCTAssertEqual(groupOf(62, gs)?.kind, .system)
    }
}
