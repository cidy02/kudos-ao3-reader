import Foundation
import SwiftData

nonisolated enum EPUBPreservationStatus: String, Codable, CaseIterable {
    case notPreserved
    case queued
    case preserving
    case preserved
    case failed
    case missingFile
}

nonisolated enum MetadataSyncStatus: String, Codable, CaseIterable {
    case unknown
    case pending
    case syncing
    case complete
    case incomplete
    case failed
}

nonisolated enum SyncRecordStatus: String, Codable, CaseIterable {
    case localOnly
    case pending
    case syncing
    case synced
    case conflict
    case failed
    case assetsMissing
}

nonisolated enum ReadingQueueKind: String, Codable, CaseIterable {
    case savedForLater
    case custom
    /// Fills itself from the library. Members are computed, never stored.
    case smart
}

nonisolated enum SyncTombstoneRecordType: String, Codable, CaseIterable {
    case savedWork
    case workCollection
    case readingQueue
    case readingQueueMembership
    /// A work explicitly removed from a collection. Collection membership has no
    /// first-class join model (unlike ReadingQueueMembership), so `recordID` here is a
    /// deterministic composite of the collection and work IDs — see
    /// `SyncTombstone.collectionMembershipID(collectionID:workID:)`.
    case workCollectionMembership
    /// An in-book bookmark / highlight / note the user deleted. Without this a
    /// restore from an older archive would silently resurrect it, the same way
    /// queue memberships needed their own tombstones.
    case readingAnnotation
    /// A saved AO3 link the user deleted. There is no Recently Deleted UI;
    /// the row is hard-deleted immediately and this tombstone is what stops
    /// a later Merge of an older archive from putting it back.
    case bookmark
    /// A named AO3 search the user deleted. Same immediate-delete class as
    /// `.bookmark` and `.readingAnnotation` — no recovery window, no RD UI.
    case savedSearch
    /// A reading-history row the user swiped away (1ah). Immediate hard-delete;
    /// no Recently Deleted. History outlives the EPUB, so deleting the work
    /// does not mint this — only deleting the session itself does.
    case readingSession
    /// A local star (work / author / fandom / tag) the user removed. Never an
    /// AO3 write. Same immediate-delete class as `.savedSearch`.
    case readingFavorite
    /// A per-fandom last-visited watermark the user (or replace-mode) removed.
    case fandomReadWatermark
    /// A locally followed tag removed via Unfollow or replace-mode.
    case followedTag
    /// A learned canonical tag alias removed via delete or replace-mode.
    case tagAlias
    /// A queue source (author, series, tag, or unknown kind) the user removed
    /// from a queue. Immediate hard-delete class, like `.savedSearch`.
    case queueSource
    case chapterUpdateEvent
    case ownAO3ActionEvent

    var isInsightsEvent: Bool { self == .chapterUpdateEvent || self == .ownAO3ActionEvent }
}

/// Durable marker for an explicit local deletion. Future cloud merge code must treat
/// tombstones as user intent and not resurrect records just because another device
/// still has an older copy.
@Model final class SyncTombstone {
    var id: UUID = UUID()
    var recordID: UUID = UUID()
    var recordTypeRaw: String = SyncTombstoneRecordType.savedWork.rawValue
    var createdAt: Date = Date()
    var lastModifiedAt: Date = Date()
    var sourceURL: String = ""
    var ao3WorkID: Int?
    var deletedOnDeviceID: String = ""
    var deletionReason: String = ""
    /// 64-char lowercase hex Ed25519 public key. Empty means unsigned.
    var signerPublicKey: String = ""
    /// 128-char lowercase hex Ed25519 signature. Empty means unsigned.
    var signature: String = ""

    init(
        recordID: UUID,
        recordType: SyncTombstoneRecordType,
        sourceURL: String = "",
        ao3WorkID: Int? = nil,
        createdAt: Date = Date(),
        deletedOnDeviceID: String = "",
        deletionReason: String = "",
        signerPublicKey: String = "",
        signature: String = ""
    ) {
        id = UUID()
        self.recordID = recordID
        recordTypeRaw = recordType.rawValue
        self.sourceURL = sourceURL
        self.ao3WorkID = ao3WorkID
        self.createdAt = createdAt
        lastModifiedAt = createdAt
        self.deletedOnDeviceID = deletedOnDeviceID
        self.deletionReason = deletionReason
        self.signerPublicKey = signerPublicKey
        self.signature = signature
    }

    var recordType: SyncTombstoneRecordType {
        get { SyncTombstoneRecordType(rawValue: recordTypeRaw) ?? .savedWork }
        set { recordTypeRaw = newValue.rawValue }
    }

    /// Deterministic, order-independent composite ID for a (collection, work) pair,
    /// used as `recordID` for `.workCollectionMembership` tombstones since that
    /// membership has no first-class join model of its own to carry a stable ID.
    static func collectionMembershipID(collectionID: UUID, workID: UUID) -> UUID {
        let collectionBytes = withUnsafeBytes(of: collectionID.uuid) { Array($0) }
        let workBytes = withUnsafeBytes(of: workID.uuid) { Array($0) }
        var combined = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { combined[i] = collectionBytes[i] ^ workBytes[i] }
        return UUID(uuid: (
            combined[0], combined[1], combined[2], combined[3],
            combined[4], combined[5], combined[6], combined[7],
            combined[8], combined[9], combined[10], combined[11],
            combined[12], combined[13], combined[14], combined[15]
        ))
    }
}

/// A work the user has saved from AO3, backed by an EPUB file on disk.
@Model final class SavedWork {
    /// Stable identifier; also used as the on-disk EPUB file name.
    var id: UUID = UUID()
    var title: String = ""
    var author: String = ""
    /// AO3-verified byline identities, encoded as JSON for an additive SwiftData
    /// migration. This is derived enrichment rather than user-authored data, so it
    /// is intentionally omitted from `.kudosbackup`; restoring an older backup
    /// safely leaves the author text visible but non-tappable until AO3 refreshes it.
    var authorIdentitiesJSON: String = ""
    /// A plain optional JSON column avoids SwiftData composite migration faults.
    var coverRecipeJSON: String?
    /// T-573: this work's own choice, "generated" or "embedded" (`CoverArtPreference`); nil or
    /// "follow" follows the global setting. A plain optional string so no composite attribute can lose it.
    var coverArtPreferenceRaw: String?
    /// T-573: when the reader last edited the choice. The choice merges by this stamp alone, never by
    /// `lastModifiedAt`; reading, refreshing or favouriting touches neither field.
    var coverArtPreferenceChangedAt: Date?
    var summary: String = ""
    var sourceURL: String = ""
    var dateAdded: Date = Date()
    /// When this copy was downloaded or imported. Optional for works created
    /// before the field existed; once captured it changes only when the reader
    /// edits it in My copy.
    var downloadedAt: Date?
    var createdAt: Date = Date()
    var lastModifiedAt: Date = Date()
    var deletedAt: Date?
    var isPendingDeletion: Bool = false
    /// When a soft-deleted work's 90-day Recently Deleted window ends and it becomes
    /// eligible for permanent removal (`PreservedWorkService.sweepExpired`). Only
    /// meaningful while `isPendingDeletion == true`.
    var permanentDeletionScheduledAt: Date?

    /// Derived, rebuildable search text: the work's searchable fields (title, author,
    /// tags, rating, language, …) normalized once (lowercased, diacritics folded) by
    /// `WorkSearchIndex.reindex` so Library/Search matching never re-normalizes per
    /// keystroke. Never source of truth, never exported in backups — any record can be
    /// rebuilt from the real fields at any time (see `searchIndexVersion`).
    var searchText: String = ""
    /// Stamp of the `WorkSearchIndex` schema this record was last indexed with. A
    /// mismatch with `WorkSearchIndex.currentVersion` (including 0 for records that
    /// predate indexing or arrived via backup restore) marks it for the launch rebuild.
    var searchIndexVersion: Int = 0

    /// Stable name for the EPUB asset associated with this metadata record. This is
    /// intentionally separate from title/author/source URL so future iCloud Documents
    /// asset lookup can survive AO3 metadata edits and local title changes.
    var assetIdentifier: String = ""
    /// Set when a restore was promised an EPUB it never received — an iCloud
    /// placeholder that had not downloaded, or an archive entry that failed its
    /// checksum.
    ///
    /// It exists because `hasEPUB` in a manifest is a statement about the
    /// *library*, not about this device's disk. Without it, a device that
    /// simply had not finished downloading published "this work has no EPUB"
    /// and every other device stopped looking for one.
    var remoteEPUBPending: Bool = false
    /// SHA-256 of the EPUB currently on disk, or empty when unknown.
    ///
    /// Cached rather than computed on demand: a manifest is built on every
    /// folder sync, and hashing every book each time would be a real cost.
    /// `ReadingQueueService.replaceEPUB` is the one place an EPUB is written,
    /// so keeping it current there keeps it current everywhere. Empty simply
    /// means "not known yet" — a work whose file predates this, which the
    /// comparisons fall back to size for.
    var epubDigest: String = ""
    var syncStatusRaw: String = SyncRecordStatus.localOnly.rawValue
    var lastSyncAttemptAt: Date?
    var lastSyncError: String = ""

