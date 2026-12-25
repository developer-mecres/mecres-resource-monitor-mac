// Sends usage events to PostHog and crash files to Sentry, only while the
// user allows it (Settings.maySendData) and only when the build has keys.
// See docs/TELEMETRY.md for what is sent and when.
//
// Thread safety: every mutable property is touched only on `q`, a private
// serial queue. Public methods hop onto it; URLSession callbacks hop back
// onto it. `generation` changes on every turn on/off, so a reply that
// arrives after sharing was turned off is ignored.
//
// Offline (see Net.swift): a failed send keeps its events or crash file and
// is tried again after 1, 2, 4, 8, then every 15 minutes. NWPathMonitor (on
// q, only while sharing is on) and waking from sleep move the next try
// forward. Nothing here ever blocks the main thread, except flush() at
// quit, which waits at most its timeout and not at all after a failed send.
// What couldn't be sent by then is kept in unsent.json and sent at the next
// start. While offline the file is also written every 10 minutes.

import Darwin
import Foundation
import MonitorCore
import Network

final class TelemetrySender: @unchecked Sendable {
    let keys: TelemetryKeys
    let app: AppInfo
    private let dataDir: URL?
    private let q = DispatchQueue(label: "com.mecres.ResourceMonitor.telemetry", qos: .utility)
    /// How a body is posted. Tests put in their own, so nothing leaves the Mac.
    typealias Post = @Sendable (_ url: String, _ body: Data, _ contentType: String, _ headers: [String: String],
                                _ done: @escaping @Sendable (Int) -> Void) -> Void
    private let post: Post
    /// Work on `q`, for the watchdog. Only disk access there can hang.
    let pulse: Pulse

    // Only on q.
    private var enabled = false
    private var generation = 0
    private var distinctID: String?
    private var events = TelemetryQueue(now: 0)
    private var sending = false
    private var logs: [LogLine] = []
    private var sendingLogs = false
    private var timer: DispatchSourceTimer?
    private var path: NWPathMonitor?
    /// Waiting crash files: a pass sends each once; the next pass waits on backoff.
    private var crashRetry = RetrySchedule(dueAt: nil)
    /// Backoff for Sentry log sends: offline, they wait 60 s doubling to
    /// 15 minutes instead of retrying on every 15-second check.
    private var logsRetry = RetrySchedule(dueAt: nil)
    private var crashPending = 0
    private var crashPassFailed = false
    private var forceDue = false // Self-test only.

    private var crashDir: URL? { CrashCapture.crashDir(dataDir) }
    /// When unsent.json was last written; nil when there is none.
    private var savedAt: UInt64?
    private var idURL: URL? { dataDir?.appendingPathComponent("telemetry_id") }
    private var savedURL: URL? { dataDir?.appendingPathComponent("unsent.json") }

    init(dataDir: URL?, keys: TelemetryKeys, app: AppInfo, pulse: Pulse = Pulse(), post: Post? = nil) {
        self.dataDir = dataDir
        self.keys = keys
        self.app = app
        self.pulse = pulse
        let session = Net.session(requestTimeout: 15, resourceTimeout: 15)
        self.post = post ?? { url, body, type, headers, done in
            Net.post(session, url, body: body, contentType: type, headers: headers, done: done)
        }
    }

    /// Runs `work` on `q`. Once another sender took over, nothing runs.
    private func run(_ work: @escaping @Sendable () -> Void) {
        q.async { [pulse] in
            guard !pulse.retired else { return }
            pulse.begin()
            work()
            pulse.rest()
        }
    }

    /// Keys come from the app's Info.plist, filled in at build time by
    /// scripts/make-app.sh. Empty or malformed keys mean nothing is sent.
    static func fromBundle(dataDir: URL?, pulse: Pulse = Pulse()) -> TelemetrySender {
        let info = Bundle.main.infoDictionary ?? [:]
        let keys = TelemetryKeys(sentryDSN: info["MecresSentryDSN"] as? String,
                                 postHogKey: info["MecresPostHogKey"] as? String,
                                 postHogHost: info["MecresPostHogHost"] as? String)
        return TelemetrySender(dataDir: dataDir, keys: keys, app: appInfo(), pulse: pulse)
    }

