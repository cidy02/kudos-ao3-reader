#if os(iOS)
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// Following's loading states. Nothing here contacts AO3.
@MainActor
struct SubscriptionsLoadingTests {
    @Test func aListOnScreenStaysThroughAReloadAndAFailure() {
        #expect(SubscriptionsLoading.phase(hasList: true, failed: false) == .loaded)
        #expect(SubscriptionsLoading.phase(hasList: true, failed: true) == .loaded)
        #expect(SubscriptionsLoading.phase(hasList: false, failed: false) == .loading)
        #expect(SubscriptionsLoading.phase(hasList: false, failed: true) == .failed)
    }

    @Test func eachKindRemembersItsOwnCount() {
        let keys = [FollowingListView.Scope.works, .series, .authors].compactMap {
            SubscriptionsLoading.countKey($0, hidesMature: false)
        }
        #expect(Set(keys).count == 3)
        #expect(SubscriptionsLoading.countKey(.tidyUp, hidesMature: false) == nil)
    }

    @Test func hideNeitherStoresNorUsesTheWorksCount() {
        #expect(SubscriptionsLoading.countKey(.works, hidesMature: true) == nil)
        #expect(SubscriptionsLoading.countKey(.series, hidesMature: true) != nil)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theNameSkeletonsAreAsTallAsTheirRows(size: DynamicTypeSize) {
        expectSameHeight(
            FollowedEntityRowSkeleton(),
            FollowedNameRow(title: "Salt", subtitle: "Wren", leadingStyle: .seriesTile), size: size
        )
        expectSameHeight(
            FollowedEntityRowSkeleton(isCircle: true, showsSubtitle: false),
            FollowedNameRow(title: "Wren", subtitle: nil, leadingStyle: .authorAvatar(name: "Wren")), size: size
        )
    }

