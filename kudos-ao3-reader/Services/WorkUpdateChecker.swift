import Foundation
import OSLog
import SwiftData

/// Polls AO3 for new chapters on the user's in-progress works, feeding Home's
/// "Recently Updated". Polite by design: only **WIP** works (complete works can't
/// gain chapters), serial (through the already-serialized `AO3Client`), and
/// throttled so opening Home re-checks each work at most every few hours.
@MainActor
enum WorkUpdateChecker {
    /// Don't re-poll a work more often than this. The subscriptions scan uses the
    /// same gap (`SubscriptionScanService`) so a follow checked recently is not
    /// requested again.
    static let minInterval: TimeInterval = 6 * 3600

    /// Re-checks the live AO3 chapter count for each eligible work, updating its
    /// stored `chapters` (so `hasUpdate` reflects reality) and baselining
    /// `knownChapterCount` on first sight. Failures are kept silent and retried.
    ///
    /// `fetchTags` is a test seam; production reads AO3.
    static func checkForUpdates(
        among works: [SavedWork],
        in context: ModelContext,
        fetchTags: @Sendable (Int) async throws -> AO3WorkTagGroups = {
            try await AO3Client.shared.workTags(workID: $0)
        }
    ) async {
        let due = works.filter(shouldCheck)
        guard !due.isEmpty else { return }
        Log.network.info("Checking \(due.count) work(s) for AO3 updates")

        for work in due {
            // Home's `.task` is cancelled on a tab switch; stop rather than stamp
            // every remaining work as checked (T-255, WorkMetadataRefresh pattern).
            if Task.isCancelled { break }
            guard let id = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) else { continue }
            do {
                let groups = try await fetchTags(id)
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

    private static func shouldCheck(_ work: SavedWork) -> Bool {
        guard !work.isQueueOnlyWork, !work.isComplete,
              work.ao3WorkID != nil || WorkTags.ao3WorkID(from: work.sourceURL) != nil
        else { return false }
        if let last = work.lastUpdateCheck, Date().timeIntervalSince(last) < minInterval {
            return false
        }
        return true
    }
}
