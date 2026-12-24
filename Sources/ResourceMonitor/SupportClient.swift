// Calls to the Mecres support relay, with the app's usual rules (Net.swift).
// Nothing sent or received here is logged.

import Foundation
import MonitorCore

@MainActor
enum SupportClient {
    private static let session = Net.session(requestTimeout: 15, resourceTimeout: 15)
    private static var refreshing = false

    static func post(_ path: String, _ body: String, done: @escaping @MainActor @Sendable (Int, Data) -> Void) {
        Net.postReply(session, Support.relayBase + path, body: Data(body.utf8), contentType: "application/json") { code, data in
            if !SendResult.isSuccess(status: code) { Report.failed("The support service couldn't be reached", code: code) }
            Task { @MainActor in done(code, data) }
        }
    }

    /// Asks for the status of unfinished tickets. None means no network
    /// call. Failures are silent.
    static func refresh() {
        let set = SupportData.load().refreshSet(now: UInt64(max(Date().timeIntervalSince1970, 0)))
        guard !refreshing, !set.isEmpty else { return }
        refreshing = true
        post("/v1/tickets", Support.listBody(set)) { code, data in
            SupportClient.refreshing = false
            guard code == 200, let items = Support.parseList(data) else { return }
            // Loaded again: a ticket may have been added or cleared meanwhile.
            let old = SupportData.load()
            var new = old
            new.apply(items)
            if new != old { SupportData.save(new) }
        }
    }
}
