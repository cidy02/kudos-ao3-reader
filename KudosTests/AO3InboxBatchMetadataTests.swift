import Foundation
import Testing
@testable import Kudos

private actor InboxLookupLog {
    private(set) var batches: [[Int]] = []
    private(set) var singles: [Int] = []

    func batch(_ ids: [Int]) { batches.append(ids) }
    func single(_ id: Int) { singles.append(id) }
}

/// Inbox work context hydration: one signed-in id search for the visible works,
/// a work page only for works the search did not return. Titles and names are
/// invented.
@MainActor
@Suite(.serialized)
struct AO3InboxBatchMetadataTests {
    private static func makeAuthService() -> AO3AuthService {
        AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
    }

    nonisolated private static func context(_ id: Int) -> AO3CommentsWorkContext {
        AO3CommentsWorkContext(
            title: "Orchard Letters \(id)", authors: ["quillwren"],
            fandoms: ["Original Work"], rating: "General Audiences", chapters: "2/5"
        )
    }

    private func makeModel(
        log: InboxLookupLog,
        searchable: Set<Int>,
        searchError: Error? = nil
    ) -> AO3InboxModel {
        AO3InboxModel(
            workContextLoader: { id, _ in
                await log.single(id)
                return Self.context(id)
            },
            batchContextLoader: { ids, _ in
                await log.batch(ids)
                if let searchError { throw searchError }
                var found: [Int: AO3CommentsWorkContext] = [:]
                for id in ids where searchable.contains(id) { found[id] = Self.context(id) }
                return found
            }
        )
    }

    private func signedIn() async -> AO3AuthService {
        let auth = Self.makeAuthService()
        await auth.login(username: "harbourlight", password: "password")
        return auth
    }

    @Test func visibleWorksShareOneSearchAndOnlyMissesFetchTheirPage() async {
        let auth = await signedIn()
        let log = InboxLookupLog()
        let model = makeModel(log: log, searchable: [301, 302])
        model.syncAuthenticationContext(auth: auth)

        await model.enrichVisibleWorkContexts(
            workIDs: [301, 302, 303, 301], seededContexts: [:], auth: auth
        )

        #expect(await log.batches == [[301, 302, 303]])
        #expect(await log.singles == [303])
        for id in [301, 302, 303] {
            #expect(model.workContext(for: id)?.title == "Orchard Letters \(id)")
        }
    }

    @Test func aStopFromTheSearchSendsNoWorkPages() async {
        let auth = await signedIn()
        let log = InboxLookupLog()
        let model = makeModel(log: log, searchable: [], searchError: AO3Error.rateLimited(retryAfter: nil))
        model.syncAuthenticationContext(auth: auth)

        await model.enrichVisibleWorkContexts(workIDs: [311, 312], seededContexts: [:], auth: auth)

        #expect(await log.batches.count == 1)
        #expect(await log.singles.isEmpty)
    }

    @Test func aServerErrorFromTheSearchSendsNoWorkPages() async {
        let auth = await signedIn()
        let log = InboxLookupLog()
        let model = makeModel(log: log, searchable: [], searchError: AO3Error.server(status: 502))
        model.syncAuthenticationContext(auth: auth)

        await model.enrichVisibleWorkContexts(workIDs: [331, 332], seededContexts: [:], auth: auth)

        #expect(await log.batches.count == 1)
        #expect(await log.singles.isEmpty)
    }

    @Test func anUnreadableSearchFallsBackToWorkPages() async {
        let auth = await signedIn()
        let log = InboxLookupLog()
        let model = makeModel(log: log, searchable: [], searchError: AO3Error.parse)
        model.syncAuthenticationContext(auth: auth)

        await model.enrichVisibleWorkContexts(workIDs: [321, 322], seededContexts: [:], auth: auth)

        #expect(await log.singles == [321, 322])
    }

    @Test func oneWorkSkipsTheSearch() async {
        let auth = await signedIn()
        let log = InboxLookupLog()
        let model = makeModel(log: log, searchable: [331])
        model.syncAuthenticationContext(auth: auth)

        await model.enrichVisibleWorkContexts(workIDs: [331], seededContexts: [:], auth: auth)

        #expect(await log.batches.isEmpty)
        #expect(await log.singles == [331])
    }

    @Test func seededCompleteContextsAreNotLookedUp() async {
        let auth = await signedIn()
        let log = InboxLookupLog()
        let model = makeModel(log: log, searchable: [342, 343])
        model.syncAuthenticationContext(auth: auth)

        await model.enrichVisibleWorkContexts(
            workIDs: [341, 342, 343], seededContexts: [341: Self.context(341)], auth: auth
        )

        #expect(await log.batches == [[342, 343]])
        #expect(await log.singles.isEmpty)
    }

    @Test func searchBlurbsBecomeContextsForRequestedIDsOnly() {
        var blurb = AO3WorkSummary.subscription(id: 351, title: "Tidewater Hymns", authors: ["saltmarsh"])
        blurb.fandoms = ["Original Work"]
        blurb.rating = "Teen And Up Audiences"
        blurb.chapters = "3/3"
        let stray = AO3WorkSummary.subscription(id: 999, title: "Other", authors: ["someone"])

        let contexts = AO3InboxModel.contexts(from: [blurb, stray], requested: [351, 352])

        #expect(Set(contexts.keys) == [351])
        #expect(contexts[351]?.needsSummaryEnrichment == false)
        #expect(contexts[351]?.authors == ["saltmarsh"])
    }
}
