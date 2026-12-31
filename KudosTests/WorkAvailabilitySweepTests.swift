import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Tests the library-wide availability sweep.
///
/// These are mostly *politeness* tests. The sweep's whole justification is that it sends
/// no more traffic than it has to, so what needs pinning is which works it skips, how
/// many it will contact, and that it stops when told — not that it can make a request.
@MainActor
struct WorkAvailabilitySweepTests {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    @discardableResult
    private func ao3Work(_ context: ModelContext, id: Int, checked: Date? = nil) -> SavedWork {
        let work = SavedWork(
            title: "Work \(id)",
            author: "A",
            sourceURL: "https://archiveofourown.org/works/\(id)"
        )
        work.ao3WorkID = id
        work.lastAvailabilityCheck = checked
        context.insert(work)
        return work
    }

    /// No pacing, so tests do not spend real seconds sleeping.
    private func run(
        _ context: ModelContext,
        limit: Int = WorkAvailabilitySweep.defaultLimit,
        verify: @escaping (SavedWork) async -> Void
    ) async -> WorkAvailabilitySweep.Summary {
        await WorkAvailabilitySweep.run(
            in: context,
            limit: limit,
            spacing: .zero,
            verify: { work in
                await verify(work)
                return .inconclusive
            },
            isHeld: { false }
        )
    }

    // MARK: - What it will and won't contact

    @Test func onlyAO3WorksAreEverContacted() async throws {
        // A fanfiction.net work cannot be checked at all, so it must not cost a request.
        let context = try makeContext()
        ao3Work(context, id: 1)
        let ffn = SavedWork(title: "FFN", author: "A", sourceURL: "https://www.fanfiction.net/s/9/1/")
        context.insert(ffn)
        let imported = SavedWork(title: "Imported", author: "A")
        context.insert(imported)

        var contacted: [String] = []
        let summary = await run(context) { work in
            contacted.append(work.title)
            work.lastAvailabilityCheck = Date()
        }

        #expect(contacted == ["Work 1"])
        #expect(summary.checked == 1)
        // Reported rather than hidden, so the count not matching the library is explained.
        #expect(summary.unverifiable == 2)
    }

    @Test func recentlyCheckedWorksAreSkipped() async throws {
        // Running twice in an afternoon should send no traffic the second time.
        let context = try makeContext()
        ao3Work(context, id: 1, checked: Date())
        ao3Work(context, id: 2, checked: Date().addingTimeInterval(-8 * 24 * 3600))

        var contacted: [String] = []
        let summary = await run(context) { work in
            contacted.append(work.title)
            work.lastAvailabilityCheck = Date()
        }

        #expect(contacted == ["Work 2"], "a work checked today must not be re-asked")
        #expect(summary.skippedRecent == 1)
    }

    @Test func worksInRecentlyDeletedAreLeftAlone() async throws {
        let context = try makeContext()
        let work = ao3Work(context, id: 1)
        work.isPendingDeletion = true

        var contacted = 0
        let summary = await run(context) { _ in contacted += 1 }
        #expect(contacted == 0)
        #expect(summary.checked == 0)
    }

    @Test func neverCheckedWorksGoFirst() async throws {
        // Oldest-first ordering is what makes repeated runs cover a large library
        // instead of re-walking the same prefix.
        let context = try makeContext()
        ao3Work(context, id: 1, checked: Date().addingTimeInterval(-10 * 24 * 3600))
        ao3Work(context, id: 2, checked: nil)
        ao3Work(context, id: 3, checked: Date().addingTimeInterval(-30 * 24 * 3600))

        let order = WorkAvailabilitySweep.pending(in: context).map(\.title)
        #expect(order == ["Work 2", "Work 3", "Work 1"])
    }

    // MARK: - Bounds and reporting

    @Test func theRunIsCappedAndSaysWhatItDidNotReach() async throws {
        let context = try makeContext()
        for id in 1...5 { ao3Work(context, id: id) }

        var contacted = 0
        let summary = await run(context, limit: 2) { work in
            contacted += 1
            work.lastAvailabilityCheck = Date()
        }

        #expect(contacted == 2)
        #expect(summary.checked == 2)
        // A silent cap would read as "your library is fine".
        #expect(summary.remaining == 3)
    }

