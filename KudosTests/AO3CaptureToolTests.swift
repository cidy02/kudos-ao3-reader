import Foundation
import Synchronization
import Testing
import XCTest
@testable import Kudos

/// T-686: the writers' fixture capture, offline. Every request here goes to
/// `AO3CaptureStubProtocol`, never to AO3; the live case is `AO3LiveCaptureTests`.
@Suite(.serialized)
struct AO3CaptureToolTests {
    private static let workURL = URL(string: "https://archiveofourown.org/works/1")!
    private static let pinsTSV = """
    # comment
    area\tswift files\totwarchive paths\tpinned commit\tnote
    work-page\ta.swift\tapp/views/works/show.html.erb\t452391b648f2fb06b55c36133812449747634504\tnote
    series\tb.swift\tapp/views/series/show.html.erb\t1111111111111111111111111111111111111111\tnote
    """

    private static func stubClient(waits: CaptureWaitRecorder? = nil, now: Date = Date()) -> AO3Client {
        let config = AO3Client.makeAnonymousSessionConfiguration()
        config.protocolClasses = [AO3CaptureStubProtocol.self]
        return AO3Client(
            session: URLSession(configuration: config),
            paceSleep: { wait in await waits?.add(wait) },
            clock: { now }
        )
    }

    /// A fresh folder outside any repository, removed by the caller.
    private static func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ao3-capture-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func plan(
        _ entries: [AO3FixtureCaptureEntry],
        in destination: URL,
        force: Bool = false,
        now: Date = Date()
    ) throws -> AO3FixtureCapturePlan {
        try AO3FixtureCapturePlan(
            request: AO3FixtureCaptureRequest(entries: entries, force: force, destination: destination),
            repositoryRoot: nil,
            now: now
        )
    }

    private static func entry(_ name: String, _ address: String, method: String = "GET") -> AO3FixtureCaptureEntry {
        AO3FixtureCaptureEntry(name: name, url: URL(string: address)!, method: method)
    }

    // MARK: Refusals, before any request