    /// A real user, one of our own Macs, or a copy built by hand or by CI.
    static let origin = Origin.of(releaseBuild: Bundle.main.infoDictionary?["MecresRelease"] as? Bool == true,
                                  marked: UserDefaults.standard.bool(forKey: Origin.markKey))

    static func appInfo(origin: Origin = TelemetrySender.origin) -> AppInfo {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return AppInfo.mac(version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                           osVersion: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)", origin: origin)
    }

    static func now() -> UInt64 { UInt64(max(Date().timeIntervalSince1970, 0)) }

    /// Called at startup and whenever settings change. Off drops every
    /// queued event, deletes waiting crash files and the install id.
    func setEnabled(_ on: Bool) {
        run { [self] in
            if on { turnOn() } else { turnOff() }
        }
    }

    /// Queues an event if sharing is on. It passes the allow-list now and
    /// again when the batch is built.
    func track(_ name: String, _ props: [String: TelemetryValue] = [:]) {
        let at = TelemetrySender.now()
        run { [self] in
            guard enabled, keys.posthog != nil,
                  let ev = Telemetry.filter(TelemetryEvent(name: name, props: props)) else { return }
            events.push(QueuedEvent(event: ev, at: at))
        }
    }

    /// The network may be back (woke from sleep): try what waits now.
    func networkMayBeBack() {
        run { [self] in networkBack() }
    }

    /// Queues a log line if sharing is on. Text is scrubbed before it is kept.
    func log(_ level: String, _ message: String) {
        let at = TelemetrySender.now()
        run { [self] in
            guard enabled, keys.sentry != nil,
                  let line = SentryLogs.clean(level: level, message: message, at: at) else { return }
            if logs.count >= SentryLogs.queueCap { logs.removeFirst() }
            logs.append(line)
        }
    }

    /// At quit: sends what is queued and waits at most `timeout` seconds.
    /// After a failed send (most likely offline) it doesn't wait at all,
    /// so quitting is never held up. What didn't go is written to a
    /// file for the next start.
    func flush(timeout: TimeInterval) {
        guard !pulse.retired else { return }
        let group = DispatchGroup()
        group.enter()
        // Not q.sync: a queue stuck on the disk must not hold up quitting.
        run { [self] in
            defer { group.leave() }
            guard enabled else { return }
            let offline = events.failures > 0 || logsRetry.failures > 0
            defer { saveUnsent() }
            if !offline, let ph = keys.posthog, let id = distinctID {
                while events.count > 0 {
                    let batch = events.takeBatch()
                    group.enter()
                    post(ph.batchURL, Data(PostHogBatch.build(apiKey: ph.key, distinctID: id, events: batch, app: app).utf8),
                         "application/json", [:]) { [self] status in
                        guard SendResult.shouldRetry(status: status) else { return group.leave() }
                        q.async { [self] in
                            defer { group.leave() }
                            guard enabled, !pulse.retired else { return }
                            events.putBack(batch)
                            saveUnsent()
                        }
                    }
                }
            }
            if !offline, !sendingLogs, let dsn = keys.sentry, !logs.isEmpty {
                group.enter()
                postLogs(dsn) { group.leave() }
            }
        }
        _ = group.wait(timeout: .now() + timeout)
    }

    /// Sends the queued log lines to Sentry; keeps them for a retry if offline.
    private func postLogs(_ dsn: SentryDSN, done: @escaping @Sendable () -> Void) {
        guard let traceID = InstallID.eventID(TelemetrySender.randomBytes(16)) else { done(); return }
        let batch = logs
        sendingLogs = true
        let gen = generation
        let body = SentryLogs.envelope(batch, traceID: traceID, sentAt: TelemetrySender.now(), app: app)
        let auth = SentryEnvelope.authHeader(key: dsn.publicKey, version: app.version)
        post(dsn.envelopeURL, Data(body.utf8), "application/x-sentry-envelope", ["X-Sentry-Auth": auth]) { [weak self] status in
            guard let self else { done(); return }
            // Not run {}: `done` must be called also when this one is retired.
            self.q.async {
                defer { done() }
                guard !self.pulse.retired, gen == self.generation else { return } // Turned off meanwhile: dropped.
                self.sendingLogs = false
                if SendResult.shouldRetry(status: status) {
                    self.logsRetry.failed(now: TelemetrySender.now()) // Kept for the next try.
                } else {
                    self.logsRetry.succeeded()
                    self.logs.removeFirst(min(batch.count, self.logs.count))
                }
                if self.savedAt != nil { self.saveUnsent() }
            }
        }
    }