    /// Whether the user has marked this work as a favorite.
    var isFavorite: Bool = false

    /// Whether the user has successfully left kudos on this work through the app,
    /// via their signed-in AO3 account (the only way kudos-giving works here —
    /// there's no guest/anonymous kudos path). Persisted so the kudos heart shows
    /// filled after a relaunch instead of resetting to unfilled every session.
    var hasGivenKudos: Bool = false

    /// Whether the user marked this work as Downloaded — keep its EPUB permanently
    /// (never auto-freed). Distinct from Saved for Later (reading queue) and AO3 bookmarks.
    var isSaved: Bool = false

    /// Whether the user has finished reading. When finished and not kept
    /// (`isProtected == false`), the EPUB is freed and the work becomes history.
    var isFinished: Bool = false

    /// 1ai Abandoned is derived (mid-way and untouched past a threshold).
    /// Setting this true is the undo: the threshold must not re-abandon it.
    var readingStatusRaw: String = ""
    var statusChangedAt: Date?
    var stoppedAt: Date?
    var stopReasonRaw: String = ""
    var stopTag: String = ""
    var stopNote: String = ""
    var stackThreshold: Int = 3
    var stackBaselineChapterCount: Int = 0
    var statusWasRecorded: Bool = false

    // MARK: Insights provenance (T-536 D8, D9)
    // Every field is optional or defaulted (lightweight migration) and set once or only
    // ever moved forward by `WorkProvenance` (Models/WorkProvenance.swift); a metadata
    // refresh never touches them. A value that was never recorded is nil, never a guess.

    /// D8: how this copy first reached the library (`WorkImportSource.rawValue`). nil = a
    /// work saved before recording began, or by a build that did not know the path.
    var importSourceRaw: String?
    /// D8: when `importSourceRaw` was recorded (the date recording began for this work).
    var importSourceSince: Date?
    /// D9: AO3's own figures when the work was first saved. Never refreshed.
    var kudosAtSave: Int?
    var hitsAtSave: Int?
    var bookmarksAtSave: Int?
    var statsSavedAt: Date?
    /// D9: days between the posting date and the save, when the posting date was known.
    var ageDaysAtSave: Int?
    /// D9: size of the work's first fandom when Kudos had seen that fandom's tag page.
    var fandomWorksAtSave: Int?

    var hasRecordedStatus: Bool {
        statusWasRecorded || !readingStatusRaw.isEmpty || statusChangedAt != nil
            || stoppedAt != nil || !stopReasonRaw.isEmpty || !stopTag.isEmpty
            || !stopNote.isEmpty || stackThreshold != 3 || stackBaselineChapterCount != 0
    }

    func setReadingStatus(_ status: ExplicitReadingStatus?, at date: Date = .now) {
        readingStatusRaw = status?.rawValue ?? ""
        statusChangedAt = status == nil ? nil : date
        statusWasRecorded = true
        stackBaselineChapterCount = status == .stacking ? postedChapterCount : 0
        if status != .stopped {
            stoppedAt = nil
            stopReasonRaw = ""
            stopTag = ""
            stopNote = ""
        }
        markModified(date)
    }

    func recordStopped(reason: String, tag: String, note: String, at date: Date = .now) {
        let existingStopDate = readingStatusRaw == ExplicitReadingStatus.stopped.rawValue ? stoppedAt : nil
        setReadingStatus(.stopped, at: date)
        stoppedAt = existingStopDate ?? date
        stopReasonRaw = reason
        stopTag = tag
        stopNote = note
    }

    enum ExplicitReadingStatus: String { case reading, onHold, stacking, stopped }
    enum InsightsReadingStatus: String, CaseIterable {
        case stopped, onHold, stacking, finished, caughtUp, reading, savedForLater
    }

    /// Canonical WIP caught-up check shared by `insightsReadingStatus` and the
    /// queue's derived **Waiting** section: not complete, not manually finished,
    /// started, every posted chapter reached (`>= 99%` of its final spine or `100%`
    /// whole-book progress), and no newer chapter posted since `knownChapterCount`.
    var isCaughtUpOnWIP: Bool {
        guard !isComplete, !isFinished, hasStartedReading, postedChapterCount > 0, !hasUpdate else { return false }
        // Phone test build: an HTML place says how far in by itself.
        if usesHTMLPlace, let place = AO3HTMLLibraryStore.progress(forWorkID: id) {
            // Every posted chapter reached, and the last one read to its end (or past
            // it, in the Afterword), as the EPUB path asks of its last chapter.
            guard (place.displayChapter ?? 0) >= postedChapterCount else { return false }
            return place.chapterNumber == nil || place.fraction >= 0.99
        }
        return lastSpineIndex + 1 >= postedChapterCount
            && (lastScrollFraction >= 0.99 || publicationProgress == 1)
    }

    var insightsReadingStatus: InsightsReadingStatus {
        switch ExplicitReadingStatus(rawValue: readingStatusRaw) {
        case .stopped: return .stopped
        case .onHold: return .onHold
        case .stacking: return .stacking
        case .reading, .none: break
        }
        if isFinished { return .finished }
        if isCaughtUpOnWIP {
            return .caughtUp
        }
        if readingStatusRaw == ExplicitReadingStatus.reading.rawValue || hasStartedReading {
            return .reading
        }
        return .savedForLater
    }

    func shouldResumeStacking(postedChapters: Int) -> Bool {
        readingStatusRaw == ExplicitReadingStatus.stacking.rawValue
            && statusChangedAt != nil
            && postedChapters - stackBaselineChapterCount >= max(1, stackThreshold)
    }

    var keepInProgressOverride: Bool = false

    /// 1ah's "Remove from history": when the reader took this work off History.
    /// A hide marker, never a deletion — the work, its file and its reading log
    /// all stay. `markProgressModified` clears it, so reading the work again
    /// puts it back. Optional so every record that predates it reads as shown.
    var hiddenFromHistoryAt: Date?

    /// Whether the EPUB is currently on disk. False = a history entry whose file
    /// was freed; revisiting re-downloads it.
    var hasEPUB: Bool = true

    /// When finishing this un-kept work put its copy in Recently Deleted's
    /// "Finished, not kept" section (owner, 2026-10-01). The file stays on the
    /// device until `WorkLifecycle.freedCopyWindow` has passed, so Restore is
    /// instant and offline; nil when the copy is not being held. Device-local,
    /// like `hasEPUB`'s file: it describes this device's storage, so backups and
    /// sync do not carry it. Additive optional — a lightweight migration.
    var freedAt: Date?

    /// Whether AO3 marks the work complete (known only for native imports).
    /// Reaching the end auto-finishes only complete works; WIPs need a manual mark.
    var isComplete: Bool = false

    /// Reading Queue membership/protection state. This says the work belongs to at
    /// least one native queue; it does *not* guarantee the EPUB is present.
    var isQueuedForLater: Bool = false

    /// Durable preservation state for queued works. Stored as raw strings so future
    /// app versions and other platforms can decode unknown/default values safely.
    var epubPreservationStatusRaw: String = EPUBPreservationStatus.notPreserved.rawValue
    var metadataSyncStatusRaw: String = MetadataSyncStatus.unknown.rawValue
    var preservedAt: Date?
    var lastPreservationAttemptAt: Date?
    var lastAvailabilityCheck: Date?

    /// Stable AO3 identity, when known. Legacy works can derive it from `sourceURL`.
    var ao3WorkID: Int?

    /// AO3 rating (e.g. "Mature"), read from the EPUB metadata. Used by the
    /// mature-content privacy feature and tag display.
    var rating: String = ""

    /// Human-readable language (e.g. "English"), from the EPUB's `dc:language`
    /// on import and refreshed from AO3's work page. A Library filter facet.
    var language: String = ""

    /// Total word count from AO3's work stats. 0 until refreshed from AO3 (the
    /// EPUB doesn't carry it); used by the Library word-count filter and sort.
    var wordCount: Int = 0

    /// Per-chapter word (or character) counts from the local EPUB's chapter
    /// prose only (preface, summaries, notes, and afterword excluded), encoded as
    /// a JSON `[Int]`. Empty string until computed; read via `chapterWordCounts`.
    var chapterWordCountsJSON: String = ""

    /// Measurement unit for `chapterWordCountsJSON`: `"words"` or
    /// `"characters"` (no-space languages: Chinese, Japanese, Thai). Empty string
    /// until recorded so untouched works omit the backup key.
    var wordUnitRaw: String = ""

    /// Best-effort AO3/EPUB date text. Remote AO3 summaries already carry their own
    /// dates; these persist dates parsed from a locally imported EPUB.
    var datePublished: String = ""
    var dateUpdated: String = ""

    /// AO3 work stats shown on the Library card, mirroring the Search results.
    /// Both come from the AO3 refresh (the EPUB carries neither): `chapters` is
    /// printed as AO3 shows it (e.g. "5/10"); `kudos` is 0 until known.
    var chapters: String = ""
    var kudos: Int = 0
    /// AO3 comment, bookmark and hit counts, from the AO3 refresh / native
    /// import. 0 = unknown.
    var comments: Int = 0
    var bookmarks: Int = 0
    var hits: Int = 0

