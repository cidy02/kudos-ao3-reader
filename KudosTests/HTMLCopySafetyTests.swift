import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Phone test build. An HTML copy has no field in the library's records, so every place
/// that asks "is there a copy?" has to ask for it: deletes that sync, a second download, a
/// new version over an old one. Invented works; nothing reaches AO3.
@MainActor
@Suite(.serialized)
struct HTMLCopySafetyTests {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            ChapterUpdateEvent.self, SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self, ReadingSession.self, ReadingFavorite.self,
            FandomReadWatermark.self
        ])
        return ModelContext(try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        ))
    }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).html"))
    }

    private func work(_ id: Int, in context: ModelContext) -> SavedWork {
        let work = SavedWork(
            title: "The Lighthouse Almanac", author: "Riley Harbor",
            sourceURL: "https://archiveofourown.org/works/\(id)"
        )
        work.ao3WorkID = id
        work.hasEPUB = false
        context.insert(work)
        return work
    }

    private func htmlWork(_ id: Int, in context: ModelContext) async throws -> SavedWork {
        let work = work(id, in: context)
        try await AO3HTMLLibraryStore.install(fixture("ao3_download_multi_chapter"), updatedAt: 1, for: work)
        return work
    }

    // MARK: Nothing treats an HTML copy as no copy

    /// Update from inside the book: AO3 sends HTML, which is what Read opens next time.
    @Test func theCopyOnScreenStaysWhenAnotherOneTakesOver() async throws {
        let context = try makeContext()
        let work = work(920_000_030, in: context)
        defer {
            AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        #expect(WorkReaderPreparation.copyToRead(for: work, shown: nil) == nil)
        work.hasEPUB = true
        try FileManager.default.createDirectory(at: Storage.worksDirectory, withIntermediateDirectories: true)
        try Data("epub".utf8).write(to: work.fileURL)
        #expect(WorkReaderPreparation.copyToRead(for: work, shown: nil) == .epub)

        try await AO3HTMLLibraryStore.install(fixture("ao3_download_multi_chapter"), updatedAt: 1, for: work)
        AO3HTMLLibraryStore.setOpensHTML(true, forWorkID: work.id)
        #expect(WorkReaderPreparation.copyToRead(for: work, shown: nil) == .html)
        #expect(WorkReaderPreparation.copyToRead(for: work, shown: .epub) == .epub)
        // Its file gone (freed, or restored as another copy), the other one takes over.
        try FileManager.default.removeItem(at: work.fileURL)
        #expect(WorkReaderPreparation.copyToRead(for: work, shown: .epub) == .html)
    }

    @Test func anHTMLCopyCountsAsACopy() async throws {
        let context = try makeContext()
        let work = try await htmlWork(920_000_001, in: context)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }

        // Clear Reading History deletes works without a copy, on every device.
        #expect(LocalDataClearDialogs.freedHistory(from: [work]).isEmpty)
        #expect(DownloadQueue.disposition(for: work) == .skip)
        // Closing Add to Queue drops a record nothing uses: this one has a copy.
        ReadingQueueService.discardUnattachedMetadataIfNeeded(work, in: context)
        #expect(work.modelContext != nil)
        // An empty (or unreadable) library takes no copy with it at launch.
        AO3HTMLLibraryStore.removeOrphanedCopies(in: try makeContext())
        #expect(FileManager.default.fileExists(atPath: AO3HTMLLibraryStore.htmlURL(for: work).path))
        #expect(AO3HTMLLibraryStore.hasReadableHTML(for: work))
    }

    /// Clear Reading History on a device that never had the copy: HTML copies don't sync,
    /// so a work downloaded since AO3 went HTML-only may still be read on another device.
    @Test func historyThatMayBeReadElsewhereIsNotCleared() throws {
        let context = try makeContext()
        let elsewhere = work(920_000_002, in: context)
        elsewhere.downloadedAt = LocalDataClearDialogs.firstHTMLDownloads.addingTimeInterval(3_600)
        #expect(LocalDataClearDialogs.freedHistory(from: [elsewhere]).isEmpty)

        // Before that day every download was an EPUB, and those sync (a first HTML copy
        // moves the date).
        let older = work(920_000_003, in: context)
        older.downloadedAt = LocalDataClearDialogs.firstHTMLDownloads.addingTimeInterval(-3_600)
        // An EPUB this device held once doesn't say what another holds now.
        let freed = work(920_000_004, in: context)
        freed.downloadedAt = LocalDataClearDialogs.firstHTMLDownloads.addingTimeInterval(3_600)
        freed.epubDigest = "abc"
        // Never downloaded.
        let opened = work(920_000_005, in: context)
        let cleared = LocalDataClearDialogs.freedHistory(from: [older, freed, opened, elsewhere])
        #expect(Set(cleared.map(\.id)) == [older.id, opened.id])
    }

    /// The sync merge itself, not only the rule it asks: another device's record that still
    /// says "deleted from AO3" doesn't undo a later check, and a later one that says so counts.
    @Test func theSyncMergeKeepsTheNewerAnswerAboutAO3() throws {
        let checked = Date().addingTimeInterval(-3_600)
        for (backupIsNewer, expected) in [(false, false), (true, true)] {
            let source = try makeContext()
            let theirs = work(920_000_006, in: source)
            theirs.ao3Unavailable = true
            theirs.lastAvailabilityCheck = checked.addingTimeInterval(backupIsNewer ? 1_800 : -1_800)
            let name = "HTMLCopySafetyTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let contents = try KudosBackupService.makeContents(
                works: [theirs], bookmarks: [], fonts: [], collections: [], readingQueues: [], defaults: defaults
            )

            let context = try makeContext()
            let mine = SavedWork(
                id: theirs.id, title: theirs.title, author: theirs.author, sourceURL: theirs.sourceURL
            )
            mine.ao3WorkID = theirs.ao3WorkID
            mine.hasEPUB = false
            mine.lastAvailabilityCheck = checked
            context.insert(mine)
            try context.save()
            _ = try KudosBackupService.restore(contents, into: context, defaults: defaults, mode: .reconcile)
            let merged = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
            #expect(merged.ao3Unavailable == expected)
        }
    }

    // MARK: A new version over an old one

    @Test func aRefusedVersionLeavesTheCopyAndItsPlace() async throws {
        let context = try makeContext()
        let work = try await htmlWork(920_000_007, in: context)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        let place = AO3HTMLLibraryStore.Progress(
            chapter: 2, fraction: 0.4, readAt: nil, chapterNumber: 2, chapterCount: 2
        )
        AO3HTMLLibraryStore.setProgress(place, forWorkID: work.id)
        let before = try Data(contentsOf: AO3HTMLLibraryStore.htmlURL(for: work))

        await #expect(throws: AO3HTMLLibraryStore.InstallError.noReadableChapters) {
            try await AO3HTMLLibraryStore.install(fixture("ao3_download_no_chapters"), updatedAt: 2, for: work)
        }
        #expect(try Data(contentsOf: AO3HTMLLibraryStore.htmlURL(for: work)) == before)
        #expect(AO3HTMLLibraryStore.progress(forWorkID: work.id) == place)
    }

    @Test func thePlaceFollowsTheNewNumberOfChapters() async throws {
        let context = try makeContext()
        let work = try await htmlWork(920_000_008, in: context)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        AO3HTMLLibraryStore.setProgress(
            .init(chapter: 2, fraction: 0.4, readAt: nil, chapterNumber: 2, chapterCount: 2), forWorkID: work.id
        )
        // A chapter was taken down: the place stays inside the copy.
        try await AO3HTMLLibraryStore.install(fixture("ao3_download_one_chapter"), updatedAt: 2, for: work)
        var place = try #require(AO3HTMLLibraryStore.progress(forWorkID: work.id))
        #expect(place.chapterNumber == 1)
        #expect(place.chapterCount == 1)
        #expect(place.fraction == 0.4)

        // At the end of what was the last chapter, a new one opens at its top.
        AO3HTMLLibraryStore.setProgress(
            .init(chapter: 1, fraction: 1, readAt: nil, chapterNumber: 1, chapterCount: 1), forWorkID: work.id
        )
        try await AO3HTMLLibraryStore.install(fixture("ao3_download_multi_chapter"), updatedAt: 3, for: work)
        place = try #require(AO3HTMLLibraryStore.progress(forWorkID: work.id))
        #expect(place.chapterNumber == nil)
        #expect(place.chaptersBefore == 1)
        #expect(place.chapterCount == 2)
        #expect(place.fraction == 0)
    }

    // MARK: An EPUB and an HTML copy of one work

    /// Whichever copy opens is the one whose place, chapter and progress count.
    @Test func theCopyThatOpensIsTheOneWhosePlaceCounts() async throws {
        let context = try makeContext()
        let work = try await htmlWork(920_000_009, in: context)
        defer {
            AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        try Data("an invented EPUB".utf8).write(to: work.fileURL)
        work.hasEPUB = true
        work.legacyReaderProgress = 0.9
        work.lastSpineIndex = 7
        AO3HTMLLibraryStore.setProgress(
            .init(chapter: 1, fraction: 0.5, readAt: Date(), chapterNumber: 1, chapterCount: 2), forWorkID: work.id
        )
        #expect(WorkReaderPreparation.hasReadableEPUB(for: work))
        #expect(work.readingProgress == 0.9)
        #expect(ReadingLogService.spineIndex(for: work) == 7)

        AO3HTMLLibraryStore.setOpensHTML(true, forWorkID: work.id)
        #expect(!WorkReaderPreparation.hasReadableEPUB(for: work))
        #expect(work.readingProgress == 0.25)
        #expect(ReadingLogService.spineIndex(for: work) == 1)

        // An emptied file can't be read, so the EPUB opens again.
        try Data().write(to: AO3HTMLLibraryStore.htmlURL(for: work))
        #expect(WorkReaderPreparation.hasReadableEPUB(for: work))
        #expect(work.readingProgress == 0.9)
    }

    /// The reader picked this EPUB in Files: it opens, though the work was read as HTML.
    @Test func anEPUBTheReaderChoseIsTheOneThatOpens() async throws {
        let sample = try #require(Bundle(for: DownloadQueueSpacingTests.BundleAnchor.self)
            .url(forResource: "sample", withExtension: "epub"))
        let context = try makeContext()
        let first = try await importUserEPUB(sample, verifyAvailability: false, into: context)
        let work = first.work
        defer {
            AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
            try? FileManager.default.removeItem(at: work.fileURL)
        }
        try await AO3HTMLLibraryStore.install(fixture("ao3_download_multi_chapter"), updatedAt: 1, for: work)
        AO3HTMLLibraryStore.setOpensHTML(true, forWorkID: work.id)
        // Freed, as Remove Download leaves it (the file stays only so the import, which knows
        // a file without an AO3 address by its size, finds this work).
        work.hasEPUB = false

        let again = try await importUserEPUB(sample, verifyAvailability: false, into: context)
        #expect(again.work.id == work.id)
        #expect(!AO3HTMLLibraryStore.opensHTML(forWorkID: work.id))
        #expect(WorkReaderPreparation.hasReadableEPUB(for: work))
    }

    /// The launch clean-up takes copies whose work is gone, and no other.
    @Test func onlyACopyWithoutItsWorkIsCleanedUp() async throws {
        let context = try makeContext()
        let kept = try await htmlWork(920_000_012, in: context)
        let gone = try await htmlWork(920_000_013, in: context)
        let (keptID, goneID) = (kept.id, gone.id)
        defer { for id in [keptID, goneID] { AO3HTMLLibraryStore.removeCopy(forWorkID: id) } }
        context.delete(gone)
        try context.save()
        let orphans = AO3HTMLLibraryStore.orphanedCopies(in: context)
        #expect(orphans.contains(goneID))
        #expect(!orphans.contains(keptID))
    }

    /// Delete keeps the copy for Restore; Delete Permanently takes the copy, its place and
    /// the choice with the work.
    @Test func deletingForGoodTakesTheCopyAndItsPlace() async throws {
        let context = try makeContext()
        let work = try await htmlWork(920_000_031, in: context)
        let id = work.id
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: id) }
        AO3HTMLLibraryStore.setProgress(
            AO3HTMLLibraryStore.Progress(
                chapter: 1, fraction: 0.4, readAt: Date(), chapterNumber: 1, chapterCount: 2
            ), forWorkID: id
        )
        AO3HTMLLibraryStore.setOpensHTML(true, forWorkID: id)
        PreservedWorkService.softDelete(work, in: context)
        #expect(AO3HTMLLibraryStore.hasCopy(forWorkID: id))
        #expect(AO3HTMLLibraryStore.progress(forWorkID: id) != nil)

        PreservedWorkService.deletePermanently(work, in: context)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).isEmpty)
        AO3HTMLLibraryStore.forgetCaches()
        #expect(!AO3HTMLLibraryStore.hasCopy(forWorkID: id))
        #expect(AO3HTMLLibraryStore.progress(forWorkID: id) == nil)
        #expect(AO3HTMLLibraryStore.copyChapters(forWorkID: id) == nil)
        #expect(UserDefaults.standard.object(forKey: "htmlReader.opensHTML.\(id.uuidString)") == nil)
    }

    /// Recently Deleted's "Delete" on a finished work's held EPUB says what goes and what stays.
    @Test func freeingAHeldEPUBSaysThatTheHTMLCopyStays() async throws {
        let context = try makeContext()
        let work = try await htmlWork(920_000_032, in: context)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        #expect(RecentlyDeletedEntry.heldCopyDeletionMessage(work).contains("HTML copy stays"))
        AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
        #expect(!RecentlyDeletedEntry.heldCopyDeletionMessage(work).contains("HTML copy stays"))
    }

    /// What a relaunch finds: the copy, its place, the choice and its chapters are on the
    /// disk, not only in memory.
    @Test func theCopyAndItsPlaceOutliveARelaunch() async throws {
        let context = try makeContext()
        let work = try await htmlWork(920_000_014, in: context)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        let place = AO3HTMLLibraryStore.Progress(
            chapter: 2, fraction: 0.4, readAt: Date(timeIntervalSince1970: 1_796_600_000),
            chapterNumber: 2, chapterCount: 2
        )
        AO3HTMLLibraryStore.setProgress(place, forWorkID: work.id)
        AO3HTMLLibraryStore.setOpensHTML(true, forWorkID: work.id)
        let chapters = try #require(AO3HTMLLibraryStore.copyChapters(forWorkID: work.id))
        AO3HTMLLibraryStore.forgetCaches()
        #expect(AO3HTMLLibraryStore.hasCopy(forWorkID: work.id))
        #expect(AO3HTMLLibraryStore.progress(forWorkID: work.id) == place)
        #expect(AO3HTMLLibraryStore.opensHTML(forWorkID: work.id))
        #expect(AO3HTMLLibraryStore.copyChapters(forWorkID: work.id)?.count == chapters.count)
    }

    /// A work half read as HTML shows in Reading Now and in History, by its own read time,
    /// and never writes the date that syncs.
    @Test func aWorkReadAsHTMLIsStartedAndOrderedByItsOwnTime() async throws {
        let context = try makeContext()
        let work = try await htmlWork(920_000_015, in: context)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        #expect(!work.hasStartedReading)
        let read = Date(timeIntervalSince1970: 1_796_600_000)
        AO3HTMLLibraryStore.setProgress(
            .init(chapter: 1, fraction: 0.5, readAt: read, chapterNumber: 1, chapterCount: 2), forWorkID: work.id
        )
        #expect(work.hasStartedReading)
        #expect(work.shelfLastReadDate == read)
        #expect(work.lastReadDate == nil)

        // Clear Reading Positions forgets the place and keeps the shelf.
        #expect(LocalDataClearing.selectReadingPositions(from: [work]).map(\.id) == [work.id])
        #expect(LocalDataClearing.clearReadingPositions(from: [work], in: context) == 1)
        #expect(!AO3HTMLLibraryStore.hasPlace(forWorkID: work.id))
        #expect(work.shelfLastReadDate == read)
    }

    /// "New chapters" counts from the copy on this device. `knownChapterCount` syncs, so
    /// another device's Update would hide them here.
    @Test func newChaptersCountFromThisDevicesCopy() async throws {
        let context = try makeContext()
        let work = work(920_000_016, in: context)
        work.chapters = "2/?"
        try await AO3HTMLLibraryStore.install(fixture("ao3_download_multi_chapter"), updatedAt: 1, for: work)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        #expect(!work.hasUpdate)
        work.chapters = "3/?"
        work.knownChapterCount = 3
        #expect(work.hasUpdate)
        #expect(work.newChapterCount == 1)
        #expect(work.seenChapterCount == 2)
        // Without a copy here the synced count is all there is.
        AO3HTMLLibraryStore.removeCopy(forWorkID: work.id)
        #expect(!work.hasUpdate)
    }

    /// The author took two chapters down and the library still says 4: the new copy has
    /// all there is, so Update doesn't come back for ever. A later chapter does count.
    @Test func aCopyShorterThanAnOldCountIsNotBehind() async throws {
        let context = try makeContext()
        let work = work(920_000_017, in: context)
        work.chapters = "4/4"
        work.knownChapterCount = 3
        try await AO3HTMLLibraryStore.install(fixture("ao3_download_multi_chapter"), updatedAt: 1, for: work)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        #expect(!work.hasUpdate)
        work.chapters = "3/4"
        #expect(work.hasUpdate)
    }

    @Test func aLongerChapterListKeepsThePlannedTotal() {
        let work = SavedWork(title: "The Lighthouse Almanac", author: "Riley Harbor")
        for (before, posted, after) in [
            ("5/?", 6, "6/?"), ("5/12", 6, "6/12"), ("5/5", 6, "6/?"), ("6/12", 5, "6/12"), ("", 2, "2/?")
        ] {
            work.chapters = before
            work.notePostedChapters(posted)
            #expect(work.chapters == after)
        }
    }

    /// Chapters only the HTML copy has are words read, though the word counts come from
    /// the older EPUB. A sitting in that EPUB is counted as before.
    @Test func newChaptersReadAsHTMLCountTheirWords() async throws {
        let context = try makeContext()
        let work = work(920_000_018, in: context)
        work.chapterWordCounts = Array(repeating: 5_000, count: 10)
        work.wordCount = 60_000
        work.chapters = "12/?"
        try await AO3HTMLLibraryStore.install(fixture("ao3_download_multi_chapter"), updatedAt: 1, for: work)
        defer { AO3HTMLLibraryStore.removeCopy(forWorkID: work.id) }
        let now = Date()
        func sitting(_ offset: TimeInterval, from start: Double, to end: Double, words: Int, of chapters: Int)
            -> ReadingSession {
            ReadingSession(
                workID: work.id, startedAt: now.addingTimeInterval(offset),
                endedAt: now.addingTimeInterval(offset + 600), durationSeconds: 600,
                startProgress: start, endingProgress: end, wordCount: words, chapterCountAtVisit: chapters
            )
        }
        let epub = sitting(-86_400, from: 0, to: 1, words: 50_000, of: 10)
        let html = sitting(3_600, from: 10.0 / 12.0, to: 1, words: 60_000, of: 12)
        let read = ReadingLogService.wordsRead(sessions: [epub, html], works: [work])
        #expect(read[epub.id] == 50_000)
        #expect(read[html.id] == 10_000)

        // The old EPUB opened again after AO3 grew, before the HTML copy came.
        let stale = sitting(-3_600, from: 0.5, to: 1, words: 60_000, of: 12)
        let mixed = ReadingLogService.wordsRead(sessions: [epub, stale, html], works: [work])
        #expect(mixed[stale.id] == 0)
        #expect(mixed[html.id] == 10_000)
    }

    /// Notes and the Afterword aren't chapters: a saved chapter opens at its own section.
    @Test func aSavedChapterOpensAtItsOwnSection() {
        func section(_ title: String, _ isChapter: Bool) -> HTMLReaderDocument.Section {
            HTMLReaderDocument.Section(title: title, isChapter: isChapter, blocks: [])
        }
        let sections = [
            section("About This Work", false), section("One", true), section("Two", true), section("Afterword", false)
        ]
        func index(number: Int?, before: Int?) -> Int? {
            HTMLReaderView.sectionIndex(
                for: .init(
                    chapter: 0, fraction: 0, readAt: nil, chapterNumber: number, chapterCount: 2, chaptersBefore: before
                ),
                in: sections
            )
        }
        #expect(index(number: 1, before: nil) == 1)
        #expect(index(number: 2, before: nil) == 2)
        #expect(index(number: nil, before: 0) == 0)
        #expect(index(number: nil, before: 2) == 3)
        #expect(index(number: 3, before: nil) == nil)
    }

    // MARK: Ratings

    /// A stricter rating replaces the stored one; a lower one, from a listing that may be
    /// older than the record, doesn't.
    @Test func aStoredRatingIsRaisedNeverLowered() async throws {
        let context = try makeContext()
        let work = work(920_000_019, in: context)
        work.rating = "Teen And Up Audiences"
        var listing = AO3WorkSummary.subscription(id: 920_000_019, title: work.title, authors: ["riley"])
        listing.rating = "General Audiences"
        ReadingQueueService.applyRemoteMetadata(listing, to: work)
        #expect(work.rating == "Teen And Up Audiences")
        listing.rating = "Explicit"
        ReadingQueueService.applyRemoteMetadata(listing, to: work)
        #expect(work.rating == "Explicit")
        listing.rating = "General Audiences"
        ReadingQueueService.applyRemoteMetadata(listing, to: work)
        #expect(work.rating == "Explicit")

        // The work's own page, read in the background for its tags.
        let other = self.work(920_000_020, in: context)
        other.rating = "Teen And Up Audiences"
        await WorkTags.refreshFromAO3(for: other, in: context) { id in
            var page = AO3WorkMetadata(id: id, title: "The Lighthouse Almanac", authors: ["riley"], fandoms: ["Original Work"])
            page.rating = "Mature"
            return page
        }
        #expect(other.rating == "Mature")
    }

    /// Deleted while its page loaded, so the new rating never reached the record: Recently
    /// Deleted covers it all the same.
    @Test func aRatingLearnedAfterADeleteCoversTheRecordToo() throws {
        let id = 920_000_021
        let context = try makeContext()
        let work = work(id, in: context)
        work.rating = "General Audiences"
        PreservedWorkService.softDelete(work, in: context)
        let gate = PrivacyGate()
        #expect(!gate.isConcealed(work, enabled: true))
        AO3LearnedRatings.shared.note("Explicit", forWorkID: id)
        defer { AO3LearnedRatings.shared.note("General Audiences", forWorkID: id) }
        #expect(gate.isHidden(work, enabled: true, mode: .hide))
        #expect(gate.isBlurred(work, enabled: true, mode: .obscure))
        #expect(gate.isConcealed(work, enabled: true))
    }

    // MARK: Subscriptions

    /// The library knows the work's rating but has no copy here (it is on another device):
    /// the row is covered, and says nothing about a copy.
    @Test func aWorkWithNoCopyHereStillLendsItsRating() throws {
        let context = try makeContext()
        let adult = work(920_000_010, in: context)
        adult.rating = "Explicit"
        let tame = work(920_000_011, in: context)
        tame.rating = "General Audiences"
        let facts = SubscriptionLibraryFacts.index([adult, tame], ids: [920_000_010, 920_000_011])
        let covered = try #require(facts[920_000_010])
        #expect(covered.adultRating == "Explicit")
        #expect(covered.isPrivacyOnly)
        #expect(covered.forRows == nil)
        #expect(facts[920_000_011] == nil)
    }

    // MARK: What a page that hides the work stops

    /// The page's rating is known before anything is downloaded, and a rating that hides
    /// the work ends it there.
    @Test func aRatingThatHidesTheWorkEndsItBeforeTheDownload() async throws {
        let page = String(decoding: try fixture("ao3_download_work_menu_html_only"), as: UTF8.self)
        var rating = ""
        await #expect(throws: CancellationError.self) {
            _ = try await AO3DownloadPlan.acquire(
                workID: 900_000_001,
                fetchWorkPage: { _, _ in (page, URL(string: "https://archiveofourown.org/works/900000001")) },
                downloadHTML: { _, _, _ in
                    Issue.record("downloaded a work its page had just hidden")
                    throw AO3Error.notFound
                },
                downloadEPUB: { _ in
                    Issue.record("downloaded a work its page had just hidden")
                    throw AO3Error.notFound
                },
                onTrustedRating: { rating = $0 },
                stillAllowed: { rating.isEmpty }
            )
        }
        #expect(rating == "General Audiences")
    }

    // MARK: Redirects

    /// What a redirect guard answered, and that it did.
    private nonisolated final class Answer: @unchecked Sendable {
        var count = 0
        var request: URLRequest?
    }

    /// The request `delegate` lets a redirect to `address` go on with, or nil when it
    /// refuses it.
    private func followed(_ address: String, by delegate: any URLSessionTaskDelegate) throws -> URLRequest? {
        let from = try #require(URL(string: "https://archiveofourown.org/downloads/7/A.html?updated_at=1"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        // Never resumed: it only stands for the request that was redirected.
        let task = session.dataTask(with: from)
        let response = try #require(HTTPURLResponse(
            url: from, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": address]
        ))
        let next = URLRequest(url: try #require(URL(string: address)))
        let answer = Answer()
        delegate.urlSession?(
            session, task: task, willPerformHTTPRedirection: response, newRequest: next,
            completionHandler: { request in
                answer.count += 1
                answer.request = request
            }
        )
        #expect(answer.count == 1)
        return answer.request
    }

    @Test func aSignedInDownloadIsNeverSentOffAO3() throws {
        for address in [
            "http://archiveofourown.org/downloads/7/A.html", "https://example.org/downloads/7/A.html",
            "https://archiveofourown.org:8443/downloads/7/A.html"
        ] {
            let guarded = AO3SignedInDownloadHopGuard(relay: AO3RedirectCookieRelay())
            #expect(try followed(address, by: guarded) == nil)
        }
        let guarded = AO3SignedInDownloadHopGuard(relay: AO3RedirectCookieRelay())
        #expect(try followed("https://archiveofourown.org/404", by: guarded)?.url?.path == "/404")
    }

    @Test func aDownloadFollowsThreeRedirectsAndNoMore() throws {
        let guarded = AO3DownloadHopGuard()
        for _ in 0..<AO3DownloadHopGuard.maxHops {
            #expect(try followed("https://archiveofourown.org/works/7/chapters/1", by: guarded) != nil)
        }
        #expect(try followed("https://archiveofourown.org/works/7/chapters/1", by: guarded) == nil)
        #expect(guarded.hops == AO3DownloadHopGuard.maxHops + 1)
    }

    /// A chaptered work's page redirects to its first chapter: two requests to AO3, and the
    /// shared budget has to count both.
    @Test func aFollowedRedirectCountsAgainstTheRequestBudget() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RedirectedPageProbe.self]
        let now = Date(timeIntervalSince1970: 1_796_500_000)
        let client = AO3Client(session: URLSession(configuration: config), paceSleep: { _ in }, clock: { now })
        let page = try #require(URL(string: "https://archiveofourown.org/works/7?view_adult=true"))
        let calls = AO3Client.requestBudgetLimit / 2
        for _ in 0..<calls { _ = try await client.workPageForDownload(url: page) }
        #expect(await client.budgetNoticeCount == 0)
        _ = try await client.workPageForDownload(url: page)
        #expect(await client.budgetNoticeCount == 1)
    }
}

/// Answers every request as AO3 does for a chaptered work: from its first chapter.
private final class RedirectedPageProbe: URLProtocol, @unchecked Sendable {
    // swiftlint:disable:next static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }

    // swiftlint:disable:next static_over_final_class
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = URL(string: "https://archiveofourown.org/works/7/chapters/1"),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("<html></html>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
