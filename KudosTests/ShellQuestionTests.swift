#if os(iOS)
import SwiftUI
import Testing
@testable import Kudos

/// Delete Queue and Delete Collection ask from the ••• button. The question hangs off a
/// toolbar item now, so these prove it still comes up and still deletes.
@MainActor
@Suite(.serialized)
struct ShellQuestionTests {
    @MainActor @Test func deletingACollectionFromItsMenuAsksThenDeletes() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .collection)
        defer { fixture.cleanUp() }
        let page = NavigationStack { CollectionDetailView(collection: fixture.collection) }
        try await askAndDelete(
            on: AnyView(page), row: "Delete Collection…",
            question: "Delete “\(fixture.collection.name)”?", fixture: fixture
        ) { fixture.collection.isPendingDeletion }
    }

    @MainActor @Test func deletingAQueueFromItsMenuAsksThenDeletes() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .queue)
        defer { fixture.cleanUp() }
        let page = NavigationStack { ReadingQueueDetailView(queue: fixture.queue) }
        try await askAndDelete(
            on: AnyView(page), row: "Delete Queue",
            question: "Delete “\(fixture.queue.displayName)”?", fixture: fixture
        ) { fixture.queue.isPendingDeletion }
    }

    @MainActor private func askAndDelete(
        on page: AnyView, row: String, question: String,
        fixture: ConcealedWorkSweepFixture, isDeleted: () -> Bool
    ) async throws {
        let menus = SweepMenuItems()
        let host = try SweepWindow(root: fixture.root(hosting: VStack(spacing: 0) {
            page.environment(\.observeToolbarMenu) { menus.observe($0) }
            SweepMenuShelf(menus: menus)
        }))
        defer { host.close() }

        try await host.press(row, amongItems: { menus.items(of: "More") }, of: menus)
        let asked = try await host.read(until: question, attempts: 24)
        try #require(asked.contains(question))
        #expect(!isDeleted())
        let confirmed = try await host.activate("Delete")
        try #require(confirmed)
        for _ in 0..<25 where !isDeleted() {
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(isDeleted())
    }
}
#endif