    /// AO3 archive warnings and categories for the work (e.g. "Graphic Depictions
    /// Of Violence", "M/M"). Populated on AO3 refresh; before then the Library
    /// filter derives them from `workTags`, which also include these names.
    var workWarnings: [String] = []
    var workCategories: [String] = []

    /// Series info, when the work belongs to one. Title + position come from the
    /// EPUB (calibre series metadata); the AO3 series URL is set for native imports.
    var seriesTitle: String = ""
    var seriesPosition: Int = 0
    var seriesURL: String = ""
    var ao3SeriesID: Int?

    /// Reading progress so the reader can resume where the user left off. The legacy
    /// WKWebView reader uses spine index + scroll fraction; the Readium reader persists
    /// its richer `Locator` as a JSON string (`readiumLocator`).
    var lastSpineIndex: Int = 0
    var lastScrollFraction: Double = 0
    var readiumLocator: String = ""
    var progressModifiedAt: Date?
    /// The macOS reader's position as Readium's whole-publication fraction
    /// (`WorkReadingPosition.publicationProgress`). Display only — neither reader
    /// resumes from it. The Mac writes it once its session moves
    /// (`ReaderProgressBridge.persist`); the Readium reader clears it when it
    /// writes a new position, so labels follow whichever reader last moved.
    var legacyReaderProgress: Double?

    /// When the work was last opened in the reader. Drives the Library's
    /// "Continue Reading" ordering; nil for works never opened (or pre-migration).
    var lastReadDate: Date?

    /// Update detection (Home → Recently Updated). `knownChapterCount` is the posted
    /// chapter count the user has "seen" — set to the downloaded count on a native
    /// import, or baselined on the first update check. When AO3's live posted count
    /// (parsed from `chapters`) exceeds it, the work has new chapters. `0` = not yet
    /// baselined. `lastUpdateCheck` is when AO3 was last polled for this work.
    var knownChapterCount: Int = 0
    var lastUpdateCheck: Date?

    /// AO3's own tags for this work (fandoms, relationships, characters, freeform),
    /// read from the EPUB on import. These are intrinsic to the work — distinct from
    /// `tags`, which are the user's own organizational tags. Shown read-only and
    /// usable as a Library filter. Kept as the flat union of the categorized lists
    /// below (EPUB subjects are uncategorized, so before an AO3 refresh only this is
    /// populated and the detail view shows it as a single list).
    var workTags: [String] = []

    /// AO3's tags split by type, populated when refreshed from the live work page.
    /// EPUB metadata is uncategorized, so these stay empty until the refresh.
    var workFandoms: [String] = []
    var workCharacters: [String] = []
    var workRelationships: [String] = []
    var workFreeforms: [String] = []

    /// Whether `workTags` have been refreshed from AO3's live work page (the
    /// canonical source). Until then they come from the EPUB; the refresh runs in
    /// the background and retries on failure, so this only flips on success.
    var workTagsFetched: Bool = false

    /// When a tag refresh was last *attempted* (success or not), so locked/failing
    /// works aren't re-fetched every session. Device-local politeness state, not
    /// user data — deliberately NOT carried in `.kudosbackup`.
    var lastTagRefreshAttemptAt: Date?

    /// Set once AO3 returns 404 for this work — it's been deleted (or hidden) on the
    /// site, so the background refresh stops re-fetching it and the work keeps whatever
    /// tags it already has (EPUB-derived or a prior AO3 fetch). Distinct from a locked /
    /// login-gated page, which returns content (no tags) and stays retryable.
    var ao3Unavailable: Bool = false

    /// Which site this work came from, derived from `sourceURL`.
    ///
    /// Derived rather than stored, so it needs no migration and no backup bump — see
    /// `WorkOrigin`. An AO3 work id is trusted over the URL, since a work downloaded
    /// natively always has one and its `sourceURL` may be a `/downloads/` link.
    var origin: WorkOrigin {
        if ao3WorkID != nil { return .archiveOfOurOwn }
        return WorkOrigin.detect(sourceURL: sourceURL)
    }

    /// How this copy stands relative to the site it came from.
    ///
    /// The point of the whole preservation feature made visible: a work AO3 has
    /// deleted, whose file we still hold, is the last copy the user will ever get.
    /// It should not look like every other row in the Library.
    var preservationState: WorkPreservationState {
        // `ao3Unavailable` is set only when AO3 answered 404 for this work — deleted
        // or hidden. A locked or merely failing page leaves it false and retryable,
        // so this never mistakes a network problem for a deletion.
        guard ao3Unavailable else { return .available }
        // An HTML copy (phone test build) is a last copy too.
        return hasLocalCopy ? .preservedLastCopy : .goneWithNoCopy
    }

    /// True once the type-split Work Tags are available (after an AO3 refresh).
    var hasCategorizedWorkTags: Bool {
        !(workFandoms.isEmpty && workCharacters.isEmpty
            && workRelationships.isEmpty && workFreeforms.isEmpty)
    }

    var verifiedAuthorIdentities: [AO3AuthorIdentity] {
        get { AO3AuthorIdentityCodec.decode(authorIdentitiesJSON) }
        set { authorIdentitiesJSON = AO3AuthorIdentityCodec.encode(newValue) }
    }

    /// Don't re-attempt a tag refresh for the same work more often than this.
    static let tagRefreshMinInterval: TimeInterval = 24 * 3600

    /// Whether an AO3 refresh would still add data the Library filters rely on:
    /// the categorized Work Tags, or the newer warnings/categories/language/word
    /// count. Drives both the on-demand refresh and the Library's background
    /// backfill, so the two never diverge on what counts as "needs refreshing".
    var needsAO3Refresh: Bool {
        // A work deleted from AO3 can't be refreshed — keep the tags we have and stop
        // hitting the site for it.
        guard !ao3Unavailable else { return false }
        // Locked/empty pages stay retryable, but only after a cooldown — otherwise
        // the Library backfill re-fetches every locked work each session forever.
        if let attempt = lastTagRefreshAttemptAt,
           Date().timeIntervalSince(attempt) < Self.tagRefreshMinInterval {
            return false
        }
        return !workTagsFetched || !hasCategorizedWorkTags
            || (workWarnings.isEmpty && workCategories.isEmpty
                && language.isEmpty && wordCount == 0)
            // Backfill the newer card stats for works saved before they existed.
            || chapters.isEmpty
            // Author profile links are AO3-verified enrichment added after many works
            // already had tags fetched — re-hit AO3 once so bylines become tappable.
            // Pure local/user EPUBs (no AO3 id/URL) stay non-tappable by design.
            || (authorIdentitiesJSON.isEmpty && hasAO3SourceForAuthorEnrichment)
    }

    /// True when this work can be matched to an AO3 work page for byline enrichment.
    private var hasAO3SourceForAuthorEnrichment: Bool {
        if ao3WorkID != nil { return true }
        let url = sourceURL.lowercased()
        return url.contains("archiveofourown.org") || url.contains("ao3.org")
    }

    /// The user's own organizational tags (User Tags), shared across works.
    @Relationship(inverse: \Tag.works) var tags: [Tag] = []

    /// The user's Collections (named shelves) this work belongs to. A work can be in
    /// many collections; a collection holds many works.
    @Relationship(inverse: \WorkCollection.works) var collections: [WorkCollection] = []

    /// Reading Queue memberships this work belongs to. Queue membership protects
    /// preserved EPUBs but remains distinct from Library saved/favorite state.
    @Relationship(deleteRule: .cascade, inverse: \ReadingQueueMembership.work)
    var queueMemberships: [ReadingQueueMembership] = []

    var epubPreservationStatus: EPUBPreservationStatus {
        get { EPUBPreservationStatus(rawValue: epubPreservationStatusRaw) ?? .notPreserved }
        set { epubPreservationStatusRaw = newValue.rawValue }
    }

    var metadataSyncStatus: MetadataSyncStatus {
        get { MetadataSyncStatus(rawValue: metadataSyncStatusRaw) ?? .unknown }
        set { metadataSyncStatusRaw = newValue.rawValue }
    }

    var syncStatus: SyncRecordStatus {
        get { SyncRecordStatus(rawValue: syncStatusRaw) ?? .localOnly }
        set { syncStatusRaw = newValue.rawValue }
    }

    var effectiveAssetIdentifier: String {
        assetIdentifier.isEmpty ? Storage.defaultEPUBAssetIdentifier(for: id) : assetIdentifier
    }

    /// Queue-only works are preserved/readable but intentionally hidden from normal
    /// Library shelves until the user explicitly saves or favorites them.
    var isQueueOnlyWork: Bool {
        isQueuedForLater && !isSaved && !isFavorite
    }

