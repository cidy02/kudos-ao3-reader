import Foundation
import OSLog
import SwiftData

@MainActor
// Queue lifecycle rules are centralized here; avoid behavior refactors for lint.
// swiftlint:disable:next type_body_length
enum ReadingQueueService {
    static let savedForLaterName = "Saved for Later"
    nonisolated static let preservationRequestPauseNanos: UInt64 = 2_000_000_000

    struct SeriesPreservationResult: Equatable {
        var total = 0
        var preserved = 0
        var alreadyPreserved = 0
        var skipped = 0
        var failed = 0
        var unavailable = 0
        /// Still on AO3 (its page loads) but AO3 served no EPUB. T-684.
        var downloadUnavailable = 0
        var cancelled = 0
        /// Why the run stopped early (AO3 pushed back), counted with `failed`.
        var stopReason: String?

        var completed: Int {
            preserved + alreadyPreserved + skipped + failed + unavailable + downloadUnavailable + cancelled
        }

        /// The count fragments ("N <verb>", "M already preserved", …) shared by
        /// every series-preservation completion message. Empty when there's
        /// nothing to report. `verb` names what a non-zero `preserved` count did
        /// ("preserved" for Work Detail's own-series preservation, "added" for
        /// Add to Queue's to-other-queues flow) — the one piece of copy that
        /// genuinely differs between call sites.
        func summaryParts(verb: String) -> [String] {
            var parts: [String] = []
            if preserved > 0 { parts.append("\(preserved) \(verb)") }
            if alreadyPreserved > 0 { parts.append("\(alreadyPreserved) already preserved") }
            if unavailable > 0 { parts.append("\(unavailable) unavailable") }
            if downloadUnavailable > 0 { parts.append("\(downloadUnavailable) not downloadable from AO3") }
            if failed > 0 { parts.append("\(failed) failed") }
            if skipped > 0 { parts.append("\(skipped) skipped") }
            return parts
        }
    }

    struct SeriesPreservationPrompt: Equatable {
        var preview: AO3SeriesPreview?
        var threshold: Int
        var previewFailed = false

        var knownCount: Int {
            preview?.works.count ?? 0
        }

        var canAutoPreserve: Bool {
            guard let preview else { return false }
            return preview.isComplete && preview.works.count <= threshold
        }

        var canUsePreviewForPreservation: Bool {
            preview?.isComplete == true
        }

        var message: String {
            if previewFailed || preview == nil {
                return "Kudos couldn't check how many works are in this series. Continuing may download many works. "
                    + "Kudos adds them one at a time."
            }
            if canUsePreviewForPreservation {
                return "This series has \(knownCount) work\(knownCount == 1 ? "" : "s"). "
                    + "Download every work in the series?"
            }
            return "This series has at least \(knownCount) work\(knownCount == 1 ? "" : "s") "
                + "and more may be on other pages. Download every work in the series?"
        }

        var autoPreserveLabel: String {
            "Always auto-preserve series under \(threshold) works"
        }
    }

    typealias SeriesWorkPreserver = @MainActor (
        AO3WorkSummary,
        [ReadingQueue],
        ModelContext
    ) async throws -> SavedWork

    static func seriesPrompt(
        for preview: AO3SeriesPreview?,
        threshold: Int,
        previewFailed: Bool = false
    ) -> SeriesPreservationPrompt {
        SeriesPreservationPrompt(
            preview: preview,
            threshold: threshold,
            previewFailed: previewFailed
        )
    }

    @discardableResult
    static func ensureSavedForLaterQueue(in context: ModelContext) -> ReadingQueue {
        let descriptor = FetchDescriptor<ReadingQueue>(
            sortBy: [
                SortDescriptor(\.sortOrder),
                SortDescriptor(\.dateCreated)
            ]
        )
        let queues = (try? context.fetch(descriptor)) ?? []
        let savedQueues = queues.filter { $0.kind == .savedForLater }
        if let primary = savedQueues.first {
            if primary.isPendingDeletion {
                PreservedWorkService.restore(primary, in: context, save: false)
            }
            primary.name = savedForLaterName
            primary.kind = .savedForLater
            primary.sortOrder = min(primary.sortOrder, -1000)
            primary.lastMembershipChangedAt = max(
                primary.lastMembershipChangedAt,
                primary.memberships.map(\.lastModifiedAt).max() ?? primary.dateCreated
            )

            mergeSavedForLaterDuplicates(savedQueues.dropFirst(), into: primary, in: context)
            context.saveBestEffort(reason: "Saving merged Saved for Later queue failed")
            return primary
        }

        let queue = ReadingQueue(
            name: savedForLaterName,
            kind: .savedForLater,
            sortOrder: -1000
        )
        context.insert(queue)
        context.saveBestEffort(reason: "Saving Saved for Later queue failed")
        return queue
    }

    /// The queue's works in display order (explicit sort order, then most
    /// recently queued), excluding soft-deleted works. The single ordering
    /// projection shared by the queue screen and Work Details' queue rows.
    /// Ordered active memberships for a queue (`T-528`), keeping tie-breaks
    /// identical to `orderedWorks(in:)`.
    static func orderedMemberships(in queue: ReadingQueue) -> [ReadingQueueMembership] {
        queue.memberships
            .filter { membership in
                !membership.isPendingDeletion
                    && !(membership.work?.isPendingDeletion ?? true)
            }
            .sorted {
                if $0.sortOrderInQueue != $1.sortOrderInQueue {
                    return $0.sortOrderInQueue < $1.sortOrderInQueue
                }
                return $0.queuedAt > $1.queuedAt
            }
    }

    /// `include` (smart queues only) runs before the rules' limit; pass the Hide
    /// Mature check wherever the result is counted or acted on.
    static func orderedWorks(in queue: ReadingQueue, where include: ((SavedWork) -> Bool)? = nil) -> [SavedWork] {
        if queue.kind == .smart {
            return smartWorks(in: queue, where: include)
        }
        return orderedMemberships(in: queue).compactMap(\.work)
    }

    /// `include` (smart queues only) runs before the rules' limit, so works the
    /// reader cannot see do not use up the limit; pass the Hide Mature check.
    static func orderedWorks(
        in queue: ReadingQueue,
        snapshot: SmartLibrarySnapshot,
        where include: ((SavedWork) -> Bool)? = nil
    ) -> [SavedWork] {
        if queue.kind == .smart {
            return snapshot.matching(queue, where: include)
        }
        return orderedMemberships(in: queue).compactMap(\.work)
    }

    /// Library works that match the queue's rules, in the document's order.
    /// A missing context, a nil document, or JSON this build cannot read
    /// matches nothing and does not rewrite `smartRulesJSON`.
    static func smartWorks(in queue: ReadingQueue, where include: ((SavedWork) -> Bool)? = nil) -> [SavedWork] {
        guard queue.kind == .smart, let context = queue.modelContext else { return [] }
        return SmartLibrarySnapshot(in: context).matching(queue, where: include)
    }

    /// `hue` is 1j's colour swatch: `nil` leaves the queue taking its colour from
    /// its name, which is what every queue did before the swatches existed.
    /// 1j's create step, including its seed: "an empty queue is the one thing you
    /// never actually want".
    ///
    /// Seeding COPIES rather than moves — a work stays in Saved for Later as well
    /// as joining the new queue. Moving would make creating a queue quietly empty
    /// another one, which is not what "start from" says.
    ///
    /// `id` lets New Queue hand over the draft id its preview cover already used;
    /// `nil` mints a fresh `UUID`.
    ///
    /// `keepsWorksOffline` is written as a real choice because the sheet asked:
    /// `nil` on the model means "never asked", and this reader was.
    static func createQueue(
        id: UUID? = nil,
        named rawName: String,
        hue: Double? = nil,
        colorHex: String? = nil,
        keepsWorksOffline: Bool? = nil,
        seededFrom seed: NewQueueSeed = .empty,
        tagNames: [String] = [],
        seedWorkIDs: [UUID] = [],
        smartRulesJSON: String? = nil,
        in context: ModelContext
    ) -> ReadingQueue {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Hold the commit until the queue and every seeded membership are in,
        // so a failed Create cannot leave a prefix that a retry would duplicate.
        let previousAutosave = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = previousAutosave }

