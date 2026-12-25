import Foundation

/// T-674 (phone test build). One per download GET. DESIGN.md rule 3: every redirect
/// hop is counted as a request; rule 5: a hop off https AO3 is not requested at all.
/// URLSession follows redirects inside one call, so this delegate counts each hop as
/// it happens and refuses any hop that leaves the archive or runs past a few hops.
/// A refused hop returns the redirect response itself, which `checkStatus` and the
/// download guard then reject.
/// Anonymous downloads only: signed in, `AO3RedirectCookieRelay` handles the hop.
nonisolated final class AO3DownloadHopGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    /// Work page, chapter, download: no download needs more.
    static let maxHops = 3

    private let lock = NSLock()
    private var hopCount = 0

    /// Hops followed (or refused after being asked for) so far.
    var hops: Int {
        lock.lock()
        defer { lock.unlock() }
        return hopCount
    }

    /// True when `url` is an https URL on AO3 with no port or user info.
    static func allowsHop(to url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.host?.lowercased() == AO3DownloadPlan.archiveHost,
              url.port == nil, url.user == nil, url.password == nil else { return false }
        return true
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let count: Int = {
            lock.lock()
            defer { lock.unlock() }
            hopCount += 1
            return hopCount
        }()
        guard count <= Self.maxHops, Self.allowsHop(to: newRequest.url) else {
            completionHandler(nil)
            return
        }
        completionHandler(newRequest)
    }
}

/// The signed-in download's redirects: the same count, cap and https-AO3 rule as
/// `AO3DownloadHopGuard`, then `AO3RedirectCookieRelay` keeps the cookie current on
/// AO3 (and off anywhere else) for each hop that is followed.
nonisolated final class AO3SignedInDownloadHopGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let hopGuard = AO3DownloadHopGuard()
    private let relay: any URLSessionTaskDelegate

    init(relay: any URLSessionTaskDelegate) {
        self.relay = relay
    }

    var hops: Int { hopGuard.hops }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        hopGuard.urlSession(
            session, task: task, willPerformHTTPRedirection: response, newRequest: newRequest
        ) { [relay] allowed in
            guard let allowed else {
                completionHandler(nil)
                return
            }
            let relayed: Void? = relay.urlSession?(
                session, task: task, willPerformHTTPRedirection: response, newRequest: allowed,
                completionHandler: completionHandler
            )
            if relayed == nil { completionHandler(allowed) }
        }
    }
}
