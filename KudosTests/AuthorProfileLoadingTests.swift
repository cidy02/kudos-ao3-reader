import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

/// What an author page and its lists show for the state their model is in.
@MainActor
struct AuthorProfileLoadingTests {
    @Test func aListKeepsItsSkeletonUntilItsOwnRowsLand() {
        // The page is still being read: the list's skeleton starts with it.
        #expect(AuthorProfileLoading.content(.idle, isEmpty: true, header: .loading) == .loading)
        #expect(AuthorProfileLoading.content(.idle, isEmpty: true) == .loading)
        #expect(AuthorProfileLoading.content(.loading, isEmpty: true) == .loading)
        #expect(AuthorProfileLoading.content(.loaded, isEmpty: true) == .empty)
        #expect(AuthorProfileLoading.content(.failed("No"), isEmpty: true) == .failed)
        #expect(AuthorProfileLoading.content(.loaded, isEmpty: true, header: .failed) == .failed)
    }

    @Test func rowsOnScreenAreNeverReplacedByASkeleton() {
        for phase: AO3AuthorProfileModel.Phase in [.idle, .loading, .loaded, .failed("No")] {
            #expect(AuthorProfileLoading.content(phase, isEmpty: false) == .loaded)
        }
        #expect(AuthorProfileLoading.refreshFailure(.failed("No"), hasContent: true) == "No")
        #expect(AuthorProfileLoading.refreshFailure(.failed("No"), hasContent: false) == nil)
        #expect(AuthorProfileLoading.refreshFailure(.loaded, hasContent: true) == nil)
    }

    /// A section nobody scrolled to has asked for nothing, so nothing ticks for it.
    @Test func anUnrequestedSectionRunsNoClock() {
        #expect(AuthorProfileLoading.driven(.loading, by: .idle) == .loaded)
        #expect(AuthorProfileLoading.driven(.loading, by: .loading) == .loading)
        #expect(AuthorProfileLoading.driven(.empty, by: .loaded) == .empty)
    }

    /// Through the real model: the first failure is a page, a failed refresh is a
    /// notice over the author who is still there.
    @Test func aFailedRefreshKeepsTheAuthorOnScreen() async throws {
        struct Offline: Error {}
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        var isOffline = true
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if isOffline { throw Offline() }
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        func landing() -> LoadingHandoffPhase {
            AuthorProfileLoading.header(model.headerPhase, hasHeader: model.header != nil)
        }

        #expect(landing() == .loading)
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        #expect(landing() == .failed)

        isOffline = false
        model.retry(auth: auth)
        await model.waitForActiveLoad()
        #expect(landing() == .loaded)

        isOffline = true
        await model.refresh(auth: auth)
        #expect(landing() == .loaded)
        #expect(AuthorProfileLoading.refreshFailure(model.headerPhase, hasContent: model.header != nil) != nil)
    }

    /// A pseud switch reads the page and its sections in one task. Each section's
    /// read still has to light that section's line.
    @Test func aPseudSwitchReloadsEachSectionUnderItsOwnWait() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let about = try fixture("ao3_author_profile")
        let works = try fixture("ao3_author_works")
        var tokens: [UInt64?] = []
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        let model = AO3AuthorProfileModel(route: route, overviewMode: true) { url, _, _ in
            if url.path.hasSuffix("/works") {
                tokens.append(AO3PacingWaitScope.tokenID)
                return .init(html: works, isStale: false)
            }
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        }
        let auth = AO3AuthService()
        let handoffs = AuthorOverviewHandoffs()
        let page = AO3PacingWaitToken()
        model.overviewWaitIDs = handoffs.waitIDs
        model.activate(auth: auth)
        await model.waitForActiveLoad()
        handoffs.request(.popular) { model.ensureSectionVisible(.popular, auth: auth) }
        await model.waitForActiveLoad()

