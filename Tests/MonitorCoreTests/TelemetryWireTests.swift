import XCTest
@testable import MonitorCore

private func json(_ s: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
}

private let mac = AppInfo.mac(version: "2026.12.19", osVersion: "14.5.0", origin: .production)

final class KeyTests: XCTestCase {
    func testSentryDSN() {
        let d = SentryDSN("https://abc123@o42.ingest.us.sentry.io/4507")
        XCTAssertEqual(d?.publicKey, "abc123")
        XCTAssertEqual(d?.host, "o42.ingest.us.sentry.io")
        XCTAssertEqual(d?.projectID, "4507")
        XCTAssertEqual(d?.envelopeURL, "https://o42.ingest.us.sentry.io/api/4507/envelope/")
        // Whitespace from a pasted secret, a trailing slash, a port.
        XCTAssertEqual(SentryDSN("  https://k@Sentry.Example.com:9000/7/\n")?.envelopeURL,
                       "https://sentry.example.com:9000/api/7/envelope/")
    }

    func testBadSentryDSNsAreRefused() {
        let bad = [
            "", "   ", "abc", "http://k@o1.ingest.sentry.io/1", "https://o1.ingest.sentry.io/1",
            "https://@o1.ingest.sentry.io/1", "https://k:secret@o1.ingest.sentry.io/1", "https://k@o1.ingest.sentry.io",
            "https://k@o1.ingest.sentry.io/", "https://k@o1.ingest.sentry.io/abc", "https://k@o1.ingest.sentry.io/1?x=1",
            "https://k@o1.ingest.sentry.io/1/2", "https://k@localhost/1", "https://k@a..b/1", "https://k@-a.b/1",
            "https://k@a.b:0/1", "https://k@a.b:70000/1", "https://k@a.b:/1", "https://k@a@b.c/1", "https://k@a b.c/1",
            "https://k\u{e9}@a.b/1", "ftp://k@a.b/1", "https://k@a.b/1#x", "__SENTRY_DSN__",
        ]
        for s in bad { XCTAssertNil(SentryDSN(s), s) }
    }

    func testPostHogConfig() {
        let p = PostHogConfig(key: "phc_abcdEF123", host: nil)
        XCTAssertEqual(p?.host, "https://us.i.posthog.com")
        XCTAssertEqual(p?.batchURL, "https://us.i.posthog.com/batch/")
        XCTAssertEqual(PostHogConfig(key: "phc_abcdEF123", host: "")?.host, "https://us.i.posthog.com")
        XCTAssertEqual(PostHogConfig(key: " phc_abcdEF123\n", host: "https://eu.i.posthog.com/")?.batchURL, "https://eu.i.posthog.com/batch/")
        XCTAssertEqual(PostHogConfig(key: "phc_abcdEF123", host: "https://EU.i.posthog.com")?.host, "https://eu.i.posthog.com")
    }

    func testBadPostHogKeysAreRefused() {
        XCTAssertNil(PostHogConfig(key: "", host: nil))
        XCTAssertNil(PostHogConfig(key: "phc_", host: nil))
        XCTAssertNil(PostHogConfig(key: "phx_personal_secret_key", host: nil)) // a personal key must never ship
        XCTAssertNil(PostHogConfig(key: "abc123456", host: nil))
        XCTAssertNil(PostHogConfig(key: "phc_abc def", host: nil))
        XCTAssertNil(PostHogConfig(key: "phc_abcdEF123", host: "http://eu.i.posthog.com"))
        XCTAssertNil(PostHogConfig(key: "phc_abcdEF123", host: "https://eu.i.posthog.com/path"))
        XCTAssertNil(PostHogConfig(key: "phc_abcdEF123", host: "eu.i.posthog.com"))
        XCTAssertNil(PostHogConfig(key: "phc_abcdEF123", host: "https://user@eu.i.posthog.com"))
    }

    func testKeysMissingOrMalformedTurnThatHalfOff() {
        let none = TelemetryKeys(sentryDSN: nil, postHogKey: nil, postHogHost: nil)
        XCTAssertNil(none.sentry); XCTAssertNil(none.posthog); XCTAssertFalse(none.any)
        let empty = TelemetryKeys(sentryDSN: "", postHogKey: "", postHogHost: "")
        XCTAssertFalse(empty.any)
        let half = TelemetryKeys(sentryDSN: "nonsense", postHogKey: "phc_abcdEF123", postHogHost: nil)
        XCTAssertNil(half.sentry); XCTAssertNotNil(half.posthog); XCTAssertTrue(half.any)
        let badHost = TelemetryKeys(sentryDSN: "https://k@o1.ingest.sentry.io/1", postHogKey: "phc_abcdEF123", postHogHost: "ftp://x.y")
        XCTAssertNotNil(badHost.sentry); XCTAssertNil(badHost.posthog)
    }
}

