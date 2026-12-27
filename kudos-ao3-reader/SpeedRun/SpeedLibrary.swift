#if KUDOS_SPEED && os(iOS)
import CryptoKit
import Foundation
import SwiftData

/// Fills an empty speed-build store with an invented library shaped like a real one: a few big fandoms and
/// many small ones, books in every state, real EPUB files, sittings, highlights, queues and collections.
/// Every value comes from a fixed seed. The runs of an old and a new build start from a copy of one seeded
/// library, so neither side can be given the easier data.
///
/// The derived fields (search text, pinned cover) are written by the app's own functions, and sync states are
/// what the app's one-time upgrade leaves behind. Otherwise the app would spend each run filling them in.
@MainActor
enum SpeedLibrary {
    nonisolated static let smallestLibrary = 1_000
    /// The book the reader steps open: ordinal 3 is always in progress, kept, and long.
    nonisolated static let readingOrdinal = 3
    nonisolated static let detailOrdinal = 11

    /// The first queues, by size: how opening one grows with its length is measured on these.
    nonisolated static let queueSizes = [50, 100, 200, 400, 1_000]
    nonisolated static func queueID(ofSize size: Int) -> UUID {
        id(for: 31_000_001 + (queueSizes.firstIndex(of: size) ?? 0))
    }

    nonisolated static func ao3ID(for ordinal: Int) -> Int { 900_000_000 + ordinal }

    nonisolated static func id(for ordinal: Int) -> UUID {
        var bytes = UUID(uuidString: "5EED0000-0000-4000-8000-000000000000")!.uuid
        bytes.12 = UInt8(truncatingIfNeeded: ordinal >> 24)
        bytes.13 = UInt8(truncatingIfNeeded: ordinal >> 16)
        bytes.14 = UInt8(truncatingIfNeeded: ordinal >> 8)
        bytes.15 = UInt8(truncatingIfNeeded: ordinal)
        return UUID(uuid: bytes)
    }

    private struct Book {
        let file: URL
        let digest: String
        let chapterWords: [Int]
    }

    static func seed(
        works total: Int, in container: ModelContainer, progress: @escaping (String) -> Void
    ) async throws {
        let base = Calendar.current.startOfDay(for: .now)
        let books = try makeBooks()
        let device = ReadingLogService.deviceID()
        var tagNames: [String] = []
        for index in 0..<60 { tagNames.append("My tag \(SpeedWords.trope(index * 3))") }

        for start in stride(from: 0, to: total, by: 500) {
            try autoreleasepool {
                let context = ModelContext(container)
                context.autosaveEnabled = false
                var tags = try context.fetch(FetchDescriptor<Tag>(sortBy: [SortDescriptor(\.name)]))
                if tags.isEmpty {
                    tags = Array(Set(tagNames)).sorted().map { Tag(name: $0) }
                    tags.forEach { context.insert($0) }
                }
                for ordinal in start..<min(start + 500, total) {
                    try insertWork(ordinal, base: base, books: books, tags: tags, device: device, in: context)
                }
                try context.save()
            }
            progress("\(min(start + 500, total)) of \(total) works")
            await Task.yield()
        }
        progress("Queues and collections")
        try insertShelves(total: total, base: base, in: container)
    }

    // MARK: Files

    /// Twenty-four different books from 4,000 to 120,000 words. Each work gets its own copy of one.
    private static func makeBooks() throws -> [Book] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("speed-books", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try (0..<24).map { index in
            var random = SpeedRandom(seed: UInt64(90_000 + index))
            // Book 0 is the one the reader steps open: 20 chapters of about 3,500 words.
            let chapters = index == 0 ? 20 : [1, 1, 2, 4, 8, 14, 22, 30][index % 8]
            let words = index == 0 ? 3_500 : 1_800 + random.below(3_000)
            var counts: [Int] = []
            let bodies = (0..<chapters).map { number -> EPUBBuilder.Chapter in
                var body = ""
                var written = 0
                while written < words {
                    let text = SpeedWords.summary(&random, sentences: 4)
                    written += text.split(separator: " ").count
                    body += "<p>\(text)</p>\n"
                }
                counts.append(written)
                return EPUBBuilder.Chapter(title: "Chapter \(number + 1)", bodyXHTML: body)
            }
            let data = try EPUBBuilder.archive(
                metadata: EPUBBuilder.Metadata(
                    title: "Invented book \(index)", author: "Nobody", identifier: "kudos-speed-\(index)"
                ),
                chapters: bodies, modified: Date(timeIntervalSince1970: 1_767_225_600)
            )
            let file = folder.appendingPathComponent("\(index).epub")
            try data.write(to: file)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return Book(file: file, digest: digest, chapterWords: counts)
        }
    }

