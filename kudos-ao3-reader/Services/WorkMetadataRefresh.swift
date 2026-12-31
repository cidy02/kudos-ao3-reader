import Foundation
import OSLog
import SwiftData

/// Explicit, user-triggered AO3 metadata refresh. This is intentionally separate
/// from background backfill/update checks because pull-to-refresh must never become
/// a sync-delete path: AO3 404/private/rate-limit/network/parse failures leave the
/// local work exactly as-is.
@MainActor
enum WorkMetadataRefresh {
    struct Summary: Equatable {
        var refreshed = 0
        var failed = 0
        var skipped = 0

        var attempted: Int {
            refreshed + failed + skipped
        }

        var hasFailures: Bool {
            failed > 0
        }
    }

    enum RefreshError: LocalizedError {
        case missingAO3ID

        var errorDescription: String? {
            switch self {
            case .missingAO3ID:
                "This work does not have an AO3 source URL to refresh."
            }
        }
    }

    static func refresh(
        _ works: [SavedWork], in context: ModelContext, auth: AO3AuthService, fetchMetadata: MetadataFetch? = nil
    ) async -> Summary {
        var seen = Set<UUID>()
        var summary = Summary()
        // Deleted while the ones before it loaded: skipped, unread.
        for work in works where work.modelContext != nil && seen.insert(work.id).inserted {
            // Check *before* starting the next fetch — a cancelled URLSession request
            // throws URLError(.cancelled), not CancellationError, so relying solely on
            // the catch clause below to stop the loop is unreliable. This keeps a pull
            // that was abandoned (view dismissed, refresh re-triggered) from walking
            // through every remaining work in the list.
            if Task.isCancelled {
                summary.failed += 1
                break
            }
            // Before the wait: the work can be deleted during it.
            let id = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) ?? -1
            do {
                try await refresh(work, in: context, auth: auth, fetchMetadata: fetchMetadata)
                summary.refreshed += 1
            } catch RefreshError.missingAO3ID {
                summary.skipped += 1
            } catch is CancellationError {
                summary.failed += 1
                break
            } catch let urlError as URLError where urlError.code == .cancelled {
                summary.failed += 1
                break
            } catch {
                summary.failed += 1
                Log.network.notice(
                    "Metadata refresh failed for work \(id, privacy: .private(mask: .hash)): \(message(for: error), privacy: .public)"
                )
                // AO3 refusing, being down or out of reach stops the run, as it does downloads.
                if !WorkDownload.bulkDownloadContinues(after: error) { break }
            }
        }
        return summary
    }

    typealias MetadataFetch = @MainActor (Int, URLRequest?, String?) async throws -> AO3WorkMetadata

    /// Returns the metadata it applied, for a screen that also shows it from
    /// its own remote snapshot (Work Details opened from a listing).
    @discardableResult
    static func refresh(
        _ work: SavedWork, in context: ModelContext, auth: AO3AuthService, fetchMetadata: MetadataFetch? = nil
    ) async throws -> AO3WorkMetadata {
        guard let id = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) else {
            throw RefreshError.missingAO3ID
        }

        let generation = auth.sessionGeneration
        let account = auth.username
        let metadata = try await AO3RequestCoordinator.shared.withSlot {
            try auth.requireSessionGeneration(generation)
            let request = authenticatedRequest(workID: id, auth: auth)
            let username = request == nil ? nil : account
            if let fetchMetadata { return try await fetchMetadata(id, request, username) }
            return try await AO3Client.shared.workMetadata(workID: id, request: request, currentUsername: username)
        }
        try auth.requireSessionGeneration(generation)
        guard work.modelContext != nil, !work.isPendingDeletion else { throw CancellationError() }

        let previous = work.postedChapterCount
        let isAO3Work = InsightsEventIdentity.ao3ID(for: work) == id
        // Safety rule: all network/parse failures throw before this point. From here
        // onward we merge a fully parsed value and never delete/unlink local records.
        apply(metadata, to: work)
        if let kudos = metadata.kudos { KudosLedger.shared.noteRefreshed(kudos, workID: id) }
        WorkSearchIndex.reindex(work)
        try context.save()
        if isAO3Work {
            InsightsEventStore.recordChapters(
                ao3WorkID: id, workID: work.id, previous: previous,
                posted: work.postedChapterCount, detectedAt: Date(),
                postedDate: WorkStat.date(from: metadata.dateUpdated), in: context.container
            )
            if metadata.kudosGivenByCurrentUser {
                auth.recordInsightsAction(.kudos, workID: id, account: account)
            }
        }
        return metadata
    }

    /// The full parsed work-page metadata, for callers (Work Details refresh)
    /// that need fields `AO3WorkSummary` doesn't carry, like the published date.
    static func remoteMetadata(workID: Int, auth: AO3AuthService) async throws -> AO3WorkMetadata {
        let metadata = try await AO3RequestCoordinator.shared.withSlot {
            try await AO3Client.shared.workMetadata(
                workID: workID, request: authenticatedRequest(workID: workID, auth: auth)
            )
        }
        if let kudos = metadata.kudos { KudosLedger.shared.noteRefreshed(kudos, workID: workID) }
        return metadata
    }

    /// A restricted AO3 work (visible only to registered users) 404s/login-walls an
    /// anonymous fetch — `parseWorkMetadata` then finds no title/tags/words/chapters
    /// at all and throws `.parse`, which reads as "AO3 changed its page format"
    /// rather than the real "you're not logged in" cause. Signed in, refresh should
    /// see exactly what the user sees browsing the work themselves. `nil` (not a
    /// thrown error) when signed out or the request can't be built — every existing
    /// caller already handles `workMetadata`'s anonymous-fetch fallback correctly,
    /// and a public work refreshes the same either way.
    private static func authenticatedRequest(workID: Int, auth: AO3AuthService) -> URLRequest? {
        guard let url = URL(string: "https://archiveofourown.org/works/\(workID)?view_adult=true") else { return nil }
        return try? auth.authenticatedRequest(for: url)
    }

    /// `signedIn`: someone who never signed in has no session that could have expired.
    static func message(for error: Error, signedIn: Bool = true) -> String {
        if !signedIn, (error as? AO3Error) == .authenticationRequired {
            return "This work is for registered users. Sign in to AO3 to see it."
        }
        return UserFacingError.message(for: error)
    }

    // Field-level merge guards are deliberately explicit for refresh safety.
    // swiftlint:disable:next cyclomatic_complexity
    private static func apply(_ metadata: AO3WorkMetadata, to work: SavedWork) {
        work.ao3WorkID = metadata.id
        // The page loaded, so the work is there. Stamped, or a sync with a device that
        // holds the older "deleted" answer would bring the flag back.
        work.ao3Unavailable = false
        work.lastAvailabilityCheck = Date()

        if !metadata.title.isEmpty { work.title = metadata.title }
        if !metadata.authors.isEmpty { work.author = metadata.authorText }
        if !metadata.authorIdentities.isEmpty {
            work.verifiedAuthorIdentities = metadata.authorIdentities
        }
        if !metadata.summary.isEmpty { work.summary = metadata.summary }
        if !metadata.rating.isEmpty { work.rating = metadata.rating }

        work.workFandoms = TagMerge.merged(work.workFandoms, metadata.fandoms)
        work.workRelationships = TagMerge.merged(work.workRelationships, metadata.relationships)
        work.workCharacters = TagMerge.merged(work.workCharacters, metadata.characters)
        work.workFreeforms = TagMerge.merged(work.workFreeforms, metadata.freeforms)
        work.workWarnings = TagMerge.merged(work.workWarnings, metadata.warnings)
        work.workCategories = TagMerge.merged(work.workCategories, metadata.categories)

        let categorized = work.workFandoms + work.workRelationships + work.workCharacters
            + work.workWarnings + work.workCategories
        let categorizedKeys = Set(categorized.map(TagMerge.key))
        work.workFreeforms.removeAll { categorizedKeys.contains(TagMerge.key($0)) }
        work.workTags = TagMerge.merged(
            work.workTags,
            work.workFandoms + work.workRelationships + work.workCharacters + work.workFreeforms
        )

        work.applyLanguageMetadata(metadata.language)
        if let words = metadata.words { work.wordCount = words }
        if !metadata.chapters.isEmpty { work.chapters = metadata.chapters }
        // Insights D9: only while the work is new, and before the live figures overwrite
        // anything; a later refresh never touches the at-save fields.
        work.recordStatsAtSaveIfJustSaved(
            kudos: metadata.kudos, hits: metadata.hits, bookmarks: metadata.bookmarks
        )
        if let kudos = metadata.kudos { work.kudos = kudos }
        // OR, never assigned outright: metadata.kudosGivenByCurrentUser is a
        // positive-only signal (see its own doc comment) — a miss doesn't mean
        // kudos wasn't given, AO3 truncates this list on popular works, so this
        // can only ever confirm a kudos-given the app didn't already know about,
        // never clear one it already recorded from the user's own in-app tap.
        if metadata.kudosGivenByCurrentUser { work.hasGivenKudos = true }
        if let comments = metadata.comments { work.comments = comments }
        if let bookmarks = metadata.bookmarks { work.bookmarks = bookmarks }
        if let hits = metadata.hits { work.hits = hits }
        if !metadata.datePublished.isEmpty {
            work.datePublished = metadata.datePublished
            work.completeAgeAtSave()
        }
        if !metadata.dateUpdated.isEmpty { work.dateUpdated = metadata.dateUpdated }
        if let complete = metadata.isComplete { work.isComplete = complete }
        if let title = metadata.seriesTitle, !title.isEmpty { work.seriesTitle = title }
        if let url = metadata.seriesURL, !url.isEmpty {
            work.seriesURL = url
            work.ao3SeriesID = ReadingQueueService.ao3SeriesID(from: url)
        }
        if let position = metadata.seriesPosition, position > 0 { work.seriesPosition = position }
        if !metadata.tagGroups.isEmpty { work.workTagsFetched = true }
        work.refreshCoverIfNeeded()
        work.lastUpdateCheck = Date()
        work.markModified()
    }
}
