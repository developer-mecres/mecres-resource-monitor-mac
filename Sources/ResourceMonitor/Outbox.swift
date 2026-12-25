// Sends what the user wrote (feedback, a rating, a support request), and
// keeps it when that fails: offline, a server that is down, or the app being
// closed in the middle. The rules are in MonitorCore's Outbox.swift.
//
// A message is written to disk before it is sent and deleted once it arrived,
// was refused for good, or is 7 days old. The folder is in the app's own data
// folder, only this user can open it, and Time Machine leaves it out.
//
// One message at a time is tried again: after 1, 2, 4, 8, then every 15
// minutes, and soon after the network comes back or the Mac wakes. There is
// no timer and no network watching while nothing waits.
//
// A support request is only sent again within the time the service would
// recognise it, so it never makes two tickets. After that, or when it is
// refused, its text is held for the form (`draft`), up to 30 days.
//
// Everything runs on the main actor; replies hop back to it. Every request
// ends by itself (Net.swift), so none can hold the rest up for good.

import Foundation
import MonitorCore
import Network

@MainActor
final class Outbox {
    enum Outcome: Sendable {
        case sent(Int, Data)
        /// Not taken: an answer that trying again won't change, or "too many
        /// requests" for a form that can say so itself.
        case refused(Int, Data)
        /// It waits on this Mac and goes out by itself.
        case kept
        /// It couldn't be sent, nor kept.
        case failed
    }

    typealias Reply = @MainActor @Sendable (Int, Data) -> Void
    typealias Post = @MainActor (OutboxItem, @escaping Reply) -> Void

    static let shared = Outbox(folder: Store.dir?.appendingPathComponent("outbox", isDirectory: true), post: Outbox.send)

    private let folder: URL?
    private let post: Post
    /// Oldest first; one that failed goes to the back.
    private var items: [OutboxItem] = []
    /// Being sent now.
    private var out: Set<String> = []
    private var retry = RetrySchedule(dueAt: nil)
    private var lastTry: UInt64?
    private var trying = false
    private var timer: Timer?
    private var path: NWPathMonitor?
    private var pathSeen = false
    /// Called when what waits has changed.
    var changed: (() -> Void)?
    /// A support request that had waited has an answer.
    var answered: ((OutboxItem, Outcome) -> Void)?

    init(folder: URL?, post: @escaping Post) {
        self.folder = folder
        self.post = post
    }

    var count: Int { items.count }
    /// Support requests that wait, for the ticket list.
    var waitingSupport: Int { items.filter { $0.kind == .support && !$0.held && !out.contains($0.id) }.count }

    private static func now() -> UInt64 { TelemetrySender.now() }

    static func item(_ kind: OutboxItem.Kind, _ body: String) -> OutboxItem {
        OutboxItem(id: InstallID.uuidV4(TelemetrySender.randomBytes(16)) ?? UUID().uuidString.lowercased(), kind: kind, at: now(), body: body)
    }

    // MARK: Sending

    private static let session = Net.session(requestTimeout: 15, resourceTimeout: 20)

    private static func send(_ i: OutboxItem, _ done: @escaping Reply) {
        let url = i.kind == .support ? Support.relayBase + "/v1/support" : FeedbackForm.captureURL
        let what: String
        switch i.kind {
        case .feedback: what = "Feedback couldn't be sent"
        case .rating: what = "A rating couldn't be sent"
        case .support: what = "The support service couldn't be reached"
        }
        Net.postReply(session, url, body: Data(i.body.utf8), contentType: "application/json") { code, data in
            if !SendResult.isSuccess(status: code) { Report.failed(what, code: code) }
            Task { @MainActor in done(code, data) }
        }
    }

    /// Reads what waits from the last run. Call once, at launch.
    func start() {
        items = read()
        guard !items.isEmpty else { return }
        retry = RetrySchedule(dueAt: Outbox.now() + 10) // Launching comes first.
        plan()
        changed?()
    }

    /// Sends a message now, and keeps it if that fails. `done` is called once.
    func submit(_ item: OutboxItem, _ done: @escaping @MainActor @Sendable (Outcome) -> Void) {
        let saved = keep(item)
        out.insert(item.id)
        lastTry = Outbox.now()
        post(item) { [self] code, data in
            out.remove(item.id)
            if SendResult.isSuccess(status: code) {
                drop(item.id)
                done(.sent(code, data))
            } else if !SendResult.shouldRetry(status: code) || (code == 429 && item.kind == .support) {
                drop(item.id)
                done(.refused(code, data))
            } else if saved {
                if retry.nextAt == nil, !trying { retry.failed(now: Outbox.now()) }
                plan()
                changed?()
                done(.kept)
            } else {
                done(.failed)
            }
        }
    }

    /// Writes a message down for the next launch, without sending it. For
    /// when the app quits.
    @discardableResult
    func keep(_ item: OutboxItem) -> Bool {
        guard items.count < OutboxRules.maxItems else { return false }
        guard write(item) else {
            delete(item.fileName) // Whatever was written of it.
            return false
        }
        items.append(item)
        return true
    }