    // MARK: Works

    private static func insertWork(
        _ ordinal: Int, base: Date, books: [Book], tags: [Tag], device: String, in context: ModelContext
    ) throws {
        var random = SpeedRandom(seed: UInt64(ordinal + 1))
        let isReading = ordinal == readingOrdinal || random.chance(3)
        let isFinished = !isReading && random.chance(42)
        let isAbandoned = !isReading && !isFinished && random.chance(8)
        let title = SpeedWords.title(&random)
        let authorIndex = random.skewed(3_500)
        let author = SpeedWords.author(authorIndex)
        var summary = SpeedWords.summary(&random, sentences: 1 + random.below(5))
        // A quarter came from EPUB files and still hold markup, like the ones the app imports.
        if random.chance(25) { summary = "<p>\(summary)</p><p>With thanks &amp; <em>apologies</em>.</p>" }

        let ao3 = ao3ID(for: ordinal)
        let work = SavedWork(
            id: id(for: ordinal), title: title, author: author, summary: summary,
            sourceURL: "https://archiveofourown.org/works/\(ao3)"
        )
        work.ao3WorkID = ao3
        let daysAgo = Int(pow(Double(random.below(10_000)) / 10_000, 1.5) * 2_200)
        work.dateAdded = base.addingTimeInterval(-Double(daysAgo) * 86_400 - Double(ordinal % 80_000))
        work.createdAt = work.dateAdded
        work.lastModifiedAt = work.dateAdded
        // Ahead of every run, so that no run asks for updates and another doesn't.
        work.lastUpdateCheck = base.addingTimeInterval(3 * 86_400)
        work.syncStatus = .pending

        let fandoms = Array(Set((0..<(random.chance(18) ? 2 : 1)).map { _ in SpeedWords.fandom(random.skewed(420)) }))
            .sorted()
        let people = (0..<(2 + random.below(5))).map { _ in SpeedWords.person(random.skewed(500)) }
        work.workFandoms = fandoms
        work.workCharacters = people
        work.workRelationships = random.chance(70) ? ["\(people[0])/\(people[1])"] : ["\(people[0]) & \(people[1])"]
        work.workFreeforms = (0..<(3 + random.below(18))).map { _ in SpeedWords.trope(random.skewed(400)) }
        work.workTags = work.workFandoms + work.workRelationships + work.workCharacters + work.workFreeforms
        work.workTagsFetched = true
        work.workWarnings = [random.chance(80) ? "No Archive Warnings Apply" : "Graphic Depictions Of Violence"]
        work.workCategories = [["Gen", "M/M", "F/M", "F/F", "Multi"][random.below(5)]]
        // Hide Mature is on by default, and the two works that the steps open must not hide behind it.
        let roll = random.below(100)
        work.rating = [readingOrdinal, detailOrdinal].contains(ordinal) ? "General Audiences" : rating(roll)
        work.language = random.chance(94) ? "English" : "Español"
        if let identity = AO3AuthorIdentity(displayName: author, href: "/users/\(author)/pseuds/\(author)") {
            work.verifiedAuthorIdentities = [identity]
        }
        if random.chance(20) {
            work.seriesTitle = "The \(SpeedWords.fandom(ordinal % 900)) Letters"
            work.seriesPosition = 1 + random.below(9)
            work.ao3SeriesID = 800_000 + ordinal % 900
        }

        let bookIndex = ordinal == readingOrdinal ? 0 : 1 + random.below(books.count - 1)
        let book = books[bookIndex]
        let posted = book.chapterWords.count
        work.isComplete = random.chance(70)
        work.chapters = work.isComplete ? "\(posted)/\(posted)" : "\(posted)/?"
        // One unfinished work in ten has a chapter the reader hasn't seen.
        work.knownChapterCount = !work.isComplete && posted > 1 && random.chance(10) ? posted - 1 : posted
        work.wordCount = book.chapterWords.reduce(0, +)
        work.kudos = random.below(9_000)
        work.hits = work.kudos * 14
        work.comments = random.below(400)
        work.bookmarks = random.below(900)
        work.datePublished = "20\(18 + random.below(8))-0\(1 + random.below(9))-1\(random.below(10))"
        work.dateUpdated = work.datePublished

        work.isFinished = isFinished
        work.isFavorite = random.chance(6)
        // A person keeps, reads or favorites what is in their library; the rest is saved without a file.
        work.isSaved = isReading || random.chance(55) || !(isFinished || isAbandoned || work.isFavorite)
        work.hasEPUB = isReading || work.isSaved && random.chance(85) || random.chance(10)
        if work.hasEPUB {
            let file = Storage.worksDirectory.appendingPathComponent(work.effectiveAssetIdentifier)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.copyItem(at: book.file, to: file)
            work.epubDigest = book.digest
            work.downloadedAt = work.dateAdded
            // The app counts these at launch, 50 books at a time, until none is left.
            work.chapterWordCounts = book.chapterWords
        }
        if isReading || isFinished || isAbandoned {
            read(work, ordinal: ordinal, base: base, chapters: posted, finished: isFinished, device: device,
                 random: &random, in: context)
        }
        context.insert(work)
        if random.chance(30) { work.tags = [tags[random.skewed(tags.count)]] }
        work.pinCover(salt: 0, automatic: true)
        WorkSearchIndex.reindex(work)
        if work.hasEPUB, random.chance(12) {
            let spine = random.below(posted)
            context.insert(ReadingAnnotation(
                id: id(for: 40_000_000 + ordinal), work: work, kind: .highlight,
                locatorString: locator(chapter: spine, chapters: posted, progress: 0.4),
                selectedText: SpeedWords.sentence(&random), note: random.chance(40) ? "Come back to this" : "",
                progression: Double(spine) / Double(posted), spineIndex: spine, chapterTitle: "Chapter \(spine + 1)",
                createdAt: work.lastReadDate ?? base
            ))
        }
    }