final class ScrubTests: XCTestCase {
    func testPathsAreRemoved() {
        XCTAssertEqual(Scrub.text("can't open /Users/alex/Documents/tax.pdf now"), "can't open <removed> now")
        XCTAssertEqual(Scrub.text("~/Library/x.plist missing"), "<removed> missing")
        XCTAssertEqual(Scrub.text("~alex"), "<removed>")
        XCTAssertEqual(Scrub.text("file:///Users/x/a"), "<removed>")
        XCTAssertEqual(Scrub.text("C:\\Users\\x"), "<removed>")
        XCTAssertEqual(Scrub.text("in (/Volumes/Backup)."), "in <removed>")
    }

    func testQuotedPathWithSpacesIsRemovedToItsQuote() {
        XCTAssertEqual(Scrub.text("file '/Users/x/My Tax Files/a.pdf' not found"), "file <removed> not found")
        XCTAssertEqual(Scrub.text("file \"/Users/x/My Files/a.pdf\": gone"), "file <removed> gone")
        XCTAssertEqual(Scrub.text("file '/Users/x/a.pdf' here"), "file <removed> here")
        // An unclosed quote removes everything after it, which is the safe way.
        XCTAssertEqual(Scrub.text("bad '/Users/x/My Files and more"), "bad <removed>")
        // A quoted word that isn't a path stays.
        XCTAssertEqual(Scrub.text("key 'name' missing"), "key 'name' missing")
    }

    func testEmailsAndURLsAreRemoved() {
        XCTAssertEqual(Scrub.text("user alex@example.com failed"), "user <removed> failed")
        XCTAssertEqual(Scrub.text("(alex@example.com)"), "<removed>")
        XCTAssertEqual(Scrub.text("GET https://example.com/a?b=c failed"), "GET <removed> failed")
        XCTAssertEqual(Scrub.text("see http://x.y"), "see <removed>")
    }

    func testLongDigitRunsAreRemoved() {
        XCTAssertEqual(Scrub.text("card 4111111111111111"), "card <removed>")
        XCTAssertEqual(Scrub.text("id=123456,"), "id=<removed>,")
        XCTAssertEqual(Scrub.text("index 12345 out of range"), "index 12345 out of range")
        XCTAssertEqual(Scrub.text("phone+919876543210x"), "phone+<removed>x")
        XCTAssertEqual(Scrub.text("a 12345 b 123456"), "a 12345 b <removed>")
    }

    func testOrdinaryTextIsKept() {
        let s = "*** -[__NSArrayM objectAtIndex:]: index 5 beyond bounds [0 .. 2]"
        XCTAssertEqual(Scrub.text(s), s)
        XCTAssertEqual(Scrub.text(""), "")
        XCTAssertEqual(Scrub.text("a\nb\tc"), "a\nb\tc")
    }

    func testTruncatedAt300() {
        let long = String(repeating: "abc ", count: 200)
        XCTAssertEqual(Scrub.text(long).count, 300)
        XCTAssertEqual(Scrub.text(String(repeating: "x", count: 299)).count, 299)
        XCTAssertEqual(Scrub.text(String(repeating: "é", count: 400)).count, 300)
        // Scrubbed first, then cut: a path at the end can't sneak in half.
        let tail = String(repeating: "a", count: 295) + " /Users/alex/secret"
        XCTAssertFalse(Scrub.text(tail).contains("Users"))
    }
}

