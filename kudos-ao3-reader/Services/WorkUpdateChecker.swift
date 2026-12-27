import Foundation
import OSLog
import SwiftData

/// Polls AO3 for new chapters on the user's in-progress works, feeding Home's
/// "Recently Updated". Polite by design: only **WIP** works (complete works can't
/// gain chapters), serial, capped at `maxPerPass` works per Home visit (most
/// recently read first), batched into one `/works/search` request per 25 works
/// (`feature=update-search`, falling back to per-work `feature=update-checks`
/// only for search-invisible works or failed searches), spaced ≥ 3 s apart via
/// `AO3Client.paceUpdateCheck()`, skipping works already covered by mail
/// notifications while mail is connected, and throttled per work every 6 hours.
@MainActor
enum WorkUpdateChecker {
    /// Don't re-poll a work more often than this. The subscriptions scan uses the
    /// same gap (`SubscriptionScanService`) so a follow checked recently is not
    /// requested again.
    static let minInterval: TimeInterval = 6 * 3600

    /// Maximum due works fetched on a single Home pass; leftovers stay unstamped
    /// and are picked up on later passes.
    static let maxPerPass = 15

    /// AO3 work IDs already covered by mail notifications while mail is connected.
    /// Combines the subscription state Home already holds without extra requests;
    /// empty whenever mail is disconnected.
    static func mailCoveredWorkIDs(
        mailConnected: Bool,
        loadedSubscriptions: [AO3WorkSummary],
        scanFollowedWorkIDs: [Int],
        mailUpdates: [SubscriptionUpdate]
    ) -> Set<Int> {
        guard mailConnected else { return [] }
        var ids = Set(loadedSubscriptions.map(\.id))
        ids.formUnion(scanFollowedWorkIDs)
        for update in mailUpdates where update.pinsTheWork {
            if let id = Int(exactly: update.workID) {
                ids.insert(id)
            }
        }
        return ids
    }

    /// Eligible due works for one pass: not mail-covered, ordered most recently
    /// read first (`lastReadDate`, matching Library's `LibrarySort.lastRead`),
    /// capped at `maxPerPass`.
    static func dueWorks(
        among works: [SavedWork],
        mailCoveredWorkIDs: Set<Int> = [],
        now: Date = Date()
    ) -> [SavedWork] {
        works
            .filter { shouldCheck($0, mailCoveredWorkIDs: mailCoveredWorkIDs, now: now) }
            .sorted(by: isOrderedBefore)
            .prefix(maxPerPass)
            .map { $0 }
    }

    /// Re-checks the live AO3 chapter count for each eligible work, updating its
    /// stored `chapters` (so `hasUpdate` reflects reality) and baselining
    /// `knownChapterCount` on first sight. First queries `/works/search` in
    /// batches of up to 25 IDs; works invisible to search (restricted /
    /// unrevealed / hidden) or batches whose search failed fall back to the
    /// per-work fetch so nothing is lost.
    ///
    /// `client`, `searchBatch`, `seenStoreDefaults`, and `fetchTags` are test
    /// seams; production reads AO3 through `AO3Client.shared.updateSearchPage`
    /// and falls back to `AO3Client.shared.workTags(workID:feature: .updateChecks)`.
    static func checkForUpdates(
        among works: [SavedWork],
        in context: ModelContext,
        mailCoveredWorkIDs: () -> Set<Int> = { [] },
        client: AO3Client = .shared,
        searchBatch: (@Sendable (AO3WorkUpdateSearch.Batch, Int) async throws -> AO3SearchPage)? = nil,
        seenStoreDefaults: UserDefaults = .standard,
        fetchTags: (@Sendable (Int) async throws -> AO3WorkTagGroups)? = nil
    ) async {
        let due = dueWorks(among: works, mailCoveredWorkIDs: mailCoveredWorkIDs())
        guard !due.isEmpty else { return }
        Log.network.info("Checking \(due.count) work(s) for AO3 updates")

        let fetch: @Sendable (Int) async throws -> AO3WorkTagGroups = fetchTags ?? { workID in
            try await client.workTags(workID: workID, feature: .updateChecks)
        }
        let search: (@Sendable (AO3WorkUpdateSearch.Batch, Int) async throws -> AO3SearchPage)? =
            if let searchBatch {
                searchBatch
            } else if fetchTags == nil {
                { batch, page in try await client.updateSearchPage(for: batch, page: page) }
            } else {
                nil
            }

        guard let search else {
            await checkPerWork(
                due,
                in: context,
                mailCoveredWorkIDs: mailCoveredWorkIDs,
                seenStoreDefaults: seenStoreDefaults,
                fetch: fetch
            )
            return
        }

        let contextState = BatchCheckContext(
            worksByID: groupWorksByAO3ID(due),
            seenStoreDefaults: seenStoreDefaults,
            modelContext: context
        )
        let probed = WorkUpdateSearchSeenStore.loadProbed(defaults: seenStoreDefaults)
        let candidates = due.compactMap { work in
            ao3WorkID(for: work).map {
                AO3WorkUpdateSearch.Candidate(workID: $0, lastChecked: work.lastUpdateCheck)
            }
        }
        for batch in AO3WorkUpdateSearch.batches(for: candidates, probedWorkIDs: probed) {
            if Task.isCancelled { break }
            let stopped = await processBatch(
                batch,
                state: contextState,
                mailCoveredWorkIDs: mailCoveredWorkIDs,
                search: search,
                fetch: fetch
            )
            if stopped { return }
        }
    }