    private static func rating(_ roll: Int) -> String {
        switch roll {
        case ..<20: "General Audiences"
        case ..<54: "Teen And Up Audiences"
        case ..<74: "Mature"
        case ..<93: "Explicit"
        default: "Not Rated"
        }
    }

    private static func locator(chapter: Int, chapters: Int, progress: Double) -> String {
        let total = (Double(chapter) + progress) / Double(max(chapters, 1))
        return "{\"href\":\"OEBPS/chapter-\(chapter + 1).xhtml\",\"type\":\"application/xhtml+xml\","
            + "\"title\":\"Chapter \(chapter + 1)\",\"locations\":{\"position\":\(chapter * 12 + 1),"
            + "\"progression\":\(progress),\"totalProgression\":\(total)}}"
    }

    private static func read(
        _ work: SavedWork, ordinal: Int, base: Date, chapters: Int, finished: Bool, device: String,
        random: inout SpeedRandom, in context: ModelContext
    ) {
        let sittings = 1 + random.below(5)
        let span = max(1, base.timeIntervalSince(work.dateAdded))
        let last = base.addingTimeInterval(-min(span, Double(random.below(500)) * 86_400) * 0.9)
        let endChapter = finished ? chapters - 1 : random.below(chapters)
        work.lastReadDate = last
        work.progressModifiedAt = last
        work.lastModifiedAt = max(work.dateAdded, last)
        work.lastSpineIndex = endChapter
        work.lastScrollFraction = finished ? 1 : 0.4
        work.readiumLocator = locator(chapter: endChapter, chapters: chapters, progress: finished ? 1 : 0.4)
        for sitting in 0..<sittings {
            let start = last.addingTimeInterval(-Double(sittings - sitting) * 86_400 * 1.3)
            let seconds = Double(300 + random.below(3_000))
            let session = ReadingSession(
                id: id(for: 20_000_000 + ordinal * 8 + sitting), workID: work.id, ao3WorkID: work.ao3WorkID,
                sourceURL: work.sourceURL, workTitle: work.title, startedAt: start,
                endedAt: start.addingTimeInterval(seconds), durationSeconds: seconds, activeSeconds: seconds,
                deviceID: device, rulesVersion: ReadingLogService.currentRulesVersion,
                lastSpineIndex: min(sitting, endChapter), chapterTitle: "Chapter \(min(sitting, endChapter) + 1)",
                endingProgress: Double(sitting + 1) / Double(sittings) * (finished ? 1 : 0.6),
                wordCount: work.wordCount, chapterCountAtVisit: chapters,
                didFinish: finished && sitting == sittings - 1
            )
            session.snapshot(from: work)
            context.insert(session)
        }
    }