    /// Kept works (saved, favorited, or held by a Keep-offline queue or
    /// collection — `isKeptOffline`) never have their EPUB freed. A work
    /// with no known AO3 origin is also always protected — freeing only makes sense
    /// when the EPUB can be re-downloaded, and a plain (non-AO3) import has no way
    /// back if its only copy is deleted.
    ///
    /// `ao3Unavailable` is protected for exactly the reason the sentence above
    /// gives. It is set ONLY when AO3 answered 404 — deleted or hidden, never a
    /// network blip (see `preservationState`) — so the EPUB on this device is the
    /// last copy in existence. Without this, finishing such a work used to run
    /// `WorkLifecycle.markFinished` → `freeEPUB`, which deleted the file outright:
    /// the reader lost the only copy of a work AO3 had already removed, by
    /// reaching the end of it. (Finishing now holds the copy in Recently Deleted
    /// first — `holdFinishedCopy` — but a protected work is never held at all.)
    var isProtected: Bool {
        isSaved || isFavorite || isKeptOffline || ao3WorkID == nil || ao3Unavailable
    }

    /// "Downloaded" as the app says it (owner, 2026-10-01): a copy on this
    /// device that the reader chose to keep — Download, "Keep works you read", a
    /// Keep-offline queue or collection, or a file they imported themselves (no
    /// AO3 id: it has nowhere else to come from). A copy fetched only so a work
    /// could be read is bookkeeping, and nothing in the UI calls it downloaded.
    var isDownloaded: Bool {
        hasLocalCopy && (isSaved || isKeptOffline || ao3WorkID == nil)
    }

    /// The EPUB, or on the phone test build an HTML download (`AO3HTMLLibraryStore`,
    /// which has no schema field). Without the test build this is `hasEPUB`.
    var hasLocalCopy: Bool {
        hasEPUB || AO3HTMLLibraryStore.hasCopy(forWorkID: id)
    }

    /// T-276: a queue with Keep downloaded on (or never asked, as queues always
    /// kept) or a collection with Keep downloads on holds this work's EPUB. A
    /// queue in Recently Deleted still counts, so restoring it finds its works
    /// as they were. A queue switched off is a plain list and holds nothing.
    var isKeptOffline: Bool {
        queueMemberships.contains { membership in
            guard let queue = membership.queue, queue.kind != .smart else { return false }
            return KeepOffline.queueKeeps(queue.keepsWorksOffline)
        }
            || collections.contains { KeepOffline.collectionKeeps($0.keepsWorksOffline) }
    }

    /// Memberships that still point at a queue the reader can actually open.
    ///
    /// `PreservedWorkService.softDelete(_ queue:)` deliberately KEEPS a deleted
    /// queue's memberships, so restoring the queue brings every work back in
    /// order — which means the raw array goes on naming queues that now sit in
    /// Recently Deleted. Every count taken from it disagreed with the list drawn
    /// beside it, so the projection lives here rather than at each call site.
    var activeQueueMemberships: [ReadingQueueMembership] {
        queueMemberships.filter { membership in
            guard let queue = membership.queue, queue.kind != .smart else { return false }
            return !membership.isPendingDeletion && !queue.isPendingDeletion
        }
    }

    /// Collections that are not in Recently Deleted. A soft-deleted collection
    /// keeps its works for the same restore reason, with the same consequence.
    var activeCollections: [WorkCollection] {
        collections.filter { !$0.isPendingDeletion }
    }

    var isInSavedForLaterQueue: Bool {
        queueMemberships.contains { $0.queue?.kind == .savedForLater }
    }

    /// What the Saved for Later shelf actually contains: native queue members plus
    /// legacy `isSaved` works that predate queues.
    ///
    /// One property rather than the same expression written at each site, because
    /// the two halves are not obviously equivalent and a screen counting "3 in Saved
    /// for Later" that disagreed with the shelf showing two would be a bug nobody
    /// could explain from either side.
    var isOnSavedForLaterShelf: Bool {
        isInSavedForLaterQueue || (isSaved && !isQueuedForLater)
    }

    /// The posted-chapter count parsed from the `chapters` stats string ("5/10" → 5).
    var postedChapterCount: Int {
        Self.postedChapterCount(from: chapters)
    }

    /// AO3 has new chapters the user hasn't seen (live posted count exceeds the
    /// baseline). Drives Home → Recently Updated.
    var hasUpdate: Bool {
        if let copy = openHTMLCopyChapters { return copy.missing(posted: postedChapterCount) > 0 }
        guard knownChapterCount > 0, postedChapterCount > knownChapterCount else { return false }
        // The EPUB opens, and an HTML copy beside it may have those chapters already.
        return AO3HTMLLibraryStore.copyChapters(forWorkID: id).map { $0.missing(posted: postedChapterCount) > 0 } ?? true
    }

    /// How many: posted chapters past the baseline, or past the HTML copy that opens here.
    var newChapterCount: Int {
        if let copy = openHTMLCopyChapters { return copy.missing(posted: postedChapterCount) }
        let past = max(0, postedChapterCount - knownChapterCount)
        return min(past, AO3HTMLLibraryStore.copyChapters(forWorkID: id)?.missing(posted: postedChapterCount) ?? past)
    }

    /// What "new chapters" counts from.
    var seenChapterCount: Int {
        openHTMLCopyChapters?.count
            ?? max(knownChapterCount, AO3HTMLLibraryStore.copyChapters(forWorkID: id)?.count ?? 0)
    }

    /// An HTML copy with `count` chapters came to this device. `knownChapterCount` syncs and
    /// the copy doesn't: raising it would tell another device, whose EPUB still ends earlier,
    /// that nothing is new there. This device counts from its copy anyway. So it is raised
    /// only for a work that never had an EPUB, or had no count yet.
    func noteHTMLChapters(_ count: Int) {
        let hadEPUB = hasEPUB || !epubDigest.isEmpty || !chapterWordCountsJSON.isEmpty
        guard knownChapterCount == 0 || !hadEPUB else { return }
        knownChapterCount = max(knownChapterCount, count)
    }

    /// Phone test build: the chapters of the HTML copy Read opens here, nil when an EPUB
    /// opens or there is no copy.
    private var openHTMLCopyChapters: AO3HTMLLibraryStore.CopyChapters? {
        opensHTMLCopy ? AO3HTMLLibraryStore.copyChapters(forWorkID: id) : nil
    }

    /// Phone test build: Read opens this work's HTML copy (no EPUB file, or the reader
    /// chose HTML). The files are checked only for works with a copy.
    var opensHTMLCopy: Bool {
        // As `hasReadableEPUB`: a chosen HTML copy that can't be read gives way to the EPUB.
        AO3HTMLLibraryStore.hasCopy(forWorkID: id)
            && (!(hasEPUB && FileManager.default.fileExists(atPath: fileURL.path))
                || (AO3HTMLLibraryStore.opensHTML(forWorkID: id)
                    && AO3HTMLLibraryStore.isUsableCopyFile(at: AO3HTMLLibraryStore.htmlURL(forWorkID: id))))
    }

    /// AO3 now rates this work adult, and the record doesn't say so yet.
    func isBelowAdult(_ rating: String) -> Bool {
        !PrivacyGate.isBlankRating(rating) && MatureContentRating.isAdult(rating) && !MatureContentRating.isAdult(self.rating)
    }

    /// AO3's chapter list shows more chapters than the library knew of: keep the count, so
    /// Update can fetch them. The planned total stays.
    func notePostedChapters(_ posted: Int) {
        guard posted > postedChapterCount else { return }
        let planned = chapters.split(separator: "/").last
            .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        chapters = "\(posted)/" + (planned.flatMap { $0 >= posted ? String($0) : nil } ?? "?")
    }

    /// Overall reading fraction (0…1) persisted by the Readium reader, parsed from
    /// its stored locator JSON. Pure Foundation parsing, so it needs no Readium
    /// dependency (and works on macOS). `nil` when never read in the Readium reader.
    var readiumProgress: Double? {
        Self.totalProgression(in: readiumLocator)
    }

    /// Whole-publication fraction from whichever reader had the work open last:
    /// the macOS reader's Readium-equivalent value, else Readium's own.
    var publicationProgress: Double? {
        legacyReaderProgress ?? readiumProgress
    }

    /// The EPUB's place in one string, to tell whether it has moved.
    var epubPlaceKey: String { "\(lastSpineIndex)|\(lastScrollFraction)|\(readiumLocator)" }

    /// Phone test build: this work is read in the HTML reader (an HTML copy with a
    /// place, and no EPUB file), so its place is the HTML one, not an EPUB place left
    /// from before the EPUB was freed. The file is checked only for such works.
    /// Until the copy itself is read, a later read of the EPUB counts instead.
    var usesHTMLPlace: Bool {
        AO3HTMLLibraryStore.hasCopy(forWorkID: id)
            && AO3HTMLLibraryStore.placeStands(forWorkID: id, epubPlaceKey: epubPlaceKey) && opensHTMLCopy
    }

    /// `lastReadDate`, or a later read in the HTML reader on this device (phone test
    /// build), which never writes the synced date. For shelf order only.
    var shelfLastReadDate: Date? {
        guard let html = AO3HTMLLibraryStore.lastRead(forWorkID: id) else { return lastReadDate }
        guard let synced = lastReadDate else { return html }
        return max(synced, html)
    }

