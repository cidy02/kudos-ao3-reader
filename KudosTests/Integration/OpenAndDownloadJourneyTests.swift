import Foundation
import SwiftData
import Testing
@testable import Kudos

extension IntegrationSuites {
    /// From a work's page on AO3 to a book on the phone, and what trouble on AO3's side does to it.
    @MainActor
    struct OpenAndDownloadJourneyTests {
        private typealias Work = FakeAO3.Work

        // MARK: The work's page

        @Test func theWorkPageSaysWhatAO3Says() async throws {
            try await journey { phone in
                let work = try await phone.client.workMetadata(workID: Work.threeChapters)
                #expect(work.title == "The Lamplighter's Tally")
                #expect(work.authors == ["saltmarsh"])
                #expect(work.summary.contains("Wren keeps count of the harbour lights."))
                #expect(work.fandoms == ["Harbour Lights (Invented Series)"])
                #expect(work.relationships == ["Wren Alder & Captain Osk"])
                #expect(work.chapters == "3/3")
                #expect(work.isComplete == true)
                #expect((work.words ?? 0) > 6_000)
                #expect(work.kudos == 11)
                #expect(!work.kudosGivenByCurrentUser)
            }
        }

        /// The app already asked the reader about adult works, so AO3's notice is not mistaken for the work.
        @Test func anAdultWorkOpensPastAO3sNotice() async throws {
            try await journey { phone in
                let work = try await phone.client.workMetadata(workID: Work.adult)
                #expect(work.title == "Behind the Storm Door")
                #expect(work.rating == "Explicit")
                #expect(work.chapters == "1/1")
                #expect(try await FakeAO3.requests("GET", "/works/\(Work.adult)").count == 1)
            }
        }

        /// AO3 answers a work in chapters with the address of its first chapter, and remembers in a cookie that the
        /// reader agreed to adult content.
        @Test func anAdultWorkInChaptersOpensToo() async throws {
            try await journey { phone in
                let work = try await phone.client.workMetadata(workID: Work.adultInChapters)
                #expect(work.title == "Two Nights in the Cellar")
                #expect(work.rating == "Explicit")
                #expect(work.chapters == "2/2")
            }
        }

        /// The same for a reader who signed in and hasn't told AO3 to always show such works.
        @Test func anAdultWorkInChaptersOpensWithTheSession() async throws {
            try await journey { phone in
                let auth = try await phone.signedIn()
                let request = try #require(auth.authenticatedRequest())
                let work = try await phone.client.workMetadata(workID: Work.adultInChapters, request: request)
                withKnownIssue("The app takes only the session along to the chapter, so AO3 asks again there.") {
                    #expect(work.title == "Two Nights in the Cellar")
                    #expect(work.rating == "Explicit")
                }
            }
        }

        /// A work for signed-in readers stays shut for a guest and opens with the session.
        @Test func aMembersWorkOpensWithTheSession() async throws {
            try await journey { phone in
                await #expect(throws: AO3Error.self) {
                    try await phone.client.workMetadata(workID: Work.membersOnly)
                }
                let auth = try await phone.signedIn()
                let request = try #require(auth.authenticatedRequest())
                let work = try await phone.client.workMetadata(workID: Work.membersOnly, request: request)
                #expect(work.title == "Members of the Lamp Guild")
                #expect(work.isRestricted)
            }
        }

        // MARK: Downloading

        /// A downloaded work is in the library with AO3's facts, its file is AO3's
        /// file, it opens, and all of that is still so after a relaunch.
        @Test func aDownloadedWorkOpensFromTheDisk() async throws {
            try await journey { phone in
                #expect(try await phone.download(Work.threeChapters, Work.short) == [.done, .done])

                try phone.relaunch()
                let work = try phone.work(Work.threeChapters)
                #expect(work.title == "The Lamplighter's Tally")
                #expect(work.author == "saltmarsh")
                #expect(work.chapters == "3/3")
                #expect(work.workFandoms == ["Harbour Lights (Invented Series)"])
                #expect(work.hasEPUB)
                #expect(work.epubDigest == Storage.fileDigest(at: work.fileURL))
                #expect(!work.ao3Unavailable)
                let chapters = try storyChapters(of: work)
                #expect(chapters.count == 3)
                #expect(chapters[0].contains("Chapter 1, paragraph 1:"))
                #expect(chapters[2].contains("Chapter 3, paragraph 26:"))
                #expect(try phone.works().count == 2)

                // Two downloads never start within two seconds of each other.
                let downloads = try await FakeAO3.requests("GET").filter { $0.path.hasPrefix("/downloads/") }
                #expect(downloads.count == 2)
                #expect(downloads[1].at - downloads[0].at > 1.5)

                // A work that is already here is not fetched again.
                #expect(try await phone.download(Work.short) == [.skipped])
                #expect(try await FakeAO3.requests("GET", "/downloads/\(Work.short)/work.epub").count == 1)
            }
        }