    @Test func cancellationStopsAndKeepsWhatItFound() async throws {
        let context = try makeContext()
        for id in 1...20 { ao3Work(context, id: id) }

        let task = Task { @MainActor in
            await WorkAvailabilitySweep.run(
                in: context,
                spacing: .milliseconds(50),
                verify: { work in
                    work.lastAvailabilityCheck = Date()
                    return .present
                }
            )
        }
        // Let a couple through, then stop it.
        try await Task.sleep(for: .milliseconds(120))
        task.cancel()
        let summary = await task.value

        #expect(summary.cancelled)
        #expect(summary.checked > 0, "work done before cancelling must be kept")
        #expect(summary.checked < 20)
        #expect(summary.remaining > 0)
    }

    // MARK: - Outcomes

    @Test func deletedWorksAreCountedAndBadged() async throws {
        let context = try makeContext()
        let gone = ao3Work(context, id: 1)
        gone.hasEPUB = true
        ao3Work(context, id: 2)

        let summary = await run(context) { work in
            // Work 1 is gone from AO3; work 2 is fine.
            WorkAvailability.record(work.ao3WorkID == 1 ? .deleted : .present, on: work, in: context)
        }

        #expect(summary.nowUnavailable == 1)
        #expect(summary.stillAvailable == 1)
        #expect(gone.preservationState == .preservedLastCopy)
    }

    @Test func anInconclusiveCheckCountsAsNeitherOutcome() async throws {
        // A timeout records nothing, so it must not be reported as "still available" —
        // that would be a clean bill of health the sweep did not earn.
        let context = try makeContext()
        ao3Work(context, id: 1)

        let summary = await run(context) { _ in }
        #expect(summary.checked == 0)
        #expect(summary.unanswered == 1)
        #expect(summary.remaining == 1)
        #expect(summary.stillAvailable == 0)
        #expect(summary.nowUnavailable == 0)
    }

    @Test func anOldAnswerIsNotANewOne() async throws {
        // Checked last month, no answer today: still nothing learned today.
        let context = try makeContext()
        ao3Work(context, id: 1, checked: Date().addingTimeInterval(-30 * 24 * 3600))

        let summary = await run(context) { _ in }
        #expect(summary.checked == 0)
        #expect(summary.unanswered == 1)
        #expect(summary.stillAvailable == 0)
    }

    @Test func theRunStopsWhenAO3StopsAnswering() async throws {
        let context = try makeContext()
        for id in 1...20 { ao3Work(context, id: id) }

        var asked = 0
        let summary = await run(context) { work in
            asked += 1
            if asked <= 2 { WorkAvailability.record(.present, on: work, in: context) }
        }
        #expect(asked == 2 + WorkAvailabilitySweep.unansweredInARowLimit)
        #expect(summary.checked == 2)
        #expect(summary.stoppedByNoAnswer)
        // Everything not answered is still to check.
        #expect(summary.remaining == 18)
    }

    @Test func aHoldStopsTheRunAtOnce() async throws {
        // Under AO3's pause every check fails before it is sent.
        let context = try makeContext()
        for id in 1...5 { ao3Work(context, id: id) }

        var asked = 0
        let summary = await WorkAvailabilitySweep.run(
            in: context, spacing: .zero,
            verify: { _ in
                asked += 1
                return .inconclusive
            },
            isHeld: { true }
        )
        #expect(asked == 1)
        #expect(summary.checked == 0)
        #expect(summary.stoppedByNoAnswer)
        #expect(summary.remaining == 5)
    }

