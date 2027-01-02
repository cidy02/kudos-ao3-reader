import Foundation
import SwiftData
import Testing
@testable import Kudos

/// The Library pages' search, in both of the ways mature works are kept back.
@MainActor
@Suite(.serialized)
struct LibrarySearchTests {
    private func library() throws -> (works: [SavedWork], context: ModelContext) {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self
        ])
        let context = ModelContext(try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        ))
        let garden = SavedWork(title: "Winter Garden", author: "Héloïse")
        let lamp = SavedWork(title: "The Lamp", author: "moss")
        let storm = SavedWork(title: "Winter Storm", author: "moss")
        storm.rating = "Explicit"
        for work in [garden, lamp, storm] { context.insert(work) }
        lamp.workFandoms = ["Lighthouse Keepers"]
        lamp.summary = "Nothing here mentions a harbour."
        let tag = Kudos.Tag(name: "bedtime")
        context.insert(tag)
        garden.tags = [tag]
        return ([garden, lamp, storm], context)
    }

    private func titles(_ works: [SavedWork], _ query: String, _ gate: PrivacyGate, hide: Bool = true) -> [String] {
        LibrarySearch.narrow(works, to: query, gate: gate, hideMature: hide).map(\.title)
    }

    @Test func itLooksInTitleAuthorFandomAndTheReadersTags() throws {
        let (works, context) = try library()
        let gate = PrivacyGate()
        #expect(titles(works, "winter", gate) == ["Winter Garden"])
        #expect(titles(works, "heloise", gate) == ["Winter Garden"])
        #expect(titles(works, "lighthouse", gate) == ["The Lamp"])
        #expect(titles(works, "bedtime", gate) == ["Winter Garden"])
        #expect(titles(works, "moss lamp", gate) == ["The Lamp"])
        #expect(titles(works, "harbour", gate).isEmpty)
        #expect(titles(works, "  ", gate) == works.map(\.title))
        withExtendedLifetime(context) {}
    }

    @Test func aMatureWorkMatchesOnlyOnceItIsShown() throws {
        let (works, context) = try library()
        let gate = PrivacyGate()
        // Hidden and blurred works are both kept back here, whichever the reader chose.
        #expect(titles(works, "storm", gate).isEmpty)
        #expect(titles(works, "moss", gate) == ["The Lamp"])
        gate.reveal(works[2])
        #expect(titles(works, "storm", gate) == ["Winter Storm"])
        #expect(titles(works, "moss", PrivacyGate(), hide: false) == ["The Lamp", "Winter Storm"])
        withExtendedLifetime(context) {}
    }

    @Test func aQueueAnswersByAMembersFandomAndTags() throws {
        let (works, context) = try library()
        let queue = ReadingQueue(name: "Later")
        context.insert(queue)
        for term in ["lighthouse", "bedtime"] {
            #expect(QueueOrganizerSelection.matchesSearch(queue, term: term, works: works) { _ in true })
            #expect(!QueueOrganizerSelection.matchesSearch(queue, term: term, works: works) { _ in false })
        }
        withExtendedLifetime(context) {}
    }

    @Test func namesAreMatchedWordByWord() {
        #expect(LibrarySearch.matches(name: "Comfort reads", query: "reads comf"))
        #expect(!LibrarySearch.matches(name: "Comfort reads", query: "rainy"))
    }
}
