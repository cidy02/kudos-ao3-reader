import Foundation
import SwiftData

/// Keeps a saved work's Work Tags in sync with AO3's canonical work page. Imports
/// seed `workTags` from the EPUB immediately; this then refreshes them from AO3 in
/// the background so the list matches the live work (and works even when the EPUB's
/// metadata is sparse). Failures are silent and leave the EPUB tags in place.
enum WorkTags {
    /// Replaces `workTags` with AO3's tags for the work, once. No-ops if already
    /// fetched, if there's no AO3 work id, or if AO3 returns nothing — staying
    /// un-flagged in those last cases so a later attempt can still succeed.
    @MainActor
    @discardableResult
    static func refreshFromAO3(
        for work: SavedWork,
        in context: ModelContext,
        fetchMetadata: WorkAvailability.MetadataFetch? = nil
    ) async -> WorkAvailability.Verdict {
        // Callers fire this as a detached best-effort Task, so the work can already be
        // deleted (or, in tests, its whole container torn down) by the time this runs —
        // and touching any attribute of an invalidated model is a SwiftData assertion
        // crash. Same liveness guard PersistenceMigrationService uses.
        guard work.modelContext != nil, !work.isPendingDeletion,
              let id = work.ao3WorkID ?? ao3WorkID(from: work.sourceURL) else { return .unchecked }
        work.ao3WorkID = id
        // Fetch when never fetched, when fetched before categorized tags existed, or
        // when the newer filter metadata (warnings/categories/language/word count) is
        // still absent — so works saved by an older build gain all of it.
        guard work.needsAO3Refresh else { return .unchecked }
        // Stamp every attempt so a locked/failing work waits out the cooldown before
        // the next try. The success/404 paths save it; on a pure failure it lives
        // only for this session, which is enough to stop same-session re-fetches.
        let previousAttempt = work.lastTagRefreshAttemptAt
        work.lastTagRefreshAttemptAt = Date()
        do {
            // `workMetadata` reads the same page and parser as `workTags`, while
            // also retaining the verified author hrefs already present in that
            // response. No additional AO3 request is introduced.
            let metadata = try await (fetchMetadata ?? { try await AO3Client.shared.workMetadata(workID: $0) })(id)
            let groups = metadata.tagGroups
            // Re-check after the network await — the work can be deleted mid-fetch.
            guard work.modelContext != nil, !work.isPendingDeletion else { return .unchecked }
            guard !groups.isEmpty else { return .inconclusive } // locked/empty page — keep EPUB tags, retry later
            let hadEmptyFandoms = work.workFandoms.isEmpty
            let hadZeroWords = work.wordCount == 0
            // A record made from an id alone (a copy kept while orphaning works) has no names.
            if work.title.isEmpty { work.title = metadata.title }
            if work.author.isEmpty { work.author = metadata.authorText }
            // The work's own page: a rating AO3 raised since covers the work here too.
            if work.isBelowAdult(metadata.rating) { work.rating = metadata.rating }
            if !metadata.authorIdentities.isEmpty {
                work.verifiedAuthorIdentities = metadata.authorIdentities
            }
            work.workFandoms = TagMerge.merged(work.workFandoms, groups.fandoms)
            work.workRelationships = TagMerge.merged(work.workRelationships, groups.relationships)
            work.workCharacters = TagMerge.merged(work.workCharacters, groups.characters)
            work.workFreeforms = TagMerge.merged(work.workFreeforms, groups.freeforms)
            work.workWarnings = TagMerge.merged(work.workWarnings, groups.warnings)
            work.workCategories = TagMerge.merged(work.workCategories, groups.categories)
            let categorized = work.workFandoms + work.workRelationships + work.workCharacters
                + work.workWarnings + work.workCategories
            let categorizedKeys = Set(categorized.map(TagMerge.key))
            work.workFreeforms.removeAll {
                categorizedKeys.contains(TagMerge.key($0))
            }
            // Flat union for the Library filter. Warnings/categories stay in their
            // dedicated fields and are not duplicated into Additional Tags.
            work.workTags = TagMerge.merged([], work.workFandoms + work.workRelationships
                + work.workCharacters + work.workFreeforms)
            work.applyLanguageMetadata(groups.language)
            if let words = groups.words { work.wordCount = words }
            let previous = work.postedChapterCount
            work.chapters = groups.chapters
            // Insights D9: the first figures a just-saved work sees are its figures at save.
            work.recordStatsAtSaveIfJustSaved(kudos: groups.kudos, hits: groups.hits, bookmarks: groups.bookmarks)
            if let kudos = groups.kudos { work.kudos = kudos }
            if let comments = groups.comments { work.comments = comments }
            if let bookmarks = groups.bookmarks { work.bookmarks = bookmarks }
            if let hits = groups.hits { work.hits = hits }
            work.workTagsFetched = true
            work.refreshCoverAfterMetadataUpdate(hadEmptyFandoms: hadEmptyFandoms, hadZeroWords: hadZeroWords)
            work.markModified()
            WorkSearchIndex.reindex(work)
            // The page answered, so the work exists: record that, which also clears a
            // stale `ao3Unavailable` if the work has come back. Routed through
            // `WorkAvailability` so both callers stamp the same fields.
            WorkAvailability.record(.present, on: work, in: context)
            if (try? context.save()) != nil, InsightsEventIdentity.ao3ID(for: work) == id {
                InsightsEventStore.recordChapters(
                    ao3WorkID: id, workID: work.id, previous: previous,
                    posted: work.postedChapterCount, detectedAt: Date(),
                    postedDate: WorkStat.date(from: metadata.dateUpdated), in: context.container
                )
            }
            return .present
        } catch AO3Error.notFound {
            // 404 — the work has been deleted from AO3. Stop re-fetching it and keep
            // whatever tags it already has (EPUB-derived or a prior AO3 fetch).
            guard work.modelContext != nil, !work.isPendingDeletion else { return .unchecked }
            work.markModified()
            WorkAvailability.record(.deleted, on: work, in: context)
            return .deleted
        } catch is CancellationError where work.modelContext != nil {
            // Cancelled, so not an attempt: the cooldown would hide the work from
            // the next sweep for nothing (T-255). A deleted work falls through.
            work.lastTagRefreshAttemptAt = previousAttempt
            return .unchecked
        } catch AO3Error.authenticationRequired {
            return .signInOnly
        } catch let error as AO3Error where asksForAPause(error) && work.modelContext != nil {
            // AO3 asked for a pause: nothing was learned about this work, and during a long
            // hold every work in the library would wait out the cooldown for nothing.
            work.lastTagRefreshAttemptAt = previousAttempt
            return .inconclusive
        } catch {
            // Other network or parse failure: keep the EPUB-derived tags and retry next time.
            return .inconclusive
        }
    }