final class CrashReportTests: XCTestCase {
    func testMatchesTheSpecJSON() {
        let spec = #"{"kind":"panic","message":"index out of bounds","location":"app/src/win/panel.rs:120","code":null,"offset":null,"frames":["0x1a2b"],"release":"2026.12.19","os_version":"10.0.22631","at":1766221200}"#
        let r = CrashReport.parse(Data(spec.utf8))
        XCTAssertEqual(r, CrashReport(kind: "panic", message: "index out of bounds", location: "app/src/win/panel.rs:120",
                                      frames: ["0x1a2b"], release: "2026.12.19", osVersion: "10.0.22631", at: 1_766_221_200))
        // Written back, absent values are null, as the spec shows.
        let back = json(String(decoding: r!.toJSON(), as: UTF8.self))
        XCTAssertTrue(back?["code"] is NSNull)
        XCTAssertTrue(back?["offset"] is NSNull)
        XCTAssertEqual(back?["os_version"] as? String, "10.0.22631")
        XCTAssertEqual(CrashReport.parse(r!.toJSON()), r)
    }

    func testSignalFileFromTheHandler() {
        let s = #"{"kind":"signal","message":"SIGSEGV","location":null,"code":11,"offset":null,"frames":["0x1f00","other","0x2a"],"release":"2026.12.19","os_version":"14.5.0","at":1797757200}"#
        let r = CrashReport.parse(Data(s.utf8))
        XCTAssertEqual(r?.code, 11)
        XCTAssertEqual(r?.frames, ["0x1f00", "other", "0x2a"])
        XCTAssertNil(r?.location)
    }

    func testCodeAsHexText() {
        let s = #"{"kind":"exception","message":"","code":"0xC0000005","frames":[],"release":"2026.12.19","os_version":"10.0","at":1}"#
        XCTAssertEqual(CrashReport.parse(Data(s.utf8))?.code, 0xC000_0005)
    }

    func testParseMakesItSafe() {
        let frames = (0..<40).map { "0x\(String($0, radix: 16))" } + ["/Users/x", "0xZZ", "0x12345678901234567", "OTHER"]
        let r = CrashReport(kind: "objc_exception", message: "can't read /Users/alex/a.txt for alex@x.com",
                            location: "/Users/alex/src/a.swift:1", offset: "/Users/x", frames: frames,
                            release: "2026.12.19 /x", osVersion: "14.5.0", at: 5)
        let p = CrashReport.parse(r.toJSON())
        XCTAssertEqual(p?.message, "can't read <removed> for <removed>")
        XCTAssertNil(p?.location)
        XCTAssertNil(p?.offset)
        XCTAssertEqual(p?.frames.count, 32)
        XCTAssertTrue(p?.frames.allSatisfy(CrashReport.isFrame) ?? false)
        XCTAssertEqual(p?.release, "unknown")
    }