    /// At accessibility sizes the row's chapter line wraps, and the skeleton's with it.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theWorkSkeletonIsAsTallAsAnUnsavedWorksRow(size: DynamicTypeSize) {
        let row = FollowedWorkRow(
            work: .subscription(id: 1, title: "Salt", authors: ["Wren"]),
            snapshot: nil, library: nil, state: .stillGoing
        )
        expectSameHeight(FollowedWorkRowSkeleton(), row, size: size)
    }

    /// The rows from before a failed reload stay, with the notice above them.
    @Test func aFailedReloadShowsTheNoticeOverTheRows() async throws {
        let schema = Schema([SavedWork.self, Tag.self, WorkCollection.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let list = FollowingListView(
            works: [], scope: .authors, unfollowed: .constant([]),
            authors: [AO3FollowedAuthor(subscriptionID: 1, name: "Wren", route: nil)],
            refreshError: "AO3 did not answer.", onRetryRefresh: {}
        )
        let host = try SweepWindow(root: AnyView(
            NavigationStack { list }
                .environment(AO3AuthService())
                .environment(ThemeManager())
                .environment(PrivacyGate())
                .environment(AppRouter())
                .modelContainer(container)
        ))
        defer { host.close() }
        let surface = try await host.read(until: "Couldn't refresh", attempts: 20)
        #expect(surface.contains("Couldn't refresh"))
        #expect(surface.contains("Wren"))
    }

    #if DEBUG
    /// Series fails while works is still on its way. Try Again asks for series once
    /// more and leaves the works request alone.
    @Test func tryAgainAsksOnlyForTheListThatFailed() async throws {
        let index = FollowingIndexFake()
        index.failures[.series] = 1
        index.held = [.works]
        let (host, fixture) = try await following(.series, index: index)
        defer {
            index.release()
            host.close()
            fixture.cleanUp()
        }
        let failed = try await host.read(until: "Couldn't load subscriptions", attempts: 30)
        #expect(failed.contains("Couldn't load subscriptions"))
        // Authors follows series in the same task, so let it finish first.
        for _ in 0..<50 where index.count(.users) == 0 { try await Task.sleep(for: .milliseconds(20)) }

        let pressed = try await host.activate("Try Again")
        #expect(pressed)
        let loaded = try await host.read(until: "Followed series", attempts: 30)
        #expect(loaded.contains("Followed series"))
        #expect(index.count(.works) == 1)
        #expect(index.count(.series) == 2)
        #expect(index.count(.users) == 1)
    }

    /// Series is on screen while the author request is still out, and stays when it fails.
    @Test func seriesShowsBeforeAuthorsAnswer() async throws {
        let index = FollowingIndexFake()
        index.failures[.users] = 1
        index.held = [.users]
        let (host, fixture) = try await following(.series, index: index)
        defer {
            index.release()
            host.close()
            fixture.cleanUp()
        }
        let early = try await host.read(until: "Followed series", attempts: 30)
        #expect(early.contains("Followed series"))
        #expect(index.requests.filter { $0 != .works } == [.series, .users])

        index.release()
        try await Task.sleep(for: .milliseconds(200))
        let later = try await host.read(until: "Followed series", attempts: 10)
        #expect(later.contains("Followed series"))
        #expect(!later.contains("Couldn't load subscriptions"))
        #expect(index.count(.series) == 1)
        #expect(index.count(.users) == 1)
    }

    /// A sign-in moves the generation twice before it is done. The key that loads series
    /// and authors must change once for it, or SwiftUI can drop the change that counts.
    @Test func aSignInChangesTheListsKeyOnce() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .waiting)
        defer { fixture.cleanUp() }
        let auth = fixture.auth
        func key() -> String {
            SubscriptionsView.followedListsSession(
                username: auth.username, generation: auth.sessionGeneration, reloadToken: 0
            )
        }
        await auth.login(username: "privacy-sweep-fixture", password: "fixture")
        try #require(auth.isLoggedIn)
        let first = key()
        await auth.logout()
        let generation = auth.sessionGeneration
        // Every value the key takes on the way in: the generation is what moves.
        let signedOut = key()
        for step in 1 ... 2 {
            #expect(SubscriptionsView.followedListsSession(
                username: nil, generation: generation + step, reloadToken: 0
            ) == signedOut)
        }
        await auth.login(username: "privacy-sweep-fixture", password: "fixture")
        try #require(auth.isLoggedIn)
        #expect(auth.sessionGeneration == generation + 2)
        #expect(key() != signedOut)
        // The same account again is still another session.
        #expect(key() != first)
    }

    /// Try Again is still out when the reader signs out and in again. The new session
    /// loads its lists; the old answer, arriving after that, asks for nothing.
    @Test(arguments: [SubscriptionsView.FollowingKind.works, .series, .authors])
    func aRetryFromAnOldSessionAsksForNothing(kind: SubscriptionsView.FollowingKind) async throws {
        let list: AO3SubscriptionListType = switch kind {
        case .works: .works
        case .series: .series
        default: .users
        }
        let index = FollowingIndexFake()
        index.failures[list] = 1
        let (host, fixture) = try await following(kind, index: index)
        defer {
            index.release()
            host.close()
            fixture.cleanUp()
        }
        _ = try await host.read(until: "Couldn't load subscriptions", attempts: 30)
        await index.reaches(1, of: .users)
        index.held = [list]
        let pressed = try await host.activate("Try Again")
        #expect(pressed)
        await index.reaches(2, of: list)
        #expect(index.count(list) == 2)
        // The retry stays held; what the new session asks for is answered at once.
        index.held = []

        await fixture.auth.logout()
        try await Task.sleep(for: .milliseconds(200))
        await fixture.auth.login(username: "privacy-sweep-fixture", password: "fixture")
        try #require(fixture.auth.isLoggedIn)
        await index.reaches(3, of: list)
        try await Task.sleep(for: .milliseconds(300))
        let settled = index.requests
        #expect(index.count(list) == 3)

        #expect(index.waiting == 1)
        index.release()
        try await Task.sleep(for: .milliseconds(300))
        #expect(index.waiting == 0)
        #expect(index.requests == settled)
    }

    /// Back from a page that unsubscribed, and page 1 fails: the old rows stay, and
    /// Load more waits until page 1 is in again.
    @Test(arguments: [SubscriptionsView.FollowingKind.series, .authors])
    func loadMoreIsOffAfterAFailedReload(kind: SubscriptionsView.FollowingKind) async throws {
        let list: AO3SubscriptionListType = kind == .series ? .series : .users
        let row = kind == .series ? "Followed series" : "Wren"
        let button = kind == .series ? "Load more series" : "Load more authors"
        let index = FollowingIndexFake()
        index.totalPages = 2
        let path = FollowingTestPath()
        let (host, fixture) = try await following(kind, index: index, path: path)
        defer {
            host.close()
            fixture.cleanUp()
        }
        let first = try await host.read(until: button, attempts: 30)
        #expect(first.contains(button))

        path.pushed = [1]
        _ = try await host.read(until: "Pushed page", attempts: 30)
        index.failures[list] = 9
        AO3SubscriptionWrites.note()
        path.pushed = []
        let failed = try await host.read(until: "Couldn't refresh", attempts: 40)
        #expect(failed.contains("Couldn't refresh"))
        #expect(failed.contains(row))
        #expect(failed.contains(button))
        try await Task.sleep(for: .milliseconds(200))
        index.failures[list] = 0

        let before = index.count(list)
        _ = try await host.activate(button)
        try await Task.sleep(for: .milliseconds(200))
        #expect(index.count(list) == before)

        // The same press does ask once page 1 is in.
        let retried = try await host.activate("Try Again")
        #expect(retried)
        await index.reaches(before + 1, of: list)
        try await Task.sleep(for: .milliseconds(300))
        let pressed = try await host.activate(button)
        #expect(pressed)
        await index.reaches(before + 2, of: list)
        #expect(index.count(list) == before + 2)
    }

    private func following(
        _ kind: SubscriptionsView.FollowingKind, index: FollowingIndexFake, path: FollowingTestPath? = nil
    ) async throws -> (SweepWindow, ConcealedWorkSweepFixture) {
        let fixture = try ConcealedWorkSweepFixture(screen: .waiting)
        await fixture.auth.login(username: "privacy-sweep-fixture", password: "fixture")
        try #require(fixture.auth.isLoggedIn)
        var screen = SubscriptionsView(initialTab: .following, initialKind: kind)
        screen.fetchIndex = { kind, _ in try await index.fetch(kind) }
        let stack = FollowingTestStack(path: path ?? FollowingTestPath(), screen: screen)
        return (try SweepWindow(root: fixture.root(hosting: stack)), fixture)
    }
    #endif

    private func expectSameHeight(_ skeleton: some View, _ row: some View, size: DynamicTypeSize) {
        let placeholder = height(skeleton, size: size)
        let real = height(row, size: size)
        #expect(placeholder > 0)
        #expect(abs(placeholder - real) <= 1, "\(size): skeleton \(placeholder) against row \(real)")
    }

    private func height(_ view: some View, size: DynamicTypeSize) -> CGFloat {
        UIHostingController(rootView: view
            .fixedSize(horizontal: false, vertical: true)
            .environment(ThemeManager())
            .environment(AppRouter())
            .environment(PrivacyGate())
            .dynamicTypeSize(size))
            .sizeThatFits(in: CGSize(width: 393, height: 10_000)).height
    }
}

