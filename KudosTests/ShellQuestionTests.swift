#if os(iOS)
import SwiftData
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
            on: AnyView(page), row: "Delete Collection",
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

    /// The queue goes away on another device while its question is up. The page falls back to
    /// another queue, which the question must never delete.
    @MainActor @Test func theDeleteQuestionIsOnlyEverAboutItsOwnQueue() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .queue)
        defer { fixture.cleanUp() }
        let context = fixture.container.mainContext
        let other = ReadingQueue(name: "Another queue")
        context.insert(other)
        try context.save()
        let menus = SweepMenuItems()
        let host = try SweepWindow(root: fixture.root(hosting: VStack(spacing: 0) {
            NavigationStack { ReadingQueueDetailView(queue: fixture.queue) }
                .environment(\.observeToolbarMenu) { menus.observe($0) }
            SweepMenuShelf(menus: menus)
        }))
        defer { host.close() }
        let question = "Delete “\(fixture.queue.displayName)”?"
        try await host.press("Delete Queue", amongItems: { menus.items(of: "More") }, of: menus)
        try #require(try await host.read(until: question, attempts: 24).contains(question))

        PreservedWorkService.softDelete(fixture.queue, in: context)
        // Gone with its queue, or still up: either way its Delete reaches no other queue.
        _ = try await host.activate("Delete")
        try await Task.sleep(for: .milliseconds(400))
        // The page falls back to Saved for Later, not to "Another queue": check them all.
        let deleted = try context.fetch(FetchDescriptor<ReadingQueue>()).filter(\.isPendingDeletion)
        #expect(deleted.map(\.id) == [fixture.queue.id])

        let asked = QueueDeleteQuestion(id: fixture.queue.id, name: "Gone")
        #expect(asked.queue(in: [other]) == nil)
        let savedForLater = ReadingQueue(name: "Saved for Later", kind: .savedForLater)
        #expect(QueueDeleteQuestion(id: savedForLater.id, name: "Saved for Later").queue(in: [savedForLater]) == nil)
        #expect(QueueDeleteQuestion(id: other.id, name: other.displayName).queue(in: [savedForLater, other]) === other)
    }

    /// The queue goes away while works are being picked in it. The page falls back to another
    /// queue, whose bulk Remove and Move must not act on the works picked in the first.
    @MainActor @Test func selectModeEndsWithTheQueueItWasStartedIn() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .queue)
        defer { fixture.cleanUp() }
        fixture.reveal()
        let context = fixture.container.mainContext
        for queue in [ReadingQueue(name: "Another queue"), ReadingQueue(name: "Saved for Later", kind: .savedForLater)] {
            context.insert(queue)
            ReadingQueueService.add(fixture.work, to: queue, in: context)
        }
        try context.save()
        let menus = SweepMenuItems()
        let host = try SweepWindow(root: fixture.root(hosting: VStack(spacing: 0) {
            NavigationStack { ReadingQueueDetailView(queue: fixture.queue) }
                .environment(\.observeToolbarMenu) { menus.observe($0) }
            SweepMenuShelf(menus: menus)
        }))
        defer { host.close() }
        try await host.press("Select", amongItems: { menus.items(of: "More") }, of: menus)
        try #require(try await host.activate("Select All"))
        try #require(try await host.read(until: "1 Selected", attempts: 24).contains("1 Selected"))

        PreservedWorkService.softDelete(fixture.queue, in: context)
        var after = try await host.read(until: fixture.work.title, attempts: 8)
        for _ in 0 ..< 20 where after.contains("1 Selected") {
            after = try await host.read(until: fixture.work.title, attempts: 2)
        }
        #expect(!after.contains("1 Selected"))
        #expect(after.contains(fixture.work.title))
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