        let isSmart = smartRulesJSON != nil
        let queue = ReadingQueue(
            id: id ?? UUID(),
            name: trimmed.isEmpty ? "Reading Queue" : trimmed,
            kind: isSmart ? .smart : .custom,
            sortOrder: nextQueueSortOrder(in: context)
        )
        queue.hue = hue
        queue.colorHex = colorHex
        // A smart queue is a list of matches. `nil` would mean "never asked",
        // and a never-asked queue keeps its works (`KeepOffline.queueKeeps`).
        queue.keepsWorksOffline = isSmart ? false : keepsWorksOffline
        queue.smartRulesJSON = smartRulesJSON
        context.insert(queue)
        // 1j's tags, through the same lookup-before-create `QueueTagSheet` uses.
        // Its fetch sees pending inserts, so a tag made for an earlier name is
        // found by a later one.
        for name in tagNames {
            queue.addTag(named: name, in: context)
        }
        // Smart queues have no members to seed. The rules decide the list.
        if !isSmart, seed == .savedForLater {
            seedFromSavedForLater(into: queue, in: context)
        }
        // Works picked in the sheet, after a Saved for Later copy. `append`
        // skips anyone already in the queue, and a queue-only record is not a
        // library work the picker is allowed to add.
        if !isSmart, !seedWorkIDs.isEmpty {
            let library = (try? context.fetch(FetchDescriptor<SavedWork>())) ?? []
            let byID = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let picked = seedWorkIDs.compactMap { byID[$0] }.filter {
                !$0.isPendingDeletion && !$0.isQueueOnlyWork
            }
            append(
                picked,
                to: queue,
                state: .new,
                origin: ReadingQueueMembershipOrigin(kind: .manual),
                in: context
            )
        }
        guard previousAutosave else { return queue }
        context.autosaveEnabled = previousAutosave
        // One save. On failure the inserts stay pending so the sheet's
        // `saveBestEffort` + `rollback` can drop the whole prefix; an
        // in-method rollback would make that second save a success on an
        // empty context and the sheet would close as if Create worked.
        context.saveBestEffort(reason: "Saving reading queue failed")
        return queue
    }

    /// "Edit Queue": the New queue sheet's fields written onto an existing
    /// queue. A blank name keeps the old one; tags not in `options.tagNames`
    /// come off the queue only (they stay on their works). Offline is written
    /// only when it changes, so a never-asked queue stays never-asked. Returns
    /// true when Keep works offline was turned on, so the caller can fetch the
    /// works still missing their EPUB (`preserveMissingWorks`).
    @discardableResult
    static func updateQueue(
        _ queue: ReadingQueue,
        name rawName: String,
        hue: Double?,
        options: NewQueueOptions,
        in context: ModelContext
    ) -> Bool {
        var changed = false
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != queue.name {
            queue.name = trimmed
            changed = true
        }
        if queue.hue != hue || queue.colorHex != options.colorHex {
            queue.hue = hue
            queue.colorHex = options.colorHex
            changed = true
        }
        let wasKept = KeepOffline.queueKeeps(queue.keepsWorksOffline)
        if queue.kind == .smart {
            // Keep-offline does not apply. A stored `nil` would start keeping.
            if queue.keepsWorksOffline != false {
                queue.keepsWorksOffline = false
                changed = true
            }
            if let json = options.smartRulesJSON, json != queue.smartRulesJSON {
                queue.smartRulesJSON = json
                changed = true
            }
        } else if options.keepsWorksOffline != wasKept {
            queue.keepsWorksOffline = options.keepsWorksOffline
            changed = true
        }
        // `addTag` / `removeTag` stamp the queue themselves.
        for tag in queue.tags where !options.tagNames.contains(tag.name) {
            queue.removeTag(tag)
        }
        for name in options.tagNames {
            queue.addTag(named: name, in: context)
        }
        if queue.kind != .smart, syncSearchLinks(for: queue, searchIDs: options.searchIDs, in: context) {
            changed = true
        }
        if queue.kind != .smart, options.syncsNonSearchSources,
           syncNonSearchSources(for: queue, drafts: options.sources, in: context) {
            changed = true
        }
        if changed { queue.markModified() }
        context.saveBestEffort(reason: "Saving queue changes failed")
        if queue.kind == .smart { return false }
        return options.keepsWorksOffline && !wasKept
    }

    private static func syncSearchLinks(
        for queue: ReadingQueue,
        searchIDs: [UUID],
        in context: ModelContext
    ) -> Bool {
        var sourcesChanged = false
        for link in queue.searchLinks
        where link.isSavedSearchSource && (link.search.map({ !searchIDs.contains($0.id) }) ?? true) {
            context.delete(link)
            sourcesChanged = true
        }
        let linkedIDs = Set(
            queue.searchLinks.filter(\.isSavedSearchSource).compactMap { $0.search?.id }
        )
        if let searches = try? context.fetch(FetchDescriptor<SavedSearch>()) {
            for search in searches where searchIDs.contains(search.id) && !linkedIDs.contains(search.id) {
                if search.lastOpenedAt == nil {
                    search.lastOpenedAt = Date()
                    FolderSyncService.markDirty()
                }
                context.insert(QueueSavedSearchLink(queue: queue, search: search))
                sourcesChanged = true
            }
        }
        if sourcesChanged {
            queue.searchSourcesModifiedAt = Date()
            FolderSyncService.markDirty()
        }
        return sourcesChanged
    }

    /// Reconciles known non-search sources (author, series, tag) against `drafts`.
    /// Unknown source kinds from newer builds are left untouched so round-trips never drop them.
    @discardableResult
    static func syncNonSearchSources(
        for queue: ReadingQueue,
        drafts: [QueueSourceDraft],
        in context: ModelContext
    ) -> Bool {
        guard queue.kind != .smart else { return false }
        var seenKeys = Set<String>()
        let uniqueDrafts = drafts.filter { draft in
            draft.kind != .savedSearch && seenKeys.insert(draft.dedupKey).inserted
        }
        let incomingByKey = Dictionary(
            uniqueDrafts.map { ($0.dedupKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var changed = false
        let existingKnown = queue.searchLinks.filter { !$0.isSavedSearchSource && $0.isKnownSource }
        var existingByKey: [String: QueueSavedSearchLink] = [:]
        for link in existingKnown {
            // A row the sheet could not show (no draft) is not the reader's to have removed here.
            guard link.sourceDraft != nil else { continue }
            let key = link.dedupKey
            if incomingByKey[key] == nil || existingByKey[key] != nil {
                // A removal travels as a tombstone so another device's copy goes too.
                if incomingByKey[key] == nil { SyncTombstones.recordDeletion(of: link, in: queue, context: context) }
                queue.searchLinks.removeAll { $0.id == link.id }
                context.delete(link)
                changed = true
            } else {
                existingByKey[key] = link
            }
        }
        let now = Date()
        for draft in uniqueDrafts {
            if let existing = existingByKey[draft.dedupKey] {
                if existing.displayName != draft.displayName
                    || existing.subtitle != draft.subtitle
                    || existing.tagCategoryRaw != draft.tagCategoryRaw
                    || existing.urlString != draft.urlString {
                    existing.apply(draft)
                    changed = true
                }
            } else {
                let created = QueueSavedSearchLink(
                    id: draft.id,
                    queue: queue,
                    kindRaw: draft.kind.rawValue,
                    targetKey: draft.targetKey,
                    displayName: draft.displayName,
                    subtitle: draft.subtitle,
                    authorUsername: draft.authorUsername,
                    authorPseud: draft.authorPseud,
                    ao3SeriesID: draft.ao3SeriesID,
                    tagName: draft.tagName,
                    tagCategoryRaw: draft.tagCategoryRaw,
                    urlString: draft.urlString,
                    lastOpenedAt: now,
                    dateAdded: now
                )
                context.insert(created)
                changed = true
            }
        }
        if changed {
            queue.sourcesModifiedAt = now
            FolderSyncService.markDirty()
        }
        return changed
    }

    @discardableResult
    static func addSavedSearchSource(
        _ search: SavedSearch,
        to queue: ReadingQueue,
        in context: ModelContext
    ) -> Bool {
        guard queue.kind != .smart else { return false }
        guard !queue.savedSearchLinks.contains(where: { $0.search?.id == search.id }) else { return false }
        let now = Date()
        if search.lastOpenedAt == nil {
            search.lastOpenedAt = now
        }
        context.insert(QueueSavedSearchLink(queue: queue, search: search))
        queue.searchSourcesModifiedAt = now
        queue.markModified(now)
        FolderSyncService.markDirty()
        return context.saveBestEffort(reason: "Adding saved search source failed")
    }

    @discardableResult
    static func addSource(
        _ draft: QueueSourceDraft,
        to queue: ReadingQueue,
        in context: ModelContext
    ) -> Bool {
        guard queue.kind != .smart, draft.kind != .savedSearch else { return false }
        guard !queue.nonSearchSources.contains(where: { $0.dedupKey == draft.dedupKey }) else { return false }
        let now = Date()
        let link = QueueSavedSearchLink(
            id: draft.id,
            queue: queue,
            kindRaw: draft.kind.rawValue,
            targetKey: draft.targetKey,
            displayName: draft.displayName,
            subtitle: draft.subtitle,
            authorUsername: draft.authorUsername,
            authorPseud: draft.authorPseud,
            ao3SeriesID: draft.ao3SeriesID,
            tagName: draft.tagName,
            tagCategoryRaw: draft.tagCategoryRaw,
            urlString: draft.urlString,
            lastOpenedAt: now,
            dateAdded: now
        )
        context.insert(link)
        queue.sourcesModifiedAt = now
        queue.markModified(now)
        FolderSyncService.markDirty()
        return context.saveBestEffort(reason: "Adding queue source failed")
    }

    static func removeSource(
        _ link: QueueSavedSearchLink,
        from queue: ReadingQueue,
        in context: ModelContext
    ) {
        guard queue.kind != .smart else { return }
        let wasSavedSearch = link.isSavedSearchSource
        let now = Date()
        queue.searchLinks.removeAll { $0.id == link.id }
        if wasSavedSearch {
            queue.searchSourcesModifiedAt = now
        } else {
            if link.isKnownSource { SyncTombstones.recordDeletion(of: link, in: queue, context: context) }
            queue.sourcesModifiedAt = now
        }
        context.delete(link)
        queue.markModified(now)
        FolderSyncService.markDirty()
        context.saveBestEffort(reason: "Removing queue source failed")
    }

    /// Stamps `lastOpenedAt` and resets the new-works count after the reader opens
    /// a queue source's listing (page 1 loaded or cached page displayed).
    static func recordSourceOpen(
        _ link: QueueSavedSearchLink,
        at date: Date = Date(),
        in context: ModelContext
    ) {
        if link.isSavedSearchSource {
            guard let search = link.search else { return }
            search.lastOpenedAt = date
            for queueLink in search.queueLinks {
                queueLink.newResultCount = 0
            }
        } else {
            link.lastOpenedAt = date
            link.newResultCount = 0
        }
        FolderSyncService.markDirty()
        context.saveBestEffort(reason: "Saving queue source visit failed")
    }

    /// Works whose preservation is running in this launch. A `.preserving` status
    /// left by a run the app was killed in is not busy (it would lock Work Detail's
    /// Want to Read toggle for good).
    private(set) static var preservingNow: Set<UUID> = []
    /// Works waiting their turn in a run over many works, so Work Details doesn't call
    /// them stopped. Counted, since two runs can hold the same work.
    private static var waitingInRun: [UUID: Int] = [:]

    static func isWaitingInRun(_ work: SavedWork) -> Bool { waitingInRun[work.id] != nil }

    private static func noteWaiting(_ ids: [UUID]) {
        for id in ids { waitingInRun[id, default: 0] += 1 }
    }

    private static func noteDoneWaiting(_ id: UUID) {
        guard let count = waitingInRun[id] else { return }
        waitingInRun[id] = count > 1 ? count - 1 : nil
    }

    static func isPreservingNow(_ work: SavedWork) -> Bool {
        work.epubPreservationStatus == .preserving && preservingNow.contains(work.id)
    }

    /// One run per queue: turning Keep offline on again replaces the run already
    /// going, so two never fetch side by side.
    private static var missingWorksRuns: [UUID: Task<Void, Never>] = [:]

    /// Keep works offline turned on: fetches the works still missing their
    /// EPUB, one at a time through the paced client. Only that tap starts it:
    /// nothing polls.
    static func preserveMissingWorks(in queue: ReadingQueue, context: ModelContext) {
        guard queue.kind != .smart else { return }
        let missing = orderedWorks(in: queue).filter { !$0.hasLocalCopy && !$0.isPendingDeletion }
        guard !missing.isEmpty else { return }
        let queueID = queue.id
        missingWorksRuns[queueID]?.cancel()
        missingWorksRuns[queueID] = Task {
            // A gap between works, and a stop when AO3 pushes back, as every run
            // over many works keeps (DESIGN.md).
            // `preserve` reports most AO3 errors as a failed outcome, so the 429 hold
            // is checked here; it throws a cancel when one work is deleted mid-run,
            // which skips only that work.
            var waiting = missing.map(\.id)
            noteWaiting(waiting)
            defer { waiting.forEach(noteDoneWaiting) }
            // The ids from before the wait: a work can be deleted for good while it waits, and
            // reading a deleted model is a crash.
            for (offset, (work, id)) in zip(missing, missing.map(\.id)).enumerated() {
                defer {
                    if let at = waiting.firstIndex(of: id) { noteDoneWaiting(waiting.remove(at: at)) }
                }
                if offset > 0 {
                    do { try await Task.sleep(nanoseconds: preservationRequestPauseNanos) } catch { return }
                }
                if await AO3Client.shared.rateLimitHoldRemaining != nil { return }
                // Keep offline turned off, or the queue deleted: stop.
                guard !Task.isCancelled, queue.modelContext != nil,
                      KeepOffline.queueKeeps(queue.keepsWorksOffline) else { return }
                // Deleted, or copied in another way, while the run waited: skip it.
                guard work.modelContext != nil, !work.isPendingDeletion, !work.hasLocalCopy else { continue }
                do {
                    // Anonymous, like every run over many works (DESIGN.md).
                    _ = try await preserve(
                        work, in: context, fetchMetadata: WorkAvailability.anonymousFetch, throwsPushback: true
                    )
                } catch is CancellationError {
                    if Task.isCancelled { return }
                } catch {
                    guard WorkDownload.bulkDownloadContinues(after: error) else { return }
                }
            }
        }
    }

    /// How many works `.savedForLater` seeding would actually copy, so 1j's
    /// "Copy all N" can name a number rather than a vague promise.
    ///
    /// Deliberately NOT `ensureSavedForLaterQueue`, which renames the queue,
    /// merges duplicates and can insert one — a sheet previewing a choice must
    /// not write. It unions `orderedWorks` across every `.savedForLater` queue,
    /// which is the set `ensureSavedForLaterQueue` merges into one before
    /// `seedFromSavedForLater` walks it through the same projection. Built on
    /// `orderedWorks` so it agrees with the Saved for Later queue card beside
    /// the sheet, which counts the same way — including dropping a work sitting
    /// in Recently Deleted, whose membership `softDelete` leaves in place.
    static func savedForLaterSeedCount(in context: ModelContext) -> Int {
        let queues = (try? context.fetch(FetchDescriptor<ReadingQueue>())) ?? []
        var seen = Set<UUID>()
        for queue in queues where queue.kind == .savedForLater {
            for work in orderedWorks(in: queue) { seen.insert(work.id) }
        }
        return seen.count
    }

    /// Order is preserved: the new queue reads in the order Saved for Later
    /// *shows*, because it walks the same `orderedWorks` projection the queue
    /// screen draws. It used to sort on `sortOrderInQueue` alone, which left
    /// ties — which `ensureSavedForLaterQueue` creates when it merges a
    /// duplicate queue's memberships in with their old orders — to the
    /// relationship array's unordered fetch, and copied works sitting in
    /// Recently Deleted that the queue screen hides.
    private static func seedFromSavedForLater(into queue: ReadingQueue, in context: ModelContext) {
        let memberships = orderedMemberships(in: ensureSavedForLaterQueue(in: context))
        let additions = memberships.compactMap { membership -> MembershipAddition? in
            guard let work = membership.work else { return nil }
            return MembershipAddition(work: work, state: membership.state, origin: membership.origin)
        }
        appendMemberships(additions, to: queue, in: context)
    }

    @discardableResult
    static func add(
        _ work: SavedWork,
        to queue: ReadingQueue,
        state: ReadingQueueMembershipState = .inLine,
        origin: ReadingQueueMembershipOrigin? = nil,
        in context: ModelContext
    ) -> ReadingQueueMembership {
        add(work, to: queue, state: state, origin: origin, sortOrder: nil, in: context)
    }

    static func add(
        _ work: SavedWork,
        to queue: ReadingQueue,
        state: ReadingQueueMembershipState,
        origin: ReadingQueueMembershipOrigin?,
        sortOrder: Int?,
        in context: ModelContext
    ) -> ReadingQueueMembership {
        if queue.kind == .smart {
            return refusedSmartMembership(work, queue: queue, state: state, origin: origin, in: context)
        }
        backfillKnownChapterCount(for: work)
        if let existing = work.queueMemberships.first(where: { $0.queue?.id == queue.id }) {
            normalize(work)
            return existing
        }

        let membership = ReadingQueueMembership(
            queue: queue,
            work: work,
            sortOrderInQueue: sortOrder ?? nextMembershipSortOrder(in: queue),
            state: state,
            origin: origin
        )
        context.insert(membership)
        queue.memberships.append(membership)
        work.queueMemberships.append(membership)
        let now = Date()
        queue.markMembershipChanged(now)
        membership.markModified(now)
        work.markModified(now)
        work.isQueuedForLater = true
        normalize(work)
        context.saveBestEffort(reason: "Saving queue membership failed")
        return membership
    }

    static func backfillKnownChapterCount(for work: SavedWork) {
        if work.knownChapterCount == 0, work.postedChapterCount > 0 {
            work.knownChapterCount = work.postedChapterCount
        }
    }

    /// A smart queue has no memberships. Returning a detached value with nil
    /// endpoints avoids mutating managed inverses or dirtying `ModelContext`.
    private static func refusedSmartMembership(
        _ work: SavedWork,
        queue: ReadingQueue,
        state: ReadingQueueMembershipState,
        origin: ReadingQueueMembershipOrigin?,
        in _: ModelContext
    ) -> ReadingQueueMembership {
        ReadingQueueMembership(
            queue: nil,
            work: nil,
            sortOrderInQueue: 0,
            state: state,
            origin: origin
        )
    }

    /// Moves one or more `New` memberships into `In line` at the end of the
    /// reader's order (`T-528`), bumping sync timestamps so the change replicates.
    static func sortIntoLine(
        _ memberships: [ReadingQueueMembership],
        in queue: ReadingQueue,
        context: ModelContext
    ) {
        guard queue.kind != .smart else { return }
        let candidates = memberships.filter {
            $0.queue?.id == queue.id && !$0.isPendingDeletion && $0.state != .inLine
        }
        guard !candidates.isEmpty else { return }
        let now = Date()
        var nextOrder = nextMembershipSortOrder(in: queue)
        for membership in candidates {
            membership.state = .inLine
            membership.stateWasRecorded = true
            membership.sortOrderInQueue = nextOrder
            nextOrder += 1
            membership.markModified(now)
        }
        queue.markMembershipChanged(now)
        FolderSyncService.markDirty()
        context.saveBestEffort(reason: "Sorting queue items into line failed")
    }

    static func sortIntoLine(
        _ membership: ReadingQueueMembership,
        in queue: ReadingQueue,
        context: ModelContext
    ) {
        sortIntoLine([membership], in: queue, context: context)
    }

    /// 1h's library picker offers these: real Library works (queue-only
    /// preservation records excluded, as `CollectionWorkPicker.candidates` does)
    /// not already in `queue`.
    static func appendCandidates(from works: [SavedWork], notIn queue: ReadingQueue) -> [SavedWork] {
        guard queue.kind != .smart else { return [] }
        return works.filter { work in
            !work.isQueueOnlyWork
                && !work.queueMemberships.contains { $0.queue?.id == queue.id }
        }
    }

    @discardableResult
    static func addAndPreserve(
        _ work: SavedWork,
        to queue: ReadingQueue,
        state: ReadingQueueMembershipState = .inLine,
        origin: ReadingQueueMembershipOrigin? = nil,
        in context: ModelContext,
        allowsPreservation: (SavedWork) -> Bool = { _ in true },
        fetchMetadata: WorkAvailability.MetadataFetch? = nil,
        signedInDownload: Bool = false
    ) async -> ReadingQueueMembership {
        let membership = add(work, to: queue, state: state, origin: origin, in: context)
        // A smart queue never downloads. `add` already refused the membership.
        guard queue.kind != .smart else { return membership }
        // T-276: a queue with Keep downloaded off is just a list; nothing is fetched.
        guard KeepOffline.queueKeeps(queue.keepsWorksOffline) else { return membership }
        do {
            try await preserve(
                work, in: context, fetchMetadata: fetchMetadata, allowsWork: allowsPreservation,
                signedInDownload: signedInDownload
            )
        } catch {
            // User-facing callers keep the queue membership and surface the
            // preservation state on the work instead of throwing out of the UI.
        }
        return membership
    }

    /// Adds many works to a queue at once, then, when the queue keeps works offline,
    /// fetches them as a run over many works does (DESIGN.md): anonymous, a gap
    /// between works, and a stop when AO3 pushes back or the phone is offline.
    /// Every membership is added before the first request, so the list shows them all.
    static func addAndPreserveMany(
        _ works: [SavedWork],
        to queue: ReadingQueue,
        state: ReadingQueueMembershipState = .inLine,
        origin: ReadingQueueMembershipOrigin? = nil,
        in context: ModelContext,
        allowsPreservation: (SavedWork) -> Bool = { _ in true }
    ) async {
        let added = works.filter { $0.modelContext != nil && !$0.isPendingDeletion }
        for work in added {
            _ = add(work, to: queue, state: state, origin: origin, in: context)
        }
        guard queue.kind != .smart, KeepOffline.queueKeeps(queue.keepsWorksOffline) else { return }
        await preserveMany(added, in: context, allowsWork: allowsPreservation)
    }

    /// One work at a time with `preservationRequestPauseNanos` between them, the 429
    /// hold checked before each, and a stop on pushback.
    static func preserveMany(
        _ works: [SavedWork], in context: ModelContext, allowsWork: (SavedWork) -> Bool = { _ in true }
    ) async {
        // Only works that will go to AO3 wait; one already offline is handled at once.
        var waiting = works.filter { !WorkReaderPreparation.hasReadableCopy(for: $0) }.map(\.id)
        noteWaiting(waiting)
        defer { waiting.forEach(noteDoneWaiting) }
        // The gap comes only after a work that went to AO3: one already offline sends nothing.
        var pauses = false
        // The ids from before the wait, as in `preserveMissingWorks`.
        for (work, id) in zip(works, works.map(\.id)) {
            defer {
                if let at = waiting.firstIndex(of: id) { noteDoneWaiting(waiting.remove(at: at)) }
            }
            guard work.modelContext != nil else { continue }
            if WorkReaderPreparation.hasReadableCopy(for: work) {
                guard !work.isPendingDeletion, allowsWork(work) else { continue }
                _ = try? await preserve(work, in: context, allowsWork: allowsWork)
                continue
            }
            if pauses {
                do { try await Task.sleep(nanoseconds: preservationRequestPauseNanos) } catch { return }
            }
            if await AO3Client.shared.rateLimitHoldRemaining != nil { return }
            guard !Task.isCancelled else { return }
            guard work.modelContext != nil, !work.isPendingDeletion, allowsWork(work) else { continue }
            pauses = true
            do {
                _ = try await preserve(
                    work, in: context, fetchMetadata: WorkAvailability.anonymousFetch,
                    allowsWork: allowsWork, throwsPushback: true
                )
            } catch is CancellationError {
                if Task.isCancelled { return }
            } catch {
                guard WorkDownload.bulkDownloadContinues(after: error) else { return }
            }
        }
    }

    /// Save for Later on, or off — the one toggle every row and menu shares.
    /// Taking a work off removes a queue-only record with it, as the queue does,
    /// and returns an undo outcome for the bottom toast.
    @MainActor
    @discardableResult
    static func toggleSavedForLater(
        _ work: SavedWork,
        origin: ReadingQueueMembershipOrigin = ReadingQueueMembershipOrigin(kind: .manual),
        in context: ModelContext,
        allowsWork: @escaping (SavedWork) -> Bool = { _ in true }
    ) -> WorkUndoOutcome? {
        guard allowsWork(work) else { return nil }
        if work.isInSavedForLaterQueue {
            return WorkActionUndo.removeFromQueue(
                work,
                from: ensureSavedForLaterQueue(in: context),
                deleteIfQueueOnly: true,
                in: context
            )
        } else {
            // Discard membership: Task must not inherit a non-Sendable PersistentModel result.
            Task { @MainActor in
                guard work.modelContext != nil, allowsWork(work) else { return }
                // One work the user tapped: their session can see a restricted work.
                _ = await addToSavedForLater(
                    work, state: .inLine, origin: origin, in: context, allowsPreservation: allowsWork,
                    fetchMetadata: WorkAvailability.signedInFetch, signedInDownload: true
                )
            }
            return nil
        }
    }

    @discardableResult
    static func addToSavedForLater(
        _ work: SavedWork,
        state: ReadingQueueMembershipState = .inLine,
        origin: ReadingQueueMembershipOrigin? = nil,
        in context: ModelContext,
        allowsPreservation: (SavedWork) -> Bool = { _ in true },
        fetchMetadata: WorkAvailability.MetadataFetch? = nil,
        signedInDownload: Bool = false
    ) async -> ReadingQueueMembership {
        let queue = ensureSavedForLaterQueue(in: context)
        return await addAndPreserve(
            work, to: queue, state: state, origin: origin, in: context, allowsPreservation: allowsPreservation,
            fetchMetadata: fetchMetadata, signedInDownload: signedInDownload
        )
    }

    static func addToSavedForLater(
        _ summary: AO3WorkSummary,
        state: ReadingQueueMembershipState = .inLine,
        origin: ReadingQueueMembershipOrigin? = nil,
        importSource: WorkImportSource? = nil,
        in context: ModelContext,
        downloadEPUB: ((Int) async throws -> URL)? = nil,
        fetchMetadata: WorkAvailability.MetadataFetch? = nil,
        signedInDownload: Bool = false
    ) async throws -> SavedWork {
        try await addToSavedForLater(
            summary, state: state, origin: origin, importSource: importSource, in: context,
            downloadEPUB: downloadEPUB, fetchMetadata: fetchMetadata, using: nil,
            signedInDownload: signedInDownload
        )
    }

    static func addToSavedForLater(
        _ summary: AO3WorkSummary,
        state: ReadingQueueMembershipState,
        origin: ReadingQueueMembershipOrigin?,
        importSource: WorkImportSource? = nil,
        in context: ModelContext,
        downloadEPUB: ((Int) async throws -> URL)?,
        fetchMetadata: WorkAvailability.MetadataFetch? = nil,
        using batch: RemoteSaveForLaterBatch?,
        throwsPushback: Bool = false,
        signedInDownload: Bool = false
    ) async throws -> SavedWork {
        let saved: SavedWork
        let createdNewWork: Bool
        let match: SavedWork?
        if let batch {
            match = batch.identity.existingWork(ao3WorkID: summary.id, sourceURL: summary.workURL.absoluteString)
        } else {
            match = existingWork(for: summary, in: context)
        }
        if let existing = match {
            // Same revival rule as addAndPreserveSummary — never queue a record that
            // stays scheduled for permanent deletion.
            if existing.isPendingDeletion {
                PreservedWorkService.restore(existing, in: context)
            }
            saved = existing
            createdNewWork = false
        } else {
            saved = SavedWork(
                title: summary.title,
                author: summary.authorText,
                summary: summary.summary,
                sourceURL: summary.workURL.absoluteString
            )
            saved.ao3WorkID = summary.id
            saved.knownChapterCount = SavedWork.postedChapterCount(from: summary.chapters)
            saved.recordArrival(
                source: importSource ?? WorkImportSource(origin: origin), summary: summary, origin: origin
            )
            context.insert(saved)
            createdNewWork = true
        }

        saved.ao3WorkID = summary.id
        applyRemoteMetadata(summary, to: saved)
        batch?.identity.record(saved)
        if createdNewWork { saved.isSaved = false }
        if let batch {
            try batch.add(saved, state: state, origin: origin)
        } else {
            let queue = ensureSavedForLaterQueue(in: context)
            _ = add(saved, to: queue, state: state, origin: origin, in: context)
            try context.save()
        }
        try await preserve(
            saved, in: context, downloadEPUB: downloadEPUB, fetchMetadata: fetchMetadata,
            throwsPushback: throwsPushback, signedInDownload: signedInDownload
        )
        return saved
    }

    /// How a `preserve` call ended. Callers that only need the work's stored state
    /// can ignore it; it exists so a run can say *why* a work wasn't preserved.
    enum PreservationOutcome: Equatable {
        case preserved
        /// Not in a queue, so there was nothing to preserve.
        case notQueued
        case failed
        /// AO3 served no EPUB, but the work page loads: the work is still there
        /// (AO3 has had downloads switched off since 2026-12-04). T-684.
        case downloadUnavailable
        /// AO3 answered 404 for the work page itself.
        case noLongerOnAO3
    }

    /// Work Detail's line when a retried preservation didn't produce a file. Names no
    /// work, so it is safe beside a concealed one.
    static func preservationFailureMessage(for outcome: PreservationOutcome) -> String {
        switch outcome {
        case .downloadUnavailable:
            "AO3 didn't provide a download for this work. It's still on AO3."
        case .noLongerOnAO3:
            "This work is no longer on AO3."
        case .preserved, .notQueued, .failed:
            AO3HTMLLibraryGate.isEnabled
                ? (AO3AuthWindows.shared.anySignedIn() == nil
                    ? "The work couldn't be downloaded right now. If it's for registered users, sign in first."
                    : "The work couldn't be downloaded right now. Try again later.")
                : "The EPUB couldn't be preserved right now."
        }
    }

    @discardableResult
    static func preserve(
        _ work: SavedWork,
        in context: ModelContext,
        downloadEPUB: ((Int) async throws -> URL)? = nil,
        fetchMetadata: WorkAvailability.MetadataFetch? = nil,
        allowsWork: (SavedWork) -> Bool = { _ in true },
        throwsPushback: Bool = false,
        signedInDownload: Bool = false
    ) async throws -> PreservationOutcome {
        guard allowsWork(work) else { throw CancellationError() }
        normalize(work)
        guard work.isQueuedForLater else { return .notQueued }

        work.lastPreservationAttemptAt = Date()
        let existingFile = FileManager.default.fileExists(atPath: work.fileURL.path)
        if work.hasEPUB, existingFile {
            work.epubPreservationStatus = .preserved
            work.preservedAt = Date()
            try context.save()
            await syncMetadata(for: work, in: context)
            return .preserved
        }
        // Phone test build: a work with a readable HTML copy is already offline. No EPUB
        // request (AO3 answers it with /404) and no work-page check; the stored status is
        // left alone, since it describes the EPUB and syncs to devices without the copy.
        if !work.hasEPUB, AO3HTMLLibraryStore.hasReadableHTML(for: work) {
            return .preserved
        }

        guard let id = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) else {
            work.epubPreservationStatus = .failed
            work.metadataSyncStatus = .incomplete
            try context.save()
            return .failed
        }

        work.ao3WorkID = id
        work.epubPreservationStatus = .preserving
        try context.save()
        let preservingID = work.id
        preservingNow.insert(preservingID)
        defer { preservingNow.remove(preservingID) }

        do {
            // Phone test build: AO3 answers the EPUB link with /404, so go through the
            // download menu (EPUB, or HTML). Anonymous, as runs over many works are, unless
            // one work the user asked for passes `signedInDownload`.
            if AO3HTMLLibraryGate.isEnabled, downloadEPUB == nil {
                try await WorkReaderPreparation.restoreReadableEPUB(
                    for: work, in: context, signedIn: signedInDownload, forReading: false, allowsWork: allowsWork
                )
                guard work.modelContext != nil, !work.isPendingDeletion else { throw CancellationError() }
                // An HTML copy leaves the EPUB status queued: it describes the EPUB.
                if !(work.hasEPUB && FileManager.default.fileExists(atPath: work.fileURL.path)) {
                    work.epubPreservationStatus = .queued
                    try context.save()
                }
                return .preserved
            }
            let temp: URL = if let downloadEPUB {
                try await downloadEPUB(id)
            } else {
                try await AO3Client.shared.downloadEPUB(workID: id)
            }
            guard work.modelContext != nil, !work.isPendingDeletion, allowsWork(work) else {
                try? FileManager.default.removeItem(at: temp)
                throw CancellationError()
            }
            try replaceEPUB(for: work, with: temp)
            work.hasEPUB = true
            work.epubPreservationStatus = .preserved
            work.preservedAt = Date()
            work.lastAvailabilityCheck = Date()
            // A download that succeeded proves the work is on AO3.
            if work.ao3Unavailable {
                work.ao3Unavailable = false
                work.markModified()
            }
            await AO3EPUBChapterWordCounter.populate(for: work, force: true)
            try context.save()
            guard work.modelContext != nil, allowsWork(work) else { return .preserved }
            await WorkTags.backfillFromEPUB(for: work, in: context)
            guard work.modelContext != nil, allowsWork(work) else { return .preserved }
            await syncMetadata(for: work, in: context)
            return .preserved
        } catch is CancellationError {
            guard work.modelContext != nil, !work.isPendingDeletion else { throw CancellationError() }
            work.epubPreservationStatus = work.hasEPUB
                && FileManager.default.fileExists(atPath: work.fileURL.path) ? .preserved : .queued
            try context.save()
            throw CancellationError()
        } catch AO3Error.notFound {
            // T-684: since 2026-12-04 AO3 answers every EPUB download with a redirect
            // to /404, so a 404 here no longer means the work is gone. Only the work
            // page can say that; until it does, nothing is recorded about availability.
            let verdict: WorkAvailability.Verdict = if WorkAvailability.wasRecentlyConfirmedPresent(work) {
                .present
            } else {
                // Anonymous unless the caller passes a fetch: runs over many works must
                // be anonymous (DESIGN.md). A single work the user asked for passes
                // `WorkAvailability.signedInFetch`, so a restricted work can still be seen.
                await WorkAvailability.confirm(
                    work, in: context, fetchMetadata: fetchMetadata ?? WorkAvailability.anonymousFetch
                )
            }
            guard work.modelContext != nil, !work.isPendingDeletion else { throw CancellationError() }
            if Task.isCancelled {
                // Same state the cancellation branch above leaves.
                work.epubPreservationStatus = .queued
                try context.save()
                throw CancellationError()
            }
            work.epubPreservationStatus = .failed
            switch verdict {
            case .deleted:
                work.metadataSyncStatus = .failed
                try context.save()
                return .noLongerOnAO3
            case .present:
                Log.library.notice(
                    "AO3 served no EPUB for \(work.id.uuidString, privacy: .public), whose page loads; keeping it available"
                )
                // An earlier 404 read as "deleted" marked the metadata failed; the page loads.
                if work.metadataSyncStatus == .failed { work.metadataSyncStatus = .incomplete }
                try context.save()
                return .downloadUnavailable
            case .inconclusive, .unchecked, .signInOnly:
                try context.save()
                return .failed
            }
        } catch {
            guard work.modelContext != nil, !work.isPendingDeletion else {
                // Deleted meanwhile, but AO3's pushback still stops the run.
                if throwsPushback, !WorkDownload.bulkDownloadContinues(after: error) { throw error }
                throw CancellationError()
            }
            let message = error.localizedDescription
            Log.library.error(
                "Queue preserve failed for \(work.id.uuidString, privacy: .public): \(message, privacy: .private)"
            )
            work.epubPreservationStatus = .failed
            try context.save()
            // The work page loaded, but AO3 offers no download for it (phone test build).
            if let plan = error as? AO3DownloadPlan.PlanError, plan == .downloadsOff || plan == .epubNotOffered {
                return .downloadUnavailable
            }
            // A run over many works asks for AO3's pushback (403, 5xx, maintenance,
            // offline) so it can stop instead of trying every work that is left.
            if throwsPushback, !WorkDownload.bulkDownloadContinues(after: error) { throw error }
            return .failed
        }
    }

    static func syncMetadata(for work: SavedWork, in context: ModelContext) async {
        normalize(work)
        guard work.ao3WorkID != nil || WorkTags.ao3WorkID(from: work.sourceURL) != nil else {
            work.metadataSyncStatus = work.workTags.isEmpty ? .incomplete : .complete
            context.saveBestEffort(reason: "Saving queue metadata status failed")
            return
        }
        guard work.needsAO3Refresh else {
            work.metadataSyncStatus = .complete
            context.saveBestEffort(reason: "Saving queue metadata completion failed")
            return
        }

        work.metadataSyncStatus = .syncing
        context.saveBestEffort(reason: "Saving queue metadata sync start failed")
        await WorkTags.refreshFromAO3(for: work, in: context)
        if work.needsAO3Refresh {
            work.metadataSyncStatus = work.ao3Unavailable ? .failed : .incomplete
        } else {
            work.metadataSyncStatus = .complete
        }
        context.saveBestEffort(reason: "Saving queue metadata sync result failed")
    }

    static func preserveSeries(
        anchoredAt anchor: SavedWork,
        to queues: [ReadingQueue]? = nil,
        state: ReadingQueueMembershipState = .new,
        origin: ReadingQueueMembershipOrigin? = nil,
        in context: ModelContext,
        pauseNanos: UInt64 = preservationRequestPauseNanos,
        progress: ((SeriesPreservationResult) -> Void)? = nil
    ) async -> SeriesPreservationResult {
        guard let url = URL(string: anchor.seriesURL), !anchor.seriesURL.isEmpty else {
            return SeriesPreservationResult()
        }

        do {
            let summaries = try await AO3Client.shared.seriesWorks(seriesURL: url)
            return await preserveSeries(
                summaries,
                to: queues,
                state: state,
                origin: origin,
                in: context,
                pauseNanos: pauseNanos,
                progress: progress
            )
        } catch is CancellationError {
            return SeriesPreservationResult(cancelled: 1)
        } catch {
            Log.library.error(
                "Couldn't load series for queue preservation: \(error.localizedDescription, privacy: .public)"
            )
            return SeriesPreservationResult(failed: 1)
        }
    }

    // Series preservation keeps its accounting in one place for safety.
    // swiftlint:disable:next cyclomatic_complexity
    static func preserveSeries(
        _ summaries: [AO3WorkSummary],
        to queues: [ReadingQueue]? = nil,
        state: ReadingQueueMembershipState = .new,
        origin: ReadingQueueMembershipOrigin? = nil,
        in context: ModelContext,
        preserveWork: SeriesWorkPreserver? = nil,
        downloadEPUB: ((Int) async throws -> URL)? = nil,
        fetchMetadata: WorkAvailability.MetadataFetch? = nil,
        pauseNanos: UInt64 = preservationRequestPauseNanos,
        progress: ((SeriesPreservationResult) -> Void)? = nil
    ) async -> SeriesPreservationResult {
        var result = SeriesPreservationResult(total: summaries.count)
        let targetQueues = (queues ?? [ensureSavedForLaterQueue(in: context)]).filter { $0.kind != .smart }
        // Live AO3 (no stubs): the run stops when AO3 pushes back (a 429 hold, 403,
        // 5xx, maintenance, offline) instead of trying every work that is left.
        let isLive = preserveWork == nil && downloadEPUB == nil
        let pendingDeletion = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.isPendingDeletion })
        let deletedBefore = Set(((try? context.fetch(pendingDeletion)) ?? []).map(\.id))
        progress?(result)

        for summary in summaries {
            if Task.isCancelled {
                result.cancelled += max(0, result.total - result.completed)
                progress?(result)
                break
            }
            if targetQueues.isEmpty {
                result.skipped += 1
                progress?(result)
                continue
            }

            if let existing = existingWork(for: summary, in: context) {
                // Revive before any branch below can `continue` — a series preserve
                // that touches a Recently Deleted record must never leave it
                // scheduled for permanent deletion. One deleted while the works before it
                // were added stays deleted: that is the reader's later word.
                if existing.isPendingDeletion {
                    guard deletedBefore.contains(existing.id) else {
                        result.skipped += 1
                        progress?(result)
                        continue
                    }
                    PreservedWorkService.restore(existing, in: context)
                }
                // T-684: a flag may have been set by a download 404 alone (AO3 switched
                // downloads off on 2026-12-04), so it is re-checked rather than trusted:
                // one counted work-page fetch, paced like any other request in the run.
                // A page that loads clears the flag (`WorkAvailability.record(.present…)`)
                // and the work is processed as normal; a 404 or no answer keeps the skip.
                if existing.ao3Unavailable {
                    // AO3 asked the app to wait: no request until the hold ends.
                    if isLive, await AO3Client.shared.rateLimitHoldRemaining != nil {
                        result.failed += max(0, result.total - result.completed)
                        result.stopReason = WorkDownload.runStopReason(AO3Error.rateLimited(retryAfter: nil))
                        progress?(result)
                        break
                    }
                    let verdict = await WorkAvailability.confirm(
                        existing, in: context, fetchMetadata: fetchMetadata ?? WorkAvailability.anonymousFetch
                    )
                    if verdict != .present {
                        result.unavailable += 1
                        progress?(result)
                        guard result.completed < result.total else { continue }
                        if await pauseBetweenRequests(pauseNanos) { continue }
                        result.cancelled += max(0, result.total - result.completed)
                        progress?(result)
                        break
                    }
                    guard await pauseBetweenRequests(pauseNanos) else {
                        result.cancelled += max(0, result.total - result.completed)
                        progress?(result)
                        break
                    }
                }
                let existingIsOffline = existing.epubPreservationStatus == .preserved
                    || (!WorkReaderPreparation.hasReadableEPUB(for: existing)
                        && AO3HTMLLibraryStore.hasReadableHTML(for: existing))
                if existingIsOffline,
                   targetQueues.allSatisfy({ queue in
                       existing.queueMemberships.contains { $0.queue?.id == queue.id }
                   }) {
                    result.alreadyPreserved += 1
                    progress?(result)
                    continue
                }
                if existingIsOffline {
                    for queue in targetQueues {
                        _ = add(existing, to: queue, state: state, origin: origin, in: context)
                    }
                    result.alreadyPreserved += 1
                    progress?(result)
                    continue
                }
            }

            // Checked only before a request, so works skipped or already offline
            // still count as such while AO3's hold runs.
            if isLive, await AO3Client.shared.rateLimitHoldRemaining != nil {
                result.failed += max(0, result.total - result.completed)
                result.stopReason = WorkDownload.runStopReason(AO3Error.rateLimited(retryAfter: nil))
                progress?(result)
                break
            }

            do {
                try Task.checkCancellation()
                let saved: SavedWork
                var outcome: PreservationOutcome?
                if let preserveWork {
                    saved = try await preserveWork(summary, targetQueues, context)
                } else {
                    let preserved = try await addAndPreserveSummary(
                        summary,
                        to: targetQueues,
                        state: state,
                        origin: origin,
                        importSource: .series,
                        in: context,
                        downloadEPUB: downloadEPUB,
                        fetchMetadata: fetchMetadata,
                        throwsPushback: isLive
                    )
                    saved = preserved.0
                    outcome = preserved.1
                }
                if saved.modelContext == nil {
                    result.skipped += 1
                } else if saved.ao3Unavailable {
                    result.unavailable += 1
                } else if outcome == .downloadUnavailable {
                    result.downloadUnavailable += 1
                } else if saved.epubPreservationStatus == .preserved
                            || (outcome == .preserved && saved.hasLocalCopy) {
                    // An HTML copy (phone test build) leaves the EPUB status queued.
                    result.preserved += 1
                } else {
                    result.failed += 1
                }
            } catch is CancellationError {
                guard !Task.isCancelled else {
                    result.cancelled += max(1, result.total - result.completed)
                    progress?(result)
                    break
                }
                // This work was deleted while its copy was asked for. The rest go on.
                result.skipped += 1
            } catch AO3Error.notFound {
                result.unavailable += 1
            } catch {
                result.failed += 1
                if isLive, !WorkDownload.bulkDownloadContinues(after: error) {
                    result.failed += max(0, result.total - result.completed)
                    result.stopReason = WorkDownload.runStopReason(error)
                    progress?(result)
                    break
                }
            }
            progress?(result)

            guard result.completed < result.total else { continue }
            guard await pauseBetweenRequests(pauseNanos) else {
                result.cancelled += max(0, result.total - result.completed)
                progress?(result)
                break
            }
        }

        return result
    }

    /// The series run's gap between AO3 requests. False when the run was cancelled
    /// during the wait.
    private static func pauseBetweenRequests(_ pauseNanos: UInt64) async -> Bool {
        guard pauseNanos > 0 else { return true }
        do {
            try await Task.sleep(nanoseconds: pauseNanos)
            return true
        } catch {
            return false
        }
    }

    private static func addAndPreserveSummary(
        _ summary: AO3WorkSummary,
        to queues: [ReadingQueue],
        state: ReadingQueueMembershipState = .new,
        origin: ReadingQueueMembershipOrigin? = nil,
        importSource: WorkImportSource? = nil,
        in context: ModelContext,
        downloadEPUB: ((Int) async throws -> URL)? = nil,
        fetchMetadata: WorkAvailability.MetadataFetch? = nil,
        throwsPushback: Bool = false
    ) async throws -> (SavedWork, PreservationOutcome) {
        let saved: SavedWork
        let createdNewWork: Bool
        if let existing = existingWork(for: summary, in: context) {
            // Queueing a work that's sitting in Recently Deleted revives it — a
            // pending-deletion record would otherwise be queued invisibly and then
            // swept for good when its recovery window lapses.
            if existing.isPendingDeletion {
                PreservedWorkService.restore(existing, in: context)
            }
            saved = existing
            createdNewWork = false
        } else {
            saved = SavedWork(
                title: summary.title,
                author: summary.authorText,
                summary: summary.summary,
                sourceURL: summary.workURL.absoluteString
            )
            saved.ao3WorkID = summary.id
            saved.knownChapterCount = SavedWork.postedChapterCount(from: summary.chapters)
            saved.recordArrival(
                source: importSource ?? WorkImportSource(origin: origin), summary: summary, origin: origin
            )
            context.insert(saved)
            createdNewWork = true
        }

        saved.ao3WorkID = summary.id
        applyRemoteMetadata(summary, to: saved)
        if createdNewWork { saved.isSaved = false }
        for queue in queues {
            _ = add(saved, to: queue, state: state, origin: origin, in: context)
        }
        try context.save()
        let outcome = try await preserve(
            saved, in: context, downloadEPUB: downloadEPUB, fetchMetadata: fetchMetadata,
            throwsPushback: throwsPushback
        )
        return (saved, outcome)
    }

    static func removeFromQueue(_ work: SavedWork, from queue: ReadingQueue, in context: ModelContext) {
        guard queue.kind != .smart else { return }
        let matches = work.queueMemberships.filter { $0.queue?.id == queue.id }
        for membership in matches {
            SyncTombstones.recordDeletion(of: membership, in: context)
            work.queueMemberships.removeAll { $0.id == membership.id }
            queue.memberships.removeAll { $0.id == membership.id }
            context.delete(membership)
        }
        let now = Date()
        queue.markMembershipChanged(now)
        work.markModified(now)
        work.isQueuedForLater = !work.queueMemberships.isEmpty
        normalize(work)
        context.saveBestEffort(reason: "Saving queue removal failed")
    }

    static func removeFromQueueAndDeleteIfQueueOnly(
        _ work: SavedWork,
        from queue: ReadingQueue,
        in context: ModelContext
    ) {
        let wasQueueOnly = work.isQueueOnlyWork
        removeFromQueue(work, from: queue, in: context)
        if wasQueueOnly, !work.isQueuedForLater, !work.isSaved, !work.isFavorite {
            PreservedWorkService.softDelete(work, in: context)
        }
    }

    static func removeFromAllQueues(_ work: SavedWork, in context: ModelContext) {
        let queues = work.queueMemberships.compactMap(\.queue)
        for queue in queues {
            removeFromQueue(work, from: queue, in: context)
        }
    }

    static func removeFromAllQueuesAndDeleteIfQueueOnly(_ work: SavedWork, in context: ModelContext) {
        let wasQueueOnly = work.isQueueOnlyWork
        removeFromAllQueues(work, in: context)
        if wasQueueOnly, !work.isQueuedForLater, !work.isSaved, !work.isFavorite {
            PreservedWorkService.softDelete(work, in: context)
        }
    }

    static func existingWork(for summary: AO3WorkSummary, in context: ModelContext) -> SavedWork? {
        let works = (try? context.fetch(FetchDescriptor<SavedWork>())) ?? []
        return WorkIdentityIndex(works).existingWork(for: summary)
    }

    /// Instant local row for remote-card actions that should not wait on an EPUB
    /// download (Add to Queue / Collection sheets, Save flag flips, etc.).
    ///
    /// Reuses an existing match (reviving Recently Deleted when needed); otherwise
    /// inserts a metadata-only `SavedWork` (`hasEPUB = false`) from the search-page
    /// summary. EPUB download still happens later via `preserve` / Read / explicit
    /// download — never as a gate on presenting UI.
    ///
    /// Android parity: `WorkImporter.saveMetadataOnly`.
    @discardableResult
    static func ensureLocalMetadata(
        for summary: AO3WorkSummary,
        importSource: WorkImportSource? = nil,
        origin: ReadingQueueMembershipOrigin? = nil,
        in context: ModelContext
    ) throws -> SavedWork {
        if let existing = existingWork(for: summary, in: context) {
            if existing.isPendingDeletion {
                PreservedWorkService.restore(existing, in: context)
            }
            applyRemoteMetadata(summary, to: existing)
            try context.save()
            return existing
        }

        let saved = SavedWork(
            title: summary.title,
            author: summary.authorText,
            summary: summary.summary,
            sourceURL: summary.workURL.absoluteString
        )
        saved.ao3WorkID = summary.id
        saved.knownChapterCount = SavedWork.postedChapterCount(from: summary.chapters)
        saved.recordArrival(source: importSource, summary: summary, origin: origin)
        // No package on disk yet — preserve/Read will fetch later.
        saved.hasEPUB = false
        saved.isSaved = false
        applyRemoteMetadata(summary, to: saved)
        context.insert(saved)
        try context.save()
        return saved
    }

    /// Drops a metadata-only stub that never became a real library item: no EPUB,
    /// no queue/collection membership, not saved/favorited, never opened. Used when
    /// the user dismisses Add to Queue without picking anything so search → queue
    /// doesn't leave History ghosts.
    static func discardUnattachedMetadataIfNeeded(_ work: SavedWork, in context: ModelContext) {
        // Gone already (another view dropped it): reading a deleted model is a crash. While
        // its copy is downloading, that download decides what happens to the record.
        // One the reader deleted waits in Recently Deleted like any other.
        guard work.modelContext != nil, !work.isPendingDeletion,
              !WorkReaderPreparation.isFetchingCopy(forWorkID: work.id) else { return }
        guard !work.isSaved,
              !work.isFavorite,
              !work.isFinished,
              !work.hasEPUB,
              !AO3HTMLLibraryStore.hasReadableHTML(for: work),
              work.queueMemberships.isEmpty,
              work.collections.isEmpty,
              // Added by the user while the first download ran: theirs to keep.
              work.tags.isEmpty,
              !work.hasGivenKudos,
              !work.hasRecordedStatus,
              work.lastReadDate == nil,
              // Its copy was here, or is on another device: a restored or synced work. An
              // HTML copy's reading place and date don't travel with the record.
              work.downloadedAt == nil,
              work.readiumLocator.isEmpty,
              work.lastSpineIndex == 0,
              work.lastScrollFraction == 0
        else { return }
        // On a screen: when that is gone.
        guard !WorkRecordHold.postponesDrop(of: work, in: context) else { return }
        context.delete(work)
        context.saveBestEffort(reason: "Discarding unattached metadata stub failed")
    }

    static func resolveLocalWork(
        for summary: AO3WorkSummary,
        importSource: WorkImportSource? = nil,
        origin: ReadingQueueMembershipOrigin? = nil,
        in context: ModelContext,
        allowsWork: (@MainActor (SavedWork?) -> Bool)? = nil
    ) async throws -> SavedWork {
        try await resolveLocalWork(for: summary, importSource: importSource, origin: origin,
                                   using: nil, in: context, allowsWork: allowsWork)
    }

    /// `resolveLocalWork`'s default download. Named rather than a closure literal: under
    /// strict concurrency a default-argument closure that calls the `AO3Client` actor is
    /// inferred as actor-isolated, which a main-actor function may not take (T-659).
    static func liveDownloadEPUB(_ workID: Int) async throws -> URL {
        try await AO3Client.shared.downloadEPUB(workID: workID)
    }

    static func resolveLocalWork(
        for summary: AO3WorkSummary,
        importSource: WorkImportSource?,
        origin: ReadingQueueMembershipOrigin?,
        using batch: WorkIdentityBatch?,
        in context: ModelContext,
        allowsWork: (@MainActor (SavedWork?) -> Bool)? = nil,
        downloadEPUB: (Int) async throws -> URL = ReadingQueueService.liveDownloadEPUB
    ) async throws -> SavedWork {
        let match: SavedWork?
        if let batch {
            match = batch.existingWork(ao3WorkID: summary.id, sourceURL: summary.workURL.absoluteString)
        } else {
            match = existingWork(for: summary, in: context)
        }
        guard allowsWork?(match) ?? true else { throw CancellationError() }
        if let existing = match {
            // Acting on a remote card whose local twin sits in Recently Deleted
            // revives it — otherwise the action would mutate a hidden record still
            // scheduled for permanent deletion.
            if existing.isPendingDeletion {
                PreservedWorkService.restore(existing, in: context)
            }
            return existing
        }

        let temp = try await downloadEPUB(summary.id)
        // Typed, not `allowsWork.map { … }`: map infers a `@Sendable` result, and `allowsWork` is not one.
        var canImport: (@MainActor () -> Bool)?
        if let allowsWork {
            canImport = { allowsWork(existingWork(for: summary, in: context)) }
        }
        let saved = try await importEPUB(
            temp,
            source: summary.workURL,
            isComplete: summary.isComplete ?? false,
            seriesURL: summary.seriesURL ?? "",
            knownChapterCount: SavedWork.postedChapterCount(from: summary.chapters),
            importSource: importSource,
            statsAtSave: WorkStatsAtSave(summary: summary, origin: origin),
            canImport: canImport,
            using: batch,
            into: context
        )
        // Fill in and save the listing's metadata before checking post-import privacy,
        // so a work whose downloaded EPUB turns out mature keeps its listing fields
        // (without overwriting the EPUB's stricter rating) while the action still cancels.
        applyRemoteMetadata(summary, to: saved)
        if saved.coverRecipeJSON == nil || GeneratedCoverRecipe.isAutomaticPin(in: saved.coverRecipeJSON) {
            saved.pinCover(salt: 0, automatic: saved.workFandoms.isEmpty || saved.wordCount == 0)
        }
        batch?.record(saved)
        do { try context.save() } catch { batch?.invalidate() }
        guard allowsWork?(saved) ?? true else { throw CancellationError() }
        return saved
    }

    // Metadata merge is a field-by-field guard sequence by design.
    // swiftlint:disable:next cyclomatic_complexity
    static func applyRemoteMetadata(_ summary: AO3WorkSummary, to work: SavedWork) {
        work.ao3WorkID = summary.id
        if work.author.isEmpty { work.author = summary.authorText }
        if !summary.authorIdentities.isEmpty {
            work.verifiedAuthorIdentities = summary.authorIdentities
        }
        if work.workFandoms.isEmpty { work.workFandoms = summary.fandoms }
        // A rating AO3 has since raised replaces the stored one; a lower one doesn't, as a
        // listing may be older than the record.
        let rating = AO3LearnedRatings.shared.current(summary.rating, forWorkID: summary.id)
        if work.rating.isEmpty || work.isBelowAdult(rating) { work.rating = rating }
        if work.workWarnings.isEmpty { work.workWarnings = summary.warnings }
        if work.workCategories.isEmpty { work.workCategories = summary.categories }
        if work.workRelationships.isEmpty { work.workRelationships = summary.relationships }
        if work.workCharacters.isEmpty { work.workCharacters = summary.characters }
        if work.workFreeforms.isEmpty { work.workFreeforms = additionalTags(from: summary) }
        work.workTags = TagMerge.merged(
            work.workTags,
            work.workFandoms + work.workRelationships + work.workCharacters + work.workFreeforms
        )
        if work.kudos == 0, let kudos = summary.kudos { work.kudos = kudos }
        if work.comments == 0, let comments = summary.comments { work.comments = comments }
        if work.bookmarks == 0, let bookmarks = summary.bookmarks { work.bookmarks = bookmarks }
        if work.hits == 0, let hits = summary.hits { work.hits = hits }
        if work.wordCount == 0, let words = summary.words { work.wordCount = words }
        if work.chapters.isEmpty { work.chapters = summary.chapters }
        if work.language.isEmpty { work.language = summary.language }
        if work.dateUpdated.isEmpty { work.dateUpdated = summary.dateUpdated }
        if let complete = summary.isComplete { work.isComplete = complete }
        if work.seriesTitle.isEmpty { work.seriesTitle = summary.seriesTitle ?? "" }
        if work.seriesURL.isEmpty { work.seriesURL = summary.seriesURL ?? "" }
        if work.seriesPosition == 0 { work.seriesPosition = summary.seriesPosition ?? 0 }
        if work.ao3SeriesID == nil { work.ao3SeriesID = ao3SeriesID(from: work.seriesURL) }
        if work.coverRecipeJSON == nil { work.pinCover(salt: 0, automatic: true) }
        work.refreshCoverIfNeeded()
        work.markModified()
        WorkSearchIndex.reindex(work)
    }

    static func ao3SeriesID(from urlString: String) -> Int? {
        guard let url = URL(string: urlString, relativeTo: URL(string: "https://archiveofourown.org")),
              urlString.hasPrefix("/") || url.scheme != nil else { return nil }
        guard case let .series(id) = AO3Link(url.absoluteURL).kind else { return nil }
        return id
    }

    private static func additionalTags(from summary: AO3WorkSummary) -> [String] {
        let categorized = Set(
            (summary.fandoms + summary.warnings + summary.categories
                + summary.relationships + summary.characters)
                .map(TagMerge.key)
        )
        return summary.tags.filter { !categorized.contains(TagMerge.key($0)) }
    }

    static func replaceEPUB(for work: SavedWork, with temp: URL) throws {
        let destination = work.fileURL
        _ = try EPUBDocument.inspectPackage(ofEPUBAt: temp)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        #if os(iOS)
        NotificationCenter.default.post(
            name: .kudosWorkEPUBWillChange, object: work.id,
            userInfo: [Notification.Name.changedCopyKey: ReaderCopy.epub]
        )
        #endif
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(
                destination,
                withItemAt: temp,
                backupItemName: nil,
                options: .usingNewMetadataOnly
            )
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
        // The one place an EPUB is written, so the one place the cached content
        // identity can be kept honest. Every other caller — download, import,
        // reconversion, restore, sync — comes through here.
        let previousDigest = work.epubDigest
        let newDigest = Storage.fileDigest(at: destination) ?? ""
        work.epubDigest = newDigest
        if previousDigest.isEmpty || newDigest.isEmpty || newDigest != previousDigest {
            WorkEPUBWriteGuard.noteEPUBChanged(for: work.id)
        }
        if !previousDigest.isEmpty && !newDigest.isEmpty && newDigest != previousDigest {
            work.chapterWordCountsJSON = ""
            work.wordUnitRaw = ""
        }
        // The bytes arrived, so nothing is outstanding any more.
        work.remoteEPUBPending = false
    }

    private static func nextQueueSortOrder(in context: ModelContext) -> Int {
        let queues = (try? context.fetch(FetchDescriptor<ReadingQueue>())) ?? []
        return (queues.map(\.sortOrder).max() ?? 0) + 1
    }

    static func nextMembershipSortOrder(in queue: ReadingQueue) -> Int {
        (queue.memberships.map(\.sortOrderInQueue).max() ?? -1) + 1
    }

    /// Pure index arithmetic for a single-step reorder (`ReadingQueueDetailView.moveWork(_:toIndex:)`,
    /// the compact grid's VoiceOver Move Up/Down/to Top/to Bottom actions) — extracted so the
    /// math is directly unit-testable without a `ModelContext`/SwiftUI. Mirrors
    /// `WorkReorderDropDelegate.dropEntered`'s direction convention: `toOffset` gets `+1` only
    /// when moving forward, matching `Array.move(fromOffsets:toOffset:)`'s contract that
    /// `toOffset` names a position in the array as it stood *before* the move. Returns `nil`
    /// when `requestedIndex` clamps to `currentIndex` (already at that boundary) — the safe
    /// no-op every accessibility action relies on to be attachable unconditionally.
    static func moveOffsets(currentIndex: Int, requestedIndex: Int, count: Int) -> (from: IndexSet, to: Int)? {
        guard count > 0 else { return nil }
        let clamped = max(0, min(requestedIndex, count - 1))
        guard clamped != currentIndex else { return nil }
        return (IndexSet(integer: currentIndex), clamped > currentIndex ? clamped + 1 : clamped)
    }

    /// Pure index arithmetic for the compact grid's live drag-over reorder
    /// (`WorkReorderDropDelegate.dropEntered`) — extracted for the same reason as
    /// `moveOffsets` above: directly unit-testable without a `ModelContext`/SwiftUI
    /// drag session, which simulator automation cannot reliably drive (A6-F1).
    /// `base` is the order the drag started from, or the accumulated preview from an
    /// earlier crossing in the same still-live gesture. Returns `base` unchanged when
    /// either id is absent from it, or when the drag is hovering its own source card
    /// (`draggedID == targetID`) — both safe no-ops callable unconditionally. Otherwise
    /// replicates `RangeReplaceableCollection.move(fromOffsets:toOffset:)`'s single-
    /// element semantics by hand — that SwiftUI extension isn't available here, and
    /// this file deliberately doesn't import SwiftUI (a service layer, not a view).
    /// `toOffset` gets `+1` only when moving forward, same convention `moveOffsets` uses;
    /// removing the dragged element first shifts every later index down by one, so the
    /// insert position is `toOffset - 1` whenever the move is forward (`toOffset` sits
    /// past the removed element), else `toOffset` unchanged.
    static func reorderedIDs(base: [UUID], moving draggedID: UUID, over targetID: UUID) -> [UUID] {
        guard draggedID != targetID,
              let fromIndex = base.firstIndex(of: draggedID),
              let toIndex = base.firstIndex(of: targetID)
        else { return base }
        let toOffset = toIndex > fromIndex ? toIndex + 1 : toIndex
        var ids = base
        let dragged = ids.remove(at: fromIndex)
        ids.insert(dragged, at: toOffset > fromIndex ? toOffset - 1 : toOffset)
        return ids
    }

    /// Resolves a retained In line move against the current queue immediately before saving.
    @discardableResult
    static func reorderInLine(
        _ requested: [UUID], in queue: ReadingQueue, context: ModelContext, gate: PrivacyGate, hideMature: Bool
    ) -> Bool {
        guard queue.modelContext != nil, !queue.isPendingDeletion, queue.kind != .smart else { return true }
        let memberships = orderedMemberships(in: queue)
        let works = memberships.compactMap(\.work)
        let inLine = ReadingQueueFacts.partition(memberships: memberships).inLineAll.map(\.work)
        guard let fullOrder = LibraryWorkSwipePrivacy.reorderTargets(
            requested, in: works, candidates: inLine, gate: gate, hideMature: hideMature
        ), fullOrder != works.map(\.id) else { return true }
        let hasCoveredWork = works.contains {
            !LibraryWorkSwipePrivacy.allowsRowActions(for: $0, gate: gate, hideMature: hideMature)
        }
        return reorder(fullOrder, in: queue, context: context, preservingUnmovedSlots: hasCoveredWork)
    }

    /// Applies a user-dragged reorder of a queue's works. `workIDs` is the full,
    /// unfiltered work list in its new order; each matching membership's
    /// `sortOrderInQueue` is rewritten to its index, so the same ordering survives
    /// relaunch, backup/restore, and sync exactly like the existing sort already does.
    @discardableResult
    static func reorder(
        _ workIDs: [UUID], in queue: ReadingQueue, context: ModelContext, preservingUnmovedSlots: Bool = false
    ) -> Bool {
        guard queue.kind != .smart else { return false }
        let ordered = preservingUnmovedSlots ? orderedMemberships(in: queue) : []
        let oldIDs = ordered.compactMap { $0.work?.id }
        if preservingUnmovedSlots {
            guard workIDs.count == oldIDs.count, Set(workIDs) == Set(oldIDs), workIDs != oldIDs else { return false }
        }
        let membershipsByWorkID = Dictionary(
            (preservingUnmovedSlots ? ordered : queue.memberships).compactMap { membership in
                membership.work.map { ($0.id, membership) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        if preservingUnmovedSlots {
            // Old devices can leave two slots with the same numeric order.
            // Refuse a permutation the existing date tie-break cannot express
            // without changing a protected slot.
            for index in ordered.indices.dropFirst() where
                ordered[index - 1].sortOrderInQueue == ordered[index].sortOrderInQueue {
                if oldIDs[index - 1] == workIDs[index - 1], oldIDs[index] == workIDs[index] { continue }
                guard let previous = membershipsByWorkID[workIDs[index - 1]],
                      let current = membershipsByWorkID[workIDs[index]],
                      previous.queuedAt > current.queuedAt
                else { return false }
            }
        }
        let slotOrders = ordered.map(\.sortOrderInQueue)
        for (index, workID) in workIDs.enumerated() {
            guard let membership = membershipsByWorkID[workID] else { continue }
            if preservingUnmovedSlots, oldIDs[index] == workID { continue }
            membership.sortOrderInQueue = preservingUnmovedSlots ? slotOrders[index] : index
            // Each reordered membership is its own sync record — flip it to .pending
            // too, not just the queue's own timestamp, so the new order actually syncs.
            membership.markModified()
        }
        queue.markMembershipChanged()
        return context.saveBestEffort(reason: "Saving queue reorder failed")
    }
}