        /// Hide Mature goes by the rating, so a download has to bring it along.
        @Test func anAdultDownloadIsKnownToBeAdult() async throws {
            try await journey { phone in
                #expect(try await phone.download(Work.adult) == [.done])
                try phone.relaunch()
                let work = try phone.work(Work.adult)
                #expect(work.rating == "Explicit")
                #expect(work.isAdult)
            }
        }

        /// A guest who downloads a members' work is told it failed, and gets no
        /// book that holds AO3's login page.
        @Test func theLoginPageIsNotABook() async throws {
            try await journey { phone in
                let ended = try await phone.download(Work.membersOnly)
                #expect(ended == [.failed])
                #expect(try phone.works().isEmpty)
            }
        }

        /// A work that was deleted from AO3 stays readable here, marked as the last copy.
        @Test func aWorkGoneFromAO3KeepsItsCopy() async throws {
            try await journey { phone in
                #expect(try await phone.download(Work.short) == [.done])
                let work = try phone.work(Work.short)
                let bytes = try Data(contentsOf: work.fileURL)
                try await FakeAO3.deleteWork(Work.short)
                try await FakeAO3.deleteWork(Work.adult)

                #expect(await WorkAvailability.confirm(work, in: phone.context) == .deleted)
                await #expect(throws: (any Error).self) {
                    try await WorkMetadataRefresh.refresh(work, in: phone.context, auth: phone.authService())
                }

                #expect(work.ao3Unavailable)
                #expect(work.title == "Low Tide Ledger")
                #expect(try Data(contentsOf: work.fileURL) == bytes)
                #expect(try storyChapters(of: work).count == 1)
                #expect(try await phone.download(Work.adult) == [.failed])
                #expect(try phone.works().count == 1)
            }
        }

        // MARK: New chapters

        /// A book saved in Safari comes without its work page. How far the work has come stands in the book itself.
        @Test func aBookFromSafariSaysHowFarItHasCome() async throws {
            try await journey { phone in
                let saved = try await phone.client.downloadEPUB(workID: Work.unfinished)
                let file = phone.folder.appendingPathComponent("From Safari.epub")
                try FileManager.default.moveItem(at: saved, to: file)
                let outcome = try await importUserEPUB(file, verifyAvailability: false, into: phone.context)
                guard case .imported(let work) = outcome else {
                    Issue.record("the book was new, and the app says \(outcome)")
                    return
                }
                #expect(work.title == "Copper Kettle, Cold Morning")
                withKnownIssue("The app doesn't read AO3's line of figures, and counts the book's four files.") {
                    #expect(work.chapters == "2/?")
                }
            }
        }

        /// The update check finds a new chapter with one search. A maintenance page
        /// in place of the new file leaves the old book as it was, and the next try
        /// brings the chapter without losing the reader's place.
        @Test func aNewChapterArrivesAndTroubleOnTheWayCostsNothing() async throws {
            try await journey { phone in
                #expect(try await phone.download(Work.unfinished, isComplete: false) == [.done])
                let work = try phone.work(Work.unfinished)
                await checkForUpdates(phone)
                #expect(work.chapters == "2/?")
                #expect(!work.hasUpdate)
                phone.read(work, toChapter: 2, of: 2)
                let share = try #require(work.readiumProgress)

                try await FakeAO3.postChapter(to: Work.unfinished)
                work.lastUpdateCheck = Date(timeIntervalSinceNow: -7 * 3600)
                let pagesBefore = try await FakeAO3.requests("GET", "/works/\(Work.unfinished)").count
                await checkForUpdates(phone)
                #expect(work.chapters == "3/?")
                #expect(work.hasUpdate)
                #expect(try await FakeAO3.requests("GET", "/works/search").count == 2)
                #expect(try await FakeAO3.requests("GET", "/works/\(Work.unfinished)").count == pagesBefore)

                let bytes = try Data(contentsOf: work.fileURL)
                try await FakeAO3.go(wrong: .maintenance, at: "^/downloads/")
                await #expect(throws: AO3Error.maintenance) { try await update(work, on: phone) }
                #expect(try Data(contentsOf: work.fileURL) == bytes)
                #expect(work.hasUpdate)
                #expect(try storyChapters(of: work).count == 2)

                // The reader pulls to refresh, which ends the pause after maintenance.
                await phone.client.invalidateCachedResponses()
                try await update(work, on: phone)
                #expect(try storyChapters(of: work).count == 3)
                #expect(try storyChapters(of: work)[2].contains("Chapter 3, paragraph 1:"))
                #expect(!work.hasUpdate)
                #expect(work.epubDigest == Storage.fileDigest(at: work.fileURL))
                // Still halfway through chapter 2, which is now a smaller share of the book.
                #expect(work.readiumLocator.contains("chapter2.xhtml"), "\(work.readiumLocator)")
                #expect(work.readiumLocator.contains(#""progression":0.5"#), "\(work.readiumLocator)")
                let shareNow = try #require(work.readiumProgress)
                #expect(shareNow < share)
            }
        }

        // MARK: Trouble

        /// A download that breaks off, or a maintenance page, fails without leaving
        /// a broken book, and the next try works.
        @Test func aFailedDownloadLeavesNoBookAndCanBeTriedAgain() async throws {
            try await journey { phone in
                let queue = phone.ownQueue()
                try await FakeAO3.go(wrong: .drop, at: "^/downloads/", times: 9)
                #expect(try await phone.download(Work.short, with: queue) == [.failed])
                #expect(try phone.works().isEmpty)
                try await FakeAO3.recover()

                try await FakeAO3.go(wrong: .maintenance, at: "^/downloads/", times: 9)
                let before = try await FakeAO3.requests("GET", "/downloads/\(Work.short)/work.epub").count
                #expect(try await phone.download(Work.short, with: queue) == [.failed])
                #expect(try phone.works().isEmpty)
                // AO3 being down is not asked again and again.
                #expect(try await FakeAO3.requests("GET", "/downloads/\(Work.short)/work.epub").count == before + 1)
                try await FakeAO3.recover()

                await phone.client.invalidateCachedResponses()
                #expect(try await phone.download(Work.short, with: queue) == [.done])
                let work = try phone.work(Work.short)
                #expect(try storyChapters(of: work).count == 1)
            }
        }

        /// AO3 says how long to wait, and the app waits that long before it asks again.
        @Test func theAppWaitsAsLongAsAO3Asks() async throws {
            try await journey { phone in
                try await FakeAO3.go(wrong: .rateLimit, at: "^/works/\(Work.short)$", seconds: 4)
                let work = try await phone.client.workMetadata(workID: Work.short)
                #expect(work.title == "Low Tide Ledger")
                let requests = try await FakeAO3.requests("GET", "/works/\(Work.short)")
                try #require(requests.count == 2)
                #expect(requests[1].at - requests[0].at >= 3.9)
            }
        }

        /// However many screens ask at once, AO3 gets one request after another.
        @Test func requestsReachAO3OneByOne() async throws {
            try await journey { phone in
                let client = phone.client
                // The first request also makes the connection.
                _ = try await client.workMetadata(workID: Work.unrated)
                let ids = [Work.threeChapters, Work.short, Work.unfinished, Work.adult, Work.moderated]
                let start = Date().timeIntervalSince1970
                try await withThrowingTaskGroup(of: Int.self) { group in
                    for id in ids { group.addTask { try await client.workMetadata(workID: id).id } }
                    var answered: [Int] = []
                    for try await id in group { answered.append(id) }
                    #expect(answered.sorted() == ids)
                }
                // AO3 sends the app on to a first chapter by itself, so those don't count.
                let times = try await FakeAO3.requests("GET").filter { !$0.path.contains("/chapters/") }
                    .map(\.at).sorted()
                try #require(times.count == ids.count + 1)
                // The app leaves 0.6 seconds between two requests. A slow Mac lets some of them arrive late, and then
                // close together, but none can arrive before its turn.
                for (turn, time) in times.dropFirst().enumerated() {
                    #expect(time - start > 0.6 * Double(turn) - 0.05, "request \(turn + 1) of \(ids.count)")
                }
            }
        }

        // MARK: Helpers

        private func checkForUpdates(_ phone: Phone) async {
            await WorkUpdateChecker.checkForUpdates(
                among: (try? phone.works()) ?? [], in: phone.context, client: phone.client,
                seenStoreDefaults: phone.defaults
            )
        }

        private func update(_ work: SavedWork, on phone: Phone) async throws {
            let client = phone.client
            try await WorkReaderPreparation.updateDownloadedEPUB(for: work, in: phone.context, downloadEPUB: { id in
                try await client.downloadEPUB(workID: id)
            })
        }

        /// The text of each story chapter in the file on disk, as the reader finds them.
        private func storyChapters(of work: SavedWork) throws -> [String] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let book = try EPUBDocument.open(epubURL: work.fileURL, into: folder)
            let chapters = book.spineURLs.filter { $0.lastPathComponent.hasPrefix("chapter") }
            #expect(try EPUBDocument.storyChapterLengths(ofEPUBAt: work.fileURL).positions.count == chapters.count)
            return try chapters.map { try String(contentsOf: $0, encoding: .utf8) }
        }
    }
}
