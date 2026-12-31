import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Whole journeys through the app's own code, against the made-up AO3 in
/// `Scripts/ci/fake-ao3`. `Scripts/ci/run-integration.sh` starts it, points
/// AO3's names at this Mac and sets `KUDOS_FAKE_AO3`; everywhere else these
/// are skipped. That script fails when any of them was.
///
/// The app keeps its real https addresses. Nothing here may run before
/// `FakeAO3.begin()` has proved that those reach the made-up AO3.
@Suite(.serialized, .timeLimit(.minutes(5)), .enabled(if: FakeAO3.marker != nil, "needs Scripts/ci/run-integration.sh"))
@MainActor
enum IntegrationSuites {}

/// One journey: an AO3 as new, an iPhone as new, and nothing of either left.
@MainActor
func journey(_ steps: (Phone) async throws -> Void) async throws {
    try await FakeAO3.begin()
    let phone = try Phone()
    do {
        try await steps(phone)
    } catch {
        await phone.wipe()
        throw error
    }
    await phone.wipe()
    // A request the made-up AO3 did not understand proves nothing about the journey.
    for request in try await FakeAO3.requests() {
        #expect(request.unknown != true, "the made-up AO3 has no such page: \(request.method) \(request.path)")
        #expect(request.ignoredFields == nil, "search fields it does not know: \(request.ignoredFields ?? [])")
    }
}

/// Waits for something the app does in its own time.
@MainActor
func eventually(
    _ what: Comment, within limit: Duration = .seconds(30),
    sourceLocation: SourceLocation = #_sourceLocation, _ holds: () async throws -> Bool
) async throws {
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
        if try await holds() { return }
        try await Task.sleep(for: .milliseconds(50))
    }
    try #require(try await holds(), what, sourceLocation: sourceLocation)
}

/// Like `#expect(now == before)`, which doesn't show the values when one of them has to be fetched with `try`.
func expectSame<Value: Equatable>(_ now: Value, _ before: Value, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(now == before, sourceLocation: sourceLocation)
}

// MARK: - The made-up AO3

/// Talks to the made-up AO3's own `/__fake__/` addresses: what it was asked,
/// what it holds now, and what should go wrong next.
@MainActor
enum FakeAO3 {
    /// What this run's server answers to `/__fake__/hello`; nil outside such a run.
    nonisolated static let marker: String? = {
        // xcodebuild passes TEST_RUNNER_* on, and takes the prefix off.
        let environment = ProcessInfo.processInfo.environment
        return environment["KUDOS_FAKE_AO3"] ?? environment["TEST_RUNNER_KUDOS_FAKE_AO3"]
    }()

    nonisolated static let reader = (name: "quill_tester", password: "correct horse 1!")
    /// This one also writes as `night_pen`.
    nonisolated static let twoNames = (name: "two_pens", password: "battery staple 2!")

    nonisolated enum Work {
        static let threeChapters = 910_001
        static let short = 910_002
        static let unfinished = 910_003
        static let adult = 910_004
        static let membersOnly = 910_005
        static let moderated = 910_006
        static let unrated = 910_008
        static let adultInChapters = 910_009
    }

    enum Trouble: String {
        case maintenance
        case rateLimit = "rate-limit"
        case error
        /// The answer breaks off halfway.
        case drop
        /// AO3 does what it was asked, and the line goes dead before it says so.
        case loseAnswer = "lose-answer"
    }

    nonisolated struct Request: Decodable, Sendable {
        let method: String
        let path: String
        let query: [String: String]
        let form: [String: String]
        let cookies: [String]
        /// Seconds since 1970, on the server's clock.
        let at: Double
        let status: Int
        let signedInAs: String?
        let unknown: Bool?
        let ignoredFields: [String]?
    }

    nonisolated struct StoredWork: Decodable, Sendable {
        nonisolated struct StoredComment: Decodable, Sendable {
            let id: Int
            let author: String
            let pseud: String
            let text: String
        }

        let id: Int
        let title: String
        let kudos: [String]
        let comments: [StoredComment]
    }