    // MARK: Shelves

    private static func insertShelves(total: Int, base: Date, in container: ModelContainer) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let all = try context.fetch(FetchDescriptor<SavedWork>())
        let works = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        var random = SpeedRandom(seed: 77)

        func pick(_ count: Int) -> [SavedWork] {
            let start = random.below(total)
            // 7,919 is prime, so a walk by it doesn't repeat inside one shelf.
            return (0..<min(count, total / 2)).compactMap { works[id(for: (start + $0 * 7_919) % total)] }
        }

        for index in 0..<40 {
            let collection = WorkCollection(name: "\(SpeedWords.trope(index)) shelf")
            collection.id = id(for: 30_000_000 + index)
            collection.dateAdded = base.addingTimeInterval(-Double(index) * 86_400 * 9)
            // Not the one of 400 works: Home would be timed with a shelf few people pin.
            collection.showsOnHome = index == 1 || index == 2
            collection.syncStatus = .pending
            context.insert(collection)
            collection.works = pick(index == 0 ? 400 : 10 + random.below(90))
        }
        let saved = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        saved.syncStatus = .pending
        fill(saved, with: pick(total * 22 / 100), number: 0, base: base, in: context)
        for index in 1..<25 {
            let queue = ReadingQueue(
                id: id(for: 31_000_000 + index), name: "\(SpeedWords.trope(index + 30)) queue",
                // Home shows the first three queues, so the long ones come last.
                sortOrder: index <= queueSizes.count ? 100 + index : index,
                dateCreated: base.addingTimeInterval(-Double(index) * 86_400 * 11), dateUpdated: base
            )
            queue.keepsWorksOffline = index.isMultiple(of: 3)
            queue.syncStatus = .pending
            context.insert(queue)
            let size = index <= queueSizes.count ? queueSizes[index - 1] : 8 + random.below(70)
            fill(queue, with: pick(size), number: index, base: base, in: context)
        }
        for index in 0..<6 {
            var filters = AO3SearchFilters()
            filters.query = SpeedWords.trope(index)
            context.insert(SavedSearch(name: "Search \(index + 1)", filters: filters))
        }
        try context.save()
    }

    private static func fill(
        _ queue: ReadingQueue, with works: [SavedWork], number: Int, base: Date, in context: ModelContext
    ) {
        var memberships: [ReadingQueueMembership] = []
        for (order, work) in works.enumerated() {
            let membership = ReadingQueueMembership(
                id: id(for: 32_000_000 + number * 20_000 + order), queue: nil, work: work,
                queuedAt: base.addingTimeInterval(-Double(order) * 3_600), sortOrderInQueue: order
            )
            membership.syncStatus = .pending
            context.insert(membership)
            work.isQueuedForLater = true
            if work.hasEPUB {
                work.epubPreservationStatus = .preserved
                work.preservedAt = base
            }
            memberships.append(membership)
        }
        // Both sides at once: growing the array one row at a time is quadratic.
        queue.memberships = memberships
        queue.lastMembershipChangedAt = base
    }
}
#endif
