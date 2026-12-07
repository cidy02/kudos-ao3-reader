import Foundation
import Synchronization
import Testing
@testable import Kudos

/// Local stand-in for `URLSession` used only by `AO3HitReporterTests`.
/// Never contacts live AO3.
private final class AO3HitReporterStubProtocol: URLProtocol, @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let method: String?
        let url: URL?
        let userAgent: String?
        let accept: String?
        let requestedWith: String?
        let csrfToken: String?
        let origin: String?
        let referer: String?
        let cookie: String?
        let preparedWriteSession: String?
        let handlesCookies: Bool
        let body: Data
    }

    struct StubResponse: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private struct State: Sendable {
        var requests: [RecordedRequest] = []
        var handler: @Sendable (URLRequest) -> StubResponse = { _ in
            StubResponse(status: 200, headers: [:], body: Data())
        }
    }

    private static let state = Mutex(State())

    static func reset(
        handler: @escaping @Sendable (URLRequest) -> StubResponse
    ) {
        state.withLock {
            $0.requests = []
            $0.handler = handler
        }
    }

    static func recorded() -> [RecordedRequest] {
        state.withLock(\.requests)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private static func bodyData(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(buffer, count: count)
        }
        return data
    }

    override func startLoading() {
        let recorded = RecordedRequest(
            method: request.httpMethod,
            url: request.url,
            userAgent: request.value(forHTTPHeaderField: "User-Agent"),
            accept: request.value(forHTTPHeaderField: "Accept"),
            requestedWith: request.value(forHTTPHeaderField: "X-Requested-With"),
            csrfToken: request.value(forHTTPHeaderField: "X-CSRF-Token"),
            origin: request.value(forHTTPHeaderField: "Origin"),
            referer: request.value(forHTTPHeaderField: "Referer"),
            cookie: request.value(forHTTPHeaderField: "Cookie"),
            preparedWriteSession: request.value(
                forHTTPHeaderField: AO3Client.preparedWriteSessionHeader
            ),
            handlesCookies: request.httpShouldHandleCookies,
            body: Self.bodyData(of: request)
        )
        let handler = Self.state.withLock { state -> @Sendable (URLRequest) -> StubResponse in
            state.requests.append(recorded)
            return state.handler
        }

        let stub = handler(request)
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: stub.status,
                  httpVersion: "HTTP/1.1",
                  headerFields: stub.headers
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
@MainActor
struct AO3HitReporterTests {
    private func makeAuth() -> AO3AuthService {
        AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
    }

    private func makeClient(
        nextAllowedRequestAt: Date = .distantPast,
        paceSleep: @escaping @Sendable (TimeInterval) async throws -> Void = { _ in }
    ) -> AO3Client {
        let config = AO3Client.makeAnonymousSessionConfiguration()
        config.protocolClasses = [AO3HitReporterStubProtocol.self]
        return AO3Client(
            session: URLSession(configuration: config),
            nextAllowedRequestAt: nextAllowedRequestAt,
            paceSleep: paceSleep
        )
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "AO3HitReporterTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func installHappyPathStub(
        token: String = "csrf-tok-42",
        setSessionCookie: String? = "guest-sess-1"
    ) {
        AO3HitReporterStubProtocol.reset { request in
            if request.url?.path == "/token_dispenser.json" {
                var headers = ["Content-Type": "application/json; charset=utf-8"]
                if let setSessionCookie {
                    headers["Set-Cookie"] =
                        "\(AO3RequestDefaults.sessionCookieName)=\(setSessionCookie); path=/; HttpOnly; Secure"
                }
                return .init(
                    status: 200,
                    headers: headers,
                    body: Data(#"{"token":"\#(token)"}"#.utf8)
                )
            }
            return .init(status: 200, headers: [:], body: Data())
        }
    }

    @Test func signedOutReportFetchesTokenThenPostsHitWithMintedSessionCookie() async throws {
        installHappyPathStub(token: "guest-csrf-1", setSessionCookie: "guest-sess-1")
        let client = makeClient()
        let reporter = AO3HitReporter(client: client, defaults: makeIsolatedDefaults())
        let auth = makeAuth()

        let accepted = await reporter.reportHit(workID: 42, auth: auth)

        #expect(accepted)
        let hits = AO3HitReporterStubProtocol.recorded()
        #expect(hits.count == 2)

        let tokenReq = try #require(hits.first)
        #expect(tokenReq.method == "GET")
        #expect(tokenReq.url?.absoluteString == "https://archiveofourown.org/token_dispenser.json")
        #expect(tokenReq.userAgent == AO3RequestDefaults.userAgent(feature: .hitCounts))
        #expect(tokenReq.accept == "application/json")
        #expect(tokenReq.requestedWith == "XMLHttpRequest")
        #expect(tokenReq.handlesCookies == false)
        #expect(tokenReq.preparedWriteSession == nil)

        let postReq = try #require(hits.last)
        #expect(postReq.method == "POST")
        #expect(postReq.url?.absoluteString == "https://archiveofourown.org/works/42/hit_count.json")
        #expect(postReq.userAgent == AO3RequestDefaults.userAgent(feature: .hitCounts))
        #expect(postReq.csrfToken == "guest-csrf-1")
        #expect(postReq.accept == "application/json")
        #expect(postReq.requestedWith == "XMLHttpRequest")
        #expect(postReq.origin == "https://archiveofourown.org")
        #expect(postReq.referer == "https://archiveofourown.org/works/42")
        #expect(postReq.cookie == "\(AO3RequestDefaults.sessionCookieName)=guest-sess-1")
        #expect(postReq.body.isEmpty)
        #expect(postReq.handlesCookies == false)
        #expect(postReq.preparedWriteSession == nil)

        // The minted guest session cookie must never leak into the ambient cookie jar.
        let jarCookies = await client.session.configuration.httpCookieStorage?
            .cookies(for: AO3HitReporter.tokenDispenserURL) ?? []
        #expect(!jarCookies.contains { $0.name == AO3RequestDefaults.sessionCookieName })
    }

    @Test func signedInReportSendsAuthCookieAndMergesRefreshedSessionCookie() async throws {
        installHappyPathStub(token: "auth-csrf-99", setSessionCookie: "rotated-alice")
        let client = makeClient()
        let reporter = AO3HitReporter(client: client, defaults: makeIsolatedDefaults())
        let auth = makeAuth()
        await auth.login(username: "alice", password: "pw")

        let accepted = await reporter.reportHit(workID: 99, auth: auth)

        #expect(accepted)
        let hits = AO3HitReporterStubProtocol.recorded()
        #expect(hits.count == 2)
        let tokenReq = try #require(hits.first)
        let postReq = try #require(hits.last)
        #expect(tokenReq.cookie?.contains("\(AO3RequestDefaults.sessionCookieName)=") == true)
        #expect(postReq.cookie?.contains("\(AO3RequestDefaults.sessionCookieName)=rotated-alice") == true)
        #expect(postReq.csrfToken == "auth-csrf-99")
    }

    @Test func settingDefaultsOnAndOffSendsZeroRequests() async {
        installHappyPathStub()
        let defaults = makeIsolatedDefaults()
        #expect(AO3HitReporter.isEnabled(defaults))

        defaults.set(false, forKey: AO3HitReporter.enabledKey)
        #expect(!AO3HitReporter.isEnabled(defaults))

        let reporter = AO3HitReporter(client: makeClient(), defaults: defaults)
        let auth = makeAuth()

        let skipped = await reporter.reportHit(workID: 42, auth: auth)
        #expect(!skipped)
        #expect(AO3HitReporterStubProtocol.recorded().isEmpty)

        // Turning the toggle back on must still allow reporting (OFF did not spend the slot).
        defaults.set(true, forKey: AO3HitReporter.enabledKey)
        let sent = await reporter.reportHit(workID: 42, auth: auth)
        #expect(sent)
        #expect(AO3HitReporterStubProtocol.recorded().count == 2)
    }

    @Test func secondReportForSameWorkInSessionSendsZeroRequests() async {
        installHappyPathStub()
        let client = makeClient(
            nextAllowedRequestAt: Date().addingTimeInterval(60),
            paceSleep: { _ in await Task.yield() }
        )
        let reporter = AO3HitReporter(client: client, defaults: makeIsolatedDefaults())
        let auth = makeAuth()

        #expect(await reporter.reportHit(workID: 42, auth: auth))
        #expect(AO3HitReporterStubProtocol.recorded().count == 2)

        // Repeat for the same work in the same auth scope → zero requests.
        #expect(!(await reporter.reportHit(workID: 42, auth: auth)))
        #expect(AO3HitReporterStubProtocol.recorded().count == 2)

        // Overlapping concurrent calls for one work → only one GET + one POST.
        async let first = reporter.reportHit(workID: 77, auth: auth)
        async let second = reporter.reportHit(workID: 77, auth: auth)
        let outcomes = await (first, second)
        #expect((outcomes.0 && !outcomes.1) || (!outcomes.0 && outcomes.1))
        #expect(AO3HitReporterStubProtocol.recorded().count == 4)

        // A different work in the same scope reports once.
        #expect(await reporter.reportHit(workID: 43, auth: auth))
        #expect(AO3HitReporterStubProtocol.recorded().count == 6)

        // Same work under a different auth scope reports once, then dedupes again.
        await auth.login(username: "alice", password: "pw")
        #expect(await reporter.reportHit(workID: 42, auth: auth))
        #expect(AO3HitReporterStubProtocol.recorded().count == 8)
        #expect(!(await reporter.reportHit(workID: 42, auth: auth)))
        #expect(AO3HitReporterStubProtocol.recorded().count == 8)
    }

    @Test func signedInAuthorViewingOwnWorkSendsZeroRequests() async throws {
        installHappyPathStub()
        let reporter = AO3HitReporter(client: makeClient(), defaults: makeIsolatedDefaults())
        let auth = makeAuth()
        await auth.login(username: "alice", password: "pw")

        let ownIdentity = AO3AuthorIdentity(
            route: try #require(AO3AuthorRoute(username: "Alice", pseud: nil))
        )
        let skipped = await reporter.reportHit(
            workID: 42, auth: auth, authorIdentities: [ownIdentity]
        )
        #expect(!skipped)
        #expect(AO3HitReporterStubProtocol.recorded().isEmpty)

        // Someone else's work still reports.
        let otherIdentity = AO3AuthorIdentity(
            route: try #require(AO3AuthorRoute(username: "bob", pseud: nil))
        )
        let sent = await reporter.reportHit(
            workID: 42, auth: auth, authorIdentities: [otherIdentity]
        )
        #expect(sent)
        #expect(AO3HitReporterStubProtocol.recorded().count == 2)
    }

    @Test func failuresAreSilentAndNeverRetried() async {
        let auth = makeAuth()

        // Token GET failures: 500, 429, and malformed JSON → 1 GET, 0 retries, 0 POSTs.
        let tokenFailures: [(status: Int, body: String)] = [
            (500, "error"),
            (429, "slow down"),
            (200, #"{"token":"   "}"#),
            (200, "not-json")
        ]
        for (index, failure) in tokenFailures.enumerated() {
            AO3HitReporterStubProtocol.reset { _ in
                .init(status: failure.status, headers: [:], body: Data(failure.body.utf8))
            }
            let reporter = AO3HitReporter(client: makeClient(), defaults: makeIsolatedDefaults())
            let ok = await reporter.reportHit(workID: 100 + index, auth: auth)
            #expect(!ok)
            let hits = AO3HitReporterStubProtocol.recorded()
            #expect(hits.count == 1)
            #expect(hits.first?.method == "GET")
        }

        // POST failures: 500, 429, 403 (REQUEST_FROM_BOT), 422 (CSRF), 307 → 1 GET + 1 POST, 0 retries.
        for (index, postStatus) in [500, 429, 403, 422, 307].enumerated() {
            AO3HitReporterStubProtocol.reset { request in
                if request.url?.path == "/token_dispenser.json" {
                    return .init(status: 200, headers: [:], body: Data(#"{"token":"tok"}"#.utf8))
                }
                return .init(status: postStatus, headers: [:], body: Data())
            }
            let reporter = AO3HitReporter(client: makeClient(), defaults: makeIsolatedDefaults())
            let ok = await reporter.reportHit(workID: 200 + index, auth: auth)
            #expect(!ok)
            let hits = AO3HitReporterStubProtocol.recorded()
            #expect(hits.count == 2)
            #expect(hits[0].method == "GET")
            #expect(hits[1].method == "POST")
        }
    }

    @Test func maintenanceHoldSuppressesRequestsAndMaintenanceResponseStartsHold() async {
        let maintenanceHTML = Data("<h2>The archive is down for maintenance.</h2>".utf8)
        AO3HitReporterStubProtocol.reset { _ in
            .init(status: 418, headers: [:], body: maintenanceHTML)
        }
        let client = makeClient()
        let reporter = AO3HitReporter(client: client, defaults: makeIsolatedDefaults())
        let auth = makeAuth()

        // Existing hold (from another request) → zero requests sent by reportHit.
        _ = try? await client.getHTML(URL(string: "https://archiveofourown.org/works/1")!)
        #expect(AO3HitReporterStubProtocol.recorded().count == 1)
        #expect(!(await reporter.reportHit(workID: 42, auth: auth)))
        #expect(AO3HitReporterStubProtocol.recorded().count == 1)

        // Maintenance on token_dispenser starts the hold: 0 POSTs, and next work sends 0 requests.
        AO3HitReporterStubProtocol.reset { _ in
            .init(status: 418, headers: [:], body: maintenanceHTML)
        }
        let freshReporter = AO3HitReporter(client: makeClient(), defaults: makeIsolatedDefaults())
        #expect(!(await freshReporter.reportHit(workID: 50, auth: auth)))
        #expect(AO3HitReporterStubProtocol.recorded().count == 1)
        #expect(!(await freshReporter.reportHit(workID: 51, auth: auth)))
        #expect(AO3HitReporterStubProtocol.recorded().count == 1)
    }

    @Test func sessionGenerationChangeDuringPaceAbortsWithoutDispatching() async {
        // Case A: logout during token GET's pace() wait → 0 requests on the wire.
        installHappyPathStub()
        let authA = makeAuth()
        await authA.login(username: "alice", password: "pw")
        let clientA = makeClient(
            nextAllowedRequestAt: Date().addingTimeInterval(60),
            paceSleep: { _ in
                await authA.logout()
            }
        )
        let reporterA = AO3HitReporter(client: clientA, defaults: makeIsolatedDefaults())
        #expect(!(await reporterA.reportHit(workID: 42, auth: authA)))
        #expect(AO3HitReporterStubProtocol.recorded().isEmpty)

        // Case B: token GET succeeds, logout happens during POST's pace() wait → 1 GET, 0 POSTs.
        installHappyPathStub()
        let authB = makeAuth()
        await authB.login(username: "alice", password: "pw")
        let paceCalls = Mutex(0)
        let clientB = makeClient(
            nextAllowedRequestAt: Date().addingTimeInterval(60),
            paceSleep: { _ in
                let call = paceCalls.withLock { count -> Int in
                    count += 1
                    return count
                }
                if call == 2 {
                    await authB.logout()
                }
            }
        )
        let reporterB = AO3HitReporter(client: clientB, defaults: makeIsolatedDefaults())
        #expect(!(await reporterB.reportHit(workID: 42, auth: authB)))
        let hitsB = AO3HitReporterStubProtocol.recorded()
        #expect(hitsB.count == 1)
        #expect(hitsB.first?.method == "GET")
    }

    @Test func invalidWorkIDAndFeatureTagContract() async {
        installHappyPathStub()
        let reporter = AO3HitReporter(client: makeClient(), defaults: makeIsolatedDefaults())
        let auth = makeAuth()

        #expect(!(await reporter.reportHit(workID: 0, auth: auth)))
        #expect(!(await reporter.reportHit(workID: -7, auth: auth)))
        #expect(AO3HitReporterStubProtocol.recorded().isEmpty)

        #expect(AO3AutomatedFeature.hitCounts.token == "feature=hit-counts")
        #expect(
            AO3RequestDefaults.userAgent(feature: .hitCounts)
                .contains("feature=hit-counts")
        )
    }
}