    private nonisolated struct Greeting: Decodable { let marker: String }
    private nonisolated struct Requests: Decodable { let requests: [Request] }
    private nonisolated struct World: Decodable { let works: [StoredWork] }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // As long as the app waits for AO3. GitHub's Mac has stood still for ten seconds before.
        configuration.timeoutIntervalForRequest = 60
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Stops before the first request unless AO3's names lead to this Mac alone
    /// and this run's own server is what answers there. Then AO3 starts anew.
    static func begin() async throws {
        let expected = try #require(marker)
        for host in ["", "www.", "download.", "media.", "static."].map({ $0 + "archiveofourown.org" }) {
            let found = Set(addresses(of: host))
            let isThisMac = !found.isEmpty && found.isSubset(of: ["127.0.0.1", "::1"])
            try #require(isThisMac, "\(host) leads to \(found), so nothing may be asked of it")
        }
        try #require(try await get(Greeting.self, "hello").marker == expected)
        _ = try await ask("reset")
        await AO3Client.shared.invalidateCachedResponses()
        // What an earlier journey agreed to, such as adult content, isn't agreed to in this one.
        let jar = await AO3Client.shared.session.configuration.httpCookieStorage
        for cookie in jar?.cookies ?? [] { jar?.deleteCookie(cookie) }
        await AO3CookieBridge.clearAO3Cookies()
    }

    static func requests(_ method: String? = nil, _ path: String? = nil) async throws -> [Request] {
        try await get(Requests.self, "requests").requests.filter {
            (method == nil || $0.method == method) && (path == nil || $0.path == path)
        }
    }

    static func work(_ id: Int) async throws -> StoredWork {
        try #require(try await get(World.self, "world").works.first { $0.id == id })
    }

    /// The next `times` requests whose path matches `path` go wrong this way.
    static func go(
        wrong trouble: Trouble, at path: String, method: String? = nil, times: Int = 1, seconds: Int? = nil
    ) async throws {
        var body: [String: Any] = ["kind": trouble.rawValue, "path": path, "times": times]
        body["method"] = method
        body["seconds"] = seconds
        _ = try await ask("fail", body)
    }

    /// Nothing goes wrong any more.
    static func recover() async throws { _ = try await ask("recover") }

    static func postChapter(to id: Int) async throws { _ = try await ask("change", ["add_chapter": id]) }
    static func deleteWork(_ id: Int) async throws { _ = try await ask("change", ["delete_work": id]) }
    static func letPagesBeKept(seconds: Int) async throws { _ = try await ask("change", ["keep_for": seconds]) }
    static func endSessions() async throws { _ = try await ask("change", ["end_sessions": true]) }

    private static func get<Answer: Decodable>(_: Answer.Type, _ action: String) async throws -> Answer {
        try JSONDecoder().decode(Answer.self, from: try await ask(action))
    }

    private static func ask(_ action: String, _ body: [String: Any]? = nil) async throws -> Data {
        var request = URLRequest(url: try #require(URL(string: "https://archiveofourown.org/__fake__/\(action)")))
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        try #require((response as? HTTPURLResponse)?.statusCode == 200, "/__fake__/\(action) failed")
        return data
    }

    private static func addresses(of host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var found: [String] = []
        var next = list
        while let info = next?.pointee {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let failed = getnameinfo(
                info.ai_addr, info.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST
            )
            let bytes = name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            found.append(failed == 0 ? String(bytes: bytes, encoding: .utf8) ?? "?" : "?")
            next = info.ai_next
        }
        return found
    }
}

// MARK: - The iPhone

/// An iPhone with Kudos just installed: a library on disk with the app's whole
/// schema, settings, a place for the session, and a client of its own, so one
/// journey's pauses and caches never reach the next.
@MainActor
final class Phone {
    let defaults: UserDefaults
    let client = AO3Client()
    let vault: CascadingAO3SessionVault
    let folder: URL
    /// What this phone signs its deletes with, so that another one can tell whose they are.
    let signingKey = TombstoneSigning.makePrivateKey()
    private let name: String
    /// Every library this phone opened. SwiftData objects outlive a "relaunch",
    /// and touching one whose container is gone is a crash.
    private var libraries: [ModelContainer] = []

    var library: ModelContainer { libraries[libraries.count - 1] }
    var context: ModelContext { library.mainContext }

    init() throws {
        let name = "kudos-integration-\(UUID().uuidString)"
        self.name = name
        defaults = try #require(UserDefaults(suiteName: name))
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        vault = CascadingAO3SessionVault(
            keychain: KeychainAO3SessionVault(service: name),
            file: FileAO3SessionVault(fileURL: folder.appendingPathComponent("session.json"))
        )
        try openLibrary()
    }