    /// The user has opened this work in either reader. The Readium reader records a
    /// `readiumLocator`; the legacy reader records a spine index / scroll fraction.
    /// Both stamp `lastReadDate`, which also covers works restored from a backup.
    /// The HTML reader keeps its own record on this device (phone test build).
    var hasStartedReading: Bool {
        lastReadDate != nil || !readiumLocator.isEmpty
            || lastSpineIndex > 0 || lastScrollFraction > 0
            || AO3HTMLLibraryStore.hasProgress(forWorkID: id)
    }

    /// The single reading-lifecycle state, folding `isFinished` / `hasEPUB` /
    /// `hasStartedReading` into one partition so shelf filters, statistics, and
    /// (eventually) Library/History filter facets can't drift on the definitions.
    /// Exactly one case is true for every work.
    ///
    /// Orthogonal concerns stay out on purpose: AO3's posted status (`isComplete`,
    /// the WIP-vs-complete search filter), queue membership, privacy, and
    /// soft-deletion (`isPendingDeletion`) are separate axes callers still filter on.
    /// Note SwiftData `#Predicate`s can't call computed properties — @Query sites
    /// (e.g. reading history) keep the equivalent stored-field predicate instead.
    enum ReadingState: String, CaseIterable {
        /// EPUB on disk, never opened in a reader.
        case unread
        /// Started but not finished, with its EPUB on disk (the "Reading Now" state).
        case inProgress
        /// Marked finished by the user — wins even after the EPUB is freed.
        case finished
        /// EPUB freed without being finished: a history-only record; revisiting
        /// re-downloads it.
        case freedHistory
    }

    var readingState: ReadingState {
        if isFinished { return .finished }
        if !hasLocalCopy { return .freedHistory }
        return hasStartedReading ? .inProgress : .unread
    }

    /// A record without a copy that never had one: its download didn't finish. A freed work
    /// has the date of its download.
    var neverHadCopy: Bool {
        !hasLocalCopy && downloadedAt == nil && !hasStartedReading && !isFinished
    }

    /// Started but not finished, with its EPUB on disk — the in-progress / "Reading
    /// Now" state shared by the Home and Library shelves.
    var isInProgress: Bool {
        readingState == .inProgress
    }

    /// Reading progress in 0…1 for the Reading Now shelves. Prefers the
    /// whole-publication fraction (`publicationProgress`); falls back to the legacy
    /// reader's chapter position over the work's AO3 chapter count ("5/10") or its
    /// in-chapter scroll fraction, for works not reopened on the Mac since.
    /// `nil` when there's nothing meaningful to show.
    var readingProgress: Double? {
        // Phone test build: the HTML copy's place, kept on this device only. It wins
        // over an EPUB place left from before the EPUB was freed.
        let htmlPlace = usesHTMLPlace
        if htmlPlace {
            // A place outside the chapters (About This Work), or from an earlier build,
            // has no story fraction; the EPUB fields below would be another copy's.
            return htmlStoryFraction
        }
        // An HTML place from an earlier build has no chapter numbers: skip the EPUB place.
        if !htmlPlace, let progress = publicationProgress { return progress }
        // Read as HTML, then switched to an EPUB never opened: it has no place yet.
        if lastSpineIndex == 0, lastScrollFraction == 0, lastReadDate == nil,
           AO3HTMLLibraryStore.hasProgress(forWorkID: id) { return nil }
        let parts = chapters.split(separator: "/")
        if parts.count == 2, let total = Int(parts[1].trimmingCharacters(in: .whitespaces)), total > 1 {
            return min(1, Double(lastSpineIndex + 1) / Double(total))
        }
        return lastScrollFraction > 0 ? lastScrollFraction : nil
    }

    /// The EPUB readers' place in this work: Readium's locator, the legacy reader's
    /// spine index or scroll fraction, or the macOS reader's percent. These sync.
    var hasEPUBPlace: Bool {
        !readiumLocator.isEmpty || lastSpineIndex > 0 || lastScrollFraction > 0
            || legacyReaderProgress != nil
    }

    /// A reader holds a place in the copy that opens here: the HTML copy's own, or the
    /// EPUB's (`hasEPUBPlace`). Not `hasStartedReading`: Clear Reading Positions keeps
    /// `lastReadDate`. The one rule for progress (`startedReadingProgress`), Start versus
    /// Resume (`QueueUpNextAction`) and Work Detail's Continue Reading. That clear takes
    /// the other copy's place too (`LocalDataClearing.hasReadingPosition`).
    var hasReadingPosition: Bool {
        usesHTMLPlace ? AO3HTMLLibraryStore.hasPlace(forWorkID: id) : hasEPUBPlace
    }

    /// Reading progress only while a reader holds a place (`hasReadingPosition`).
    /// `readingProgress` falls back to `(lastSpineIndex + 1) / total` for legacy
    /// multi-chapter works, which otherwise paints Chapter 1 as read on an unopened
    /// or cleared work beside "Start".
    var startedReadingProgress: Double? {
        hasReadingPosition ? readingProgress : nil
    }

    /// Phone test build: how far through the story an HTML place is, counted against
    /// AO3's chapter count when it has posted more than the copy holds, so the bars and
    /// labels (which count AO3's chapters) agree with the reader's chapter.
    var htmlStoryFraction: Double? {
        guard let place = AO3HTMLLibraryStore.progress(forWorkID: id) else { return nil }
        let total = max(place.chapterCount ?? 0, postedChapterCount)
        guard total > 0 else { return place.storyFraction }
        if let number = place.chapterNumber, number > 0 {
            return min(1, (Double(number - 1) + min(max(place.fraction, 0), 1)) / Double(total))
        }
        if let before = place.chaptersBefore, before > 0 { return min(1, Double(before) / Double(total)) }
        return nil
    }

    /// Phone test build: the resume card's chapter for an HTML place, named by its
    /// number. Working it out from the story fraction would count against AO3's latest
    /// chapter count, not the chapters in the copy, and drift once a work in progress
    /// gains chapters.
    var htmlResumePlace: (chapterName: String, chapterProgress: Double?)? {
        guard usesHTMLPlace, let place = AO3HTMLLibraryStore.progress(forWorkID: id),
              let number = place.displayChapter else { return nil }
        let inChapter = place.chapterNumber != nil ? min(max(place.fraction, 0), 1) : nil
        return ("Chapter \(number)", inChapter)
    }

    /// Short progress label for the Reading Now / Recently Opened cards: the legacy
    /// reader's chapter, else the Readium reader's overall percent.
    var readingProgressLabel: String? {
        if usesHTMLPlace {
            // No EPUB fallback: those fields belong to another copy.
            return AO3HTMLLibraryStore.progress(forWorkID: id)?.displayChapter.map { "Ch \($0)" }
        }
        if lastSpineIndex > 0 { return "Ch \(lastSpineIndex + 1)" }
        if let readium = readiumProgress { return "\(Int((readium * 100).rounded()))%" }
        return nil
    }

    init(
        id: UUID = UUID(),
        title: String,
        author: String,
        summary: String = "",
        sourceURL: String = ""
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.summary = summary
        self.sourceURL = sourceURL
        dateAdded = Date()
        createdAt = dateAdded
        lastModifiedAt = dateAdded
        assetIdentifier = Storage.defaultEPUBAssetIdentifier(for: id)
    }

    /// Location of the stored EPUB on disk.
    var fileURL: URL {
        Storage.workAssetURL(identifier: effectiveAssetIdentifier, fallbackID: id)
    }

    func markModified(_ date: Date = Date()) {
        lastModifiedAt = date
        if syncStatus == .synced { syncStatus = .pending }
    }

    /// Full progress stamp for session open / flush / legacy macOS writes: updates
    /// Continue Reading order (`lastReadDate`), progress merge (`progressModifiedAt`),
    /// and folder-sync dirty detection (`lastModifiedAt`).
    func markProgressModified(_ date: Date = Date()) {
        lastReadDate = date
        progressModifiedAt = date
        // Reading it again returns a work the reader removed from History (1ah).
        hiddenFromHistoryAt = nil
        markModified(date)
    }

    /// Mid-session Readium locator write (debounced stream): durable resume position
    /// and progress-merge timestamp only. Deliberately does **not** rewrite
    /// `lastReadDate` (Home/Library shelf order) or `lastModifiedAt` (ContentView's
    /// folder-sync change token), so scrolled-mode settles don't thrash still-mounted
    /// `@Query` sorts or reschedule a full library sync on every tick. Also does
    /// **not** write a `ReadingSession` — sessions start/end on reader
    /// appear/disappear (`ReadingLogService`), not on mid-scroll ticks.
    func applyDebouncedReadiumLocator(_ locator: String, at date: Date = Date()) {
        let before = readiumProgress
        readiumLocator = locator
        progressModifiedAt = date
        // Only a new position retires the macOS reader's percent. The first write
        // after open is string-gated, so the restored spot re-reported as a new
        // string lands here too; a glance is not a read.
        if let before, let after = readiumProgress,
           abs(after - before) < ReadiumProgressPersistence.minProgressionDelta { return }
        legacyReaderProgress = nil
    }
}

extension SavedWork {
    nonisolated enum WordUnit: String, Equatable, Sendable {
        case words
        case characters
    }

