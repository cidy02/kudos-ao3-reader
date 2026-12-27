import Foundation
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Kudos

/// The router's tab rule reads the app's real Writing folder by default; on a shared simulator that folder can hold
/// documents from a screenshot or a manual run, so these tests use one that never exists.
private let noLocalDocuments = FileManager.default.temporaryDirectory
    .appendingPathComponent("kudos-no-local-documents-\(UUID().uuidString)", isDirectory: true)

@MainActor
struct AppRouterTests {
    @Test func consumingFindMoreKeepsTheCurrentQueue() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let queueID = UUID()
        let route = QueueSearchRoute(searchID: UUID(), queueID: queueID, page: nil)
        router.pendingQueueSearch = route
        #expect(router.consumeQueueSearchRoute()?.id == route.id)
        #expect(router.pendingQueueSearch == nil)
        #expect(router.currentQueueID == queueID)
    }

    @Test func mainTabsFollowTheWritingTabRule() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        #expect(router.mainTabs == [.home, .library, .browse])
        #expect(AppTab.mainTabs(showsWriting: false) == [.home, .library, .browse])
        #expect(AppTab.mainTabs(showsWriting: true) == [.home, .library, .writing, .browse])
        #expect(!AppTab.mainTabs(showsWriting: false).contains(.account))
        #expect(!AppTab.mainTabs(showsWriting: true).contains(.account))
    }

    @Test func legacyAccountRoutesMapToTheirNewHomes() {
        #expect(LegacyAccountRoute.dashboard.destination == .account(.dashboard))
        #expect(LegacyAccountRoute.inbox.destination == .account(.inbox))
        #expect(LegacyAccountRoute.preferences.destination == .account(.preferences))
        #expect(LegacyAccountRoute.settings.destination == .account(.settings))
        #expect(LegacyAccountRoute.works.destination == .writing(.works))
        #expect(LegacyAccountRoute.drafts.destination == .writing(.drafts))
        #expect(LegacyAccountRoute.series.destination == .writing(.series))
        #expect(LegacyAccountRoute.collections.destination == .writing(.collectionsAndChallenges))
        #expect(LegacyAccountRoute.markedForLater.destination == .library(.markedForLater))
        #expect(LegacyAccountRoute.bookmarks.destination == .library(.bookmarks))
        #expect(LegacyAccountRoute.subscriptions.destination == .library(.subscriptions))
        #expect(LegacyAccountRoute.history.destination == .library(.history))
    }

    @Test func legacyMoreOnAO3RouteOpensTheDirectory() {
        #expect(LegacyAccountRoute.moreOnAO3.destination == .account(.moreOnAO3))
    }

    @Test func restoredAccountSelectionMovesToHomeAndPresentsAccount() {
        let restored = AppRouter.restoredSelection(from: AppTab.account.rawValue)
        #expect(restored == .init(tab: .home, presentsAccount: true))

        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.restoreSelection(from: AppTab.account.rawValue)
        #expect(router.selection == .home)
        #expect(router.isPresentingAccount)
    }

    @Test func legacyRouteUpdatesTheOwningTabState() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openLegacyAccountRoute(.drafts)
        #expect(router.selection == .home)
        #expect(router.consumePendingWritingRoute() == .drafts)

        router.evaluateWritingTab(isSignedIn: true, draftCount: 1)
        router.openLegacyAccountRoute(.drafts)
        #expect(router.selection == .writing)
        #expect(router.consumePendingWritingRoute() == .drafts)

        router.openLegacyAccountRoute(.history)
        #expect(router.selection == .library)
        #expect(router.consumePendingLibraryAO3Route() == .history)

        router.openLegacyAccountRoute(.inbox)
        #expect(router.selection == .home)
        #expect(router.isPresentingAccount)
        #expect(router.consumePendingAccountRoute() == .inbox)
    }

    // MARK: - T-513 Writing tab rule

    @Test func writingTabRuleSignedOut() {
        let signedOutWithoutLocalDrafts = WritingTabRule(
            isSignedIn: false,
            workCount: 4,
            seriesCount: 2,
            draftCount: 1,
            hasLocalDrafts: false,
            lastKnownWrites: true,
            alreadyShownThisRun: true
        )
        #expect(signedOutWithoutLocalDrafts.showsWritingTab == false)

        // T-574: local documents on this device keep the Writing tab available offline.
        let signedOutWithLocalDrafts = WritingTabRule(
            isSignedIn: false,
            workCount: nil,
            seriesCount: nil,
            draftCount: nil,
            hasLocalDrafts: true,
            lastKnownWrites: false,
            alreadyShownThisRun: false
        )
        #expect(signedOutWithLocalDrafts.showsWritingTab == true)
    }

    @Test func writingTabRuleSignedInWithNothing() {
        let unseenReader = WritingTabRule(
            isSignedIn: true,
            workCount: 0,
            seriesCount: 0,
            draftCount: 0,
            hasLocalDrafts: false,
            lastKnownWrites: false,
            alreadyShownThisRun: false
        )
        #expect(unseenReader.showsWritingTab == false)

        let formerWriterWithAllZeroCounts = WritingTabRule(
            isSignedIn: true,
            workCount: 0,
            seriesCount: 0,
            draftCount: 0,
            hasLocalDrafts: false,
            lastKnownWrites: true,
            alreadyShownThisRun: false
        )
        #expect(formerWriterWithAllZeroCounts.showsWritingTab == false)
    }

    @Test func writingTabRulePartialZeroCountsKeepLastKnownAnswer() throws {
        // Only a subset of counts is 0 (e.g. Works = 0 while Drafts and Series
        // are still nil/unloaded): must fall back to `lastKnownWrites` rather
        // than hiding or overwriting stored `true` with `false`.
        let partialWriter = WritingTabRule(
            isSignedIn: true,
            workCount: 0,
            seriesCount: nil,
            draftCount: nil,
            hasLocalDrafts: false,
            lastKnownWrites: true,
            alreadyShownThisRun: false
        )
        #expect(partialWriter.showsWritingTab == true)

        let twoZeroCountsStillMissingDrafts = WritingTabRule(
            isSignedIn: true,
            workCount: 0,
            seriesCount: 0,
            draftCount: nil,
            hasLocalDrafts: false,
            lastKnownWrites: true,
            alreadyShownThisRun: false
        )
        #expect(twoZeroCountsStillMissingDrafts.showsWritingTab == true)

        let partialUnseenReader = WritingTabRule(
            isSignedIn: true,
            workCount: 0,
            seriesCount: nil,
            draftCount: nil,
            hasLocalDrafts: false,
            lastKnownWrites: false,
            alreadyShownThisRun: false
        )
        #expect(partialUnseenReader.showsWritingTab == false)

        let suiteName = "AppRouterTests.partialCounts.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WritingTabStateStore(defaults: defaults)
        store.setLastKnownWrites(true, for: "draftonlywriter")

        let router = AppRouter(writingStateStore: store, localDocumentsRoot: noLocalDocuments)
        router.evaluateWritingTab(
            isSignedIn: true,
            username: "draftonlywriter",
            workCount: 0,
            seriesCount: 0,
            draftCount: nil,
            hasLocalDrafts: false
        )
        #expect(router.showsWritingTab == true)
        #expect(store.lastKnownWrites(for: "draftonlywriter") == true)

        // Weak list-count lower bounds (0 without exact) and uncounted author headers
        // are unknown (`nil`), never zero.
        #expect(AO3AccountListCount(itemsOnPage: 0, totalPages: 2).knownCount == nil)
        #expect(AO3AccountListCount(itemsOnPage: 20, totalPages: 2).knownCount == 20)
        #expect(AO3AccountListCount(exact: 0).knownCount == 0)

        let route = try #require(AO3AuthorRoute(username: "draftonlywriter"))
        let uncountedHeader = AO3AuthorHeader(
            identity: AO3AuthorIdentity(route: route),
            pseuds: [],
            fandoms: [],
            subscriptionForm: nil,
            actions: [
                AO3AuthorWebAction(
                    label: "Works",
                    url: route.contentURL(.works),
                    kind: .works
                )
            ],
            recentWorks: [],
            recentSeries: []
        )
        let headerRouter = AppRouter(writingStateStore: store, localDocumentsRoot: noLocalDocuments)
        headerRouter.evaluateWritingTab(
            from: uncountedHeader,
            route: route,
            username: "draftonlywriter",
            isSignedIn: true
        )
        #expect(headerRouter.showsWritingTab == true)
        #expect(store.lastKnownWrites(for: "draftonlywriter") == true)
    }

    @Test func headerWithARecentWorkButNoCountShowsWriting() throws {
        let suiteName = "AppRouterTests.recentWork.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = WritingTabStateStore(defaults: defaults)
        let route = try #require(AO3AuthorRoute(username: "latestonly"))
        let recent = AO3WorkSummary(
            id: 1, title: "Latest", authors: [], authorIdentities: [], fandoms: [], rating: "",
            warnings: [], categories: [], isComplete: true, dateUpdated: "", tags: [], summary: "",
            language: "English", words: 1_000, chapters: "1/1", comments: 0, kudos: 1, bookmarks: 0,
            hits: 10, seriesTitle: nil, seriesURL: nil, seriesPosition: nil
        )
        func header(_ works: [AO3WorkSummary]) -> AO3AuthorHeader {
            AO3AuthorHeader(identity: AO3AuthorIdentity(route: route), pseuds: [], fandoms: [],
                            subscriptionForm: nil, actions: [], recentWorks: works, recentSeries: [])
        }
        // No count and nothing listed: unknown, so a first-seen account stays a reader.
        let reader = AppRouter(writingStateStore: store, localDocumentsRoot: noLocalDocuments)
        reader.evaluateWritingTab(from: header([]), route: route, username: "latestonly", isSignedIn: true)
        #expect(reader.showsWritingTab == false)
        // No count but a work under "Your Latest": the account writes.
        let writer = AppRouter(writingStateStore: store, localDocumentsRoot: noLocalDocuments)
        writer.evaluateWritingTab(from: header([recent]), route: route, username: "latestonly", isSignedIn: true)
        #expect(writer.showsWritingTab == true)
        #expect(store.lastKnownWrites(for: "latestonly") == true)
    }

    @Test func accountSwitchWithoutSignedOutStepReEvaluatesAndMovesSelectionOffWriting() {
        let suiteName = "AppRouterTests.accountSwitch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WritingTabStateStore(defaults: defaults)
        let router = AppRouter(writingStateStore: store, localDocumentsRoot: noLocalDocuments)

        router.evaluateWritingTab(isSignedIn: true, username: "alice", workCount: 2)
        router.selection = .writing
        #expect(router.showsWritingTab == true)
        #expect(router.selection == .writing)

        // Switch directly to a reader account without an intermediate signed-out step.
        router.evaluateWritingTab(
            isSignedIn: true,
            username: "bob",
            workCount: 0,
            seriesCount: 0,
            draftCount: 0,
            hasLocalDrafts: false
        )
        #expect(router.showsWritingTab == false)
        #expect(router.selection == .home)
        #expect(router.mainTabs == [.home, .library, .browse])
        #expect(router.mainTabs.contains(router.selection))
        #expect(store.lastKnownWrites(for: "bob") == false)
        #expect(store.lastKnownWrites(for: "alice") == true)
    }

    @Test func localDraftsAreScopedToTheSignedInAccount() throws {
        let suiteName = "AppRouterTests.scopedLocalDrafts.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WritingTextRecoveryTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let recovery = WritingTextRecovery(directory: tempDir)
        let copyURL = recovery.fileURL(account: "Alice_Writer", target: "work:new", field: "content")
        try recovery.save(
            text: "<p>Alice's local draft</p>",
            original: "",
            to: copyURL
        )

        #expect(recovery.hasLocalDrafts(for: "alice_writer") == true)
        #expect(recovery.hasLocalDrafts(for: "bob_reader") == false)
        #expect(recovery.hasLocalDrafts(for: nil) == false)

        let store = WritingTabStateStore(defaults: defaults)
        let router = AppRouter(writingStateStore: store, recoveryStore: recovery, localDocumentsRoot: noLocalDocuments)

        router.evaluateWritingTab(
            isSignedIn: true,
            username: "bob_reader",
            workCount: 0,
            seriesCount: 0,
            draftCount: 0
        )
        #expect(router.showsWritingTab == false)
        #expect(store.lastKnownWrites(for: "bob_reader") == false)

        router.evaluateWritingTab(
            isSignedIn: true,
            username: "alice_writer",
            workCount: 0,
            seriesCount: 0,
            draftCount: 0
        )
        #expect(router.showsWritingTab == true)
        #expect(store.lastKnownWrites(for: "alice_writer") == true)
    }

    @Test func previewingDoesNotMarkAccountAsWriting() async throws {
        let suiteName = "AppRouterTests.previewNoPersist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WritingTabStateStore(defaults: defaults)
        let router = AppRouter(writingStateStore: store, localDocumentsRoot: noLocalDocuments)
        router.evaluateWritingTab(
            isSignedIn: true,
            username: "alice",
            workCount: 0,
            seriesCount: 0,
            draftCount: 0,
            hasLocalDrafts: false
        )
        #expect(router.showsWritingTab == false)
        #expect(store.lastKnownWrites(for: "alice") == false)

        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "alice", password: "pw")

        let config = AO3Client.makeAnonymousSessionConfiguration()
        config.protocolClasses = [PreviewOnlyStubURLProtocol.self]
        let client = AO3Client(
            session: URLSession(configuration: config),
            nextAllowedRequestAt: .distantPast,
            paceSleep: { _ in }
        )

        let workForm = AO3WorkForm(
            kind: .new,
            workID: nil,
            actionURL: URL(string: "https://archiveofourown.org/works")!,
            httpMethodOverride: nil,
            csrfToken: "w==",
            isDraft: true,
            isPosted: false
        )
        _ = try await auth.previewWork(workForm, using: client)
        #expect(router.showsWritingTab == false)
        #expect(store.lastKnownWrites(for: "alice") == false)

        let chapterForm = AO3ChapterForm(
            workID: 424242,
            chapterID: nil,
            actionURL: AO3Client.chaptersURL(workID: 424242),
            httpMethodOverride: nil,
            csrfToken: "c==",
            content: "<p>Chapter preview</p>"
        )
        _ = try await auth.previewChapter(chapterForm, using: client)
        #expect(router.showsWritingTab == false)
        #expect(store.lastKnownWrites(for: "alice") == false)
    }

    @Test func writingTabRuleWithWork() {
        let rule = WritingTabRule(
            isSignedIn: true,
            workCount: 1,
            seriesCount: 0,
            draftCount: 0,
            hasLocalDrafts: false,
            lastKnownWrites: false,
            alreadyShownThisRun: false
        )
        #expect(rule.showsWritingTab == true)
    }

    @Test func writingTabRuleWithSeries() {
        let rule = WritingTabRule(
            isSignedIn: true,
            workCount: 0,
            seriesCount: 1,
            draftCount: 0,
            hasLocalDrafts: false,
            lastKnownWrites: false,
            alreadyShownThisRun: false
        )
        #expect(rule.showsWritingTab == true)
    }

    @Test func writingTabRuleWithAO3Draft() {
        let rule = WritingTabRule(
            isSignedIn: true,
            workCount: 0,
            seriesCount: 0,
            draftCount: 1,
            hasLocalDrafts: false,
            lastKnownWrites: false,
            alreadyShownThisRun: false
        )
        #expect(rule.showsWritingTab == true)
    }

    @Test func writingTabRuleWithOnlyLocalDraft() {
        let rule = WritingTabRule(
            isSignedIn: true,
            workCount: 0,
            seriesCount: 0,
            draftCount: 0,
            hasLocalDrafts: true,
            lastKnownWrites: false,
            alreadyShownThisRun: false
        )
        #expect(rule.showsWritingTab == true)
    }

    @Test func writingTabRuleOfflineUsesLastKnownAnswer() {
        let offlineWriter = WritingTabRule(
            isSignedIn: true,
            workCount: nil,
            seriesCount: nil,
            draftCount: nil,
            hasLocalDrafts: false,
            lastKnownWrites: true,
            alreadyShownThisRun: false
        )
        #expect(offlineWriter.showsWritingTab == true)

        let offlineReader = WritingTabRule(
            isSignedIn: true,
            workCount: nil,
            seriesCount: nil,
            draftCount: nil,
            hasLocalDrafts: false,
            lastKnownWrites: false,
            alreadyShownThisRun: false
        )
        #expect(offlineReader.showsWritingTab == false)
    }

    @Test func writingTabRuleNeverRemovedWhileOpen() {
        let rule = WritingTabRule(
            isSignedIn: true,
            workCount: 0,
            seriesCount: 0,
            draftCount: 0,
            hasLocalDrafts: false,
            lastKnownWrites: false,
            alreadyShownThisRun: true
        )
        #expect(rule.showsWritingTab == true)

        let suiteName = "AppRouterTests.neverRemoved.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WritingTabStateStore(defaults: defaults)
        let router = AppRouter(writingStateStore: store, localDocumentsRoot: noLocalDocuments)
        #expect(router.mainTabs == [.home, .library, .browse])

        router.evaluateWritingTab(isSignedIn: true, username: "saltwindow", workCount: 1)
        #expect(router.showsWritingTab == true)
        #expect(router.mainTabs == [.home, .library, .writing, .browse])
        #expect(store.lastKnownWrites(for: "saltwindow") == true)

        // Deleting the last work/draft while open keeps the tab for this run,
        // while updating the stored answer to false for the next launch.
        router.evaluateWritingTab(
            isSignedIn: true,
            username: "saltwindow",
            workCount: 0,
            seriesCount: 0,
            draftCount: 0,
            hasLocalDrafts: false
        )
        #expect(router.showsWritingTab == true)
        #expect(router.mainTabs == [.home, .library, .writing, .browse])
        #expect(store.lastKnownWrites(for: "saltwindow") == false)

        // Next launch offline uses the updated stored answer (false).
        let nextLaunchRouter = AppRouter(writingStateStore: store, localDocumentsRoot: noLocalDocuments)
        nextLaunchRouter.evaluateWritingTab(isSignedIn: true, username: "saltwindow")
        #expect(nextLaunchRouter.showsWritingTab == false)
        #expect(nextLaunchRouter.mainTabs == [.home, .library, .browse])
    }

    @Test func restoredWritingSelectionFallsBackToHomeWithoutLosingRouteWhenHidden() {
        let hiddenRestored = AppRouter.restoredSelection(from: AppTab.writing.rawValue, showsWriting: false)
        #expect(hiddenRestored == .init(tab: .home, presentsAccount: false))

        let visibleRestored = AppRouter.restoredSelection(from: AppTab.writing.rawValue, showsWriting: true)
        #expect(visibleRestored == .init(tab: .writing, presentsAccount: false))

        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.pendingWritingRoute = .drafts
        router.restoreSelection(from: AppTab.writing.rawValue)
        #expect(router.selection == .home)
        #expect(router.pendingWritingRoute == .drafts)

        // Once the account answers as a writer, the restored route lands on Writing
        // with its pending destination intact.
        router.evaluateWritingTab(isSignedIn: true, username: "saltwindow", workCount: 6)
        #expect(router.selection == .writing)
        #expect(router.consumePendingWritingRoute() == .drafts)
    }

    @Test func startWritingRowShowsOnlyWhileWritingTabIsHiddenAndOpensEditor() {
        // Signed-out users never see Start Writing even though the Writing tab is hidden.
        #expect(AccountView.showsStartWritingRow(isSignedIn: false, showsWritingTab: false) == false)
        #expect(AccountView.startWritingRoute(isSignedIn: false, showsWritingTab: false) == nil)

        let suiteName = "AppRouterTests.startWriting.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WritingTabStateStore(defaults: defaults)
        let router = AppRouter(writingStateStore: store, localDocumentsRoot: noLocalDocuments)
        router.evaluateWritingTab(
            isSignedIn: true,
            username: "newreader",
            workCount: 0,
            seriesCount: 0,
            draftCount: 0,
            hasLocalDrafts: false
        )
        #expect(router.showsWritingTab == false)
        #expect(AccountView.showsStartWritingRow(isSignedIn: true, showsWritingTab: router.showsWritingTab) == true)
        #expect(
            AccountView.startWritingRoute(isSignedIn: true, showsWritingTab: router.showsWritingTab) == .startWriting
        )

        // Saving the first draft from the editor reveals the Writing tab and hides Start Writing.
        router.noteDraftSaved(username: "newreader")
        #expect(router.showsWritingTab == true)
        #expect(router.mainTabs == [.home, .library, .writing, .browse])
        #expect(AccountView.showsStartWritingRow(isSignedIn: true, showsWritingTab: router.showsWritingTab) == false)
        #expect(AccountView.startWritingRoute(isSignedIn: true, showsWritingTab: router.showsWritingTab) == nil)
        #expect(store.lastKnownWrites(for: "newreader") == true)
    }

    @Test func unmungesTagSlug() {
        #expect(AppRouter.unmungeTag("Kara Danvers*s*Lena Luthor") == "Kara Danvers/Lena Luthor")
        #expect(AppRouter.unmungeTag("Literal%20Name") == "Literal%20Name")
        #expect(AppRouter.unmungeTag("Fluff") == "Fluff")
        #expect(AppRouter.unmungeTag("Tony*a*Pepper") == "Tony&Pepper")
    }

    @Test(arguments: ["/tags/Fluff", "/tags/Fluff/works"])
    func tagLinkRoutesToNativeTagWorks(path: String) {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openAO3Link(URL(string: "https://archiveofourown.org\(path)")!)
        #expect(router.pendingTagWorks?.title == "Fluff")
        #expect(router.selection == .browse)
        #expect(router.pendingURL == nil)
    }

    /// Library was the last tab. The two calls `ContentView` makes at its start, in
    /// either order: a tag link held while the library opened ends on its works.
    @Test(arguments: [true, false])
    func heldTagLinkEndsOnBrowseWithLibraryStored(restoresFirst: Bool) {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let library = AppTab.library.rawValue
        if restoresFirst {
            router.restoreStoredTab(library)
            #expect(router.selection == .library)
        }
        router.openIncomingURL(URL(string: "https://archiveofourown.org/tags/Fluff")!, storedTab: library) { _ in
            Issue.record("took a link for a file")
        }
        router.restoreStoredTab(library)
        #expect(router.selection == .browse)
        #expect(router.pendingTagWorks?.title == "Fluff")
    }

    /// A held file is imported over the stored tab.
    @Test func heldFileGoesToTheImportAndKeepsTheStoredTab() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let file = URL(fileURLWithPath: "/tmp/Held.epub")
        var imported: [URL] = []
        router.openIncomingURL(file, storedTab: AppTab.library.rawValue) { imported.append($0) }
        #expect(imported == [file])
        #expect(router.selection == .library)
    }

    @Test func encodedSlashTagInfoURLBecomesAWorksListing() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openAO3Link(URL(string: "https://archiveofourown.org/tags/A%2FB")!)
        #expect(router.pendingTagWorks?.title == "A/B")
        #expect(router.pendingTagWorks?.url.absoluteString == "https://archiveofourown.org/tags/A%2FB/works")
    }

    @Test(arguments: [
        ("https://archiveofourown.org/works/123", 123, nil as Int?),
        ("https://archiveofourown.org/works/123/chapters/456", 123, 456),
        ("https://archiveofourown.org/collections/Summer/works/123", 123, nil)
    ])
    func workLinksPresentDetailWithoutChangingTabs(urlString: String, id: Int, chapterID: Int?) {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openAO3Link(URL(string: urlString)!)
        #expect(router.pendingWorkLink?.id == id)
        #expect(router.pendingWorkLink?.chapterID == chapterID)
        #expect(router.isPresentingLinkedWork)
        #expect(router.pendingURL == nil)
        #expect(router.selection == .home)
    }

    @Test func seriesAndSearchLinksKeepTheWebsiteFallback() {
        for path in ["/series/77", "/works/search?work_search%5Bquery%5D=Fluff"] {
            let router = AppRouter(localDocumentsRoot: noLocalDocuments)
            let url = URL(string: "https://archiveofourown.org\(path)")!
            router.openAO3Link(url)
            #expect(router.pendingURL == url)
            #expect(router.isPresentingWebBrowser)
            #expect(!router.isPresentingLinkedWork)
        }
    }

    /// A lookalike host that merely *contains* "archiveofourown.org" must not
    /// qualify for the native tag-works path — that would hand the attacker's
    /// own host straight to `AO3Client.worksPage(at:)`. Same host gate as
    /// `open(_:)` (`isAO3URL`), not a looser inline check.
    @Test func lookalikeTagHostFallsBackToOpenInsteadOfNativeTagWorks() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let lookalike = URL(string: "https://archiveofourown.org.evil.example/tags/Fluff/works")!
        var opened: [URL] = []
        router.openOutside = { opened.append($0) }
        router.openAO3Link(lookalike)
        #expect(router.pendingTagWorks == nil, "Lookalike host was routed to native tag works")
        #expect(opened == [lookalike])
    }

    @Test func userLinkRoutesToNativeAuthorWithoutChangingTabs() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openAO3Link(URL(string: "https://archiveofourown.org/users/someone")!)

        #expect(router.pendingAuthorProfile == AO3AuthorRoute(username: "someone"))
        #expect(router.authorProfileNavigationEpoch == 1)
        #expect(router.pendingTagWorks == nil)
        #expect(router.pendingURL == nil)
        #expect(router.selection == .home)
    }

    @Test func authorWorksLinkKeepsItsNativeProfileRoute() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openAO3Link(URL(string: "https://archiveofourown.org/users/someone/works")!)
        #expect(router.pendingAuthorProfile == AO3AuthorRoute(username: "someone"))
        #expect(router.pendingURL == nil)
    }

    @Test func openAuthorProfileBumpsEpochEvenForSameRoute() throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let route = try #require(AO3AuthorRoute(username: "someone"))

        router.openAuthorProfile(route)
        #expect(router.authorProfileNavigationEpoch == 1)
        #expect(router.pendingAuthorProfile == route)
        #expect(router.cardNavigationSuppressed)
        #expect(router.shouldSuppressCardNavigation)

        // Same route again — Optional equality would skip onChange; epoch must advance.
        router.openAuthorProfile(route)
        #expect(router.authorProfileNavigationEpoch == 2)
        #expect(router.pendingAuthorProfile == route)

        #expect(router.consumePendingAuthorProfile() == route)
        #expect(router.pendingAuthorProfile == nil)
        #expect(router.consumePendingAuthorProfile() == nil)
    }

    @Test func percentEncodedPseudLinkRoutesToExactNativePseud() throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let url = try #require(URL(
            string: "https://archiveofourown.org/users/Avery_Archive/pseuds/Avery%20Writes"
        ))

        router.openAO3Link(url)

        let route = try #require(router.pendingAuthorProfile)
        #expect(route.username == "Avery_Archive")
        #expect(route.pseud == "Avery Writes")
    }

    @Test func nonAuthorUserPageFallsBackToWebWithoutChangingTabs() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let url = URL(string: "https://archiveofourown.org/users/someone/readings")!
        router.openAO3Link(url)

        #expect(router.pendingAuthorProfile == nil)
        #expect(router.pendingURL == url)
        // Website sheet is root-hosted — do not steal focus into Browse.
        #expect(router.isPresentingWebBrowser)
        #expect(router.selection == .home)
    }

    @Test func openWebsitePresentsSheetWithoutRequiringPendingURL() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openWebsite()
        #expect(router.isPresentingWebBrowser)
        #expect(router.pendingURL == nil)
        #expect(router.selection == .home)
    }

    @Test func openingAURLFromAccountWaitsForAccountDismissal() throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let url = try #require(URL(string: "https://archiveofourown.org/users/someone"))
        router.showAccount()

        router.open(url)

        #expect(router.isPresentingAccount == false)
        #expect(router.isPresentingWebBrowser == false)
        #expect(router.pendingURL == nil)

        router.accountDidDismiss()

        #expect(router.isPresentingWebBrowser)
        #expect(router.pendingURL == url)
    }

    @Test func fandomSearchFromAccountWaitsForDismissalAndDispatchesOnce() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.showAccount()
        router.searchAO3(.fandom, "First Fandom")
        router.searchAO3(.fandom, "Latest Fandom")

        #expect(!router.isPresentingAccount)
        #expect(router.selection == .home)
        #expect(router.pendingTagSearch == nil)

        router.finalizeAccountDismissal()

        #expect(router.selection == .search)
        #expect(router.pendingTagSearch == AO3TagSearch(field: .fandom, value: "Latest Fandom", isFreshTabJump: true))
        router.pendingTagSearch = nil
        router.finalizeAccountDismissal()
        #expect(router.pendingTagSearch == nil)
    }

    @Test func authorNavigationTargetsTheAccountSheetWhileItIsPresented() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        #expect(router.authorNavigationTarget == .home)

        router.showAccount()
        #expect(router.authorNavigationTarget == .account)

        router.isPresentingAccount = false
        router.selection = .writing
        #expect(router.authorNavigationTarget == .writing)
    }

    // MARK: - Deferred author push (T-139 / UI-8)
    //
    // The queue replaces the per-view `isOpening…` booleans the 350ms sleeps used to
    // reset, so these cover the states those guards used to hold: one push per tap,
    // no double-push, no latch, no stale route surviving into a later presentation.

    @Test func queuedAuthorRouteOpensOnceWhenTheDismissCompletes() throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let route = try #require(AO3AuthorRoute(username: "someone"))

        #expect(router.requestAuthorProfileAfterDismiss(route))
        // Queuing must not push on its own — the modal is still dismissing.
        #expect(router.pendingAuthorProfile == nil)
        #expect(router.authorProfileNavigationEpoch == 0)

        router.openPendingAuthorProfileAfterDismiss()
        #expect(router.pendingAuthorProfile == route)
        #expect(router.authorProfileNavigationEpoch == 1)

        // Every presenter in a nested chain drains, so a second drain must no-op
        // rather than push a duplicate.
        router.openPendingAuthorProfileAfterDismiss()
        #expect(router.authorProfileNavigationEpoch == 1)
    }

    @Test func secondTapMidDismissIsRefusedRatherThanOverwritingTheFirst() throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let first = try #require(AO3AuthorRoute(username: "first"))
        let second = try #require(AO3AuthorRoute(username: "second"))

        #expect(router.requestAuthorProfileAfterDismiss(first))
        // First tap wins: the caller is told it did not queue, and must leave its
        // own presentation alone instead of dismissing a second time.
        #expect(router.requestAuthorProfileAfterDismiss(second) == false)

        router.openPendingAuthorProfileAfterDismiss()
        #expect(router.pendingAuthorProfile == first)
        #expect(router.authorProfileNavigationEpoch == 1)
    }

    @Test func drainingClearsTheQueueSoLaterTapsStillWork() throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let first = try #require(AO3AuthorRoute(username: "first"))
        let second = try #require(AO3AuthorRoute(username: "second"))

        #expect(router.requestAuthorProfileAfterDismiss(first))
        router.openPendingAuthorProfileAfterDismiss()
        _ = router.consumePendingAuthorProfile()

        // The guard must not latch — a later, unrelated byline tap has to queue.
        #expect(router.requestAuthorProfileAfterDismiss(second))
        router.openPendingAuthorProfileAfterDismiss()
        #expect(router.pendingAuthorProfile == second)
        #expect(router.authorProfileNavigationEpoch == 2)
    }

    @Test func cancellingDropsAStrandedRouteInsteadOfPushingItLater() throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let route = try #require(AO3AuthorRoute(username: "someone"))

        #expect(router.requestAuthorProfileAfterDismiss(route))
        // A Comments presentation opening clears whatever was left behind, so simply
        // closing that presentation cannot push a profile the user never asked for.
        router.cancelPendingAuthorProfileAfterDismiss()

        router.openPendingAuthorProfileAfterDismiss()
        #expect(router.pendingAuthorProfile == nil)
        #expect(router.authorProfileNavigationEpoch == 0)
        // Cancelling also releases the guard.
        #expect(router.requestAuthorProfileAfterDismiss(route))
    }

    @Test func lookalikeHostIsNotRoutedAsANativeTagPage() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let bait = URL(string: "https://archiveofourown.org.evil.com/tags/Fluff/works")!
        var opened: [URL] = []
        router.openOutside = { opened.append($0) }
        router.openAO3Link(bait)
        #expect(opened == [bait])
        // The subject of this test is the native-tag gate, not the sheet.
        #expect(router.pendingTagWorks == nil)
        #expect(router.selection == .home)
        // A non-AO3 host must not reach the cookie-bearing in-app sheet at all.
        #expect(router.pendingURL == nil)
        #expect(router.isPresentingWebBrowser == false)
    }

    @Test func httpAO3TagLinkUsesTrustedCanonicalURL() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openAO3Link(URL(string: "http://archiveofourown.org/tags/Fluff/works")!)
        #expect(router.pendingTagWorks?.url.absoluteString == "https://archiveofourown.org/tags/Fluff/works")
        #expect(router.pendingURL == nil)
        #expect(router.isPresentingWebBrowser == false)
    }

    @Test func shortHostUsesNativeAuthorAndTagRoutes() {
        let author = AppRouter(localDocumentsRoot: noLocalDocuments)
        author.openAO3Link(URL(string: "https://ao3.org/users/someone")!)
        #expect(author.pendingAuthorProfile == AO3AuthorRoute(username: "someone"))
        let tag = AppRouter(localDocumentsRoot: noLocalDocuments)
        tag.openAO3Link(URL(string: "https://ao3.org/tags/Fluff")!)
        #expect(tag.pendingTagWorks?.url.host == "archiveofourown.org")
    }

    @Test func secondWorkLinkReplacesRouteEvenWhileSheetIsVisible() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/111")!)
        let firstEpoch = router.workLinkEpoch
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/222/chapters/333")!)
        #expect(router.pendingWorkLink?.id == 222)
        #expect(router.pendingWorkLink?.chapterID == 333)
        #expect(router.workLinkEpoch > firstEpoch)
    }

    @Test func workLinkWaitsForWebsiteOrAccountSheetToDismiss() {
        let browser = AppRouter(localDocumentsRoot: noLocalDocuments)
        browser.isPresentingWebBrowser = true
        browser.openAO3Link(URL(string: "https://archiveofourown.org/works/123")!)
        #expect(!browser.isPresentingWebBrowser)
        #expect(!browser.isPresentingLinkedWork)
        #expect(browser.pendingWorkLink?.id == 123)

        let account = AppRouter(localDocumentsRoot: noLocalDocuments)
        account.isPresentingAccount = true
        account.openAO3Link(URL(string: "https://archiveofourown.org/works/123")!)
        #expect(!account.isPresentingAccount)
        #expect(!account.isPresentingLinkedWork)
        #expect(account.pendingWorkLink?.id == 123)
    }

    @Test func restrictedWorkLoginKeepsChapterAndDismissesLandingFirst() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/123/chapters/456")!)
        router.requestLinkedWorkLogin(sessionGeneration: 7)
        #expect(!router.isPresentingLinkedWork)
        #expect(router.pendingLoginWorkLink?.id == 123)
        #expect(router.pendingLoginWorkLink?.chapterID == 456)
        #expect(router.pendingLoginSessionGeneration == 7)
    }

    @Test func landingTagTapStaysInItsSheet() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.isPresentingLinkedWork = true
        router.searchAO3(.fandom, "Some Fandom")
        #expect(router.pendingLandingTagSearch?.value == "Some Fandom")
        #expect(router.pendingTagSearch == nil)
        #expect(router.selection == .home)
    }

    @Test func readerPanelsDoNotBlockOrDismissLinkedWorkLanding() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        for panel: AppRouter.Panel in [.none, .readerChapters, .readerDisplay, .readerFind] {
            router.panel = panel
            #expect(router.canPresentLinkedWorkOverPanel)
        }
        for panel: AppRouter.Panel in [.searchFilters, .libraryFilters] {
            router.panel = panel
            #expect(!router.canPresentLinkedWorkOverPanel)
        }
    }

    @Test func openingAURLFromLinkedWorkLoginWaitsForLoginDismissal() throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let url = try #require(URL(string: "https://archiveofourown.org/users/password/new"))
        router.isPresentingLinkedWorkLogin = true

        router.open(url)

        #expect(!router.isPresentingLinkedWorkLogin)
        #expect(!router.isPresentingWebBrowser)
        #expect(router.pendingURL == nil)

        router.linkedWorkLoginDidDismiss()

        #expect(router.isPresentingWebBrowser)
        #expect(router.pendingURL == url)
    }

    @Test func workLinkFromSearchFiltersWaitsForPanelDismissal() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.selection = .search
        router.panel = .searchFilters
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/123")!)

        #expect(router.panel == .none)
        #expect(!router.isPresentingLinkedWork)
        #expect(router.pendingWorkLink == nil)

        router.panelDidDismiss()

        #expect(router.isPresentingLinkedWork)
        #expect(router.pendingWorkLink?.id == 123)
    }

    @Test func secondWorkLinkDuringLoginHandoffReplacesStaleLogin() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/111")!)
        router.requestLinkedWorkLogin(sessionGeneration: 3)
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/222")!)

        router.linkedWorkDidDismiss()

        #expect(router.pendingWorkLink?.id == 222)
        #expect(router.isPresentingLinkedWork)
        #expect(!router.isPresentingLinkedWorkLogin)
        #expect(router.pendingLoginWorkLink == nil)
    }

    @Test func secondAO3LinkDuringFilterDeferralKeepsTheNewerURL() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.selection = .search
        router.panel = .searchFilters
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/111")!)
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/222")!)

        #expect(router.panel == .none)
        #expect(!router.isPresentingLinkedWork)
        #expect(router.pendingWorkLink == nil)

        router.panelDidDismiss()

        #expect(router.isPresentingLinkedWork)
        #expect(router.pendingWorkLink?.id == 222)
    }

    @Test func filterHostRemovalDrainsLinkExactlyOnce() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.selection = .search
        router.panel = .searchFilters
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/123")!)

        router.panelDidDismiss()
        #expect(router.isPresentingLinkedWork)
        #expect(router.pendingWorkLink?.id == 123)
        let epoch = router.workLinkEpoch
        router.isPresentingLinkedWork = false
        router.linkedWorkDidDismiss()
        router.panelDidDismiss()

        #expect(!router.isPresentingLinkedWork)
        #expect(router.pendingWorkLink == nil)
        #expect(router.workLinkEpoch == epoch)
    }

    #if os(iOS)
    @Test func filterPresentationWidthChangeDrainsDeferredLink() async throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.selection = .search
        router.panel = .searchFilters
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/123")!)

        func root(_ width: UserInterfaceSizeClass) -> AnyView {
            AnyView(Text("Results")
                .filterPanelPresentation(
                    isPresented: router.isShowing(.searchFilters),
                    onDismiss: { router.panelDidDismiss() }
                ) { Text("Filters") }
                .environment(\.horizontalSizeClass, width)
                .environment(\.verticalSizeClass, .regular))
        }

        let host = UIHostingController(rootView: root(.compact))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        #expect(!router.isPresentingLinkedWork)

        host.rootView = root(.regular)
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        #expect(router.isPresentingLinkedWork)
        #expect(router.pendingWorkLink?.id == 123)
        let epoch = router.workLinkEpoch
        router.panelDidDismiss()
        #expect(router.workLinkEpoch == epoch)
    }
    #endif

    @Test func readerPanelBindingSuppressesAndRestoresCoveredReader() {
        #expect(!AppRouter.readerOwnsSharedPanel(landingCoversReader: true))
        #expect(AppRouter.readerOwnsSharedPanel(landingCoversReader: false))
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.panel = .readerDisplay
        let covered = router.readerPanelBinding(includesFind: true, suppressed: true)
        #expect(!covered.wrappedValue)
        covered.wrappedValue = false
        #expect(router.panel == .readerDisplay)
        let restored = router.readerPanelBinding(includesFind: true, suppressed: false)
        #expect(restored.wrappedValue)
        restored.wrappedValue = false
        #expect(router.panel == .none)
        router.panel = .readerFind
        #expect(!router.readerPanelBinding(includesFind: false, suppressed: false).wrappedValue)
        #expect(router.readerPanelBinding(includesFind: true, suppressed: false).wrappedValue)
        for panel: AppRouter.Panel in [.readerChapters, .readerDisplay, .readerFind] {
            #expect(!AppRouter.readerClearsSharedPanel(panel, ownsPanel: false))
            #expect(AppRouter.readerClearsSharedPanel(panel, ownsPanel: true))
        }
        #expect(!AppRouter.readerClearsSharedPanel(.searchFilters, ownsPanel: true))
        #expect(!AppRouter.readerClearsSharedPanel(.none, ownsPanel: true))
    }

    @Test func passwordResetBrowserBindingRestoresRestrictedWorkLogin() throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        let reset = try #require(URL(string: "https://archiveofourown.org/users/password/new"))
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/123/chapters/456")!)
        router.requestLinkedWorkLogin(sessionGeneration: 4)
        router.linkedWorkDidDismiss()
        #expect(router.isPresentingLinkedWorkLogin)

        router.open(reset)
        router.linkedWorkLoginSheetDidDismiss(isLoggedIn: false, sessionGeneration: 4)

        #expect(router.isPresentingWebBrowser)
        #expect(router.webBrowserPresentation.wrappedValue)
        #expect(!router.isPresentingLinkedWorkLogin)
        #expect(router.pendingLoginWorkLink?.id == 123)
        #expect(router.pendingLoginWorkLink?.chapterID == 456)

        router.webBrowserPresentation.wrappedValue = false
        router.webBrowserDidDismiss()

        #expect(router.isPresentingLinkedWorkLogin)
        #expect(!router.isPresentingWebBrowser)
        #expect(!router.webBrowserPresentation.wrappedValue)
        #expect(router.pendingLoginWorkLink?.id == 123)
        #expect(router.pendingLoginWorkLink?.chapterID == 456)
    }

    @Test func externalTagLinkWhileLandingIsUpStaysInSheet() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.isPresentingLinkedWork = true
        router.isPresentingWebBrowser = true
        router.openAO3Link(URL(string: "https://archiveofourown.org/tags/Fluff")!)

        #expect(router.pendingLandingTagWorks?.title == "Fluff")
        #expect(router.pendingLandingTagWorks?.url.absoluteString == "https://archiveofourown.org/tags/Fluff/works")
        #expect(router.pendingTagWorks == nil)
        #expect(!router.isPresentingWebBrowser)
        #expect(router.selection == .home)
    }

    @Test func malformedAndNonAO3UserURLsAreNotAuthorRoutes() {
        #expect(AppRouter.authorRoute(
            for: URL(string: "https://archiveofourown.org/users/login")!
        ) == nil)
        #expect(AppRouter.authorRoute(
            for: URL(string: "https://example.com/users/someone")!
        ) == nil)
    }

    /// M19: `open()` is the unguarded sink `openAO3Link` falls through to.
    /// Rejects must leave both `pendingURL` and the sheet flag untouched;
    /// a normal https AO3 URL must set both, or the rejects could pass
    /// against a no-op `open()`.
    @Test func openRejectsNonHTTPSchemes() throws {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)

        let javascript = try #require(URL(string: "javascript:alert(1)"))
        #expect(javascript.scheme?.lowercased() == "javascript")
        router.open(javascript)
        #expect(router.pendingURL == nil)
        #expect(router.isPresentingWebBrowser == false)

        let data = try #require(URL(string: "data:text/html,hello"))
        #expect(data.scheme?.lowercased() == "data")
        router.open(data)
        #expect(router.pendingURL == nil)
        #expect(router.isPresentingWebBrowser == false)

        let file = try #require(URL(string: "file:///tmp/index.html"))
        #expect(file.scheme?.lowercased() == "file")
        router.open(file)
        #expect(router.pendingURL == nil)
        #expect(router.isPresentingWebBrowser == false)

        let https = try #require(URL(string: "https://archiveofourown.org/works/1"))
        #expect(https.scheme?.lowercased() == "https")
        router.open(https)
        #expect(router.pendingURL == https)
        #expect(router.isPresentingWebBrowser == true)
    }

    @Test func revealWritingTabForSessionDoesNotPersistToDefaults() {
        let suiteName = "AppRouterTests.demoSessionOnly.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WritingTabStateStore(defaults: defaults)
        let router = AppRouter(writingStateStore: store, localDocumentsRoot: noLocalDocuments)
        router.evaluateWritingTab(
            isSignedIn: true,
            username: "saltwindow",
            workCount: 0,
            seriesCount: 0,
            draftCount: 0,
            hasLocalDrafts: false
        )
        #expect(router.showsWritingTab == false)
        #expect(store.lastKnownWrites(for: "saltwindow") == false)

        router.revealWritingTabForSession()
        #expect(router.showsWritingTab == true)
        #expect(store.lastKnownWrites(for: "saltwindow") == false)
    }

    @Test func accountNavigationPathSurvivesHandoffAndClearsOnDismissal() {
        let router = AppRouter(localDocumentsRoot: noLocalDocuments)
        router.openLegacyAccountRoute(.inbox)
        #expect(router.isPresentingAccount)
        #expect(router.consumePendingAccountRoute() == .inbox)

        // First host (e.g. Duo inspector) pushes Inbox and later Settings -> Appearance.
        router.accountNavigationPath.append(AccountView.Route.inbox)
        router.accountNavigationPath.append(AccountView.Route.settings)
        router.accountNavigationPath.append(SettingsRoute.appearance)
        #expect(router.accountNavigationPath.count == 3)

        // Switching hosts while `isPresentingAccount` stays true keeps the stack intact.
        #expect(router.isPresentingAccount)
        #expect(router.accountNavigationPath.count == 3)

        // Real dismissal resets Account's navigation path and delivers any queued work link.
        router.openAO3Link(URL(string: "https://archiveofourown.org/works/9876")!)
        #expect(!router.isPresentingAccount)
        #expect(!router.isPresentingLinkedWork)
        router.finalizeAccountDismissal()
        #expect(router.accountNavigationPath.isEmpty)
        #expect(router.isPresentingLinkedWork)
        #expect(router.pendingWorkLink?.id == 9876)
    }
}

private final class PreviewOnlyStubURLProtocol: URLProtocol, @unchecked Sendable {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let body: String
        if url.path.contains("/chapters") {
            body = WritingPreviewParsingTests.chapterPreview
        } else {
            body = """
            <html><head><meta name="csrf-token" content="w=="></head><body><div id="main">
            <div id="previewpane"><div class="draft work">
              <div id="work-skin" class="wrapper"><div id="workskin">
                <div class="preface group"><h2 class="title heading">Tide</h2></div>
                <div id="chapters"><div class="userstuff"><p>It rained.</p></div></div>
              </div></div>
            </div>
            <form class="edit_work" id="edit_work_77" action="/works/77" method="post">
              <input type="hidden" name="_method" value="patch">
              <fieldset><ul class="actions">
                <li><input type="submit" name="save_button" value="Save As Draft"></li>
                <li><input type="submit" name="edit_button" value="Edit"></li>
                <li><input type="submit" name="post_button" value="Post"></li>
              </ul></fieldset>
            </form></div>
            </div></body></html>
            """
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
