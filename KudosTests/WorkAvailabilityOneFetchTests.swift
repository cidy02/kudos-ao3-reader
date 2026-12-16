import Foundation
import SwiftData
import Testing
@testable import Kudos

/// The availability check and the tag refresh read the same work page. When the check
/// already fetched it, the tags come from that response; a later refresh must not
/// fetch the page a second time (one fetch per work, all of its data).
@MainActor
struct WorkAvailabilityOneFetchTests {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    /// A work with no AO3 tags yet, as an EPUB import or a download 404 leaves it.
    private func sparseWork(id: Int = 7_001) -> SavedWork {
        let work = SavedWork(
            title: "Invented Title",
            author: "Invented Author",
            sourceURL: "https://archiveofourown.org/works/\(id)"
        )
        work.ao3WorkID = id
        return work
    }

    private nonisolated static func fullMetadata(id: Int = 7_001) -> AO3WorkMetadata {
        var metadata = AO3WorkMetadata(id: id, title: "Invented Title")
        metadata.fandoms = ["Invented Fandom"]
        metadata.relationships = ["Character A/Character B"]
        metadata.characters = ["Character A"]
        metadata.freeforms = ["Invented Tag"]
        metadata.warnings = ["No Archive Warnings Apply"]
        metadata.categories = ["F/M"]
        metadata.language = "English"
        metadata.words = 12_345
        metadata.chapters = "3/5"
        metadata.kudos = 10
        return metadata
    }

    @Test func theCheckFillsTagsFromItsOwnFetch() async throws {
        let context = try makeContext()
        let work = sparseWork()
        context.insert(work)
        #expect(work.needsAO3Refresh)
        let calls = CallCounter()

        let verdict = await WorkAvailability.confirm(work, in: context) { id in
            await calls.bump()
            return Self.fullMetadata(id: id)
        }

        #expect(verdict == .present)
        #expect(await calls.value == 1)
        #expect(work.workFandoms == ["Invented Fandom"])
        #expect(work.wordCount == 12_345)
        #expect(work.chapters == "3/5")
        #expect(work.workTagsFetched)
        #expect(!work.needsAO3Refresh)
    }

    @Test func aFlaggedWorkThatLoadsGetsItsTagsToo() async throws {
        let context = try makeContext()
        let work = sparseWork()
        work.ao3Unavailable = true
        context.insert(work)
        let calls = CallCounter()

        let verdict = await WorkAvailability.confirm(work, in: context) { id in
            await calls.bump()
            return Self.fullMetadata(id: id)
        }

        #expect(verdict == .present)
        #expect(!work.ao3Unavailable)
        #expect(await calls.value == 1)
        #expect(work.workFandoms == ["Invented Fandom"])
    }

    @Test func aPageWithNoTagsLeavesTheWorkRetryable() async throws {
        let context = try makeContext()
        let work = sparseWork()
        context.insert(work)

        let verdict = await WorkAvailability.confirm(work, in: context) { id in
            AO3WorkMetadata(id: id, title: "Invented Title")
        }

        #expect(verdict == .present)
        #expect(!work.workTagsFetched)
    }
}

private actor CallCounter {
    private(set) var value = 0
    func bump() { value += 1 }
}