    var wordUnit: WordUnit {
        WordUnit(rawValue: wordUnitRaw) ?? Self.wordUnit(forLanguage: language)
    }

    var chapterWordCounts: [Int] {
        get {
            guard !chapterWordCountsJSON.isEmpty,
                  let data = chapterWordCountsJSON.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([Int].self, from: data)
            else { return [] }
            return decoded
        }
        set {
            if newValue.isEmpty {
                chapterWordCountsJSON = ""
                return
            }
            guard let data = try? JSONEncoder().encode(newValue),
                  let json = String(data: data, encoding: .utf8)
            else {
                chapterWordCountsJSON = ""
                return
            }
            chapterWordCountsJSON = json
        }
    }

    func applyChapterWordAnalysis(_ analysis: AO3EPUBChapterWordCounter.Analysis) {
        chapterWordCounts = analysis.chapterWordCounts
        wordUnitRaw = analysis.wordUnit.rawValue
    }

    func applyLanguageMetadata(_ language: String) {
        guard !language.isEmpty else { return }
        self.language = language
        if Self.wordUnit(forLanguage: language) == .characters {
            wordUnitRaw = WordUnit.characters.rawValue
        }
    }

    nonisolated static func validatedChapterWordCountsJSON(_ json: String?) -> String? {
        guard let json, !json.isEmpty,
              let data = json.data(using: .utf8),
              let counts = try? JSONDecoder().decode([Int].self, from: data),
              !counts.isEmpty,
              counts.allSatisfy({ $0 >= 0 }),
              let normalized = try? JSONEncoder().encode(counts),
              let normalizedString = String(data: normalized, encoding: .utf8)
        else { return nil }
        return normalizedString
    }

    nonisolated static func validatedWordUnitRaw(_ raw: String?) -> String? {
        guard let raw, let unit = WordUnit(rawValue: raw) else { return nil }
        return unit.rawValue
    }

    /// Maps a `SavedWork.language` string (EPUB `dc:language` code or AO3
    /// display language) to `.characters` for languages written without spaces
    /// (Chinese, Japanese, Thai) and `.words` otherwise.
    nonisolated static func wordUnit(forLanguage language: String) -> WordUnit {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .words }
        let lower = trimmed.lowercased()
        let code = lower
            .replacingOccurrences(of: "_", with: "-")
            .split(whereSeparator: { $0 == "-" || $0.isWhitespace })
            .first
            .map(String.init) ?? lower
        switch code {
        case "zh", "zho", "chi", "cmn", "yue", "hak", "nan", "wuu",
             "ja", "jpn",
             "th", "tha":
            return .characters
        default:
            break
        }
        let characterIndicators = [
            "中文", "chinese", "mandarin", "cantonese", "hokkien", "hakka",
            "日本語", "japanese",
            "ไทย", "thai"
        ]
        if characterIndicators.contains(where: { lower.contains($0) }) {
            return .characters
        }
        return .words
    }
}

/// A user-defined tag used to organize the library.
@Model final class Tag {
    @Attribute(.unique) var name: String = ""
    var works: [SavedWork] = []
    /// Queues carrying this tag — artboard 1h's "+ Tag" and 1i's tag rail.
    ///
    /// The *same* `Tag` a work carries, not a parallel queue-only vocabulary:
    /// 1h calls the way out of the queue's tag list "Manage all tags as the way
    /// out to **the shared vocabulary**", and a reader who tags a work "Comfort"
    /// means the same word when they tag a queue with it.
    var queues: [ReadingQueue] = []

    init(name: String) {
        self.name = name
    }
}

/// A saved AO3 link the user can reopen in the Browse tab.
@Model final class Bookmark {
    /// Stable identity for tombstones only. Merge/import still dedupes by
    /// `urlString`; nothing else keys off this UUID today.
    var id: UUID = UUID()
    var title: String = ""
    var urlString: String = ""
    var dateAdded: Date = Date()

    init(title: String, urlString: String) {
        self.title = title
        self.urlString = urlString
        dateAdded = Date()
    }

    var url: URL? {
        URL(string: urlString)
    }
}

/// A font file the user imported for use in the reader.
@Model final class CustomFont {
    /// Display name shown in the font picker.
    var name: String = ""
    /// File name within the fonts directory.
    var fileName: String = ""
    var dateAdded: Date = Date()

    init(name: String, fileName: String) {
        self.name = name
        self.fileName = fileName
        dateAdded = Date()
    }

    var fileURL: URL {
        Storage.fontsDirectory.appendingPathComponent(fileName)
    }

    /// Stable identifier used to persist the reader's font selection.
    var selectionID: String {
        "custom:\(fileName)"
    }
}

/// A user-named Collection (shelf) grouping works in the Library. Many-to-many with
/// `SavedWork` (a work can live in several collections). Named `WorkCollection` to
/// avoid shadowing Swift's `Collection` protocol.
@Model final class WorkCollection {
    var id: UUID = UUID()
    var name: String = ""
    /// The collection's own colour, 0…1 — artboard 1bk: "colour is the
    /// collection's identity everywhere else in the app, so it is picked here
    /// rather than assigned".
    ///
    /// Optional, and `nil` for every collection that predates this, so
    /// `displayHue` keeps the name hash and nothing changes appearance until
    /// someone chooses. Same shape and the same reason as `ReadingQueue.hue`,
    /// including the defect it fixes: renaming a collection silently repainted it.
    var hue: Double?
    /// The exact colour picked with the swatch row's "+", as `#RRGGBB`; `nil` for
    /// a preset swatch or a name-derived colour. `hue` is kept as this colour's
    /// hue alongside it, so an older build, Android and anything that only reads
    /// the hue still draw a near match. Same as `ReadingQueue.colorHex`.
    var colorHex: String?
    /// 1bk's Behaviour group. "Keep downloads exempts these works from the cache
    /// sweep" — the same choice `ReadingQueue.keepsWorksOffline` offers, and
    /// optional for the same reason: `nil` is "never asked", which must stay
    /// tellable from "asked and said no".
    var keepsWorksOffline: Bool?
    /// 1bk: "Show on Home adds a shelf above Recently Updated." Defaulted false
    /// so no existing collection starts claiming space on Home.
    var showsOnHome: Bool = false
    /// 1bk's "Reorder works": the reader's own order, as comma-joined work UUIDs.
    ///
    /// A local collection has no join model to hang a per-work `sortOrder` on —
    /// it is a plain `[SavedWork]` relationship — so the order lives here. Stored
    /// as one string rather than an array for the same reason
    /// `AccountShortcutStore` does: no transformer, and nothing to go wrong in a
    /// lightweight migration.
    ///
    /// Empty means "never reordered", which keeps the newest-first default. A
    /// work missing from the list still appears — sorted after the ordered ones —
    /// so adding a work to a reordered collection can never hide it.
    var workOrderRaw: String = ""

    /// `works` in the reader's order when they have set one, newest-first when
    /// they have not. Anything not in the stored order follows, newest-first,
    /// rather than being dropped.
    func inReadingOrder(_ works: [SavedWork]) -> [SavedWork] {
        let order = workOrderRaw
            .split(separator: ",")
            .enumerated()
            .reduce(into: [String: Int]()) { $0[String($1.element)] = $1.offset }
        guard !order.isEmpty else {
            return works.sorted { $0.dateAdded > $1.dateAdded }
        }
        return works.sorted { lhs, rhs in
            switch (order[lhs.id.uuidString], order[rhs.id.uuidString]) {
            case let (left?, right?): return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.dateAdded > rhs.dateAdded
            }
        }
    }

    func setReadingOrder(_ works: [SavedWork]) {
        workOrderRaw = works.map(\.id.uuidString).joined(separator: ",")
    }
    var dateAdded: Date = Date()
    var createdAt: Date = Date()
    var lastModifiedAt: Date = Date()
    /// See `markMembershipChanged`. Optional so a collection that predates the
    /// field is tellable from one whose memberships this device has chosen.
    var lastMembershipChangedAt: Date?
    var deletedAt: Date?
    var isPendingDeletion: Bool = false
    /// See `SavedWork.permanentDeletionScheduledAt`.
    var permanentDeletionScheduledAt: Date?
    var syncStatusRaw: String = SyncRecordStatus.localOnly.rawValue
    var lastSyncAttemptAt: Date?
    var lastSyncError: String = ""

    /// Android collection description, stored only so Android↔iOS backup restore
    /// does not drop it. **Not a half-finished feature** — iOS has no collection-
    /// description UI and this property is not rendered anywhere. Named
    /// `collectionDescription` (not `description`) to avoid colliding with
    /// `NSObject.description` / Core Data reserved names. Wire name in
    /// `KudosBackupCollection` is still `description`, matching Android.
    var collectionDescription: String?
    /// Android collection sort order — same passthrough-only rationale as
    /// `collectionDescription`. Wire name `sortOrder`. Defaults to nil so
    /// existing stores open via lightweight migration without a plan.
    var sortOrder: Int?

    /// The works in this collection (inverse of `SavedWork.collections`).
    var works: [SavedWork] = []

    init(name: String) {
        self.name = name
        dateAdded = Date()
        createdAt = dateAdded
        lastModifiedAt = dateAdded
    }

