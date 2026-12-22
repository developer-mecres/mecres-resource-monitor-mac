// The app's own HTTPS posts (usage events, crash reports, feedback): one
// way to make a session and send, so every send has the same offline rules.
//
// - Ephemeral: no cookies, cache or saved credentials.
// - Bounded: 15 s per request and in all, so nothing waits long.
// - waitsForConnectivity off: offline fails at once (status 0) and the
//   caller retries on its own schedule, instead of a task sitting for the
//   whole timeout.
// - Redirects are never followed. A captive portal (hotel or airport
//   Wi-Fi) answers with a redirect to its sign-in page; following it would
//   have read the portal's "200 OK" as "sent" and dropped the data. A
//   refused redirect comes back as its 3xx, which callers retry.
// - The status counts only if the reply came from the host asked.
// - Completion runs on URLSession's own queue, never the main thread, and
//   nothing ever waits on it there.

import Foundation
import MonitorCore

final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum Net {
    static func session(requestTimeout: TimeInterval = 15, resourceTimeout: TimeInterval = 15) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = requestTimeout
        c.timeoutIntervalForResource = resourceTimeout
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        c.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// POSTs `body` and calls `done` once with the HTTP status, or 0 for no
    /// answer (offline, DNS failure, timeout, TLS error, a reply from
    /// another host) and -1 for an address that isn't https.
    static func post(_ session: URLSession, _ url: String, body: Data, contentType: String, headers: [String: String] = [:],
                     done: @escaping @Sendable (Int) -> Void) {
        postReply(session, url, body: body, contentType: contentType, headers: headers) { status, _ in done(status) }
    }

    /// The largest reply body that is read.
    static let maxReply = 256 * 1024

    /// As `post`, and hands over the reply body too (empty when there is no
    /// answer or it is larger than `maxReply`).
    static func postReply(_ session: URLSession, _ url: String, body: Data, contentType: String, headers: [String: String] = [:],
                          done: @escaping @Sendable (Int, Data) -> Void) {
        guard let u = URL(string: url), u.scheme == "https", let host = u.host else {
            done(-1, Data())
            return
        }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: session.configuration.timeoutIntervalForRequest)
        r.httpMethod = "POST"
        r.httpShouldHandleCookies = false
        r.httpBody = body
        r.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        session.dataTask(with: r) { data, resp, _ in
            let http = resp as? HTTPURLResponse
            let status = SendResult.status(http?.statusCode ?? 0, askedHost: host, answeredHost: http?.url?.host)
            let reply = data ?? Data()
            done(status, status > 0 && reply.count <= Net.maxReply ? reply : Data())
        }.resume()
    }
}