    func testNotACrashFile() {
        XCTAssertNil(CrashReport.parse(Data()))
        XCTAssertNil(CrashReport.parse(Data("{".utf8)))
        XCTAssertNil(CrashReport.parse(Data("[]".utf8)))
        XCTAssertNil(CrashReport.parse(Data(#"{"message":"x"}"#.utf8)))
        XCTAssertNil(CrashReport.parse(Data(#"{"kind":"has space"}"#.utf8)))
        XCTAssertNil(CrashReport.parse(Data(repeating: 32, count: 70 * 1024)))
        // Missing optional fields are fine.
        XCTAssertEqual(CrashReport.parse(Data(#"{"kind":"signal"}"#.utf8))?.release, "unknown")
    }

    func testRetentionKeepsNewestFiveWithin30Days() {
        let day: UInt64 = 86400
        let now: UInt64 = 100 * day
        var files = (0..<8).map { CrashRetention.File(name: "c\($0).json", modified: now - UInt64($0) * day) }
        files.append(CrashRetention.File(name: "old.json", modified: now - 31 * day))
        let p = CrashRetention.plan(files.shuffled(), now: now)
        XCTAssertEqual(p.keep, ["c0.json", "c1.json", "c2.json", "c3.json", "c4.json"])
        XCTAssertEqual(Set(p.delete), ["c5.json", "c6.json", "c7.json", "old.json"])
        // Exactly 30 days is kept; a clock in the future doesn't delete.
        let edge = CrashRetention.plan([.init(name: "a", modified: now - 30 * day), .init(name: "b", modified: now + day)], now: now)
        XCTAssertEqual(edge.keep, ["b", "a"])
        XCTAssertTrue(CrashRetention.plan([], now: now).keep.isEmpty)
    }
}

final class WireTests: XCTestCase {
    private let report = CrashReport(kind: "signal", message: "SIGSEGV", code: 11, frames: ["0x1a2b", "other"],
                                     release: "2026.12.18", osVersion: "14.5.0", at: 1_797_757_200)
    private let eventID = "0123456789abcdef0123456789abcdef"

    func testEnvelopeHasThreeLines() {
        let body = SentryEnvelope.build(report: report, eventID: eventID, sentAt: 1_797_757_260, app: mac)
        let lines = body.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3)
        let head = json(lines[0])
        XCTAssertEqual(head?["event_id"] as? String, eventID)
        XCTAssertEqual(head?["sent_at"] as? String, "2026-12-20T09:01:00Z")
        XCTAssertEqual(json(lines[1]) as? [String: String], ["type": "event"])
        let ev = json(lines[2])
        XCTAssertEqual(ev?["event_id"] as? String, eventID)
        XCTAssertEqual(ev?["timestamp"] as? Int, 1_797_757_200)
        XCTAssertEqual(ev?["platform"] as? String, "native")
        XCTAssertEqual(ev?["level"] as? String, "fatal")
        XCTAssertEqual(ev?["release"] as? String, "mecres-resource-monitor-mac@2026.12.18") // the version that crashed
        XCTAssertEqual(ev?["environment"] as? String, "production")
        let os = (ev?["contexts"] as? [String: Any])?["os"] as? [String: String]
        XCTAssertEqual(os, ["name": "macOS", "version": "14.5.0"])
        let ex = ((ev?["exception"] as? [String: Any])?["values"] as? [[String: Any]])?.first
        XCTAssertEqual(ex?["type"] as? String, "signal")
        XCTAssertEqual(ex?["value"] as? String, "SIGSEGV")
        XCTAssertEqual((ex?["mechanism"] as? [String: Any])?["handled"] as? Bool, false)
        let extra = ev?["extra"] as? [String: Any]
        XCTAssertEqual(extra?["frames"] as? [String], ["0x1a2b", "other"])
        XCTAssertEqual(extra?["code"] as? Int, 11)
    }

    func testEnvelopeNeverIdentifiesTheUser() {
        let body = SentryEnvelope.build(report: report, eventID: eventID, sentAt: 0, app: mac)
        let ev = json(body.components(separatedBy: "\n")[2]) ?? [:]
        for k in ["user", "server_name", "ip_address", "request", "breadcrumbs"] { XCTAssertNil(ev[k], k) }
        XCTAssertFalse(body.contains("{{auto}}"))
        XCTAssertTrue((ev["tags"] as? [String: Any])?.isEmpty ?? false)
        var withLoc = report
        withLoc.location = "app/src/x.rs:1"
        let ev2 = json(SentryEnvelope.build(report: withLoc, eventID: eventID, sentAt: 0, app: mac).components(separatedBy: "\n")[2])
        XCTAssertEqual((ev2?["tags"] as? [String: String])?["location"], "app/src/x.rs:1")
    }

    func testEnvelopeEscapesText() {
        var r = report
        r.message = "a \"quote\" \\ and\nnewline \u{1}"
        let body = SentryEnvelope.build(report: r, eventID: eventID, sentAt: 0, app: mac)
        XCTAssertEqual(body.components(separatedBy: "\n").count, 3) // the newline is escaped
        let ex = ((json(body.components(separatedBy: "\n")[2])?["exception"] as? [String: Any])?["values"] as? [[String: Any]])?.first
        XCTAssertEqual(ex?["value"] as? String, r.message)
    }

    func testAuthHeader() {
        XCTAssertEqual(SentryEnvelope.authHeader(key: "abc", version: "2026.12.19"),
                       "Sentry sentry_version=7, sentry_key=abc, sentry_client=mecres-rm/2026.12.19")
    }

    func testPostHogBatch() {
        let evs = [
            QueuedEvent(event: TelemetryEvent(name: "app_opened", props: ["mode": .text("widget")]), at: 1_797_757_200),
            QueuedEvent(event: TelemetryEvent(name: "alert_switch_changed", props: ["alert": .text("cpu"), "enabled": .bool(false)]), at: 1_797_757_201),
            QueuedEvent(event: TelemetryEvent(name: "self_usage", props: ["self_mem_mb": .num(14.5), "self_cpu_pct": .num(0)]), at: 1_797_757_202),
        ]
        let body = json(PostHogBatch.build(apiKey: "phc_k", distinctID: "id-1", events: evs, app: mac))
        XCTAssertEqual(body?["api_key"] as? String, "phc_k")
        let batch = body?["batch"] as? [[String: Any]] ?? []
        XCTAssertEqual(batch.map { $0["event"] as? String }, ["app_opened", "alert_switch_changed", "self_usage"])
        XCTAssertEqual(batch.first?["timestamp"] as? String, "2026-12-20T09:00:00Z")
        for e in batch {
            let p = e["properties"] as? [String: Any] ?? [:]
            XCTAssertEqual(p["$process_person_profile"] as? Bool, false)
            XCTAssertEqual(p["$geoip_disable"] as? Bool, true)
            XCTAssertEqual(p["distinct_id"] as? String, "id-1")
            XCTAssertEqual(p["$lib"] as? String, "mecres-rm-mac")
            XCTAssertEqual(p["$lib_version"] as? String, "2026.12.19")
            XCTAssertEqual(p["$os"] as? String, "Mac OS X")
            XCTAssertEqual(p["$os_version"] as? String, "14.5.0")
        }
        let p0 = batch.first?["properties"] as? [String: Any]
        XCTAssertEqual(p0?["mode"] as? String, "widget")
        let p1 = batch[1]["properties"] as? [String: Any]
        XCTAssertEqual(p1?["enabled"] as? Bool, false)
        let p2 = batch[2]["properties"] as? [String: Any]
        XCTAssertEqual(p2?["self_mem_mb"] as? Double, 14.5)
        XCTAssertEqual(p2?["self_cpu_pct"] as? Int, 0)
    }

    func testPostHogBatchSendsOnlyFilteredProps() {
        let evs = [
            QueuedEvent(event: TelemetryEvent(name: "screen_viewed", props: [
                "screen": .text("settings"), "folder": .text("Downloads"), "mode": .text("/Users/alex"),
                "$os": .text("spoof"), "distinct_id": .text("other"), "self_cpu_pct": .num(.infinity),
            ]), at: 0),
            QueuedEvent(event: TelemetryEvent(name: "file_opened", props: ["screen": .text("x")]), at: 0),
        ]
        let body = json(PostHogBatch.build(apiKey: "phc_k", distinctID: "id-1", events: evs, app: mac))
        let batch = body?["batch"] as? [[String: Any]] ?? []
        XCTAssertEqual(batch.count, 1)
        let p = batch.first?["properties"] as? [String: Any] ?? [:]
        XCTAssertEqual(Set(p.keys), ["screen", "distinct_id", "$lib", "$lib_version", "$os", "$os_version",
                                     "$process_person_profile", "$geoip_disable", "environment", "$internal_or_test_user"])
        XCTAssertEqual(p["$os"] as? String, "Mac OS X")
        XCTAssertEqual(p["distinct_id"] as? String, "id-1")
        XCTAssertEqual(batch.first?["timestamp"] as? String, "1970-01-01T00:00:00Z")
        // An empty batch is still valid JSON.
        XCTAssertEqual((json(PostHogBatch.build(apiKey: "phc_k", distinctID: "i", events: [], app: mac))?["batch"] as? [Any])?.count, 0)
    }

    func testRetryRules() {
        for s in [0, -1, 408, 429, 500, 502, 503] { XCTAssertTrue(SendResult.shouldRetry(status: s), "\(s)") }
        for s in [200, 202, 204, 400, 401, 403, 413] { XCTAssertFalse(SendResult.shouldRetry(status: s), "\(s)") }
    }

    func testOnlyAReleaseOnSomeoneElsesMacIsARealUser() {
        XCTAssertEqual(Origin.of(releaseBuild: true, marked: false), .production)
        XCTAssertEqual(Origin.of(releaseBuild: false, marked: false), .internal, "a local build, on any Mac")
        XCTAssertEqual(Origin.of(releaseBuild: true, marked: true), .internal)
        XCTAssertEqual(Origin.of(releaseBuild: false, marked: true), .internal)
    }

    /// Our own Macs, builds and tests are named as such in every format.
    func testEverythingSentSaysWhereItComesFrom() throws {
        func last(_ s: String) throws -> [String: Any] {
            let line = Data((s.split(separator: "\n").last ?? "").utf8)
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: line) as? [String: Any])
        }
        let report = CrashReport(kind: "hang", message: "The window stopped responding", release: "1", osVersion: "14", at: 1)
        let line = try XCTUnwrap(SentryLogs.clean(level: "info", message: "app opened", at: 1))
        for o in Origin.allCases {
            let app = AppInfo.mac(version: "2026.12.24", osVersion: "14.5.0", origin: o)
            XCTAssertEqual(try last(SentryEnvelope.build(report: report, eventID: "0", sentAt: 1, app: app))["environment"] as? String, o.rawValue)
            let logs = try last(SentryLogs.envelope([line], traceID: "0", sentAt: 1, app: app))["items"] as? [[String: Any]]
            let attributes = logs?.first?["attributes"] as? [String: [String: String]]
            XCTAssertEqual(attributes?["sentry.environment"]?["value"], o.rawValue)
            let q = QueuedEvent(event: TelemetryEvent(name: "app_opened", props: [:]), at: 1)
            let batch = try last(PostHogBatch.build(apiKey: "phc_x", distinctID: "id", events: [q], app: app))["batch"] as? [[String: Any]]
            let props = batch?.first?["properties"] as? [String: Any]
            XCTAssertEqual(props?["environment"] as? String, o.rawValue)
            XCTAssertEqual(props?["$internal_or_test_user"] as? Bool, o != .production)
        }
    }

    func testAHangReportIsACrashFile() throws {
        let r = CrashReport(kind: "hang", message: "The window stopped responding", release: "1", osVersion: "14", at: 1)
        XCTAssertEqual(CrashReport.parse(r.toJSON()), r)
    }

    func testAppInfo() {
        XCTAssertEqual(AppInfo.mac(version: nil, osVersion: "14.5.0", origin: .production).version, "dev")
        XCTAssertEqual(AppInfo.mac(version: "2026.12.19 (dev build)", osVersion: "", origin: .production).version, "dev")
        XCTAssertEqual(AppInfo.mac(version: "2026.12.19", osVersion: "", origin: .production).osVersion, "unknown")
    }
}

final class TimeAndIDTests: XCTestCase {
    func testISOTime() {
        XCTAssertEqual(ISOTime.utc(0), "1970-01-01T00:00:00Z")
        XCTAssertEqual(ISOTime.utc(86399), "1970-01-01T23:59:59Z")
        XCTAssertEqual(ISOTime.utc(1_700_000_000), "2023-11-14T22:13:20Z")
        XCTAssertEqual(ISOTime.utc(951_782_400), "2000-02-29T00:00:00Z")
        XCTAssertEqual(ISOTime.utc(1_709_251_199), "2024-02-29T23:59:59Z")
        XCTAssertEqual(ISOTime.utc(1_766_221_200), "2025-12-20T09:00:00Z")
        XCTAssertEqual(ISOTime.utc(1_797_757_200), "2026-12-20T09:00:00Z")
        XCTAssertEqual(ISOTime.utc(4_102_444_800), "2100-01-01T00:00:00Z")
    }

    func testUUIDv4() {
        let zeros = InstallID.uuidV4([UInt8](repeating: 0, count: 16))
        XCTAssertEqual(zeros, "00000000-0000-4000-8000-000000000000")
        let ones = InstallID.uuidV4([UInt8](repeating: 0xff, count: 16))
        XCTAssertEqual(ones, "ffffffff-ffff-4fff-bfff-ffffffffffff")
        let seq = InstallID.uuidV4((0..<16).map { UInt8($0 * 17) })
        XCTAssertEqual(seq, "00112233-4455-4677-8899-aabbccddeeff")
        XCTAssertNil(InstallID.uuidV4([1, 2, 3]))
        XCTAssertNil(InstallID.uuidV4([UInt8](repeating: 0, count: 17)))
        for _ in 0..<50 {
            let id = InstallID.uuidV4((0..<16).map { _ in UInt8.random(in: 0...255) })!
            XCTAssertTrue(InstallID.isValid(id), id)
        }
        XCTAssertEqual(InstallID.eventID((0..<16).map { UInt8($0 * 17) }), "00112233445546778899aabbccddeeff")
    }

    func testInstallIDValidation() {
        XCTAssertTrue(InstallID.isValid("00112233-4455-4677-8899-aabbccddeeff"))
        XCTAssertFalse(InstallID.isValid(""))
        XCTAssertFalse(InstallID.isValid("00112233-4455-1677-8899-aabbccddeeff")) // not version 4
        XCTAssertFalse(InstallID.isValid("00112233-4455-4677-c899-aabbccddeeff")) // wrong variant
        XCTAssertFalse(InstallID.isValid("00112233-4455-4677-8899-AABBCCDDEEFF")) // uppercase
        XCTAssertFalse(InstallID.isValid("00112233445546778899aabbccddeeff"))
        XCTAssertFalse(InstallID.isValid("00112233-4455-4677-8899-aabbccddeeff\n"))
        XCTAssertFalse(InstallID.isValid("alex@example.com"))
    }
}

final class QueueTests: XCTestCase {
    private func ev(_ i: Int, at: UInt64 = 0) -> QueuedEvent {
        QueuedEvent(event: TelemetryEvent(name: "screen_viewed", props: ["screen": .text("s\(i)")]), at: at)
    }

    private func ids(_ v: [QueuedEvent]) -> [String] {
        v.map { if case .text(let t)? = $0.event.props["screen"] { return t } else { return "?" } }
    }

    func testOverflowDropsOldest() {
        var q = TelemetryQueue(now: 0)
        for i in 0..<250 { q.push(ev(i)) }
        XCTAssertEqual(q.count, 200)
        XCTAssertEqual(q.dropped, 50)
        XCTAssertEqual(ids(q.items).first, "s50")
        XCTAssertEqual(ids(q.items).last, "s249")
    }

    func testBatchesOf50InOrder() {
        var q = TelemetryQueue(now: 0)
        for i in 0..<120 { q.push(ev(i)) }
        let b1 = q.takeBatch()
        XCTAssertEqual(b1.count, 50)
        XCTAssertEqual(ids(b1).first, "s0")
        XCTAssertEqual(q.takeBatch().count, 50)
        XCTAssertEqual(q.takeBatch().count, 20)
        XCTAssertTrue(q.takeBatch().isEmpty)
    }

    func testDueEvery60Seconds() {
        var q = TelemetryQueue(now: 1000)
        XCTAssertFalse(q.isDue(now: 1100)) // nothing queued
        q.push(ev(1))
        XCTAssertFalse(q.isDue(now: 1059))
        XCTAssertTrue(q.takeDue(now: 1059).isEmpty)
        XCTAssertEqual(q.takeDue(now: 1060).count, 1)
        q.push(ev(2))
        XCTAssertFalse(q.isDue(now: 1100))
        XCTAssertTrue(q.isDue(now: 1120))
        // The clock went back a long way: send instead of waiting for hours.
        XCTAssertTrue(q.isDue(now: 10))
    }

    func testPutBackGoesInFrontAndKeepsOrder() {
        var q = TelemetryQueue(now: 0)
        for i in 0..<60 { q.push(ev(i)) }
        let b = q.takeBatch()
        q.push(ev(60))
        q.putBack(b)
        XCTAssertEqual(q.count, 61)
        XCTAssertEqual(ids(q.items), (0...60).map { "s\($0)" })
    }

    func testPutBackOverCapDropsOldest() {
        var q = TelemetryQueue(now: 0)
        for i in 0..<50 { q.push(ev(i)) }
        let b = q.takeBatch()
        for i in 50..<230 { q.push(ev(i)) } // 180 newer events
        q.putBack(b) // 230 in all
        XCTAssertEqual(q.count, 200)
        XCTAssertEqual(ids(q.items).first, "s30")
        XCTAssertEqual(ids(q.items).last, "s229")
    }

    func testClear() {
        var q = TelemetryQueue(now: 0)
        for i in 0..<10 { q.push(ev(i)) }
        q.clear()
        XCTAssertEqual(q.count, 0)
        XCTAssertFalse(q.isDue(now: 1000))
    }
}

final class FixedWriterTests: XCTestCase {
    private func written(cap: Int = 256, _ f: (inout FixedWriter) -> Void) -> (String, Bool) {
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        defer { p.deallocate() }
        var w = FixedWriter(p, cap: cap)
        f(&w)
        return (String(decoding: UnsafeBufferPointer(start: p, count: w.count), as: UTF8.self), w.overflowed)
    }

    func testHex() {
        XCTAssertEqual(written { $0.hex(0) }.0, "0x0")
        XCTAssertEqual(written { $0.hex(0x1a2b) }.0, "0x1a2b")
        XCTAssertEqual(written { $0.hex(15) }.0, "0xf")
        XCTAssertEqual(written { $0.hex(16) }.0, "0x10")
        XCTAssertEqual(written { $0.hex(UInt64.max) }.0, "0xffffffffffffffff")
        XCTAssertTrue(CrashReport.isFrame(written { $0.hex(0xdead_beef) }.0))
    }

    func testDecimal() {
        XCTAssertEqual(written { $0.decimal(0) }.0, "0")
        XCTAssertEqual(written { $0.decimal(11) }.0, "11")
        XCTAssertEqual(written { $0.decimal(1_797_757_200) }.0, "1797757200")
        XCTAssertEqual(written { $0.decimal(-42) }.0, "-42")
        XCTAssertEqual(written { $0.decimal(Int64.max) }.0, "9223372036854775807")
        XCTAssertEqual(written { $0.decimal(Int64.min) }.0, "-9223372036854775808")
    }

    func testStaticTextAndBytes() {
        let (s, over) = written {
            $0.put("{\"kind\":")
            $0.put(",") // one character: a StaticString without a pointer
        }
        XCTAssertEqual(s, "{\"kind\":,")
        XCTAssertFalse(over)
        let bytes: [UInt8] = Array("release".utf8)
        XCTAssertEqual(written { w in bytes.withUnsafeBufferPointer { w.put($0.baseAddress!, $0.count) } }.0, "release")
    }

    func testOverflowStopsAtTheEnd() {
        let (s, over) = written(cap: 5) { $0.put("abcdefgh"); $0.hex(0xffff) }
        XCTAssertEqual(s, "abcde")
        XCTAssertTrue(over)
    }

    func testWholeSignalFileParses() {
        let (s, _) = written(cap: 4096) { w in
            w.put("{\"kind\":\"signal\",\"message\":\"SIGBUS\",\"location\":null,\"code\":")
            w.decimal(10)
            w.put(",\"offset\":null,\"frames\":[\"")
            w.hex(0x1f00)
            w.put("\",\"other\"],\"release\":\"2026.12.19\",\"os_version\":\"14.5.0\",\"at\":")
            w.decimal(1_797_757_200)
            w.put("}")
        }
        let r = CrashReport.parse(Data(s.utf8))
        XCTAssertEqual(r?.kind, "signal")
        XCTAssertEqual(r?.code, 10)
        XCTAssertEqual(r?.frames, ["0x1f00", "other"])
        XCTAssertEqual(r?.at, 1_797_757_200)
    }

    func testOffsets() {
        XCTAssertEqual(FixedWriter.offset(of: 0x1000_2000, base: 0x1000_0000, size: 0x10000), 0x2000)
        XCTAssertNil(FixedWriter.offset(of: 0x0fff_ffff, base: 0x1000_0000, size: 0x10000))
        XCTAssertNil(FixedWriter.offset(of: 0x1001_0000, base: 0x1000_0000, size: 0x10000))
        XCTAssertEqual(FixedWriter.offset(of: 0x1000_0000, base: 0x1000_0000, size: 1), 0)
        XCTAssertNil(FixedWriter.offset(of: 5, base: 5, size: 0))
    }

    func testLogTextIsScrubbed() {
        let l = SentryLogs.clean(level: "WARN", message: "cannot open /Users/alex/x.txt for alex@example.com", at: 5)
        XCTAssertEqual(l?.level, "warn")
        for bad in ["alex", "Users", "example"] { XCTAssertFalse(l?.message.contains(bad) ?? true, bad) }
        XCTAssertNil(SentryLogs.clean(level: "loud", message: "hi", at: 0))
        XCTAssertNil(SentryLogs.clean(level: "info", message: "   ", at: 0))
        XCTAssertLessThanOrEqual(SentryLogs.clean(level: "info", message: String(repeating: "a ", count: 400), at: 0)?.message.count ?? 999, SentryLogs.textMax)
    }

    func testLogEnvelopeHasNoPersonalFields() {
        let app = AppInfo.mac(version: "2026.12.19", osVersion: "14.5.0", origin: .production)
        let line = SentryLogs.clean(level: "error", message: "disk query failed", at: 1_797_757_200)!
        let env = SentryLogs.envelope([line], traceID: "0123456789abcdef0123456789abcdef", sentAt: 1_797_757_260, app: app)
        XCTAssertEqual(env.split(separator: "\n").count, 3)
        XCTAssertTrue(env.contains("\"type\":\"log\""))
        XCTAssertTrue(env.contains("disk query failed"))
        for never in ["user", "server_name", "ip_address", "user.email"] { XCTAssertFalse(env.contains(never), never) }
    }
}
