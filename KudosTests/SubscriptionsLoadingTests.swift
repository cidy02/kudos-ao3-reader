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
#endif
