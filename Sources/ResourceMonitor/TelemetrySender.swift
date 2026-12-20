// Sends usage events to PostHog and crash files to Sentry, only while the
// user allows it (Settings.maySendData) and only when the build has keys.
// See docs/TELEMETRY.md for what is sent and when.
//
// Thread safety: every mutable property is touched only on `q`, a private
// serial queue. Public methods hop onto it; URLSession callbacks hop back
// onto it. `generation` changes on every turn on/off, so a reply that
// arrives after sharing was turned off is ignored.

import Darwin
import Foundation
import MonitorCore

final class TelemetrySender: @unchecked Sendable {
    let keys: TelemetryKeys
    let app: AppInfo
    private let dataDir: URL?
    private let q = DispatchQueue(label: "com.mecres.ResourceMonitor.telemetry", qos: .utility)
    private let session: URLSession

    // Only on q.
    private var enabled = false
    private var generation = 0
    private var distinctID: String?
    private var events = TelemetryQueue(now: 0)
    private var sending = false
    private var timer: DispatchSourceTimer?

    private var crashDir: URL? { CrashCapture.crashDir(dataDir) }
    private var idURL: URL? { dataDir?.appendingPathComponent("telemetry_id") }

    init(dataDir: URL?, keys: TelemetryKeys, app: AppInfo) {
        self.dataDir = dataDir
        self.keys = keys
        self.app = app
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 15
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        c.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: c)
    }

    /// Keys come from the app's Info.plist, filled in at build time by
    /// scripts/make-app.sh. Empty or malformed keys mean nothing is sent.
    static func fromBundle(dataDir: URL?) -> TelemetrySender {
        let info = Bundle.main.infoDictionary ?? [:]
        let keys = TelemetryKeys(sentryDSN: info["MecresSentryDSN"] as? String,
                                 postHogKey: info["MecresPostHogKey"] as? String,
                                 postHogHost: info["MecresPostHogHost"] as? String)
        return TelemetrySender(dataDir: dataDir, keys: keys, app: appInfo())
    }

    static func appInfo() -> AppInfo {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return AppInfo.mac(version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                           osVersion: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)")
    }

    static func now() -> UInt64 { UInt64(max(Date().timeIntervalSince1970, 0)) }

    /// Called at startup and whenever settings change. Off drops every
    /// queued event, deletes waiting crash files and the install id.
    func setEnabled(_ on: Bool) {
        q.async { [self] in
            if on { turnOn() } else { turnOff() }
        }
    }

    /// Queues an event if sharing is on. It passes the allow-list now and
    /// again when the batch is built.
    func track(_ name: String, _ props: [String: TelemetryValue] = [:]) {
        let at = TelemetrySender.now()
        q.async { [self] in
            guard enabled, keys.posthog != nil,
                  let ev = Telemetry.filter(TelemetryEvent(name: name, props: props)) else { return }
            events.push(QueuedEvent(event: ev, at: at))
        }
    }

    /// At quit: sends what is queued and waits at most `timeout` seconds.
    func flush(timeout: TimeInterval) {
        let group = DispatchGroup()
        q.sync { [self] in
            guard enabled, let ph = keys.posthog, let id = distinctID else { return }
            while events.count > 0 {
                let batch = events.takeBatch()
                group.enter()
                post(ph.batchURL, body: PostHogBatch.build(apiKey: ph.key, distinctID: id, events: batch, app: app),
                     contentType: "application/json", extra: [:]) { _ in group.leave() }
            }
        }
        _ = group.wait(timeout: .now() + timeout)
    }

    // MARK: On q

    private func turnOn() {
        guard !enabled else { return }
        enabled = true
        generation &+= 1
        let now = TelemetrySender.now()
        events = TelemetryQueue(now: now)
        if keys.posthog != nil {
            distinctID = loadOrMakeID()
            startTimer()
        }
        if keys.sentry != nil { sendCrashes(now: now) }
    }

    private func turnOff() {
        enabled = false
        generation &+= 1
        events.clear()
        timer?.cancel()
        timer = nil
        sending = false
        distinctID = nil
        let fm = FileManager.default
        if let d = crashDir, let files = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil) {
            for f in files { try? fm.removeItem(at: f) }
        }
        if let u = idURL { try? fm.removeItem(at: u) }
    }

    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        // Checks every 15 s; the queue decides when 60 s have passed.
        t.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(5))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        guard enabled, !sending, let ph = keys.posthog, let id = distinctID else { return }
        let batch = events.takeDue(now: TelemetrySender.now())
        guard !batch.isEmpty else { return }
        sending = true
        let gen = generation
        post(ph.batchURL, body: PostHogBatch.build(apiKey: ph.key, distinctID: id, events: batch, app: app),
             contentType: "application/json", extra: [:]) { [weak self] status in
            guard let self else { return }
            self.q.async {
                guard gen == self.generation else { return } // Turned off meanwhile: dropped.
                self.sending = false
                if SendResult.shouldRetry(status: status) { self.events.putBack(batch) }
            }
        }
    }

    private func loadOrMakeID() -> String {
        if let u = idURL, let d = try? Data(contentsOf: u),
           let s = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           InstallID.isValid(s) {
            return s
        }
        let id = InstallID.uuidV4(TelemetrySender.randomBytes(16)) ?? "00000000-0000-4000-8000-000000000000"
        if let u = idURL { try? Data(id.utf8).write(to: u, options: .atomic) }
        return id
    }

    /// Sends each waiting crash file once and deletes it when Sentry has it
    /// (or refuses it for good). Keeps at most 5, none older than 30 days.
    private func sendCrashes(now: UInt64) {
        guard let dsn = keys.sentry, let dir = crashDir else { return }
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return }
        var files: [CrashRetention.File] = []
        for u in urls {
            if u.pathExtension == "json" {
                let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                files.append(CrashRetention.File(name: u.lastPathComponent,
                                                 modified: UInt64(max(m?.timeIntervalSince1970 ?? 0, 0))))
            } else {
                try? fm.removeItem(at: u) // Half-written .tmp files and anything else.
            }
        }
        let plan = CrashRetention.plan(files, now: now)
        for n in plan.delete { try? fm.removeItem(at: dir.appendingPathComponent(n)) }
        let auth = SentryEnvelope.authHeader(key: dsn.publicKey, version: app.version)
        for n in plan.keep {
            let u = dir.appendingPathComponent(n)
            guard let d = try? Data(contentsOf: u), let report = CrashReport.parse(d),
                  let eventID = InstallID.eventID(TelemetrySender.randomBytes(16)) else {
                try? fm.removeItem(at: u)
                continue
            }
            let body = SentryEnvelope.build(report: report, eventID: eventID, sentAt: now, app: app)
            let gen = generation
            post(dsn.envelopeURL, body: body, contentType: "application/x-sentry-envelope",
                 extra: ["X-Sentry-Auth": auth]) { [weak self] status in
                guard let self else { return }
                self.q.async {
                    guard gen == self.generation, !SendResult.shouldRetry(status: status) else { return }
                    try? FileManager.default.removeItem(at: u)
                }
            }
        }
    }

    private func post(_ url: String, body: String, contentType: String, extra: [String: String],
                      done: @escaping @Sendable (Int) -> Void) {
        guard let u = URL(string: url), u.scheme == "https" else {
            done(-1)
            return
        }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.httpShouldHandleCookies = false
        r.httpBody = Data(body.utf8)
        r.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for (k, v) in extra { r.setValue(v, forHTTPHeaderField: k) }
        session.dataTask(with: r) { _, resp, _ in
            done((resp as? HTTPURLResponse)?.statusCode ?? 0)
        }.resume()
    }

    static func randomBytes(_ n: Int) -> [UInt8] {
        var g = SystemRandomNumberGenerator() // arc4random: cryptographically secure on macOS.
        return (0..<n).map { _ in UInt8.random(in: .min ... .max, using: &g) }
    }
}

/// The app's own memory (physical footprint, as Activity Monitor shows it)
/// and CPU use since the last sample, for the hourly self_usage event.
struct SelfUsage {
    private var lastCPU: Double
    private var lastWall: Double

    init() {
        lastCPU = SelfUsage.cpuSeconds()
        lastWall = Date().timeIntervalSince1970
    }

    mutating func sample() -> (memMB: Double, cpuPct: Double) {
        let cpu = SelfUsage.cpuSeconds()
        let wall = Date().timeIntervalSince1970
        let dWall = wall - lastWall
        let pct = dWall > 0 ? max(cpu - lastCPU, 0) / dWall * 100 : 0
        lastCPU = cpu
        lastWall = wall
        return ((SelfUsage.footprintMB() * 10).rounded() / 10, (pct * 100).rounded() / 100)
    }

    static func cpuSeconds() -> Double {
        var ru = rusage()
        guard getrusage(RUSAGE_SELF, &ru) == 0 else { return 0 }
        func secs(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return secs(ru.ru_utime) + secs(ru.ru_stime)
    }

    static func footprintMB() -> Double {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        guard r == 0 else { return 0 }
        return Double(info.ri_phys_footprint) / 1_048_576
    }
}