    /// The app is closed and opened again: everything comes back from the disk, so what the app didn't save is lost.
    func relaunch() throws { try openLibrary() }

    /// Runs the steps as this phone. All "phones" are one process with one signing key, which changes hands here.
    func asItself<Answer>(_ steps: () async throws -> Answer) async rethrows -> Answer {
        let before = TombstoneSigning.keyOverride
        TombstoneSigning.keyOverride = signingKey
        defer { TombstoneSigning.keyOverride = before }
        return try await steps()
    }

    /// What scanning the other phone's code does.
    func pair(with other: Phone) {
        #expect(TombstoneTrustStore.add(TombstoneSigning.publicKeyHex(of: other.signingKey), defaults: defaults))
    }

    private func openLibrary() throws {
        let schema = MyApp.sharedModelContainer.schema
        let configuration = ModelConfiguration(schema: schema, url: folder.appendingPathComponent("library.store"))
        libraries.append(try ModelContainer(for: schema, configurations: [configuration]))
    }

    /// The app's own sign-in service, web view and all, that has yet to restore a session.
    func authService() -> AO3AuthService {
        AO3AuthService(
            vault: vault,
            sessionHintStore: UserDefaultsAO3SessionHintStore(defaults: defaults),
            postingPseudStore: UserDefaultsAO3PostingPseudStore(defaults: defaults),
            removalTracker: UserDefaultsAO3SessionRemovalTracker(defaults: defaults)
        )
    }

    func signedIn(as reader: (name: String, password: String) = FakeAO3.reader) async throws -> AO3AuthService {
        // The app gives AO3's sign-in page 25 seconds and then shows it instead. Only a Mac that is too slow for that
        // gets another try, with a web view of its own: the one before still reports the page it stopped, and the app
        // takes that for a failure of the new try.
        var auth = authService()
        var tries: [Duration] = []
        repeat {
            if !tries.isEmpty {
                auth.cancelLogin()
                auth = authService()
            }
            await auth.restoreSession()
            let start = ContinuousClock.now
            await auth.login(username: reader.name, password: reader.password)
            tries.append(ContinuousClock.now - start)
        } while auth.status == .usingFallback && tries.last! > .seconds(24) && tries.count < 3
        if tries.count > 1 { print("SLOW SIGN-IN: \(tries.count) tries, \(tries)") }
        if auth.status != .signedIn(username: reader.name) {
            let asked = try await FakeAO3.requests().suffix(12).map {
                "\($0.method) \($0.path) \($0.status) \($0.signedInAs ?? "signed out") with \($0.cookies)"
            }
            let reason = auth.errorMessage ?? auth.fallbackMessage ?? "no reason given"
            Issue.record("\(auth.status) after \(tries): \(reason). \(asked)")
        }
        try #require(auth.status == .signedIn(username: reader.name))
        return auth
    }

    func works() throws -> [SavedWork] { try context.fetch(FetchDescriptor<SavedWork>()) }

    func work(_ id: Int) throws -> SavedWork { try #require(try works().first { $0.ao3WorkID == id }) }

    /// Taps Download on works, waits, and says how each ended.
    func download(_ ids: Int..., isComplete: Bool = true, with queue: DownloadQueue? = nil) async throws
        -> [DownloadQueue.Status] {
        let queue = queue ?? DownloadQueue()
        queue.enqueue(ids.map { id in
            DownloadQueue.Item(
                id: id, title: "Work \(id)", sourceURL: URL(string: "https://archiveofourown.org/works/\(id)"),
                isComplete: isComplete, seriesURL: ""
            )
        }, into: context)
        try await eventually("the downloads never finished", within: .seconds(90)) { !queue.isRunning }
        return queue.items.map(\.status)
    }

    /// A download queue whose transfers go through this phone's own client, for
    /// journeys where AO3 answers with trouble: the app's shared client keeps
    /// a pause after a maintenance page, and the next journey would sit it out.
    func ownQueue() -> DownloadQueue {
        DownloadQueue(downloadEPUB: { [client] id, onProgress in
            try await client.downloadEPUB(workID: id, onProgress: onProgress)
        })
    }

    /// The store files stay: SwiftData may still hold them, and the simulator goes after the run.
    func wipe() async {
        for work in (try? works()) ?? [] { try? FileManager.default.removeItem(at: work.fileURL) }
        try? vault.delete()
        defaults.removePersistentDomain(forName: name)
        await AO3CookieBridge.clearAO3Cookies()
    }
}