    private struct BatchCheckContext {
        let worksByID: [Int: [SavedWork]]
        let seenStoreDefaults: UserDefaults
        let modelContext: ModelContext
    }

    private static func groupWorksByAO3ID(_ works: [SavedWork]) -> [Int: [SavedWork]] {
        var result: [Int: [SavedWork]] = [:]
        for work in works {
            guard let id = ao3WorkID(for: work) else { continue }
            result[id, default: []].append(work)
        }
        return result
    }

    private static func processBatch(
        _ batch: AO3WorkUpdateSearch.Batch,
        state: BatchCheckContext,
        mailCoveredWorkIDs: () -> Set<Int>,
        search: @Sendable (AO3WorkUpdateSearch.Batch, Int) async throws -> AO3SearchPage,
        fetch: @Sendable (Int) async throws -> AO3WorkTagGroups
    ) async -> Bool {
        let covered = mailCoveredWorkIDs()
        let probed = WorkUpdateSearchSeenStore.loadProbed(defaults: state.seenStoreDefaults)
        let activeCandidates = batch.workIDs
            .filter { !covered.contains($0) }
            .flatMap { id in
                (state.worksByID[id] ?? []).map {
                    AO3WorkUpdateSearch.Candidate(workID: id, lastChecked: $0.lastUpdateCheck)
                }
            }
        guard let activeBatch = AO3WorkUpdateSearch.batches(
            for: activeCandidates,
            probedWorkIDs: probed
        ).first else {
            return false
        }

        switch await runSearchBatch(activeBatch, using: search) {
        case .stop:
            return true
        case .failed:
            let fallbackWorks = activeBatch.workIDs.flatMap { state.worksByID[$0] ?? [] }
            return await checkPerWork(
                fallbackWorks,
                in: state.modelContext,
                mailCoveredWorkIDs: mailCoveredWorkIDs,
                seenStoreDefaults: state.seenStoreDefaults,
                fetch: fetch
            )
        case let .completed(results, isTruncated):
            let fallbackIDs = applyBatchSearchResults(
                results,
                for: activeBatch,
                isTruncated: isTruncated,
                state: state
            )
            guard !fallbackIDs.isEmpty else { return false }
            let fallbackWorks = fallbackIDs.flatMap { state.worksByID[$0] ?? [] }
            return await checkPerWork(
                fallbackWorks,
                in: state.modelContext,
                mailCoveredWorkIDs: mailCoveredWorkIDs,
                seenStoreDefaults: state.seenStoreDefaults,
                fetch: fetch
            )
        }
    }