    var syncStatus: SyncRecordStatus {
        get { SyncRecordStatus(rawValue: syncStatusRaw) ?? .localOnly }
        set { syncStatusRaw = newValue.rawValue }
    }

    /// The hue every collection surface paints with: the chosen one, else the name
    /// hash this app used before `hue` existed, so an untouched collection keeps
    /// exactly the colour it had.
    var displayHue: Double {
        hue ?? CoverArt.hue(for: name)
    }

    func markModified(_ date: Date = Date()) {
        lastModifiedAt = date
        if syncStatus == .synced { syncStatus = .pending }
    }

    /// When THIS device's reader last added or removed a work here.
    ///
    /// Collection membership has no join model, so it has no timestamp of its
    /// own — and without one there is no telling a membership the reader
    /// re-added from one they never touched, which is the whole difference
    /// between dropping a stale membership and deleting a wanted one.
    ///
    /// Deliberately NOT stamped by a restore: this records local intent, and a
    /// restore that stamped it would make every membership look freshly chosen
    /// and defeat the sweep it exists to inform.
    func markMembershipChanged(_ date: Date = Date()) {
        lastMembershipChangedAt = date
        markModified(date)
    }
}

/// A native reading queue. The built-in Saved for Later queue is identified by
/// `kind == .savedForLater`; names are display labels, not stable identities.
@Model final class ReadingQueue {
    var id: UUID = UUID()
    var name: String = ""
    var kindRaw: String = ReadingQueueKind.custom.rawValue
    var sortOrder: Int = 0
    var dateCreated: Date = Date()
    var dateUpdated: Date = Date()
    var lastMembershipChangedAt: Date = Date()
    var deletedAt: Date?
    var isPendingDeletion: Bool = false
    /// See `SavedWork.permanentDeletionScheduledAt`.
    var permanentDeletionScheduledAt: Date?
    var syncStatusRaw: String = SyncRecordStatus.localOnly.rawValue
    var lastSyncAttemptAt: Date?
    var lastSyncError: String = ""
    /// The queue's own colour, 0…1 — artboards 1h and 1j, which both say the hue
    /// is the queue's and stored, "not hashed from the name".
    ///
    /// Optional, and `nil` is the normal state for every queue that existed before
    /// this: `displayHue` falls back to the name hash, so nothing changes
    /// appearance until someone actually picks a colour. That fallback is also
    /// what makes this a lightweight schema addition rather than a migration.
    ///
    /// Deriving the colour from the name had a real cost, which is why the spec
    /// calls it out: renaming a queue silently repainted it.
    var hue: Double?

    /// The exact colour picked with the swatch row's "+", as `#RRGGBB` — owner
    /// call 2026-10-01: a custom colour is stored as picked, not reduced to a
    /// hue. `nil` for a preset swatch or a name-derived colour. `hue` is kept as
    /// this colour's hue alongside it, so an older build, Android and anything
    /// that reads only the hue still draw a near match. Additive optional, so a
    /// lightweight schema addition like `hue`.
    var colorHex: String?

    /// 1i: "Pinned queues sit above the rest", and its overflow menu offers bulk
    /// pin. Defaults false so every existing queue keeps the order it had.
    var isPinned: Bool = false

    /// 1h's Queue Details lists "offline with its consequence spelled out"
    /// beside colour, order and last read.
    ///
    /// T-276 (`KeepOffline`): `true`, or `nil` — never asked, which keeps what
    /// queues always did — holds the queue's works' EPUBs and fetches missing
    /// ones on toggle and add; `false` makes the queue a plain list that holds
    /// nothing. Optional rather than a defaulted Bool so "not chosen" stays
    /// tellable from "chosen no".
    var keepsWorksOffline: Bool?

    /// 1h's description note. Optional so a queue that predates it, or an
    /// archive that does not carry it, reads as "no description"; an emptied
    /// note is stored as "" so clearing it travels through sync.
    var notes: String?

    /// T-533: one JSON document (`SmartQueueDocument`) for a `.smart` queue.
    /// Optional and additive, like `notes`. Absent on every older queue.
    /// Not a composite attribute — see `docs/DATA_AND_PERSISTENCE_INVARIANTS.md`.
    var smartRulesJSON: String?

    @Relationship(deleteRule: .cascade, inverse: \ReadingQueueMembership.queue)
    var memberships: [ReadingQueueMembership] = []
    @Relationship(deleteRule: .cascade, inverse: \QueueSavedSearchLink.queue)
    var searchLinks: [QueueSavedSearchLink] = []
    var searchSourcesModifiedAt: Date?
    /// Records intentional edits to non-search sources (author, series, tag),
    /// including clearing the list, so folder sync and restore can distinguish
    /// an intentional empty list from an older archive that omitted the key.
    var sourcesModifiedAt: Date?
    /// The reader's own tags on this queue — 1h draws them under the header with
    /// a dashed "+ Tag", and 1i filters the organizer by them. Shares `Tag` with
    /// `SavedWork.tags` so the vocabulary is one list, not two.
    @Relationship(inverse: \Tag.queues) var tags: [Tag] = []

    init(
        id: UUID = UUID(),
        name: String,
        kind: ReadingQueueKind = .custom,
        sortOrder: Int = 0,
        dateCreated: Date = Date(),
        dateUpdated: Date = Date()
    ) {
        self.id = id
        self.name = name
        kindRaw = kind.rawValue
        self.sortOrder = sortOrder
        self.dateCreated = dateCreated
        self.dateUpdated = dateUpdated
        lastMembershipChangedAt = dateUpdated
    }

    var kind: ReadingQueueKind {
        get { ReadingQueueKind(rawValue: kindRaw) ?? .custom }
        set { kindRaw = newValue.rawValue }
    }

    /// Custom and smart queues. Saved for Later is the only system queue.
    /// An unknown `kindRaw` still reads as `.custom`, so it stays in this set
    /// and is shown as an ordinary empty queue.
    var isUserQueue: Bool { kind != .savedForLater }

    var syncStatus: SyncRecordStatus {
        get { SyncRecordStatus(rawValue: syncStatusRaw) ?? .localOnly }
        set { syncStatusRaw = newValue.rawValue }
    }

    var displayName: String {
        kind == .savedForLater ? "Want to Read" : name
    }

    /// The hue every queue surface should paint with: the stored one when the
    /// reader has chosen it, and otherwise the name hash this app used before
    /// `hue` existed, so an untouched queue keeps exactly the colour it had.
    var displayHue: Double {
        hue ?? CoverArt.hue(for: name)
    }

    func markModified(_ date: Date = Date()) {
        dateUpdated = date
        if syncStatus == .synced { syncStatus = .pending }
    }

    func markMembershipChanged(_ date: Date = Date()) {
        lastMembershipChangedAt = date
        markModified(date)
    }
}

/// Stored state of a membership inside a queue (`new` = recently added, not yet
/// sorted into the reader's order; `inLine` = placed in order). `Waiting` and
/// `Finished` are derived from `SavedWork` and never stored.
nonisolated enum ReadingQueueMembershipState: String, CaseIterable, Codable, Sendable {
    case new
    case inLine
}

/// How a work entered a reading queue (`T-528` / `T-536` Insights D8).
nonisolated enum ReadingQueueMembershipOriginKind: String, CaseIterable, Codable, Sendable {
    case search
    case link
    case source
    case manual
}

