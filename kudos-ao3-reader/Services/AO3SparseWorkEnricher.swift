import Foundation
import os

/// Fills in work cards that AO3's own listing left bare.
///
/// The subscriptions page is the case this exists for: AO3 lists nothing there but
/// each work's title, id and author, so `parseSubscriptionsPage` can only build a
/// sparse `AO3WorkSummary` and the cards render with no tags, no stats and no
/// summary while every other list in the app shows all three.
///
/// Requests are batched. Every sparse work asked for within `gatherWindow` of
/// another (a page of rows appearing together, or `prefetch` handing over a whole
/// page) joins one anonymous `/works/search` id lookup of up to 20 works
/// (`AO3Client.workIDSearchPage`), so a page of 20 subscriptions costs one request
/// instead of 20. A work the search does not return (restricted, hidden, deleted,
/// not yet indexed) falls back to its own work page, as before. A lone work skips
/// the search: its own page is the same one request and never misses.
///
/// When the search stops on maintenance, a 403, a 429, a sign-in wall or
/// cancellation, the works in that lookup are not fetched one by one behind it.
/// After any of the AO3 answers, every lookup and work page from here pauses for
/// `pauseAfterStop` (the same minute `AO3Client.maintenanceHold` uses): cards stay
/// sparse, nothing is marked failed, and the next appearance after that asks again.
///
/// `AO3SubscriptionsPageEnrichment` calls `prefetch` for a loaded subscriptions
/// page, so Updated can classify a row that has not appeared. Other callers ask
/// as a row appears. The tasks this actor creates are not children of the caller, so
/// each one knows who still waits for it: a work nobody waits for any more is dropped
/// from its lookup, and when the last caller is cancelled (its screen is gone) the
/// lookup or work page is cancelled too, so nothing more is sent.
///
/// Results are memoised for the process lifetime: paging back to a list must not
/// re-fetch what it already has. Nothing is written to disk — this is presentation
/// detail for a screen the user is currently looking at, not library data.
actor AO3SparseWorkEnricher {
    static let shared = AO3SparseWorkEnricher()

    /// One id lookup: the blurbs AO3 returned for these ids, in any order.
    typealias SearchByIDs = @Sendable ([Int]) async throws -> [AO3WorkSummary]
    /// One work page, as a summary.
    typealias FetchWork = @Sendable (Int) async throws -> AO3WorkSummary

    /// How long a first request waits for others to join it. Short next to
    /// `AO3Client.pace()`'s spacing, so a row is not noticeably slower to fill.
    nonisolated static let defaultGatherWindow: Duration = .milliseconds(120)

    /// How long nothing goes out after AO3 answered a lookup with maintenance, a
    /// 403, a 429 or a sign-in wall.
    nonisolated static let pauseAfterStop: TimeInterval = 60
    /// After a server error or lost connection: long enough to cover the rest of the
    /// page walk that follows a failed prefetch, short enough that a scroll back
    /// soon after asks again.
    nonisolated static let pauseAfterFailure: TimeInterval = 20

    private let searchByIDs: SearchByIDs
    private let fetchWork: FetchWork
    private let gatherWindow: Duration
    private let now: @Sendable () -> Date
    private let scheduleLeave: @Sendable (@escaping @Sendable () async -> Void) -> Void

    /// Live AO3 by default. Tests pass stubs, their own window and clock.
    init(
        searchByIDs: @escaping SearchByIDs = AO3SparseWorkEnricher.liveSearchByIDs,
        fetchWork: @escaping FetchWork = AO3SparseWorkEnricher.liveFetchWork,
        gatherWindow: Duration = AO3SparseWorkEnricher.defaultGatherWindow,
        now: @escaping @Sendable () -> Date = { Date() },
        scheduleLeave: @escaping @Sendable (@escaping @Sendable () async -> Void) -> Void = { action in
            Task { await action() }
        }
    ) {
        self.searchByIDs = searchByIDs
        self.fetchWork = fetchWork
        self.gatherWindow = gatherWindow
        self.now = now
        self.scheduleLeave = scheduleLeave
    }

    /// Set when a lookup stopped on one of AO3's stop answers.
    private var pausedUntil: Date?

    private var isPaused: Bool {
        guard let pausedUntil else { return false }
        return now() < pausedUntil
    }

    nonisolated static func liveSearchByIDs(_ ids: [Int]) async throws -> [AO3WorkSummary] {
        try await AO3RequestCoordinator.shared.withSlot {
            try await AO3Client.shared.workIDSearchPage(for: ids).works
        }
    }

    nonisolated static func liveFetchWork(_ id: Int) async throws -> AO3WorkSummary {
        try await AO3RequestCoordinator.shared.withSlot {
            try await AO3Client.shared.workMetadata(workID: id)
        }.asWorkSummary
    }

    /// Successful lookups. Absent means "not fetched yet"; see `failed` for the
    /// difference between that and "asked, and AO3 said no".
    private var enriched: [Int: AO3WorkSummary] = [:]
    /// Work ids whose fetch failed. Kept so a work that 404s (deleted, or locked to
    /// registered users) is not retried on every scroll — the sparse card stands.
    private var failed: Set<Int> = []

    /// In-flight work-page fetches, so two rows appearing at once share one request
    /// rather than racing. The one at the transport would also merge them, but this
    /// avoids even queuing the second one behind a `pace()` slot. A page is cancelled
    /// once no row waits for it.
    private let pages = RequestCoalescer<Int, AO3WorkSummary>()
    /// How many callers wait for each work page being fetched.
    private var fetching: [Int: Int] = [:]

    /// One id lookup, from its gathering pause to its last answer.
    private struct Lookup {
        /// The value is the ids whose search stopped and must not fall back.
        let task: Task<Set<Int>, Never>
        /// Listing rows not searched for yet, in the order they were asked for.
        var rows: [AO3WorkSummary] = []
        /// Who is waiting, and for which works.
        var callers: [UUID: Set<Int>] = [:]
    }

    private var lookups: [UUID: Lookup] = [:]
    private let cancelledCallers = OSAllocatedUnfairLock(initialState: Set<UUID>())
    /// The lookup new rows join. Nil when none is in its gathering pause.
    private var gatheringID: UUID?
    /// Which lookup each waiting or searching id belongs to.
    private var lookupFor: [Int: UUID] = [:]
    /// Ids a finished lookup did not return, until their own page fetch starts. A row
    /// that asks for one in between goes straight to that fetch (or waits for it)
    /// instead of joining a second search.
    private var awaitingFallback: Set<Int> = []

    /// A fuller version of `work`, or nil if there is nothing to add or the fetch
    /// failed. Returns immediately for a work that already has its metadata.
    func enrich(_ work: AO3WorkSummary) async -> AO3WorkSummary? {
        guard Self.isSparse(work) else { return nil }
        if let cached = enriched[work.id] { return cached }
        if failed.contains(work.id) { return nil }
        if isPaused, fetching[work.id] == nil, lookupFor[work.id] == nil { return nil }

        // Join (or start) a batched id lookup, unless a work-page fetch for this
        // work is already running.
        if fetching[work.id] == nil, !awaitingFallback.contains(work.id) {
            let stopped = await lookUp([work])
            if let cached = enriched[work.id] { return cached }
            if Task.isCancelled { return nil }
            if stopped.contains(work.id) || failed.contains(work.id) || isPaused {
                awaitingFallback.remove(work.id)
                return nil
            }
        }

        awaitingFallback.remove(work.id)
        let fetchWork = fetchWork
        fetching[work.id, default: 0] += 1
        defer { fetching[work.id] = fetching[work.id].flatMap { $0 > 1 ? $0 - 1 : nil } }
        do {
            let result = try await pages.shared(work.id) { try await fetchWork(work.id) }
            // The first of two rows sharing a fetch has merged it already: two rows
            // showing one work must not disagree about its title and author.
            return enriched[work.id] ?? record(result, listing: work)
        } catch {
            // The row is gone, which says nothing about the work.
            if error is CancellationError || Task.isCancelled { return nil }
            Log.network.notice(
                "Sparse work \(work.id, privacy: .private(mask: .hash)) could not be enriched: \(error.localizedDescription, privacy: .public)"
            )
            // Only AO3's own answer about this work is final. Unreachable,
            // throttled or down for maintenance: the next appearance asks again.
            let isTransient = (error as? AO3Error)?.allowsStalePage ?? (error is URLError)
            if !isTransient { failed.insert(work.id) }
            return nil
        }
    }

    /// Looks up every sparse, not-yet-known work in `works` with as few id searches
    /// as possible, and returns once they have answered. Works the search did not
    /// return are left for `enrich` to fetch one by one.
    func prefetch(_ works: [AO3WorkSummary]) async {
        _ = await lookUp(works)
    }

    /// Waits for the lookups these works are in, once the ones that are in none have
    /// joined the gathering one. Returns the ids that must not fall back to their own page.
    private func lookUp(_ works: [AO3WorkSummary]) async -> Set<Int> {
        guard !Task.isCancelled else { return [] }
        join(works)
        let caller = UUID()
        let ids = Set(works.map(\.id))
        let joined = Set(ids.compactMap { lookupFor[$0] })
        for lookup in joined { lookups[lookup]?.callers[caller] = ids }
        let tasks = joined.compactMap { lookups[$0]?.task }
        let scheduleLeave = scheduleLeave
        return await withTaskCancellationHandler {
            var stopped = Set<Int>()
            for task in tasks { stopped.formUnion(await task.value) }
            return stopped
        } onCancel: {
            self.cancelledCallers.withLock { _ = $0.insert(caller) }
            scheduleLeave { await self.leave(caller) }
        }
    }

    /// Adds `works` to the gathering lookup, starting one if none is waiting. Works that
    /// are known, failed, already fetching or already in a lookup are not added again,
    /// and none is while paused (`enrich` checks the pause itself).
    private func join(_ works: [AO3WorkSummary]) {
        guard !isPaused else { return }
        for work in works {
            guard Self.isSparse(work), work.id > 0,
                  enriched[work.id] == nil, !failed.contains(work.id),
                  fetching[work.id] == nil, lookupFor[work.id] == nil,
                  !awaitingFallback.contains(work.id)
            else { continue }
            let id = gatheringID ?? startGathering()
            lookups[id]?.rows.append(work)
            lookupFor[work.id] = id
        }
    }

    private func startGathering() -> UUID {
        let window = gatherWindow
        let id = UUID()
        let task = Task<Set<Int>, Never> {
            try? await Task.sleep(for: window)
            return await self.runGathered(id)
        }
        lookups[id] = Lookup(task: task)
        gatheringID = id
        return id
    }

    /// A cancelled caller stops waiting. Rows only it wanted are not searched for, and a
    /// lookup nobody waits for is cancelled. Either way those ids are free again at once,
    /// so a card that comes straight back starts a new lookup.
    private func leave(_ caller: UUID) {
        for id in Array(lookups.keys) {
            guard var lookup = lookups[id], lookup.callers.removeValue(forKey: caller) != nil else { continue }
            guard !lookup.callers.isEmpty else {
                lookup.task.cancel()
                close(id)
                continue
            }
            let wanted = lookup.callers.values.reduce(into: Set<Int>()) { $0.formUnion($1) }
            for row in lookup.rows where !wanted.contains(row.id) { lookupFor[row.id] = nil }
            lookup.rows.removeAll { !wanted.contains($0.id) }
            lookups[id] = lookup
        }
        cancelledCallers.withLock { _ = $0.remove(caller) }
    }

    private func wantedRows(_ id: UUID) -> [AO3WorkSummary] {
        guard var lookup = lookups[id] else { return [] }
        let cancelled = cancelledCallers.withLock { $0 }
        let wanted = lookup.callers.reduce(into: Set<Int>()) { result, entry in
            if !cancelled.contains(entry.key) { result.formUnion(entry.value) }
        }
        for row in lookup.rows where !wanted.contains(row.id) { lookupFor[row.id] = nil }
        lookup.rows.removeAll { !wanted.contains($0.id) }
        lookups[id] = lookup
        return lookup.rows
    }

    private func close(_ id: UUID) {
        lookups[id] = nil
        if gatheringID == id { gatheringID = nil }
        lookupFor = lookupFor.filter { $0.value != id }
    }

    /// Searches for everything gathered that is still wanted, 20 ids per request.
    /// Returns the ids that must not fall back to their own page.
    private func runGathered(_ id: UUID) async -> Set<Int> {
        if gatheringID == id { gatheringID = nil }
        defer { close(id) }

        // A lone work: its own page costs the same one request and never misses.
        let gathered = wantedRows(id)
        if gathered.count == 1 {
            awaitingFallback.formUnion(gathered.map(\.id))
            return []
        }

        // Read again before every request: rows leave with the callers that wanted them.
        while true {
            let rows = wantedRows(id)
            guard !rows.isEmpty else { break }
            // Another lookup may have met a stop while this one waited out its
            // gathering window: send nothing behind it.
            if isPaused { return Set(rows.map(\.id)) }
            let batch = Array(rows.prefix(AO3Client.workIDSearchMaxWorkIDs))
            lookups[id]?.rows.removeFirst(batch.count)
            let asked = Set(batch.map(\.id))
            do {
                let results = try await searchByIDs(batch.map(\.id))
                for result in results where asked.contains(result.id) && enriched[result.id] == nil {
                    if let row = batch.first(where: { $0.id == result.id }) {
                        _ = record(result, listing: row)
                    }
                }
            } catch {
                // Cancelled with its last caller. AO3 said nothing, so nothing is paused.
                if Task.isCancelled { return asked }
                Log.network.notice(
                    // swiftlint:disable:next line_length
                    "Work id lookup for \(batch.count, privacy: .public) works failed: \(error.localizedDescription, privacy: .public)"
                )
                let stopped = asked.union((lookups[id]?.rows ?? []).map(\.id))
                if Self.stopsFallback(error) {
                    // Stop here: neither the rest of the lookup nor per-work pages
                    // go out behind a maintenance page, a 403/429 or a sign-in wall.
                    if error is AO3Error {
                        pausedUntil = now().addingTimeInterval(Self.pauseAfterStop)
                    }
                    return stopped
                }
                guard case AO3Error.parse = error else {
                    // A server error or no connection: work pages would meet the same
                    // answer. Hold everything briefly, so the rows still being walked
                    // don't each start another search; a later appearance asks again.
                    pausedUntil = max(pausedUntil ?? .distantPast, now().addingTimeInterval(Self.pauseAfterFailure))
                    return stopped
                }
                // An unreadable page: own pages.
            }
            awaitingFallback.formUnion(asked.filter { enriched[$0] == nil })
        }
        return []
    }

    /// Merges a fetched summary with the listing row it fills in, and caches it.
    private func record(_ fetched: AO3WorkSummary, listing work: AO3WorkSummary) -> AO3WorkSummary {
        // AO3's subscriptions listing is the only place the *title* is authoritative
        // for a subscription — the work page's title is the same string, but keeping
        // the listing's avoids a card visibly re-titling itself as it fills in.
        var merged = fetched
        if merged.title.isEmpty { merged.title = work.title }
        if merged.authors.isEmpty { merged.authors = work.authors }
        enriched[work.id] = merged
        return merged
    }

    /// Errors after which no further request should follow: the same set
    /// `SubscriptionScanService.isFatalBatchError` stops the subscriptions scan on.
    nonisolated static func stopsFallback(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        guard let ao3 = error as? AO3Error else { return false }
        switch ao3 {
        case .maintenance, .forbidden, .authenticationRequired, .rateLimited:
            return true
        default:
            return false
        }
    }

    /// Whether a summary is missing the fields a card renders.
    ///
    /// Deliberately not "is any field empty": a real work can legitimately have no
    /// fandom listed, or no summary text. What marks a *subscription* blurb is that
    /// AO3 gave the listing no stats block at all, so rating and chapters are both
    /// blank together — a combination a parsed search blurb never produces.
    nonisolated static func isSparse(_ work: AO3WorkSummary) -> Bool {
        work.rating.isEmpty && work.chapters.isEmpty && work.fandoms.isEmpty
    }
}