    /// Works for registered users answer with AO3's sign-in page. Three in a row are not AO3
    /// going quiet, and they don't come first again in the next run.
    @Test func worksForRegisteredUsersDontStopTheRun() async throws {
        let context = try makeContext()
        for id in 1...6 { ao3Work(context, id: id) }
        // The first four are never checked, so they are asked about first.
        for work in try context.fetch(FetchDescriptor<SavedWork>()) where (work.ao3WorkID ?? 0) > 4 {
            work.lastAvailabilityCheck = Date().addingTimeInterval(-30 * 24 * 3600)
        }

        var asked: [Int] = []
        let summary = await WorkAvailabilitySweep.run(
            in: context, spacing: .zero,
            verify: { work in
                asked.append(work.ao3WorkID ?? 0)
                guard (work.ao3WorkID ?? 0) > 4 else { return .signInOnly }
                WorkAvailability.record(.present, on: work, in: context)
                return .present
            },
            isHeld: { false }
        )
        #expect(asked.count == 6)
        #expect(summary.checked == 2)
        #expect(summary.signInOnly == 4)
        #expect(!summary.stoppedByNoAnswer)
        #expect(summary.unanswered == 0)
        // Running it again would only show the same page.
        #expect(summary.remaining == 0)

        let new = ao3Work(context, id: 7, checked: Date().addingTimeInterval(-30 * 24 * 3600))
        #expect(WorkAvailabilitySweep.pending(in: context).first?.id == new.id)
    }

    /// AO3's own sign-in page says "registered users"; a page that isn't AO3's (a check for
    /// robots) and every signed-out page's small sign-in form don't.
    @Test func onlyAO3sSignInPageMeansRegisteredUsers() async throws {
        let page = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appending(path: "Fixtures/ao3_download_restricted_signed_out.html"),
            encoding: .utf8
        )
        #expect(AO3Client.isSignInPage(page))
        #expect(!AO3Client.isSignInPage("<html><body><h1>Just a moment...</h1></body></html>"))
        #expect(!AO3Client.isSignInPage(
            "<html><body><div id=\"header\"><form id=\"new_user_session_small\"><input id=\"user_login\"></form></div>"
                + "<div id=\"main\"><h2>The Lighthouse Almanac</h2></div></body></html>"
        ))

        let context = try makeContext()
        let work = ao3Work(context, id: 8)
        let verdict = await WorkAvailability.confirm(work, in: context) { _ in throw AO3Error.authenticationRequired }
        #expect(verdict == .signInOnly)
        #expect(work.lastAvailabilityCheck == nil)
        #expect(!work.ao3Unavailable)
    }

    /// A work whose tags were never fetched is asked about through them.
    @Test func aWorkThatStillNeedsItsTagsAnswersTheSame() async throws {
        let context = try makeContext()
        let work = ao3Work(context, id: 10)
        #expect(work.needsAO3Refresh)
        var verdict = await WorkTags.refreshFromAO3(for: work, in: context) { _ in
            throw AO3Error.authenticationRequired
        }
        #expect(verdict == .signInOnly)

        // AO3 asked for a pause: not this work's try, so its tags don't wait a day.
        let paused = ao3Work(context, id: 11)
        verdict = await WorkTags.refreshFromAO3(for: paused, in: context) { _ in
            throw AO3Error.rateLimited(retryAfter: 600)
        }
        #expect(verdict == .inconclusive)
        #expect(paused.lastTagRefreshAttemptAt == nil)
        #expect(paused.needsAO3Refresh)
    }

    /// The same page as AO3's answer to an anonymous request for a work's page.
    @Test func aWorkPageThatIsAO3sSignInPageAsksForASignIn() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SignInPageProbe.self]
        let client = AO3Client(session: URLSession(configuration: configuration))
        await #expect(throws: AO3Error.authenticationRequired) {
            _ = try await client.workMetadata(workID: 9)
        }
        let signedOut = WorkMetadataRefresh.message(for: AO3Error.authenticationRequired, signedIn: false)
        #expect(signedOut.contains("registered users"))
        #expect(WorkMetadataRefresh.message(for: AO3Error.authenticationRequired) != signedOut)
    }
}

/// Answers every request with AO3's sign-in page.
private final class SignInPageProbe: URLProtocol, @unchecked Sendable {
    // swiftlint:disable:next static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }

    // swiftlint:disable:next static_over_final_class
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let page = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/ao3_download_restricted_signed_out.html")
        guard let url = request.url, let body = try? Data(contentsOf: page),
              let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html"]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