        let pseud = try #require(AO3AuthorRoute(username: "Avery_Archive", pseud: "Avery Writes"))
        AO3PacingWaitScope.$tokenID.withValue(page.id) { model.selectScope(pseud, auth: auth) }
        await model.waitForActiveLoad()
        #expect(tokens == [handoffs.popularWait.id, handoffs.popularWait.id])
    }

    #if os(iOS)
    /// The list is what the reader came for: heard once, when its rows are there,
    /// and never the author before it.
    @Test(arguments: [true, false])
    func voiceOverHearsTheListAndNotTheAuthorBeforeIt(authorIsCached: Bool) async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let series = try fixture("ao3_author_series")
        var holdsAuthor = !authorIsCached
        var holdsList = true
        var heard: [String] = []
        let host = try window(tab: .series, hears: { heard.append($0) }, loader: { url, _, _ in
            let isList = url.path.hasSuffix("/series")
            while isList ? holdsList : holdsAuthor { try await Task.sleep(for: .milliseconds(10)) }
            return .init(html: isList ? series : dashboard, isStale: false)
        })
        defer { host.close() }

        // Past the show delay, then past the author's own fade.
        try await Task.sleep(for: .milliseconds(500))
        holdsAuthor = false
        try await Task.sleep(for: .milliseconds(800))
        #expect(heard.isEmpty)

        holdsList = false
        try await wait { !heard.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(heard == ["Series loaded"])
    }

    /// Through the real button: the retry is the page's own request, so its line can
    /// show, and the list that lands is heard.
    @Test func tryAgainOnAFailedTabIsThePagesRequest() async throws {
        struct Offline: Error {}
        let dashboard = try fixture("ao3_author_dashboard")
        let series = try fixture("ao3_author_series")
        var isOffline = true
        var isHeld = false
        var tokens: [UInt64?] = []
        var heard: [String] = []
        let host = try window(tab: .series, hears: { heard.append($0) }, loader: { url, _, _ in
            guard url.path.hasSuffix("/series") else { return .init(html: dashboard, isStale: false) }
            tokens.append(AO3PacingWaitScope.tokenID)
            if isOffline { throw Offline() }
            while isHeld { try await Task.sleep(for: .milliseconds(10)) }
            return .init(html: series, isStale: false)
        })
        defer { host.close() }

        #expect(try await host.read(until: "Try Again", attempts: 40).contains("Try Again"))
        isOffline = false
        isHeld = true
        #expect(try await host.activate("Try Again"))
        try await wait { tokens.count == 2 }
        try await Task.sleep(for: .milliseconds(500))
        isHeld = false
        try await wait { !heard.isEmpty }
        #expect(heard == ["Series loaded"])
        #expect(tokens.count == 2)
        #expect(tokens.first != .some(nil))
        #expect(tokens.last == tokens.first)
    }

    /// Through the real row in About's Pseuds.
    @Test func choosingAPseudIsThePagesRequest() async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        let pseudDashboard = try fixture("ao3_author_pseud_dashboard")
        let about = try fixture("ao3_author_profile")
        var authorTokens: [UInt64?] = []
        var pseudTokens: [UInt64?] = []
        let host = try window(tab: .about, loader: { url, _, _ in
            if url.path.contains("/pseuds/") {
                pseudTokens.append(AO3PacingWaitScope.tokenID)
                return .init(html: pseudDashboard, isStale: false)
            }
            authorTokens.append(AO3PacingWaitScope.tokenID)
            return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
        })
        defer { host.close() }

        #expect(try await host.read(until: "Avery Writes", attempts: 40).contains("Avery Writes"))
        #expect(try await host.activate("Avery Writes"))
        try await wait { !pseudTokens.isEmpty }
        let page = try #require(authorTokens.first ?? nil)
        #expect(pseudTokens.first == .some(page))
    }

    /// Through the real overview: a section asks once when it appears and once more on
    /// Retry, and while AO3 holds that request the line shows in it and in no other.
    @Test(arguments: [AuthorProfileOverviewSection.popular, .series, .bookmarks])
    func anOverviewSectionAsksOnceAndShowsOnlyItsOwnWait(section: AuthorProfileOverviewSection) async throws {
        struct Offline: Error {}
        // Blurbs it cannot read: the page lists neither, so both sections ask for their own.
        let dashboard = try fixture("ao3_author_dashboard").replacingOccurrences(of: "</body>", with: """
        <div id="user-series"><li class="series blurb"></li></div>
        <div id="user-bookmarks"><li class="bookmark blurb"></li></div>
        </body>
        """)
        let about = try fixture("ao3_author_profile")
        let names: [AuthorProfileOverviewSection: String] = [
            .popular: "Most Kudos", .series: "Series", .bookmarks: "Bookmarks"
        ]
        let paths: [String: AuthorProfileOverviewSection] = [
            "works": .popular, "series": .series, "bookmarks": .bookmarks
        ]
        var asked: [AuthorProfileOverviewSection] = []
        var isHeld = true
        defer { isHeld = false }
        // Tall enough for every section, so all three are loading at once.
        let host = try window(tab: nil, height: 1_800, loader: { url, _, _ in
            guard let asking = paths[url.lastPathComponent] else {
                return .init(html: url.path.hasSuffix("/profile") ? about : dashboard, isStale: false)
            }
            asked.append(asking)
            // The other two are slow, but AO3 is not holding them.
            guard asking == section else {
                try await Task.sleep(for: .seconds(60))
                throw Offline()
            }
            try await Self.paced { while isHeld { try await Task.sleep(for: .milliseconds(10)) } }
            throw Offline()
        })
        defer { host.close() }

        let name = try #require(names[section])
        let loading = Set(names.map { $0.key == section ? "Loading \(name). Waiting on AO3." : "Loading \($0.value)" })
        func expectOnlyItsOwnLine() async throws {
            _ = try await host.read(until: "Loading \(name). Waiting on AO3.", attempts: 40)
            // Past the line's own fade.
            try await Task.sleep(for: .milliseconds(300))
            let page = try await host.read(until: "Waiting on AO3…")
            #expect(page.accessibility.filter { $0.hasPrefix("Loading ") } == loading)
            #expect(page.paint.contains { $0.contains("Waiting on") }, "\(page.paint)")
        }

        try await expectOnlyItsOwnLine()
        #expect(asked.count == 3)
        #expect(Set(asked) == Set(names.keys))

        isHeld = false
        #expect(try await host.read(until: "Retry", attempts: 40).contains("Retry"))
        // Past the skeleton's fade.
        try await Task.sleep(for: .milliseconds(300))
        let failed = try await host.read(until: "Retry")
        #expect(failed.contains("Couldn't load \(name)"))
        #expect(!failed.contains("Waiting on"))
        isHeld = true
        #expect(try await host.activate("Retry"))
        try await expectOnlyItsOwnLine()
        #expect(asked.count == 4)
        #expect(asked.last == section)
    }

    /// The author has landed and their list has not: its own skeleton says it waits.
    @Test(arguments: [AO3AuthorProfileTab.works, .gifts, .bookmarks])
    func aWorkListsSkeletonShowsItsWait(tab: AO3AuthorProfileTab) async throws {
        let dashboard = try fixture("ao3_author_dashboard")
        var isHeld = true
        defer { isHeld = false }
        let host = try window(tab: tab, loader: { url, _, _ in
            if url.lastPathComponent == tab.rawValue.lowercased() {
                try await Self.paced { while isHeld { try await Task.sleep(for: .milliseconds(10)) } }
            }
            return .init(html: dashboard, isStale: false)
        })
        defer { host.close() }

        let waiting = "Loading \(tab.rawValue). Waiting on AO3."
        #expect(try await host.read(until: waiting, attempts: 40).contains(waiting))
        try await Task.sleep(for: .milliseconds(300))
        let page = try await host.read(until: "Waiting on AO3…")
        #expect(page.paint.contains { $0.contains("Waiting on") }, "\(page.paint)")
    }

    /// Your own Works as Grid have covers for a skeleton: the line takes the first
    /// one's place, whole at every text size.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func yourWorksGridShowsItsWait(size: DynamicTypeSize) async throws {
        let key = WorkListKeys.yourWorksArrangement
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(WorkListArrangement.grid.rawValue, forKey: key)

        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "Avery_Archive", password: "password")
        let dashboard = try fixture("ao3_author_dashboard")
        var isHeld = true
        defer { isHeld = false }
        let host = try window(tab: .works, height: 2_600, auth: auth, size: size, loader: { url, _, _ in
            if url.lastPathComponent == "works" {
                try await Self.paced { while isHeld { try await Task.sleep(for: .milliseconds(10)) } }
            }
            return .init(html: dashboard, isStale: false)
        })
        defer { host.close() }

        let waiting = "Loading Works. Waiting on AO3."
        #expect(try await host.read(until: waiting, attempts: 40).contains(waiting))
        try await Task.sleep(for: .milliseconds(300))
        let page = try await host.read(until: "Waiting on AO3…")
        let isDrawn = page.paint.contains { $0.range(of: "Waiting on A[O0]3", options: .regularExpression) != nil }
        #expect(isDrawn, "\(page.paint)")
    }

    /// What `AO3Client.pace()` does with the token its request carries.
    private static func paced(_ hold: () async throws -> Void) async throws {
        let token = AO3PacingWaitScope.tokenID
        AO3PacingWaitHub.shared.beginHold(token)
        defer { AO3PacingWaitHub.shared.endHold(token) }
        try await hold()
    }

    private func wait(until isDone: () -> Bool) async throws {
        for _ in 0..<150 where !isDone() { try await Task.sleep(for: .milliseconds(20)) }
    }

    private func window(
        tab: AO3AuthorProfileTab?, height: CGFloat = 800, auth: AO3AuthService? = nil,
        size: DynamicTypeSize = .large, hears: @escaping (String) -> Void = { _ in },
        loader: @escaping AO3AuthorProfileModel.PageLoader
    ) throws -> SweepWindow {
        let schema = Schema([SavedWork.self, Tag.self, WorkCollection.self, SavedSearch.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let route = try #require(AO3AuthorRoute(username: "Avery_Archive"))
        return try SweepWindow(root: AnyView(
            NavigationStack { AuthorProfileView(route: route, initialTab: tab, pageLoader: loader) }
                .environment(\.loadingHandoffAnnouncer, hears)
                .environment(AppRouter())
                .environment(auth ?? AO3AuthService())
                .environment(ThemeManager())
                .environment(PrivacyGate())
                .environment(DownloadQueue())
                .environment(ActionToastCenter())
                .modelContainer(container)
                .dynamicTypeSize(size)
        ), size: CGSize(width: 393, height: height))
    }
    #endif

    private final class BundleAnchor {}

    private func fixture(_ name: String) throws -> String {
        let url = try #require(
            Bundle(for: BundleAnchor.self).url(forResource: name, withExtension: "html")
        )
        return try String(contentsOf: url, encoding: .utf8)
    }
}
