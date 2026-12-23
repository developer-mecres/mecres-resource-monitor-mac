import XCTest
@testable import MonitorCore

final class PortDec23Tests: XCTestCase {
    private let nettop = """
    ,bytes_in,bytes_out,
    Safari.120,1000,500,
    tcp4 192.168.0.2:52000<->17.57.144.1:5223,10,20,
    tcp4 192.168.0.2:52001<->17.57.144.1:443,10,20,
    tcp6 2001:db8::2.52002<->2607:f8b0::200e.443,0,0,
    tcp4 127.0.0.1:5000<->127.0.0.1:6000,0,0,
    udp4 *:5353<->*:*,0,0,
    idle, app.77,0,0,
    """

    func testNettopIsRead() throws {
        let s = try XCTUnwrap(NetProcs.parse(nettop))
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[0].pid, 120)
        XCTAssertEqual(s[0].name, "Safari")
        XCTAssertEqual(s[0].bytesIn, 1000)
        XCTAssertEqual(s[0].remotes, ["17.57.144.1", "2607:f8b0::200e"])
        XCTAssertEqual(s[1].name, "idle, app")
        XCTAssertNil(NetProcs.parse("nettop: nothing"))
    }

    func testNetRatesAndAddress() {
        let a = [NetSample(pid: 1, name: "a", bytesIn: 100, bytesOut: 100, remotes: ["1.1.1.1"]),
                 NetSample(pid: 2, name: "b", bytesIn: 500, bytesOut: 0)]
        let b = [NetSample(pid: 1, name: "a", bytesIn: 300, bytesOut: 50, remotes: ["1.1.1.1"]),
                 NetSample(pid: 2, name: "b", bytesIn: 500, bytesOut: 0)]
        let u = NetProcs.uses(before: a, now: b, elapsed: 2)
        XCTAssertEqual(u.map(\.pid), [1])
        XCTAssertEqual(u[0].down, 100)
        XCTAssertEqual(u[0].up, 0)
        XCTAssertNil(NetProcs.uses(before: nil, now: b, elapsed: 0)[0].down)
        XCTAssertEqual(NetProcs.address([], [:]), "-")
        XCTAssertEqual(NetProcs.address(["1.1.1.1", "2.2.2.2"], ["1.1.1.1": "one.example"]), "one.example +1")
    }

    func testFolderGrowth() {
        let mb: UInt64 = 1024 * 1024
        func scan(_ bytes: UInt64) -> FolderScan {
            var s = FolderScan(path: "/x")
            s.rows = [FolderRow(name: "a", path: "/x/a", kind: .folder, bytes: bytes, items: 1, unreadable: 0)]
            s.done = true
            return s
        }
        var c = FolderCache()
        c.store(scan(500 * mb), at: 0)
        XCTAssertNil(c.change(in: "/x", scan(500 * mb).rows[0]))
        c.store(scan(900 * mb), at: 7200)
        XCTAssertEqual(c.change(in: "/x", scan(900 * mb).rows[0])?.bytes, Int64(400 * mb))
        // Looking again soon keeps the same earlier sizes.
        c.store(scan(900 * mb), at: 7300)
        XCTAssertEqual(c.change(in: "/x", scan(900 * mb).rows[0])?.since, 0)
    }

    func testSpikeLimitSteps() {
        let s = Settings.fromJSON(Data(#"{"schema_version":3,"spike_gb":2.3}"#.utf8))
        XCTAssertEqual(s.spikeGB, 2.5)
        XCTAssertEqual(Settings.fromJSON(Data(#"{"schema_version":3,"spike_gb":0}"#.utf8)).spikeGB, 0.5)
    }
}