    @discardableResult
    private func write(_ item: OutboxItem) -> Bool {
        guard let folder, let d = item.toData() else { return false }
        let ok: Void? = Report.attempt("A message couldn't be kept for later") {
            try makeFolder(folder)
            let u = folder.appendingPathComponent(item.fileName)
            try d.write(to: u, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
        }
        return ok != nil
    }

    /// "Clear my support data" also takes back what wasn't sent yet.
    func clearSupport() {
        for i in items where i.kind == .support { drop(i.id) }
        plan()
        changed?()
    }

    func clearAllForTest() {
        for i in items { drop(i.id) }
        plan()
    }

    /// The network came back, or the Mac woke.
    func networkBack() {
        guard waits else { return }
        retry.networkBack(now: Outbox.now())
        plan()
    }

    /// Something is still to be sent by itself.
    private var waits: Bool { items.contains { !$0.held } }

    /// The text of a support request that didn't get through, for the form.
    func draft() -> (id: String, request: SupportRequest)? {
        guard let i = items.last(where: { $0.held }), let r = Support.request(fromBody: i.body) else { return nil }
        return (id: i.id, request: r)
    }

    /// The form has sent that text, or it waits again as a new request.
    func forget(_ id: String) { drop(id) }

    /// Stops sending a support request by itself, and keeps its text.
    private func hold(_ id: String) {
        guard let n = items.firstIndex(where: { $0.id == id }) else { return }
        items[n].held = true
        write(items[n])
    }

    /// Tries the oldest message, if its time has come.
    private func next() {
        timer = nil
        let now = Outbox.now()
        for i in items where OutboxRules.expired(i, now: now) && !out.contains(i.id) { drop(i.id) }
        for i in items where !i.held && !out.contains(i.id) && !OutboxRules.maySend(i, now: now) {
            hold(i.id)
            answered?(i, .failed)
        }
        guard !trying, retry.isDue(now: now), let item = items.first(where: { !$0.held && !out.contains($0.id) }) else {
            plan()
            changed?()
            return
        }
        trying = true
        retry.started()
        lastTry = now
        out.insert(item.id)
        post(item) { [self] code, data in
            trying = false
            out.remove(item.id)
            // Cleared meanwhile: its answer no longer matters.
            let mine = items.contains { $0.id == item.id }
            if SendResult.shouldRetry(status: code) {
                if mine {
                    items.removeAll { $0.id == item.id }
                    items.append(item) // One that keeps failing doesn't hold up the others.
                }
                retry.failed(now: Outbox.now(), atLeast: Outbox.wait(code, data))
            } else {
                if item.kind == .support, !Outbox.ticketMade(code, data) { hold(item.id) } else { drop(item.id) }
                retry.succeeded()
                if !items.isEmpty { retry = RetrySchedule(dueAt: Outbox.now()) }
                if mine { answered?(item, SendResult.isSuccess(status: code) ? .sent(code, data) : .refused(code, data)) }
            }
            plan()
            changed?()
        }
    }

    private static func ticketMade(_ code: Int, _ data: Data) -> Bool {
        if case .created = Support.classifyCreate(status: code, data: data) { return true }
        return false
    }

    private static func wait(_ code: Int, _ data: Data) -> UInt64 {
        if case .wait(let secs) = Support.classifyCreate(status: code, data: data) { return secs }
        return 0
    }

    /// Sets the timer and watches the network, or stops both when nothing waits.
    private func plan() {
        timer?.invalidate()
        timer = nil
        guard waits else {
            path?.cancel()
            path = nil
            return
        }
        watchNetwork()
        guard !trying, let at = retry.nextAt else { return }
        let secs = TimeInterval(OutboxRules.delay(next: at, lastTry: lastTry, now: Outbox.now()))
        let t = Timer(timeInterval: secs, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
        }
        t.tolerance = secs / 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func watchNetwork() {
        guard path == nil else { return }
        pathSeen = false
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] p in
            let on = p.status == .satisfied
            Task { @MainActor in self?.pathChanged(on) }
        }
        m.start(queue: .main)
        path = m
    }

    /// The first call only says how things are now.
    private func pathChanged(_ on: Bool) {
        if on && pathSeen { networkBack() }
        pathSeen = true
    }

    // MARK: Files

    private func makeFolder(_ folder: URL) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: folder.path) else { return }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var u = folder
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        _ = Report.attempt("Waiting messages couldn't be left out of backups") { try u.setResourceValues(v) }
    }

    private func read() -> [OutboxItem] {
        let fm = FileManager.default
        guard let folder, fm.fileExists(atPath: folder.path),
              let names = Report.attempt("The waiting messages couldn't be read", { try fm.contentsOfDirectory(atPath: folder.path) }) else { return [] }
        let files = names.map { name -> (name: String, data: Data?) in
            let u = folder.appendingPathComponent(name)
            let size = (try? fm.attributesOfItem(atPath: u.path))?[.size] as? Int ?? Int.max
            guard size <= OutboxRules.maxFile else { return (name: name, data: nil) }
            return (name: name, data: try? Data(contentsOf: u))
        }
        let (keep, old) = OutboxRules.load(files, now: Outbox.now())
        for n in old { delete(n) }
        return keep
    }

    private func drop(_ id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        delete(items.remove(at: i).fileName)
    }

    private func delete(_ name: String) {
        guard let u = folder?.appendingPathComponent(name), FileManager.default.fileExists(atPath: u.path) else { return }
        _ = Report.attempt("A sent message couldn't be deleted") { try FileManager.default.removeItem(at: u) }
    }
}