/// Non-persistent value describing why a work was added to a queue; backed on
/// `ReadingQueueMembership` by plain optional/defaulted primitive fields (never a
/// composite SwiftData attribute).
nonisolated struct ReadingQueueMembershipOrigin: Equatable, Hashable, Codable, Sendable {
    var kind: ReadingQueueMembershipOriginKind
    var searchID: UUID?
    var label: String?
    /// Context a screen knows that the four kinds cannot say (Insights D8/D9). Never stored on
    /// the membership: it only travels with the save so the work's own arrival is recorded.
    /// `importSourceHint` names the entry point (a fandom page is `.fandom`, not `.search`);
    /// `fandomWorks` is the work total that page had already loaded for the fandom in `label`.
    var importSourceHint: WorkImportSource?
    var fandomWorks: Int?

    init(
        kind: ReadingQueueMembershipOriginKind,
        searchID: UUID? = nil,
        label: String? = nil,
        importSourceHint: WorkImportSource? = nil,
        fandomWorks: Int? = nil
    ) {
        self.importSourceHint = importSourceHint
        self.fandomWorks = fandomWorks
        self.kind = kind
        self.searchID = searchID
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    /// Display line for queue rows (`"From <label>"`) when a label was recorded.
    var displayLine: String? {
        guard let label, !label.isEmpty else { return nil }
        return "From \(label)"
    }

    /// Reconstructs an origin from persisted/transport raw fields (`ReadingQueueMembership`
    /// and `KudosBackupReadingQueueMembership` share this normalization).
    static func normalized(kindRaw: String?, searchID: UUID?, label: String?) -> ReadingQueueMembershipOrigin? {
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLabel = (trimmed?.isEmpty == false) ? trimmed : nil
        if let kind = kindRaw.flatMap(ReadingQueueMembershipOriginKind.init(rawValue:)) {
            return ReadingQueueMembershipOrigin(kind: kind, searchID: searchID, label: cleanLabel)
        }
        if searchID != nil || cleanLabel != nil {
            return ReadingQueueMembershipOrigin(
                kind: searchID != nil ? .search : .manual,
                searchID: searchID,
                label: cleanLabel
            )
        }
        return nil
    }
}

/// Join record between a work and a reading queue. Duplicate queue/work pairs are
/// prevented in `ReadingQueueService` rather than with a fragile unique attribute.
@Model final class ReadingQueueMembership {
    var id: UUID = UUID()
    var queuedAt: Date = Date()
    var lastModifiedAt: Date = Date()
    var deletedAt: Date?
    var isPendingDeletion: Bool = false
    var sortOrderInQueue: Int = 0
    var note: String = ""
    /// `"new"` or `"inLine"`; default `"inLine"` so existing queues keep their order.
    var stateRaw: String = ReadingQueueMembershipState.inLine.rawValue
    /// Mirrors `SavedWork.statusWasRecorded` (`KudosBackup.swift`): distinguishes an
    /// explicit `.new` -> `.inLine` sort from an older/Android manifest stripping keys.
    var stateWasRecorded: Bool = false
    /// Origin fields kept per membership (not on `SavedWork`) for queue rows and Insights.
    var originKindRaw: String?
    var originSearchID: UUID?
    var originLabel: String?
    var syncStatusRaw: String = SyncRecordStatus.localOnly.rawValue
    var lastSyncAttemptAt: Date?
    var lastSyncError: String = ""

    var queue: ReadingQueue?
    var work: SavedWork?

    init(
        id: UUID = UUID(),
        queue: ReadingQueue?,
        work: SavedWork?,
        queuedAt: Date = Date(),
        sortOrderInQueue: Int = 0,
        note: String = "",
        state: ReadingQueueMembershipState = .inLine,
        stateWasRecorded: Bool = false,
        origin: ReadingQueueMembershipOrigin? = nil
    ) {
        self.id = id
        self.queue = queue
        self.work = work
        self.queuedAt = queuedAt
        lastModifiedAt = queuedAt
        self.sortOrderInQueue = sortOrderInQueue
        self.note = note
        stateRaw = state.rawValue
        self.stateWasRecorded = stateWasRecorded || state != .inLine
        originKindRaw = origin?.kind.rawValue
        originSearchID = origin?.searchID
        originLabel = origin?.label
    }

    var state: ReadingQueueMembershipState {
        get { ReadingQueueMembershipState(rawValue: stateRaw) ?? .inLine }
        set {
            stateRaw = newValue.rawValue
            stateWasRecorded = true
        }
    }

    var originKind: ReadingQueueMembershipOriginKind? {
        get { originKindRaw.flatMap(ReadingQueueMembershipOriginKind.init(rawValue:)) }
        set { originKindRaw = newValue?.rawValue }
    }

    var origin: ReadingQueueMembershipOrigin? {
        get {
            ReadingQueueMembershipOrigin.normalized(
                kindRaw: originKindRaw,
                searchID: originSearchID,
                label: originLabel
            )
        }
        set {
            originKindRaw = newValue?.kind.rawValue
            originSearchID = newValue?.searchID
            originLabel = newValue?.label
        }
    }

    var originDisplayLine: String? {
        origin?.displayLine
    }

    var syncStatus: SyncRecordStatus {
        get { SyncRecordStatus(rawValue: syncStatusRaw) ?? .localOnly }
        set { syncStatusRaw = newValue.rawValue }
    }

    func markModified(_ date: Date = Date()) {
        lastModifiedAt = date
        if syncStatus == .synced { syncStatus = .pending }
    }
}

/// What a `ReadingAnnotation` is. One model covers all three because they share an
/// identical anchor (a Readium `Locator`) and lifecycle — only the presence of a
/// highlight range, a colour, and a note body differ.
nonisolated enum ReadingAnnotationKind: String, Codable, CaseIterable {
    /// A place the reader marked to come back to. No selected text required.
    case bookmark
    /// A highlighted passage, optionally with a note attached.
    case highlight
}

/// The highlight tint. Stored as a string rather than a raw colour so the palette
/// can be re-themed (and so Sepia can warm them) without migrating stored data.
nonisolated enum ReadingAnnotationColor: String, Codable, CaseIterable {
    case yellow, green, blue, pink, purple, underline

    var title: String {
        switch self {
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .pink: "Pink"
        case .purple: "Purple"
        case .underline: "Underline"
        }
    }
}

/// One in-book bookmark, highlight, or note, anchored by a Readium `Locator`.
///
/// The anchor is `Locator.persistenceString` — exactly how reading progress is
/// stored (`SavedWork.readiumLocator`), so there is one locator-encoding path in
/// the app and no second format to keep in step. `selectedText` is a snapshot of
/// what the passage said when it was highlighted: EPUBs can be re-downloaded and
/// AO3 authors edit posted chapters, so a locator can drift or dangle — the
/// snapshot keeps the annotation meaningful (and listable) even then.
///
/// Additive, default-valued fields only, per the migration rules in
/// `docs/DATA_AND_PERSISTENCE_INVARIANTS.md`. Note the deliberate absence of any
/// property named `isDeleted` (CoreData collision).
@Model final class ReadingAnnotation {
    var id: UUID = UUID()
    var kindRaw: String = ReadingAnnotationKind.bookmark.rawValue
    var colorRaw: String = ReadingAnnotationColor.yellow.rawValue
    /// Readium `Locator` JSON — the anchor. Same encoding as `readiumLocator`.
    var locatorString: String = ""
    /// The passage as it read when annotated; empty for a plain bookmark.
    var selectedText: String = ""
    /// The reader's own note. Empty means "no note" — a highlight without one.
    var note: String = ""
    /// `totalProgression` at creation (0...1), so lists can sort in book order
    /// without re-decoding every locator.
    var progression: Double = 0
    /// Spine index at creation, for grouping a list by chapter cheaply.
    var spineIndex: Int = 0
    /// Chapter title at creation, so the list reads well even if the section
    /// list isn't loaded (the annotations sheet can open before the book does).
    var chapterTitle: String = ""
    var createdAt: Date = Date()
    var lastModifiedAt: Date = Date()
    var deletedAt: Date?
    var isPendingDeletion: Bool = false
    var syncStatusRaw: String = SyncRecordStatus.localOnly.rawValue

    var work: SavedWork?

    init(
        id: UUID = UUID(),
        work: SavedWork,
        kind: ReadingAnnotationKind,
        locatorString: String,
        selectedText: String = "",
        note: String = "",
        color: ReadingAnnotationColor = .yellow,
        progression: Double = 0,
        spineIndex: Int = 0,
        chapterTitle: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.work = work
        kindRaw = kind.rawValue
        colorRaw = color.rawValue
        self.locatorString = locatorString
        self.selectedText = selectedText
        self.note = note
        self.progression = progression
        self.spineIndex = spineIndex
        self.chapterTitle = chapterTitle
        self.createdAt = createdAt
        lastModifiedAt = createdAt
    }

    var kind: ReadingAnnotationKind {
        get { ReadingAnnotationKind(rawValue: kindRaw) ?? .bookmark }
        set { kindRaw = newValue.rawValue }
    }

    var color: ReadingAnnotationColor {
        get { ReadingAnnotationColor(rawValue: colorRaw) ?? .yellow }
        // A well colour lives in `colorRaw` as `#RRGGBB` and is not a case of
        // this enum. Assigning here replaces it with the preset's name.
        set { colorRaw = newValue.rawValue }
    }

    var syncStatus: SyncRecordStatus {
        get { SyncRecordStatus(rawValue: syncStatusRaw) ?? .localOnly }
        set { syncStatusRaw = newValue.rawValue }
    }

    /// True when this carries a reader-written note — the Notes list's filter.
    /// A highlight with no note belongs only under Highlights.
    var hasNote: Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func markModified(_ date: Date = Date()) {
        lastModifiedAt = date
        if syncStatus == .synced { syncStatus = .pending }
    }
}

extension SavedWork {
    /// `locations.totalProgression` from a Readium locator JSON string.
    static func totalProgression(in locator: String) -> Double? {
        guard !locator.isEmpty,
              let data = locator.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let locations = object["locations"] as? [String: Any],
              let total = locations["totalProgression"] as? Double
        else { return nil }
        return total
    }

    /// Parses AO3's "5/10" chapter stat into the posted-chapter count (the "5" side).
    /// Shared by `postedChapterCount` and the queue's metadata baseline.
    static func postedChapterCount(from chapters: String) -> Int {
        Int(chapters.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
    }

    /// Cleans an EPUB subject list into display-ready Work Tags: trims whitespace,
    /// drops blanks and the rating (shown separately), and removes duplicates while
    /// preserving order. Shared by import and the lazy backfill.
    static func normalizedWorkTags(_ subjects: [String], excludingRating rating: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in subjects {
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty, tag != rating, seen.insert(tag).inserted else { continue }
            result.append(tag)
        }
        return result
    }
}