    // MARK: On q

    private func turnOn() {
        guard !enabled else { return }
        enabled = true
        generation &+= 1
        let now = TelemetrySender.now()
        events = TelemetryQueue(now: now)
        crashRetry = RetrySchedule(dueAt: nil)
        logsRetry = RetrySchedule(dueAt: nil)
        crashPending = 0
        if keys.posthog != nil {
            distinctID = loadOrMakeID()
        }
        let kept = takeUnsent(now: now)
        if keys.posthog != nil { for e in kept.events { events.push(e) } }
        if keys.sentry != nil { logs = kept.logs }
        if keys.any {
            startTimer()
            startPathMonitor()
        }
        if keys.sentry != nil { sendCrashes(now: now) }
    }

    private func turnOff() {
        enabled = false
        generation &+= 1
        events.clear()
        logs.removeAll()
        sendingLogs = false
        timer?.cancel()
        timer = nil
        path?.cancel()
        path = nil
        sending = false
        crashRetry = RetrySchedule(dueAt: nil)
        logsRetry = RetrySchedule(dueAt: nil)
        crashPending = 0
        distinctID = nil
        let fm = FileManager.default
        if let d = crashDir, let files = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil) {
            for f in files { try? fm.removeItem(at: f) }
        }
        if let u = idURL { try? fm.removeItem(at: u) }
        if let u = savedURL { try? fm.removeItem(at: u) }
        savedAt = nil
    }

    /// Makes unsent.json hold what is queued now, and nothing that is being
    /// sent. Deletes it when nothing is queued.
    private func saveUnsent() {
        guard let u = savedURL else { return }
        let lines = sendingLogs ? [] : logs
        guard events.count > 0 || !lines.isEmpty, let d = Unsent.encode(events: events.items, logs: lines) else {
            if savedAt != nil { try? FileManager.default.removeItem(at: u) }
            savedAt = nil
            return
        }
        savedAt = TelemetrySender.now() // Also when it fails: not again at once.
        _ = Report.attempt("The usage events couldn't be kept") { try d.write(to: u, options: .atomic) }
    }

    /// What the last run couldn't send. The file goes first, so nothing is
    /// ever sent twice.
    private func takeUnsent(now: UInt64) -> (events: [QueuedEvent], logs: [LogLine]) {
        let fm = FileManager.default
        let none: (events: [QueuedEvent], logs: [LogLine]) = (events: [], logs: [])
        guard let u = savedURL, fm.fileExists(atPath: u.path) else { return none }
        let size = (try? fm.attributesOfItem(atPath: u.path))?[.size] as? Int ?? Int.max
        let data = size <= Unsent.maxFile ? Report.read(u, "The kept usage events couldn't be read") : nil
        guard Report.attempt("The kept usage events couldn't be deleted", { try fm.removeItem(at: u) }) != nil else { return none }
        return data.map { Unsent.decode($0, now: now) } ?? none
    }

    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        // Checks every 15 s; the queue decides when 60 s have passed.
        t.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(5))
        t.setEventHandler { [weak self] in
            guard let self, !self.pulse.retired else { return }
            self.pulse.begin()
            self.tick()
            self.pulse.rest()
        }
        t.resume()
        timer = t
    }

    /// NWPathMonitor delivers on q. It reports the current path at once,
    /// which is harmless: networkBack only moves tries that wait on backoff.
    private func startPathMonitor() {
        path?.cancel()
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] p in
            guard p.status == .satisfied else { return }
            guard let self, !self.pulse.retired else { return }
            self.networkBack()
        }
        m.start(queue: q)
        path = m
    }

    /// On q. The next 15-second check sends; never more often than that.
    private func networkBack() {
        guard enabled else { return }
        let now = TelemetrySender.now()
        events.networkBack(now: now)
        crashRetry.networkBack(now: now)
        logsRetry.networkBack(now: now)
    }

    private func tick() {
        guard enabled else { return }
        let now = TelemetrySender.now()
        if events.failures > 0 || logsRetry.failures > 0, !sending, !sendingLogs, Unsent.isDue(last: savedAt, now: now) { saveUnsent() }
        if keys.sentry != nil, crashPending == 0, crashRetry.isDue(now: now) { sendCrashes(now: now) }
        if !sendingLogs, logsRetry.failures == 0 || logsRetry.isDue(now: now), let dsn = keys.sentry,
           logs.count >= 20 || (logs.first.map { now &- $0.at >= 60 } ?? false) {
            postLogs(dsn) {}
        }
        guard !sending, let ph = keys.posthog, let id = distinctID else { return }
        let batch = forceDue ? events.takeBatch() : events.takeDue(now: now)
        guard !batch.isEmpty else { return }
        sending = true
        let gen = generation
        post(ph.batchURL, Data(PostHogBatch.build(apiKey: ph.key, distinctID: id, events: batch, app: app).utf8), "application/json", [:]) { [weak self] status in
            guard let self else { return }
            self.run {
                guard gen == self.generation else { return } // Turned off meanwhile: dropped.
                self.sending = false
                if SendResult.shouldRetry(status: status) {
                    self.events.sendFailed(batch, now: TelemetrySender.now())
                } else {
                    self.events.sendSucceeded() // Sent, or refused for good (4xx): not tried again.
                }
                if self.savedAt != nil, !SendResult.shouldRetry(status: status) { self.saveUnsent() }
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

    /// One pass: sends each waiting crash file once and deletes it when
    /// Sentry has it (or refuses it for good). A file that fails stays for
    /// the next pass, after backoff. Keeps at most 5, none older than 30
    /// days; files that aren't crash reports, or are too big to be one, are
    /// deleted unread.
    private func sendCrashes(now: UInt64) {
        crashRetry.started()
        guard let dsn = keys.sentry, let dir = crashDir else { return }
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                                     options: [.skipsHiddenFiles]) else { return }
        var files: [CrashRetention.File] = []
        for u in urls {
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if u.pathExtension == "json", size <= CrashReport.maxFileBytes {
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
        crashPassFailed = false
        for n in plan.keep where !pulse.retired {
            pulse.beat()
            let u = dir.appendingPathComponent(n)
            guard let d = try? Data(contentsOf: u), let report = CrashReport.parse(d),
                  let eventID = InstallID.eventID(TelemetrySender.randomBytes(16)) else {
                try? fm.removeItem(at: u)
                continue
            }
            let body = SentryEnvelope.build(report: report, eventID: eventID, sentAt: now, app: app)
            let gen = generation
            crashPending += 1
            post(dsn.envelopeURL, Data(body.utf8), "application/x-sentry-envelope", ["X-Sentry-Auth": auth]) { [weak self] status in
                guard let self else { return }
                self.run {
                    guard gen == self.generation else { return } // Turned off meanwhile.
                    if SendResult.shouldRetry(status: status) {
                        self.crashPassFailed = true // The file stays.
                    } else {
                        try? FileManager.default.removeItem(at: u)
                    }
                    self.crashPending -= 1
                    if self.crashPending == 0 { self.crashPassEnded() }
                }
            }
        }
        if crashPending == 0 { crashPassEnded() } // Nothing was sent.
    }

    /// On q, when every send of a pass has answered.
    private func crashPassEnded() {
        if crashPassFailed {
            crashRetry.failed(now: TelemetrySender.now())
        } else {
            crashRetry.succeeded() // New files only come from a crash, so the next pass is at the next launch.
        }
        crashPassFailed = false
    }

    /// For the self-test: queued events, failed event sends in a row,
    /// crash sends still out, and failed crash passes in a row.
    func state() -> (queued: Int, failures: Int, crashPending: Int, crashFailures: Int) {
        q.sync { (events.count, events.failures, crashPending, crashRetry.failures) }
    }

    /// For the self-test: send what's queued now, as the timer would once
    /// its wait is over.
    func sendNowForTest() {
        run { [self] in
            forceDue = true
            tick()
            forceDue = false
        }
    }

    /// Another sender has taken over: this one stops, once its queue answers.
    /// Its files stay for the new one.
    func retire() {
        pulse.retire()
        q.async { [self] in
            timer?.cancel()
            timer = nil
            path?.cancel()
            path = nil
            enabled = false
        }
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