    private static func applyBatchSearchResults(
        _ results: [AO3WorkSummary],
        for batch: AO3WorkUpdateSearch.Batch,
        isTruncated: Bool,
        state: BatchCheckContext
    ) -> [Int] {
        let resolution = AO3WorkUpdateSearch.resolve(
            batch: batch,
            results: results,
            seenBySearch: WorkUpdateSearchSeenStore.load(defaults: state.seenStoreDefaults),
            isTruncated: isTruncated
        )
        let fallbackSet = Set(resolution.fallbackWorkIDs)
        let unfiltered = AO3WorkUpdateSearch.filterDate(for: batch.sinceDate) == nil
        var matchedSeenIDs: [Int] = []
        var invisibleIDs: [Int] = []
        var fallbackIDs: [Int] = []
        for id in batch.workIDs {
            if let summary = resolution.matched[id] {
                if summary.chapters.isEmpty {
                    if unfiltered, !isTruncated {
                        invisibleIDs.append(id)
                    }
                    fallbackIDs.append(id)
                } else {
                    matchedSeenIDs.append(id)
                    let postedDate = SubscriptionScanWorkFacts.parseUpdatedDate(summary.dateUpdated)
                    for work in state.worksByID[id] ?? [] {
                        applyChapterUpdate(
                            to: work, ao3ID: id, chapters: summary.chapters,
                            postedDate: postedDate, in: state.modelContext
                        )
                    }
                }
            } else if fallbackSet.contains(id) {
                if unfiltered, !isTruncated {
                    invisibleIDs.append(id)
                }
                fallbackIDs.append(id)
            } else {
                stampUnchanged(state.worksByID[id] ?? [], in: state.modelContext)
            }
        }
        if !matchedSeenIDs.isEmpty {
            WorkUpdateSearchSeenStore.record(matchedSeenIDs, defaults: state.seenStoreDefaults)
        }
        if !invisibleIDs.isEmpty {
            WorkUpdateSearchSeenStore.recordInvisible(invisibleIDs, defaults: state.seenStoreDefaults)
        }
        return fallbackIDs
    }

    private static func stampUnchanged(_ works: [SavedWork], in context: ModelContext) {
        let now = Date()
        for work in works {
            guard work.modelContext != nil, !work.isPendingDeletion else { continue }
            work.lastUpdateCheck = now
            try? context.save()
        }
    }

    private enum SearchBatchOutcome {
        case completed(results: [AO3WorkSummary], isTruncated: Bool)
        case failed
        case stop
    }

    private static func runSearchBatch(
        _ batch: AO3WorkUpdateSearch.Batch,
        using search: @Sendable (AO3WorkUpdateSearch.Batch, Int) async throws -> AO3SearchPage
    ) async -> SearchBatchOutcome {
        do {
            let page1 = try await search(batch, 1)
            if Task.isCancelled { return .stop }
            var results = page1.works
            var isTruncated = false
            // Live AO3 serves 20 works/page while a batch holds up to 25 IDs;
            // fetch page 2 only when more than one page matched and IDs remain unseen.
            let matchedOnPage1 = Set(page1.works.map(\.id)).intersection(batch.workIDs)
            if page1.totalPages > 1, matchedOnPage1.count < batch.workIDs.count {
                do {
                    let page2 = try await search(batch, 2)
                    if Task.isCancelled { return .stop }
                    results.append(contentsOf: page2.works)
                    isTruncated = page1.totalPages > 2
                } catch is CancellationError {
                    return .stop
                } catch AO3Error.maintenance, AO3Error.forbidden, AO3Error.rateLimited {
                    return .stop
                } catch {
                    isTruncated = true
                }
            }
            return .completed(results: results, isTruncated: isTruncated)
        } catch is CancellationError {
            return .stop
        } catch AO3Error.maintenance, AO3Error.forbidden, AO3Error.rateLimited {
            return .stop
        } catch {
            return .failed
        }
    }

