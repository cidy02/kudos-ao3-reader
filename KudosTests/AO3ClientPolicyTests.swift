import Foundation
import Testing
@testable import Kudos

private final class AO3ClientPolicyBundleAnchor {}

/// Stands in for AO3 and counts how many times a scan read is actually sent.
private final class ScanRateLimitProbe: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var hitCount = 0

    static var hits: Int {
        lock.lock()
        defer { lock.unlock() }
        return hitCount
    }

    static func reset() {
        lock.lock()
        hitCount = 0
        lock.unlock()
    }

    // URLProtocol declares these as `class` methods; `static` cannot override them.
    // swiftlint:disable:next static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }

    // swiftlint:disable:next static_over_final_class
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.hitCount += 1
        Self.lock.unlock()
        let url = request.url ?? URL(string: "https://archiveofourown.org/")!
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: "HTTP/1.1",
            headerFields: ["Retry-After": "0"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Closes the coverage gap noted in docs/REGRESSION_TEST_MATRIX.md: the retry and
/// pacing policies (docs/AO3_NETWORKING_POLICY.md) were enforced only by review.
struct AO3ClientPolicyTests {
    private func maintenanceFixture() throws -> Data {
        let url = try #require(
            Bundle(for: AO3ClientPolicyBundleAnchor.self)
                .url(forResource: "ao3_maintenance", withExtension: "html")
        )
        return try Data(contentsOf: url)
    }

    private func expectMaintenance(
        statusCode: Int,
        body: Data = Data()
    ) {
        do {
            try AO3Client.checkHTTPResponse(statusCode: statusCode, body: body)
            Issue.record("Expected AO3Error.maintenance")
        } catch AO3Error.maintenance {
            #expect(
                AO3Error.maintenance.errorDescription
                    == "AO3 is down for maintenance. Check status.archiveofourown.org."
            )
        } catch {
            Issue.record("Expected maintenance, got \(error)")
        }
    }

    // MARK: - Maintenance mapping

    @Test func status418MapsToMaintenance() {
        expectMaintenance(statusCode: 418)
    }

    @Test func maintenancePageMapsOnAFailedStatus() throws {
        expectMaintenance(statusCode: 503, body: try maintenanceFixture())
    }

    /// Like every real fetch (`check`): a 2xx body is never read, so a work whose own
    /// text carries the maintenance heading still opens.
    @Test func aSuccessfulAnswerIsNeverReadForMaintenance() throws {
        #expect(throws: Never.self) {
            try AO3Client.checkHTTPResponse(statusCode: 200, body: try maintenanceFixture())
        }
    }

    /// A write that meets 418 holds like a read, whatever its body.
    @Test func everyWrite418IsMaintenance() throws {
        #expect(AO3Client.isWriteMaintenance(status: 418, body: Data()))
        #expect(AO3Client.isWriteMaintenance(status: 503, body: try maintenanceFixture()))
        #expect(!AO3Client.isWriteMaintenance(status: 200, body: try maintenanceFixture()))
        #expect(!AO3Client.isWriteMaintenance(status: 500, body: Data("oops".utf8)))
    }

    @Test func ordinaryMaintenanceMentionIsNotMatched() throws {
        let ordinary = Data("<html><title>A normal work</title><p>Maintenance tag.</p></html>".utf8)
        try AO3Client.checkHTTPResponse(statusCode: 200, body: ordinary)
    }

    // MARK: - Retry policy

    @Test func scanReadsSurface429WithoutTheClientRetry() async throws {
        ScanRateLimitProbe.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScanRateLimitProbe.self]
        // T-674: any 429 now holds every later request on its client (120 s for
        // `Retry-After: 0`), so each read gets a fresh client.
        var client = AO3Client(session: URLSession(configuration: config))
        var request = URLRequest(url: URL(string: "https://archiveofourown.org/users/ada/subscriptions?type=works")!)
        request.setValue("test=1", forHTTPHeaderField: "Cookie")

        do {
            _ = try await client.subscriptionsPage(for: request, page: 1, retryTransientFailures: false)
            Issue.record("subscriptions page should surface 429")
        } catch let AO3Error.rateLimited(retryAfter) {
            #expect(retryAfter == 0)
        } catch {
            Issue.record("unexpected subscriptions error \(error)")
        }
        #expect(ScanRateLimitProbe.hits == 1)

        ScanRateLimitProbe.reset()
        client = AO3Client(session: URLSession(configuration: config))
        var work = URLRequest(url: URL(string: "https://archiveofourown.org/works/1?view_adult=true")!)
        work.setValue("test=1", forHTTPHeaderField: "Cookie")
        do {
            _ = try await client.workMetadata(workID: 1, request: work, retryTransientFailures: false)
            Issue.record("work page should surface 429")
        } catch let AO3Error.rateLimited(retryAfter) {
            #expect(retryAfter == 0)
        } catch {
            Issue.record("unexpected work error \(error)")
        }
        #expect(ScanRateLimitProbe.hits == 1)

        ScanRateLimitProbe.reset()
        client = AO3Client(session: URLSession(configuration: config))
        let batch = try #require(AO3WorkUpdateSearch.batches(for: [1, 2], sinceDate: nil).first)
        var search = URLRequest(url: try #require(AO3WorkUpdateSearch.searchURL(for: batch)))
        search.setValue("test=1", forHTTPHeaderField: "Cookie")
        do {
            _ = try await client.updateSearchPage(for: batch, page: 1, request: search, retryTransientFailures: false)
            Issue.record("batched update search should surface 429")
        } catch let AO3Error.rateLimited(retryAfter) {
            #expect(retryAfter == 0)
        } catch {
            Issue.record("unexpected update search error \(error)")
        }
        #expect(ScanRateLimitProbe.hits == 1)
    }

    @Test func rateLimitedHonorsRetryAfterWhenLargerThanBackoff() {
        let delay = AO3Client.retryDelay(for: AO3Error.rateLimited(retryAfter: 10), attempt: 1)
        #expect(delay == 10)
    }

    @Test func rateLimitedWithoutHintFallsBackToBackoff() {
        #expect(AO3Client.retryDelay(for: AO3Error.rateLimited(retryAfter: nil), attempt: 1) == 0.5)
        #expect(AO3Client.retryDelay(for: AO3Error.rateLimited(retryAfter: nil), attempt: 2) == 1.0)
    }

    @Test func serverErrorsBackOffExponentially() {
        #expect(AO3Client.retryDelay(for: AO3Error.server(status: 502), attempt: 1) == 0.5)
        #expect(AO3Client.retryDelay(for: AO3Error.server(status: 502), attempt: 2) == 1.0)
        #expect(AO3Client.retryDelay(for: AO3Error.server(status: 502), attempt: 3) == 2.0)
    }

    @Test func transientTransportFailuresRetry() {
        #expect(AO3Client.retryDelay(for: URLError(.timedOut), attempt: 1) != nil)
        #expect(AO3Client.retryDelay(for: URLError(.networkConnectionLost), attempt: 1) != nil)
    }

    @Test func nonTransientFailuresNeverRetry() {
        #expect(AO3Client.retryDelay(for: AO3Error.notFound, attempt: 1) == nil)
        #expect(AO3Client.retryDelay(for: AO3Error.maintenance, attempt: 1) == nil)
        #expect(AO3Client.retryDelay(for: AO3Error.forbidden, attempt: 1) == nil)
        #expect(AO3Client.retryDelay(for: AO3Error.parse, attempt: 1) == nil)
        #expect(AO3Client.retryDelay(for: AO3Error.http(status: 418), attempt: 1) == nil)
        #expect(AO3Client.retryDelay(for: AO3Error.authenticationRequired, attempt: 1) == nil)
        #expect(AO3Client.retryDelay(for: AO3Error.untrustedHost, attempt: 1) == nil)
        #expect(AO3Client.retryDelay(for: URLError(.cancelled), attempt: 1) == nil)
    }

    // MARK: - Host allow-list (M6)

    @Test func trustedAO3URLsPassTheFetchAllowList() throws {
        try AO3Client.rejectIfUntrusted(URL(string: "https://archiveofourown.org/works/1")!)
        try AO3Client.rejectIfUntrusted(URL(string: "https://download.archiveofourown.org/downloads/1/1.epub")!)
    }

    @Test func lookalikeAndForeignHostsAreRejectedWithoutNetwork() throws {
        #expect(throws: AO3Error.untrustedHost) {
            try AO3Client.rejectIfUntrusted(URL(string: "https://archiveofourown.org.evil.com/tags/Fluff")!)
        }
        #expect(throws: AO3Error.untrustedHost) {
            try AO3Client.rejectIfUntrusted(URL(string: "https://evil.example/pixel.gif")!)
        }
        #expect(throws: AO3Error.untrustedHost) {
            try AO3Client.rejectIfUntrusted(URL(string: "http://archiveofourown.org/")!)
        }
        #expect(throws: AO3Error.untrustedHost) {
            try AO3Client.rejectIfUntrusted(URL(string: "https://127.0.0.1/")!)
        }
    }

    @Test func imageDataAndGetHTMLRefuseForeignHosts() async {
        let client = AO3Client()
        let beacon = URL(string: "https://127.0.0.1:1/pixel")!
        do {
            _ = try await client.imageData(at: beacon)
            Issue.record("imageData fetched a foreign host")
        } catch AO3Error.untrustedHost {
            // expected
        } catch {
            Issue.record("imageData threw \(error) instead of untrustedHost")
        }
        do {
            _ = try await client.getHTML(URL(string: "https://archiveofourown.org.evil.com/")!)
            Issue.record("getHTML fetched a lookalike host")
        } catch AO3Error.untrustedHost {
            // expected
        } catch {
            Issue.record("getHTML threw \(error) instead of untrustedHost")
        }
    }

    // MARK: - Pacing policy

    @Test func firstRequestPaysNoWaitButClaimsTheNextSlot() {
        let now = Date()
        let step = AO3Client.paceStep(now: now, nextAllowed: .distantPast, minInterval: 0.6)
        #expect(step.wait <= 0)
        #expect(step.nextAllowed == now.addingTimeInterval(0.6))
    }

    @Test func rapidCallersQueueBehindEachOtherAtMinIntervalSpacing() {
        let now = Date()
        let first = AO3Client.paceStep(now: now, nextAllowed: .distantPast, minInterval: 0.6)
        let second = AO3Client.paceStep(now: now, nextAllowed: first.nextAllowed, minInterval: 0.6)
        let third = AO3Client.paceStep(now: now, nextAllowed: second.nextAllowed, minInterval: 0.6)
        #expect(abs(second.wait - 0.6) < 0.0001)
        #expect(abs(third.wait - 1.2) < 0.0001)
    }

    @Test func idleGapsDoNotAccumulateCredit() {
        // A long-idle client's next slot is measured from *now*, not from the stale
        // nextAllowed — bursts after idle still space out.
        let now = Date()
        let stale = now.addingTimeInterval(-60)
        let step = AO3Client.paceStep(now: now, nextAllowed: stale, minInterval: 0.6)
        #expect(step.wait <= 0)
        #expect(step.nextAllowed == now.addingTimeInterval(0.6))
    }

    // MARK: - Cookie isolation policy (A5-F1 / T-100)

    /// T-100: the session's cookie jar must be its own **private, ephemeral**
    /// store — never `HTTPCookieStorage.shared` (the jar `AO3CookieBridge` used to
    /// mirror a signed-in session's cookie into, the A5-F1 leak) — so Cloudflare's
    /// own cookies can be kept warm without reopening that leak. `.ephemeral`
    /// configurations always carry their own dedicated cookie storage distinct
    /// from `.shared`, so accept/set being enabled here is safe precisely because
    /// nothing outside this one session can ever read or write into it.
    @Test func anonymousSessionConfigurationUsesAPrivateEphemeralCookieJarNeverTheSharedOne() {
        let config = AO3Client.makeAnonymousSessionConfiguration()
        #expect(config.httpCookieStorage !== HTTPCookieStorage.shared)
        #expect(config.httpShouldSetCookies == true)
        #expect(config.httpCookieAcceptPolicy == .always)
    }

    /// The AO3 auth/session cookie must never appear in the Cloudflare-cookie
    /// header authenticated/write requests append to their own explicit Cookie
    /// header — even if it somehow ended up in the jar, it must be filtered here
    /// too (defense in depth alongside `purgeSessionCookie`).
    @Test func challengeCookieHeaderNeverIncludesTheAO3AuthCookie() {
        let cloudflare = HTTPCookie(properties: [
            .name: "cf_clearance", .value: "abc123",
            .domain: ".archiveofourown.org", .path: "/"
        ])!
        let botManagement = HTTPCookie(properties: [
            .name: "__cf_bm", .value: "def456",
            .domain: ".archiveofourown.org", .path: "/"
        ])!
        let authCookie = HTTPCookie(properties: [
            .name: AO3RequestDefaults.sessionCookieName, .value: "should-never-appear-here",
            .domain: ".archiveofourown.org", .path: "/"
        ])!

        let header = AO3Client.challengeCookieHeader(from: [cloudflare, botManagement, authCookie])
        #expect(header != nil)
        #expect(header?.contains("cf_clearance=abc123") == true)
        #expect(header?.contains("__cf_bm=def456") == true)
        #expect(header?.contains(AO3RequestDefaults.sessionCookieName) == false)
    }

    @Test func challengeCookieHeaderIsNilWhenOnlyTheAuthCookieIsPresent() {
        let authCookie = HTTPCookie(properties: [
            .name: AO3RequestDefaults.sessionCookieName, .value: "secret",
            .domain: ".archiveofourown.org", .path: "/"
        ])!
        #expect(AO3Client.challengeCookieHeader(from: [authCookie]) == nil)
        #expect(AO3Client.challengeCookieHeader(from: []) == nil)
    }

    /// The purge is a structural invariant, not a best-effort cleanup: after it
    /// runs, the auth cookie cannot be read back from the jar for that URL, while
    /// an unrelated cookie in the same jar survives untouched.
    @Test func purgeSessionCookieRemovesOnlyTheAO3AuthCookie() {
        let storage = HTTPCookieStorage.sharedCookieStorage(
            forGroupContainerIdentifier: "AO3ClientPolicyTests-\(UUID().uuidString)"
        )
        let url = URL(string: "https://archiveofourown.org/")!
        let authCookie = HTTPCookie(properties: [
            .name: AO3RequestDefaults.sessionCookieName, .value: "leaked-guest-session",
            .domain: ".archiveofourown.org", .path: "/"
        ])!
        let cloudflareCookie = HTTPCookie(properties: [
            .name: "cf_clearance", .value: "abc123",
            .domain: ".archiveofourown.org", .path: "/"
        ])!
        storage.setCookie(authCookie)
        storage.setCookie(cloudflareCookie)
        #expect(storage.cookies(for: url)?.contains { $0.name == AO3RequestDefaults.sessionCookieName } == true)

        AO3Client.purgeSessionCookie(from: storage, url: url)

        let remaining = storage.cookies(for: url) ?? []
        #expect(!remaining.contains { $0.name == AO3RequestDefaults.sessionCookieName })
        #expect(remaining.contains { $0.name == "cf_clearance" })
    }

    @Test func purgeSessionCookieToleratesANilStorage() {
        // Must not crash/throw when the configuration's cookie storage is nil.
        AO3Client.purgeSessionCookie(from: nil, url: URL(string: "https://archiveofourown.org/")!)
    }

    /// The authenticated coalescer's key must differ per account (and between an
    /// anonymous and an authenticated request to the same URL), so a mid-flight
    /// account switch or logout/login can never hand one session's in-flight
    /// response to another.
    @Test func authCoalescingKeyDiffersAcrossAccountsAndAnonymousScope() {
        let url = URL(string: "https://archiveofourown.org/works/1")!
        let anonymous = AO3Client.authCoalescingKey(url: url, cookieHeader: nil)
        let accountA = AO3Client.authCoalescingKey(url: url, cookieHeader: "_otwarchive_session=aaa")
        let accountB = AO3Client.authCoalescingKey(url: url, cookieHeader: "_otwarchive_session=bbb")
        #expect(anonymous != accountA)
        #expect(anonymous != accountB)
        #expect(accountA != accountB)
    }

    @Test func authCoalescingKeyDiffersAcrossURLsForTheSameAccount() {
        let cookieHeader = "_otwarchive_session=aaa"
        let workURL = URL(string: "https://archiveofourown.org/works/1")!
        let bookmarksURL = URL(string: "https://archiveofourown.org/users/reader/bookmarks")!
        #expect(
            AO3Client.authCoalescingKey(url: workURL, cookieHeader: cookieHeader)
                != AO3Client.authCoalescingKey(url: bookmarksURL, cookieHeader: cookieHeader)
        )
    }

    @Test func anonymousSessionCachesInMemoryButNeverToDisk() {
        // AO3 serves listing pages `Cache-Control: max-age=600, public`, so the
        // cache earns its keep. It must stay memory-only: this app gates mature
        // works behind an obscure/biometric setting, and an on-disk cache of
        // fetched AO3 HTML would quietly write that content out in the clear.
        let cache = AO3Client.makeAnonymousSessionConfiguration().urlCache
        let resolved = try? #require(cache)
        #expect(resolved?.diskCapacity == 0)
        #expect((resolved?.memoryCapacity ?? 0) > 0)
    }

    @Test func anonymousSessionHonorsAO3sOwnCacheHeaders() {
        // Not `.reloadIgnoringLocalCacheData`: the whole point is to respect the
        // freshness window AO3 publishes rather than re-fetching regardless.
        #expect(AO3Client.makeAnonymousSessionConfiguration().requestCachePolicy == .useProtocolCachePolicy)
    }

    @Test func invalidatingDropsWhatTheClientHasActuallyCached() async throws {
        // Pull-to-refresh on every anonymous surface rests on this one call, and
        // until this test existed the body could be deleted outright with all 917
        // tests still green. It asserts against the *live* client's cache, not a
        // fresh configuration, because the failure mode worth catching is
        // `URLSession.configuration` handing back a copy whose `urlCache` is a
        // different object — which would make the call clear a cache nothing reads.
        let cache = try #require(AO3Client.shared.responseCache)
        let url = try #require(URL(string: "https://archiveofourown.org/works/search?page=1"))
        let request = URLRequest(url: url)
        let response = try #require(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Cache-Control": "max-age=600, public"]
        ))
        cache.storeCachedResponse(
            CachedURLResponse(response: response, data: Data("<html></html>".utf8)),
            for: request
        )
        #expect(cache.cachedResponse(for: request) != nil)

        await AO3Client.shared.invalidateCachedResponses()
        #expect(cache.cachedResponse(for: request) == nil)
    }

    /// T-255: a cancelled sweep used to walk the library, and every pass booked a
    /// 0.6 s pacer slot it never used — the next real request (Browse, any screen)
    /// then waited out the whole debt. Cancelled callers must book nothing.
    @Test func cancelledCallersDoNotBorrowPacerTime() async throws {
        let waits = PaceRecorder()
        let config = AO3Client.makeAnonymousSessionConfiguration()
        config.protocolClasses = [PolicyStubProtocol.self]
        let client = AO3Client(
            session: URLSession(configuration: config),
            paceSleep: { await waits.add($0) }
        )

        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            for id in 0..<50 {
                _ = try? await client.getHTML(URL(string: "https://archiveofourown.org/works/\(id)")!)
            }
        }.value
        await waits.reset()

        _ = try await client.getHTML(URL(string: "https://archiveofourown.org/media")!)
        let worstWait = await waits.all.max() ?? 0
        #expect(worstWait <= 0.6)
    }

    /// Same debt through an uncoalesced path: `getHTML` above is stopped by the
    /// coalescer first, so only this one proves `pace()` itself refuses a
    /// cancelled caller (EPUB downloads and write POSTs run in the caller's task).
    @Test func cancelledDownloadsDoNotBorrowPacerTime() async throws {
        let waits = PaceRecorder()
        let config = AO3Client.makeAnonymousSessionConfiguration()
        config.protocolClasses = [PolicyStubProtocol.self]
        let client = AO3Client(
            session: URLSession(configuration: config),
            paceSleep: { await waits.add($0) }
        )

        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            for id in 0..<50 {
                _ = try? await client.downloadEPUB(workID: id)
            }
        }.value
        await waits.reset()

        _ = try await client.getHTML(URL(string: "https://archiveofourown.org/media")!)
        let worstWait = await waits.all.max() ?? 0
        #expect(worstWait <= 0.6)
    }

    @Test func aCancelledLoadIsNeverRetried() {
        // URLSession reports a cancelled load as URLError.cancelled. It must not
        // be in the transient set, or cancelling a search would spend two extra
        // paced request slots retrying work nobody is waiting for.
        #expect(AO3Client.retryDelay(for: URLError(.cancelled), attempt: 1) == nil)
    }
}

private actor PaceRecorder {
    private(set) var all: [TimeInterval] = []
    func add(_ wait: TimeInterval) { all.append(wait) }
    func reset() { all = [] }
}

/// Answers every load locally with a 200, so no test request leaves the process.
private final class PolicyStubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("<html></html>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
