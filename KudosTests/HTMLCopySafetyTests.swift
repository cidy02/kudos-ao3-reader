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

        // Before that day every download was an EPUB, and those sync.
        let older = work(920_000_003, in: context)
        older.downloadedAt = LocalDataClearDialogs.firstHTMLDownloads.addingTimeInterval(-3_600)
        // An EPUB this device held and freed.
        let freed = work(920_000_004, in: context)
        freed.downloadedAt = LocalDataClearDialogs.firstHTMLDownloads.addingTimeInterval(3_600)
        freed.epubDigest = "abc"
        // Never downloaded.
        let opened = work(920_000_005, in: context)
        let cleared = LocalDataClearDialogs.freedHistory(from: [older, freed, opened, elsewhere])
        #expect(Set(cleared.map(\.id)) == [older.id, freed.id, opened.id])
    }

    /// The sync merge itself, not only the rule it asks: a restored backup that still says
    /// "deleted from AO3" doesn't undo a later check, and a later one that says so counts.
    @Test func aRestoredBackupKeepsTheNewerAnswerAboutAO3() throws {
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
            _ = try KudosBackupService.restore(contents, into: context, defaults: defaults, mode: .merge)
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
