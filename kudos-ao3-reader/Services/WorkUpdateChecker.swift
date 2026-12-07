import Foundation
import OSLog
import SwiftData

/// Polls AO3 for new chapters on the user's in-progress works, feeding Home's
/// "Recently Updated". Polite by design: only **WIP** works (complete works can't
/// gain chapters), serial, capped at `maxPerPass` works per Home visit (most
/// recently read first), spaced ≥ 3 s apart via `AO3Client.paceUpdateCheck()`,
/// tagged `feature=update-checks`, skipping works already covered by mail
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
    /// `knownChapterCount` on first sight. Failures are kept silent and retried.
    ///
    /// `client` and `fetchTags` are test seams; production reads AO3 through
    /// `AO3Client.shared.workTags(workID:feature: .updateChecks)`.
    static func checkForUpdates(
        among works: [SavedWork],
        in context: ModelContext,
        mailCoveredWorkIDs: () -> Set<Int> = { [] },
        client: AO3Client = .shared,
        fetchTags: (@Sendable (Int) async throws -> AO3WorkTagGroups)? = nil
    ) async {
        let due = dueWorks(among: works, mailCoveredWorkIDs: mailCoveredWorkIDs())
        guard !due.isEmpty else { return }
        Log.network.info("Checking \(due.count) work(s) for AO3 updates")

        let fetch: @Sendable (Int) async throws -> AO3WorkTagGroups = fetchTags ?? { workID in
            try await client.workTags(workID: workID, feature: .updateChecks)
        }

        for work in due {
            // Home's `.task` is cancelled on a tab switch; stop rather than stamp
            // every remaining work as checked (T-255, WorkMetadataRefresh pattern).
            if Task.isCancelled { break }
            guard let id = ao3WorkID(for: work) else { continue }
            if mailCoveredWorkIDs().contains(id) { continue }
            do {
                let groups = try await fetch(id)
                guard work.modelContext != nil, !work.isPendingDeletion,
                      !groups.isEmpty, !groups.chapters.isEmpty else { continue }
                let posted = SavedWork.postedChapterCount(from: groups.chapters)
                let previous = work.postedChapterCount
                if work.shouldResumeStacking(postedChapters: posted) {
                    work.setReadingStatus(.reading)
                }
                work.chapters = groups.chapters
                // Baseline on first sight (native imports seed this at download time).
                if work.knownChapterCount == 0 {
                    work.knownChapterCount = work.postedChapterCount
                }
                work.lastUpdateCheck = Date()
                if (try? context.save()) != nil, !Task.isCancelled, InsightsEventIdentity.ao3ID(for: work) == id {
                    InsightsEventStore.recordChapters(
                        ao3WorkID: id, workID: work.id, previous: previous,
                        posted: posted, detectedAt: Date(), postedDate: nil, in: context.container
                    )
                }
            } catch is CancellationError {
                break
            } catch {
                // Network / parse / locked page — keep what we have, but still stamp
                // the check so a failing work waits out `minInterval` instead of
                // being retried on every Home visit.
                guard work.modelContext != nil, !work.isPendingDeletion else { continue }
                work.lastUpdateCheck = Date()
                try? context.save()
            }
        }
    }

    private static func ao3WorkID(for work: SavedWork) -> Int? {
        work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL)
    }

    private static func isOrderedBefore(_ first: SavedWork, _ second: SavedWork) -> Bool {
        // Matches `LibraryFilters` `.lastRead`: most recently read first, never-read last.
        switch (first.lastReadDate, second.lastReadDate) {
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