    @discardableResult
    private static func checkPerWork(
        _ works: [SavedWork],
        in context: ModelContext,
        mailCoveredWorkIDs: () -> Set<Int>,
        seenStoreDefaults: UserDefaults,
        fetch: @Sendable (Int) async throws -> AO3WorkTagGroups
    ) async -> Bool {
        var unansweredInARow = 0
        for work in works {
            // Home's `.task` is cancelled on a tab switch; stop rather than stamp
            // every remaining work as checked (T-255, WorkMetadataRefresh pattern).
            if Task.isCancelled { return true }
            guard let id = ao3WorkID(for: work) else { continue }
            if mailCoveredWorkIDs().contains(id) { continue }
            do {
                let groups = try await fetch(id)
                unansweredInARow = 0
                if groups.isEmpty {
                    WorkUpdateSearchSeenStore.recordInvisible(id, defaults: seenStoreDefaults)
                }
                guard !groups.isEmpty, !groups.chapters.isEmpty else { continue }
                applyChapterUpdate(
                    to: work,
                    ao3ID: id,
                    chapters: groups.chapters,
                    postedDate: nil,
                    in: context
                )
            } catch is CancellationError {
                return true
            } catch AO3Error.maintenance, AO3Error.forbidden, AO3Error.rateLimited {
                // Under a 429 hold nothing is even sent, so nothing was checked: a stamp
                // here would hide a new chapter for good (the date is the next search's floor).
                return true
            } catch let error where isUnanswered(error) {
                // Offline, or AO3 not answering: nothing was checked, so no stamp (as
                // above). One work's page may fail on its own; two in a row end the pass.
                unansweredInARow += 1
                if unansweredInARow >= 2 { return true }
            } catch {
                unansweredInARow = 0
                // Parse / locked page — keep what we have, but still stamp
                // the check so a failing work waits out `minInterval` instead of
                // being retried on every Home visit.
                guard work.modelContext != nil, !work.isPendingDeletion else { continue }
                work.lastUpdateCheck = Date()
                try? context.save()
            }
        }
        return false
    }

    /// No answer about the work itself: no connection, a timeout, AO3 failing.
    private static func isUnanswered(_ error: Error) -> Bool {
        switch error {
        case AO3Error.network, AO3Error.server: true
        default: error is URLError
        }
    }

    private static func applyChapterUpdate(
        to work: SavedWork,
        ao3ID: Int,
        chapters: String,
        postedDate: Date?,
        in context: ModelContext
    ) {
        guard work.modelContext != nil, !work.isPendingDeletion, !chapters.isEmpty else { return }
        let posted = SavedWork.postedChapterCount(from: chapters)
        let previous = work.postedChapterCount
        if work.shouldResumeStacking(postedChapters: posted) {
            work.setReadingStatus(.reading)
        }
        work.chapters = chapters
        // Baseline on first sight (native imports seed this at download time).
        if work.knownChapterCount == 0 {
            work.knownChapterCount = work.postedChapterCount
        }
        let now = Date()
        work.lastUpdateCheck = now
        if (try? context.save()) != nil, !Task.isCancelled, InsightsEventIdentity.ao3ID(for: work) == ao3ID {
            InsightsEventStore.recordChapters(
                ao3WorkID: ao3ID, workID: work.id, previous: previous,
                posted: posted, detectedAt: now, postedDate: postedDate, in: context.container
            )
        }
    }

    private static func ao3WorkID(for work: SavedWork) -> Int? {
        work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL)
    }

    private static func isOrderedBefore(_ first: SavedWork, _ second: SavedWork) -> Bool {
        // Matches `LibraryFilters` `.lastRead`: most recently read first, never-read last.
        switch (first.shelfLastReadDate, second.shelfLastReadDate) {
        case let (lhs?, rhs?): lhs > rhs
        case (_?, nil): true
        default: false
        }
    }

    private static func shouldCheck(
        _ work: SavedWork,
        mailCoveredWorkIDs: Set<Int>,
        now: Date
    ) -> Bool {
        guard !work.isQueueOnlyWork, !work.isComplete,
              let id = ao3WorkID(for: work),
              !mailCoveredWorkIDs.contains(id)
        else { return false }
        if let last = work.lastUpdateCheck, now.timeIntervalSince(last) < minInterval {
            return false
        }
        return true
    }
}
