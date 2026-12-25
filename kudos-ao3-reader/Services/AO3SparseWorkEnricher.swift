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
/// as a row appears. The tasks this actor creates are not children of the caller:
/// cancelling the caller does not stop a fetch that has already been handed over.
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

    /// Live AO3 by default. Tests pass stubs, their own window and clock.
    init(
        searchByIDs: @escaping SearchByIDs = AO3SparseWorkEnricher.liveSearchByIDs,
        fetchWork: @escaping FetchWork = AO3SparseWorkEnricher.liveFetchWork,
        gatherWindow: Duration = AO3SparseWorkEnricher.defaultGatherWindow,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.searchByIDs = searchByIDs
        self.fetchWork = fetchWork
        self.gatherWindow = gatherWindow
        self.now = now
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

    private func markFailed(_ id: Int) { failed.insert(id) }

    /// In-flight work-page fetches, so two rows appearing at once share one request
    /// rather than racing. `RequestCoalescer` would also merge them at the
    /// transport, but this avoids even queuing the second one behind a `pace()` slot.
    private var inFlight: [Int: Task<AO3WorkSummary?, Never>] = [:]

    /// Listing rows waiting for the next id lookup, in the order they were asked for.
    private var gathering: [AO3WorkSummary] = []
    /// The lookup that `gathering` will join. Nil when nothing is waiting.
    private var gatherTask: Task<Set<Int>, Never>?
    /// Which lookup each waiting or searching id belongs to. The task's value is
    /// the ids whose search stopped on a fatal error and must not fall back.
    private var lookupFor: [Int: Task<Set<Int>, Never>] = [:]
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
        if isPaused, inFlight[work.id] == nil, lookupFor[work.id] == nil { return nil }

        // Join (or start) a batched id lookup, unless a work-page fetch for this
        // work is already running.
        if inFlight[work.id] == nil, !awaitingFallback.contains(work.id) {
            let lookup = lookupFor[work.id] ?? join([work])
            let stopped = await lookup.value
            if let cached = enriched[work.id] { return cached }
            if stopped.contains(work.id) || failed.contains(work.id) || isPaused {
                awaitingFallback.remove(work.id)
                return nil
            }
        }

        // Await someone else's fetch, then fall through to the *same* merge and
        // cache below rather than returning its raw result: the merge restores the
        // listing's title and author, and two rows showing one work must not
        // disagree about them.
        if let running = inFlight[work.id] {
            _ = await running.value
            return enriched[work.id]
        }

        awaitingFallback.remove(work.id)
        let fetchWork = fetchWork
        let task = Task<AO3WorkSummary?, Never> {
            do {
                return try await fetchWork(work.id)
            } catch {
                Log.network.notice(
                    "Sparse work \(work.id, privacy: .private(mask: .hash)) could not be enriched: \(error.localizedDescription, privacy: .public)"
                )
                // Only AO3's own answer about this work is final. Unreachable,
                // throttled or down for maintenance: the next appearance asks again.
                let isTransient = (error as? AO3Error)?.allowsStalePage ?? (error is URLError)
                if !isTransient { await self.markFailed(work.id) }
                return nil
            }
        }
        inFlight[work.id] = task
        let result = await task.value
        inFlight[work.id] = nil

        guard let result else { return nil }
        return record(result, listing: work)
    }

    /// Looks up every sparse, not-yet-known work in `works` with as few id searches
    /// as possible, and returns once they have answered. Works the search did not
    /// return are left for `enrich` to fetch one by one.
    func prefetch(_ works: [AO3WorkSummary]) async {
        let lookup = join(works)
        _ = await lookup.value
    }

    /// Adds `works` to the gathering lookup (starting one if none is waiting) and
    /// returns it. Works that are known, failed, already fetching or already in a
    /// lookup are not added again.
    private func join(_ works: [AO3WorkSummary]) -> Task<Set<Int>, Never> {
        var seen = Set<Int>()
        let joining = works.filter { work in
            Self.isSparse(work) && work.id > 0 && seen.insert(work.id).inserted
                && enriched[work.id] == nil && !failed.contains(work.id)
                && inFlight[work.id] == nil && lookupFor[work.id] == nil
                && !awaitingFallback.contains(work.id)
        }
        // Nothing new, or paused: answer at once with nothing stopped. `enrich`
        // checks the pause itself.
        guard !joining.isEmpty, !isPaused else {
            return gatherTask ?? Task { [] }
        }
        let task = gatherTask ?? startGathering()
        for work in joining {
            gathering.append(work)
            lookupFor[work.id] = task
        }
        return task
    }

    private func startGathering() -> Task<Set<Int>, Never> {
        let window = gatherWindow
        let task = Task<Set<Int>, Never> {
            try? await Task.sleep(for: window)
            return await self.runGathered()
        }
        gatherTask = task
        return task
    }

    /// Takes everything gathered so far and searches for it, 20 ids per request.
    /// Returns the ids that must not fall back to their own page.
    private func runGathered() async -> Set<Int> {
        let works = gathering
        gathering = []
        gatherTask = nil
        defer { for work in works { lookupFor[work.id] = nil } }

        // A lone work: its own page costs the same one request and never misses.
        guard works.count > 1 else {
            awaitingFallback.formUnion(works.map(\.id))
            return []
        }

        let listing = Dictionary(works.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = works.map(\.id)
        let size = AO3Client.workIDSearchMaxWorkIDs
        let chunks = stride(from: 0, to: ids.count, by: size).map {
            Array(ids[$0..<min($0 + size, ids.count)])
        }
        var stopped = Set<Int>()
        for (index, chunk) in chunks.enumerated() {
            // Another lookup may have met a stop while this one waited out its
            // gathering window: send nothing behind it.
            if isPaused {
                for rest in chunks[index...] { stopped.formUnion(rest) }
                break
            }
            do {
                let results = try await searchByIDs(chunk)
                let asked = Set(chunk)
                for result in results where asked.contains(result.id) && enriched[result.id] == nil {
                    if let row = listing[result.id] {
                        _ = record(result, listing: row)
                    }
                }
            } catch {
                Log.network.notice(
                    // swiftlint:disable:next line_length
                    "Work id lookup for \(chunk.count, privacy: .public) works failed: \(error.localizedDescription, privacy: .public)"
                )
                if Self.stopsFallback(error) {
                    // Stop here: neither the rest of the lookup nor per-work pages
                    // go out behind a maintenance page, a 403/429 or a sign-in wall.
                    for rest in chunks[index...] { stopped.formUnion(rest) }
                    if error is AO3Error {
                        pausedUntil = now().addingTimeInterval(Self.pauseAfterStop)
                    }
                    break
                }
                if case AO3Error.parse = error { continue } // An unreadable page: own pages.
                // A server error or no connection: work pages would meet the same
                // answer. Hold everything briefly, so the rows still being walked
                // don't each start another search; a later appearance asks again.
                for rest in chunks[index...] { stopped.formUnion(rest) }
                pausedUntil = max(pausedUntil ?? .distantPast, now().addingTimeInterval(Self.pauseAfterFailure))
                break
            }
        }
        awaitingFallback.formUnion(ids.filter { enriched[$0] == nil && !stopped.contains($0) })
        return stopped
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
