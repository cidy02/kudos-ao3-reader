import Foundation
import SwiftData
import Testing
@testable import Kudos

/// What a reader would notice missing. Two libraries that hold the same thing are equal.
nonisolated struct LibraryFacts: Equatable {
    nonisolated struct Book: Equatable {
        var title: String
        var author: String
        var chapters: String
        /// Hide Mature goes by it.
        var rating: String
        var tags: [String]
        var isFavorite: Bool
        var place: String
        /// The same place as the Mac's reader keeps it.
        var chapter: Int
        var chapterShare: Double
        var lastRead: Date?
        /// The book's fingerprint, read from the disk.
        var file: String?
    }

    /// Books by AO3's number, which stays the same on every device.
    var books: [Int: Book] = [:]
    /// Queues and collections by name, as the numbers in them, queues in order.
    var queues: [String: [Int]] = [:]
    var collections: [String: Set<Int>] = [:]
    var searches: [String: AO3SearchFilters] = [:]
    var notes: [String] = []
    /// Saved links, followed tags, favorites, learned tag names and sittings, each as one line.
    var others: [String] = []
}

extension Phone {
    func all<Model: PersistentModel>(_: Model.Type) throws -> [Model] { try context.fetch(FetchDescriptor<Model>()) }

    func liveWorks() throws -> [SavedWork] { try works().filter { !$0.isPendingDeletion } }

    func facts() throws -> LibraryFacts {
        var facts = LibraryFacts()
        for work in try liveWorks() {
            let id = try #require(work.ao3WorkID)
            #expect(facts.books[id] == nil, "\(work.title) is in the library twice")
            facts.books[id] = LibraryFacts.Book(
                title: work.title, author: work.author, chapters: work.chapters, rating: work.rating,
                tags: work.tags.map(\.name).sorted(), isFavorite: work.isFavorite, place: work.readiumLocator,
                chapter: work.lastSpineIndex, chapterShare: work.lastScrollFraction, lastRead: work.lastReadDate,
                file: work.hasEPUB ? Storage.fileDigest(at: work.fileURL) ?? "no file" : nil
            )
        }
        for queue in try all(ReadingQueue.self) where !queue.isPendingDeletion && !queue.memberships.isEmpty {
            facts.queues[queue.name] = queue.memberships.filter { !$0.isPendingDeletion }
                .sorted { $0.sortOrderInQueue < $1.sortOrderInQueue }
                .compactMap(\.work).filter { !$0.isPendingDeletion }.compactMap(\.ao3WorkID)
        }
        for collection in try all(WorkCollection.self) where !collection.isPendingDeletion {
            facts.collections[collection.name] = Set(
                collection.works.filter { !$0.isPendingDeletion }.compactMap(\.ao3WorkID)
            )
        }
        for search in try all(SavedSearch.self) { facts.searches[search.name] = search.filters }
        facts.notes = try all(ReadingAnnotation.self).filter { !$0.isPendingDeletion }
            .map { "\($0.work?.ao3WorkID ?? 0): \($0.selectedText) / \($0.note)" }.sorted()
        facts.others = try all(Bookmark.self).map { "link \($0.title) \($0.urlString)" }
            + all(FollowedTag.self).map { "follows \($0.name) \($0.ao3TagID)" }
            + all(ReadingFavorite.self).map { "favorite \($0.kindRaw) \($0.displayName)" }
            + all(TagAlias.self).map { "\($0.name) means \($0.canonicalName)" }
            + all(ReadingSession.self).map { "read \($0.ao3WorkID ?? 0) for \($0.durationSeconds) s" }
        facts.others.sort()
        return facts
    }

    /// Two downloaded works and one of everything a reader makes of them.
    func stockLibrary() async throws {
        #expect(try await download(FakeAO3.Work.threeChapters, FakeAO3.Work.short) == [.done, .done])
        let long = try work(FakeAO3.Work.threeChapters)
        let short = try work(FakeAO3.Work.short)
        long.isFavorite = true
        long.rating = "Mature"
        long.tags.append(Kudos.Tag(name: "comfort"))
        long.markModified()
        read(long, toChapter: 2, of: 3)

        let queue = ReadingQueueService.createQueue(named: "Rainy days", in: context)
        ReadingQueueService.add(short, to: queue, in: context)
        ReadingQueueService.add(long, to: queue, in: context)
        let collection = WorkCollection(name: "Harbours")
        context.insert(collection)
        CollectionWorkPicker.add([long], to: collection, in: context)

        var filters = AO3SearchFilters()
        filters.additionalTags = "Lighthouses"
        filters.completion = .complete
        context.insert(SavedSearch(name: "Lamps", filters: filters))
        context.insert(ReadingAnnotation(
            work: long, kind: .highlight, locatorString: Self.place(inChapter: 1, of: 3),
            selectedText: "the lamplighter counted", note: "Where it starts."
        ))
        context.insert(Bookmark(title: "Kettle on AO3", urlString: "https://archiveofourown.org/works/910003"))
        context.insert(FollowedTag(ao3TagID: 5551, name: "Lighthouses"))
        context.insert(ReadingFavorite(kind: .tag, targetKey: "Slow Mornings", displayName: "Slow Mornings"))
        context.insert(TagAlias(name: "Lighthouse", canonicalName: "Lighthouses", kind: .freeform))
        let evening = Date(timeIntervalSince1970: 1_796_000_000)
        context.insert(ReadingSession(
            workID: long.id, ao3WorkID: long.ao3WorkID, sourceURL: long.sourceURL, workTitle: long.title,
            startedAt: evening, endedAt: evening + 600, durationSeconds: 600
        ))
        defaults.set(23.0, forKey: "readerFontPt")
        try context.save()
    }

    /// The reader reads on, and closes the book halfway through this chapter.
    func read(_ work: SavedWork, toChapter chapter: Int, of count: Int) {
        // A whole second survives being written to a file unchanged, so facts compare exactly.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        work.applyDebouncedReadiumLocator(Self.place(inChapter: chapter, of: count), at: now)
        // The preface comes before the first chapter.
        work.lastSpineIndex = chapter
        work.lastScrollFraction = 0.5
        work.markProgressModified(now)
    }

    static func place(inChapter chapter: Int, of count: Int) -> String {
        let total = (Double(chapter) - 0.5) / Double(count)
        return #"{"href":"chapter\#(chapter).xhtml","locations":{"progression":0.5,"totalProgression":\#(total)},"#
            + #""type":"application/xhtml+xml"}"#
    }
}