    @Test func aPostIsRefusedBeforeAnyRequest() async throws {
        AO3CaptureStubProtocol.reset()
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(throws: AO3FixtureCaptureError.methodNotAllowed("POST")) {
            try Self.plan([Self.entry("work", Self.workURL.absoluteString, method: "POST")], in: folder)
        }
        await #expect(throws: AO3FixtureCaptureError.methodNotAllowed("POST")) {
            _ = try await Self.stubClient().fixtureCapturePage(Self.workURL, method: "POST")
        }
        #expect(AO3CaptureStubProtocol.recorded().isEmpty)
    }

    /// The app's general allow-list takes `*.archiveofourown.org`; the capture takes AO3 itself only.
    @Test func anotherHostIsRefusedBeforeAnyRequest() async throws {
        AO3CaptureStubProtocol.reset()
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let addresses = [
            "https://example.com/works/1",
            "https://www.archiveofourown.org/works/1",
            "https://archiveofourown.org.evil.example/works/1",
            "http://archiveofourown.org/works/1",
            "https://archiveofourown.org:8443/works/1",
            "https://reader@archiveofourown.org/works/1"
        ]
        for address in addresses {
            let url = try #require(URL(string: address))
            #expect(throws: AO3FixtureCaptureError.hostNotAllowed(address)) {
                try Self.plan([Self.entry("page", address)], in: folder)
            }
            await #expect(throws: AO3FixtureCaptureError.hostNotAllowed(address)) {
                _ = try await Self.stubClient().fixtureCapturePage(url)
            }
        }
        #expect(AO3CaptureStubProtocol.recorded().isEmpty)
    }

    @Test func writeAndAccountPathsAreRefusedBeforeAnyRequest() async throws {
        AO3CaptureStubProtocol.reset()
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refused: [(address: String, segment: String)] = [
            ("https://archiveofourown.org/works/1/kudos", "kudos"),
            ("https://archiveofourown.org/users/login", "login"),
            ("https://archiveofourown.org/works/1/bookmarks", "bookmarks"),
            ("https://archiveofourown.org/users/someone/bookmarks", "bookmarks"),
            ("https://archiveofourown.org/works/1/comments", "comments"),
            ("https://archiveofourown.org/users/someone/subscriptions", "subscriptions"),
            ("https://archiveofourown.org/users/someone/readings", "readings"),
            ("https://archiveofourown.org/works/1/hit_count.json", "hit_count.json"),
            ("https://archiveofourown.org/works/1/mark_for_later", "mark_for_later"),
            ("https://archiveofourown.org/token_dispenser.json", "token_dispenser.json"),
            // Percent-encoding does not hide a segment.
            ("https://archiveofourown.org/works/1/%6Budos", "kudos")
        ]
        for (address, segment) in refused {
            let url = try #require(URL(string: address))
            #expect(throws: AO3FixtureCaptureError.pathNotAllowed(segment)) {
                try Self.plan([Self.entry("page", address)], in: folder)
            }
            await #expect(throws: AO3FixtureCaptureError.pathNotAllowed(segment)) {
                _ = try await Self.stubClient().fixtureCapturePage(url)
            }
        }
        #expect(throws: AO3FixtureCaptureError.pathNotAllowed("_method")) {
            try Self.plan([Self.entry("page", "https://archiveofourown.org/works/1?_method=post")], in: folder)
        }
        #expect(AO3CaptureStubProtocol.recorded().isEmpty)
        // Public read pages pass.
        for address in [
            "https://archiveofourown.org/works/1",
            "https://archiveofourown.org/works/1/chapters/2?view_adult=true",
            "https://archiveofourown.org/tags/Some%20Tag/works",
            "https://archiveofourown.org/series/3"
        ] {
            try AO3FixtureCapturePolicy.check(method: "GET", url: try #require(URL(string: address)))
        }
    }

    @Test func anEleventhURLIsRefusedBeforeAnyRequest() throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ten = (1 ... 10).map { Self.entry("work-\($0)", "https://archiveofourown.org/works/\($0)") }
        #expect(try Self.plan(ten, in: folder).entries.count == 10)
        let eleven = ten + [Self.entry("work-11", "https://archiveofourown.org/works/11")]
        #expect(throws: AO3FixtureCapturePlanError.tooManyURLs(11)) {
            try Self.plan(eleven, in: folder)
        }
    }

    @Test func aCapturePathInsideTheRepositoryIsRefused() throws {
        let fakeRoot = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: fakeRoot) }
        let inside = fakeRoot.appendingPathComponent("KudosTests/Fixtures", isDirectory: true)
        let request = AO3FixtureCaptureRequest(
            entries: [Self.entry("work", Self.workURL.absoluteString)], force: false, destination: inside
        )
        let insideTarget = inside.standardizedFileURL.resolvingSymlinksInPath().path
        #expect(throws: AO3FixtureCapturePlanError.destinationInsideRepository(insideTarget)) {
            try AO3FixtureCapturePlan(request: request, repositoryRoot: fakeRoot, now: Date())
        }
        // The checkout itself, whatever folder it was cloned to.
        let repoRequest = AO3FixtureCaptureRequest(
            entries: request.entries, force: false, destination: fakeRoot
        )
        #expect(throws: AO3FixtureCapturePlanError.destinationInsideRepository(
            fakeRoot.standardizedFileURL.resolvingSymlinksInPath().path
        )) {
            try AO3FixtureCapturePlan(request: repoRequest, repositoryRoot: fakeRoot, now: Date())
        }
    }

    /// Any other work tree (another lane, a worktree with a `.git` file) is refused as well.
    @Test func aCapturePathInsideAnyGitWorkTreeIsRefused() throws {
        let tree = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: tree) }
        try Data("gitdir: elsewhere\n".utf8).write(to: tree.appendingPathComponent(".git"))
        let destination = tree.appendingPathComponent("captures", isDirectory: true)
        let target = destination.standardizedFileURL.resolvingSymlinksInPath().path
        #expect(throws: AO3FixtureCapturePlanError.destinationInsideRepository(target)) {
            try Self.plan([Self.entry("work", Self.workURL.absoluteString)], in: destination)
        }
    }

    @Test func savingTheSameNameTwiceInADayNeedsForce() async throws {
        AO3CaptureStubProtocol.reset()
        AO3CaptureStubProtocol.respond(to: Self.workURL, body: Data("<html>one</html>".utf8))
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date()
        let entries = [Self.entry("work", Self.workURL.absoluteString)]

        let first = await AO3FixtureCaptureRunner(client: Self.stubClient(), pins: nil)
            .run(try Self.plan(entries, in: folder, now: now))
        #expect(first.saved.count == 1)
        #expect(throws: AO3FixtureCapturePlanError.alreadyCapturedToday("work")) {
            try Self.plan(entries, in: folder, now: now)
        }
        #expect(try Self.plan(entries, in: folder, force: true, now: now).entries == entries)
        // An earlier day's capture may be replaced without force.
        #expect(try Self.plan(entries, in: folder, now: now.addingTimeInterval(2 * 24 * 60 * 60)).entries == entries)
    }

    // MARK: Pacing and throttling

    /// Through the client's own pacer seam (`paceSleep` under a frozen clock): the second
    /// capture waits out the 0.6 s gap after the first.
    @Test func twoCapturesGoThroughTheClientsPacer() async throws {
        AO3CaptureStubProtocol.reset()
        let second = URL(string: "https://archiveofourown.org/works/2")!
        AO3CaptureStubProtocol.respond(to: Self.workURL, body: Data("<html>1</html>".utf8))
        AO3CaptureStubProtocol.respond(to: second, body: Data("<html>2</html>".utf8))
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let waits = CaptureWaitRecorder()

        let report = await AO3FixtureCaptureRunner(client: Self.stubClient(waits: waits), pins: nil).run(
            try Self.plan(
                [Self.entry("one", Self.workURL.absoluteString), Self.entry("two", second.absoluteString)],
                in: folder
            )
        )

        #expect(report.stop == nil)
        #expect(report.saved.map(\.name) == ["one", "two"])
        let recorded = await waits.values
        #expect(recorded.count == 1)
        #expect(abs((recorded.first ?? 0) - 0.6) < 0.001)
        #expect(AO3CaptureStubProtocol.recorded().map(\.url) == [Self.workURL, second])
    }

    @Test func a429WritesNothingStopsTheRunAndReportsRetryAfter() async throws {
        for status in [429, 503] {
            AO3CaptureStubProtocol.reset()
            AO3CaptureStubProtocol.respond(
                to: Self.workURL, status: status, headers: ["Retry-After": "120"], body: Data("busy".utf8)
            )
            let later = URL(string: "https://archiveofourown.org/works/2")!
            AO3CaptureStubProtocol.respond(to: later, body: Data("<html>2</html>".utf8))
            let folder = try Self.scratchFolder()
            defer { try? FileManager.default.removeItem(at: folder) }

            let report = await AO3FixtureCaptureRunner(client: Self.stubClient(), pins: nil).run(
                try Self.plan(
                    [Self.entry("busy", Self.workURL.absoluteString), Self.entry("later", later.absoluteString)],
                    in: folder
                )
            )

            #expect(report.saved.isEmpty)
            let stop = try #require(report.stop)
            #expect(stop.name == "busy")
            let expected = AO3FixtureCaptureError.throttled(status: status, retryAfter: "120")
            #expect(stop.error as? AO3FixtureCaptureError == expected)
            #expect(stop.message.contains("Retry-After: 120"))
            // Sent once, never retried, and the run did not go on to the next page.
            #expect(AO3CaptureStubProtocol.recorded().map(\.url) == [Self.workURL])
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
    }

    // MARK: What is saved

    @Test func theSavedHTMLIsByteIdenticalToTheResponseBody() async throws {
        AO3CaptureStubProtocol.reset()
        // Invalid UTF-8, a NUL, CRLF and a BOM: anything that decoding to text would change.
        var body = Data([0xEF, 0xBB, 0xBF])
        body.append(Data("<!DOCTYPE html>\r\n<p>caf".utf8))
        body.append(contentsOf: [0xE9, 0xFF, 0xFE, 0x00])
        body.append(Data("</p>\r\n".utf8))
        AO3CaptureStubProtocol.respond(to: Self.workURL, body: body)
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let report = await AO3FixtureCaptureRunner(client: Self.stubClient(), pins: nil)
            .run(try Self.plan([Self.entry("work", Self.workURL.absoluteString)], in: folder))

        let saved = try #require(report.saved.first)
        #expect(saved.htmlURL == folder.appendingPathComponent("work.html"))
        #expect(try Data(contentsOf: saved.htmlURL) == body)
    }

    @Test func theSidecarHasTheRequiredFieldsAndNoCookieOrContactAddress() async throws {
        AO3CaptureStubProtocol.reset()
        let body = Data("<html>work</html>".utf8)
        AO3CaptureStubProtocol.respond(
            to: Self.workURL,
            headers: [
                "Content-Type": "text/html; charset=utf-8",
                "Set-Cookie": "_otwarchive_session=secret-session; path=/; HttpOnly",
                "Cache-Control": "max-age=600, public"
            ],
            body: body
        )
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let capturedAt = Date(timeIntervalSince1970: 1_797_000_000)

        let runner = AO3FixtureCaptureRunner(
            client: Self.stubClient(), pins: AO3OtwarchivePins(tsv: Self.pinsTSV), now: { capturedAt }
        )
        let report = await runner.run(try Self.plan([Self.entry("work", Self.workURL.absoluteString)], in: folder))

        let saved = try #require(report.saved.first)
        let json = try Data(contentsOf: saved.sidecarURL)
        let sidecar = try JSONDecoder().decode(AO3FixtureCaptureSidecar.self, from: json)
        #expect(sidecar.name == "work")
        #expect(sidecar.requestedURL == Self.workURL.absoluteString)
        #expect(sidecar.finalURL == Self.workURL.absoluteString)
        #expect(sidecar.capturedAt == ISO8601DateFormatter().string(from: capturedAt))
        #expect(sidecar.httpStatus == 200)
        #expect(sidecar.contentType == "text/html; charset=utf-8")
        #expect(sidecar.retryAfter == nil)
        #expect(sidecar.feature == "feature=fixture-capture")
        #expect(sidecar.otwarchivePin == AO3FixtureCaptureSidecar.Pin(
            area: "work-page", commit: "452391b648f2fb06b55c36133812449747634504"
        ))
        #expect(sidecar.bodyBytes == body.count)

        let text = String(decoding: json, as: UTF8.self)
        for forbidden in ["ookie", "_otwarchive_session", "secret-session", "github.com", "KudosReader", "Mozilla"] {
            #expect(!text.contains(forbidden), "sidecar contains \(forbidden)")
        }
        // Signed out on the wire too: no Cookie header, and the tagged Kudos User-Agent.
        let sent = try #require(AO3CaptureStubProtocol.recorded().first)
        #expect(sent.cookie == nil)
        #expect(sent.method == "GET")
        #expect(sent.userAgent == AO3RequestDefaults.userAgent(feature: .fixtureCapture))
    }

    @Test func aMissingPageIsKeptWithItsStatus() async throws {
        AO3CaptureStubProtocol.reset()
        let body = Data("<html>Error 404</html>".utf8)
        AO3CaptureStubProtocol.respond(to: Self.workURL, status: 404, body: body)
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let report = await AO3FixtureCaptureRunner(client: Self.stubClient(), pins: nil)
            .run(try Self.plan([Self.entry("gone", Self.workURL.absoluteString)], in: folder))

        let saved = try #require(report.saved.first)
        #expect(try Data(contentsOf: saved.htmlURL) == body)
        let sidecar = try JSONDecoder().decode(
            AO3FixtureCaptureSidecar.self, from: Data(contentsOf: saved.sidecarURL)
        )
        #expect(sidecar.httpStatus == 404)
    }

    @Test func pinsComeFromTheTSVByParserArea() throws {
        let pins = AO3OtwarchivePins(tsv: Self.pinsTSV)
        #expect(pins.commits == [
            "work-page": "452391b648f2fb06b55c36133812449747634504",
            "series": "1111111111111111111111111111111111111111"
        ])
        let areas: [(String, String?)] = [
            ("https://archiveofourown.org/works/1", "work-page"),
            ("https://archiveofourown.org/works/1/chapters/2", "work-page"),
            ("https://archiveofourown.org/works/1/navigate", "chapters-navigate"),
            ("https://archiveofourown.org/tags/Some%20Tag/works", "work-blurbs"),
            ("https://archiveofourown.org/works/search?work_search%5Bquery%5D=x", "work-blurbs"),
            ("https://archiveofourown.org/series/3", "series"),
            ("https://archiveofourown.org/users/someone", "author-profile"),
            ("https://archiveofourown.org/tags/Some%20Tag/feed.atom", "tag-feeds"),
            ("https://archiveofourown.org/about", nil)
        ]
        for (address, area) in areas {
            #expect(AO3OtwarchivePins.area(for: try #require(URL(string: address))) == area, "\(address)")
        }
        #expect(pins.pin(for: try #require(URL(string: "https://archiveofourown.org/about"))) == nil)
    }

    // MARK: Skipped unless asked for

    /// `AO3LiveCaptureTests.testCaptureRequestedPages` begins with `requireRequest`, so this is the
    /// skip it reports in every run that does not set the variable (the gate and CI included).
    @Test func theLiveCaptureCaseSkipsWithoutTheVariable() throws {
        #expect(throws: XCTSkip.self) {
            _ = try AO3LiveCaptureTests.requireRequest(environment: [:])
        }
        #expect(throws: XCTSkip.self) {
            _ = try AO3LiveCaptureTests.requireRequest(environment: ["KUDOS_AO3_CAPTURE": "  "])
        }
        let asked = try AO3LiveCaptureTests.requireRequest(environment: [
            "TEST_RUNNER_KUDOS_AO3_CAPTURE": "work-1=https://archiveofourown.org/works/1?view_adult=true",
            "TEST_RUNNER_KUDOS_AO3_CAPTURE_DIR": "/tmp/captures"
        ])
        #expect(asked.entries == [Self.entry("work-1", "https://archiveofourown.org/works/1?view_adult=true")])
        #expect(asked.destination.path == "/tmp/captures")
        #expect(asked.force == false)
    }

    @Test func theDefaultFolderIsKudosAppCapturesInTheMacsHome() throws {
        let request = try #require(try AO3FixtureCaptureRequest(environment: [
            "KUDOS_AO3_CAPTURE": "a=https://archiveofourown.org/works/1 b=https://archiveofourown.org/works/2",
            "KUDOS_AO3_CAPTURE_FORCE": "1",
            "SIMULATOR_HOST_HOME": "/Users/someone"
        ]))
        #expect(request.destination.path == "/Users/someone/Kudos_App/ao3-captures")
        #expect(request.entries.map(\.name) == ["a", "b"])
        #expect(request.force)
        #expect(throws: AO3FixtureCapturePlanError.malformedEntry("https://archiveofourown.org/works/1")) {
            _ = try AO3FixtureCaptureRequest(environment: ["KUDOS_AO3_CAPTURE": "https://archiveofourown.org/works/1"])
        }
    }

    @Test func namesArePlainFileNames() throws {
        for name in ["work-1", "Work_2.v3", "a"] {
            #expect(AO3FixtureCapturePlan.isValidName(name), "\(name)")
        }
        for name in ["", ".hidden", "../up", "a/b", "sp ace", "-dash", "é"] {
            #expect(!AO3FixtureCapturePlan.isValidName(name), "\(name)")
        }
    }
}