    private static func asksForAPause(_ error: AO3Error) -> Bool {
        switch error {
        case .rateLimited, .maintenance: true
        default: false
        }
    }

    /// Seeds `workTags` from the on-disk EPUB for a downloaded work that has none yet
    /// (imported before Work Tags existed, or whose tags were never populated). Pure
    /// local — no network — so a downloaded work always keeps the tags its EPUB carries,
    /// even when AO3 is unreachable or the work has been deleted there. No-ops once tags
    /// exist or when the work has no EPUB on disk.
    @MainActor
    static func backfillFromEPUB(for work: SavedWork, in context: ModelContext) async {
        guard work.workTags.isEmpty, work.hasEPUB else { return }
        // Reading the EPUB pulls the whole file into memory + unzips it — do it off the
        // main actor, then apply the result back on the main actor.
        let url = work.fileURL
        let meta = await Task.detached(priority: .utility) {
            try? EPUBDocument.metadata(ofEPUBAt: url)
        }.value
        guard let meta else { return }
        let tags = SavedWork.normalizedWorkTags(meta.subjects, excludingRating: meta.rating)
        guard !tags.isEmpty else { return }
        work.workTags = tags
        if work.rating.isEmpty { work.rating = meta.rating }
        work.markModified()
        WorkSearchIndex.reindex(work)
        try? context.save()
    }

    /// Extracts the numeric AO3 work id from a `…/works/<id>` source URL.
    nonisolated static func ao3WorkID(from urlString: String) -> Int? {
        guard let url = URL(string: urlString) else { return nil }
        let parts = url.pathComponents
        guard let index = parts.firstIndex(of: "works"), index + 1 < parts.count else { return nil }
        return Int(parts[index + 1])
    }

    /// Normalizes AO3 work/download URL variants to the stable work page identity.
    static func canonicalAO3WorkURL(from urlString: String) -> String? {
        if let id = ao3WorkID(from: urlString) {
            return "https://archiveofourown.org/works/\(id)"
        }
        return EPUBMetadata.canonicalAO3WorkURL(in: urlString)
    }
}