@MainActor
@Observable
private final class FollowingTestPath {
    var pushed: [Int] = []
}

private struct FollowingTestStack: View {
    @Bindable var path: FollowingTestPath
    let screen: SubscriptionsView

    var body: some View {
        NavigationStack(path: $path.pushed) {
            screen.navigationDestination(for: Int.self) { _ in Text("Pushed page") }
        }
    }
}

/// Counts what Following asks for and answers from memory.
@MainActor
private final class FollowingIndexFake {
    private(set) var requests: [AO3SubscriptionListType] = []
    /// How many requests of a kind fail before one succeeds.
    var failures: [AO3SubscriptionListType: Int] = [:]
    /// Kinds whose requests, from now on, wait for `release()`.
    var held: Set<AO3SubscriptionListType> = []
    var totalPages = 1
    private(set) var waiting = 0
    private var isReleased = false

    func release() {
        held = []
        isReleased = true
    }

    func count(_ kind: AO3SubscriptionListType) -> Int { requests.filter { $0 == kind }.count }

    func reaches(_ total: Int, of kind: AO3SubscriptionListType) async {
        for _ in 0..<150 where count(kind) < total { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func fetch(_ kind: AO3SubscriptionListType) async throws -> AO3SubscriptionIndexPage {
        requests.append(kind)
        if held.contains(kind) {
            waiting += 1
            // Outside the caller's task: a cancelled request's answer can still arrive.
            while !isReleased { await Task.detached { try? await Task.sleep(for: .milliseconds(10)) }.value }
            waiting -= 1
        }
        if let left = failures[kind], left > 0 {
            failures[kind] = left - 1
            throw AO3Error.notFound
        }
        return AO3SubscriptionIndexPage(
            series: kind == .series ? [AO3FollowedSeries(
                subscriptionID: 1, title: "Followed series", creatorNames: ["Wren"], creatorIdentities: []
            )] : [],
            authors: kind == .users ? [AO3FollowedAuthor(subscriptionID: 2, name: "Wren", route: nil)] : [],
            currentPage: 1, totalPages: totalPages
        )
    }
}
#endif