private actor CaptureWaitRecorder {
    private(set) var values: [TimeInterval] = []
    func add(_ value: TimeInterval) { values.append(value) }
}

/// Answers each load from `responses` (200 with an empty body when unset) and records what was sent.
private final class AO3CaptureStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated struct Sent: Sendable {
        let url: URL
        let method: String?
        let userAgent: String?
        let cookie: String?
    }

    nonisolated struct Answer: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private static let sent = Mutex<[Sent]>([])
    private static let answers = Mutex<[URL: Answer]>([:])

    static func reset() {
        sent.withLock { $0 = [] }
        answers.withLock { $0 = [:] }
    }

    static func respond(to url: URL, status: Int = 200, headers: [String: String] = [:], body: Data) {
        answers.withLock { $0[url] = Answer(status: status, headers: headers, body: body) }
    }

    static func recorded() -> [Sent] { sent.withLock { $0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.sent.withLock {
            $0.append(Sent(
                url: url,
                method: request.httpMethod,
                userAgent: request.value(forHTTPHeaderField: "User-Agent"),
                cookie: request.value(forHTTPHeaderField: "Cookie")
            ))
        }
        let answer = Self.answers.withLock { $0[url] } ?? Answer(status: 200, headers: [:], body: Data())
        guard let response = HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
