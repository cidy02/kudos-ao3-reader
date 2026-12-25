import Foundation
import OSLog
import SwiftData

/// Captured when a scan starts. Later runs must not overwrite it: `adopt` bumps
/// `generation` and swaps the account scope, and a stale run stops without writing.
private struct SubscriptionScanRun: Equatable {
    let generation: Int
    let scope: String
}

/// One subscriptions scan for the process. Every window observes `shared`.
/// The user starts it; nothing here runs on launch, from a BGTask, or on a timer.
/// One coordinator slot, then a pause between requests no shorter than series preservation.
@MainActor
@Observable
final class SubscriptionScanService {
    /// Every window observes this. A second instance would scan the same account file.
    static let shared = SubscriptionScanService()
    private(set) var phase: SubscriptionScanPhase = .idle
    private(set) var checked = 0
    private(set) var total = 0
    private(set) var username = ""
    private(set) var remaining: Duration?
    private(set) var statusNote: String?
    private(set) var file: SubscriptionScanFile
    @ObservationIgnored private var insightsModelContainer: ModelContainer?

    var updates: [SubscriptionUpdate] { file.updates }
    var snapshots: [SubscriptionScanSnapshot] { file.snapshots }
    var isActive: Bool { phase == .running || phase == .paused || phase == .stopped }

    var goneWorkIDs: Set<Int> {
        Set(file.snapshots.filter(\.gone).map(\.workID))
    }

    var dueCount: Int {
        let now = timing.now()
        return file.followedWorkIDs.filter { id in
            guard let checkedAt = file.snapshot(for: id)?.checkedAt else { return true }
            return now.timeIntervalSince(checkedAt) >= WorkUpdateChecker.minInterval
        }.count
    }

    var latestCheckedAt: Date? {
        file.snapshots.map(\.checkedAt).max()
    }

    /// Baselines already recorded while this scan has not finished every follow,
    /// including a scan that stopped partway. Sorted by AO3's updated date.
    /// These are not "new chapter" claims.
    var partialBaselines: [SubscriptionScanSnapshot] {
        guard phase == .running || phase == .paused || phase == .stopped else { return [] }
        guard total == 0 || checked < total else { return [] }
        return file.snapshots
            .filter { snapshot in
                !snapshot.gone && file.followedWorkIDs.contains(snapshot.workID)
            }
            .sorted { lhs, rhs in
                switch (lhs.updatedAt, rhs.updatedAt) {
                case let (left?, right?):
                    return left == right
                        ? lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                        : left > right
                case (.some, .none): return true
                case (.none, .some): return false
                case (.none, .none):
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
            }
    }

    private let timing: SubscriptionScanTiming
    private let coordinator: AO3RequestCoordinator
    private var store: SubscriptionScanStore
    private var storeLocked = false
    private var library: [Int: SubscriptionScanLibraryHint] = [:]
    private var task: Task<Void, Never>?
    private var isExecuting = false
    private var stopRequested = false
    private var pauseRequested = false
    private var resumeContinuation: CheckedContinuation<Void, Error>?
    private var requestSamples: [TimeInterval] = []
    /// Bumped on account switch. Each run captures this with the account scope and
    /// never reads a later run's copy — see `SubscriptionScanRun`.
    private var generation = 0
    /// True after this scan has made a request, so the next request waits out the pause.
    private var didRequest = false

    /// How many times a 429 may pause this scan before the scan stops and says so.
    private static let maxRateLimitWaits = 3
    /// A broken `totalPages` must not walk forever. Real lists stop earlier.
    private static let maxSubscriptionPages = 100

    init(
        store: SubscriptionScanStore = SubscriptionScanStore(
            directoryURL: SubscriptionScanStore.defaultDirectory,
            authenticationScope: "anonymous"
        ),
        timing: SubscriptionScanTiming = .live,
        coordinator: AO3RequestCoordinator = AO3RequestCoordinator(limit: 1)
    ) {
        self.store = store
        self.timing = timing
        self.coordinator = coordinator
        file = .empty(scope: store.authenticationScope)
        reloadStore()
    }

    #if DEBUG
    /// Frozen display state for snapshots. Does not start a scan or read an account file.
    convenience init(
        snapshot phase: SubscriptionScanPhase,
        checked: Int = 0,
        total: Int = 0,
        remaining: Duration? = nil,
        statusNote: String? = nil
    ) {
        self.init(
            store: SubscriptionScanStore(
                directoryURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("kudos-subscription-scan-snapshot", isDirectory: true),
                authenticationScope: "snapshot"
            )
        )
        self.phase = phase
        self.checked = checked
        self.total = total
        self.remaining = remaining
        self.statusNote = statusNote
    }
    #endif

    func adopt(authenticationScope: String) {
        guard store.authenticationScope != authenticationScope else { return }
        generation += 1
        cancel()
        isExecuting = false
        store = SubscriptionScanStore(
            directoryURL: store.directoryURL,
            authenticationScope: authenticationScope
        )
        reloadStore()
        if !storeLocked { statusNote = nil }
        phase = .idle
        checked = 0
        total = 0
        remaining = nil
        username = ""
    }

    func applying(_ work: AO3WorkSummary) -> AO3WorkSummary {
        guard let snapshot = file.snapshot(for: work.id), !snapshot.gone else { return work }
        var copy = work
        if let isComplete = snapshot.isComplete {
            copy.isComplete = isComplete
        }
        return copy
    }

    func start(
        username: String,
        fetcher: any SubscriptionScanFetching,
        library: [Int: SubscriptionScanLibraryHint] = [:],
        insightsModelContainer: ModelContainer? = nil
    ) {
        guard !isExecuting else { return }
        guard !username.isEmpty else {
            phase = .stopped
            statusNote = "Log in to AO3 before scanning subscriptions."
            return
        }
        self.insightsModelContainer = insightsModelContainer
        isExecuting = true
        let token = SubscriptionScanRun(generation: generation, scope: store.authenticationScope)
        task = Task { [weak self] in
            guard let self else { return }
            await self.loop(username: username, fetcher: fetcher, library: library, token: token)
            if self.generation == token.generation,
               self.store.authenticationScope == token.scope {
                self.isExecuting = false
            }
        }
    }

    func pause() {
        guard phase == .running else { return }
        pauseRequested = true
        phase = .paused
    }

    func resume() {
        guard pauseRequested || phase == .paused else { return }
        pauseRequested = false
        phase = .running
        resumeContinuation?.resume()
        resumeContinuation = nil
    }

    /// Stop between works. Snapshots and Waiting rows already recorded stay.
    func cancel() {
        stopRequested = true
        pauseRequested = false
        let continuation = resumeContinuation
        resumeContinuation = nil
        continuation?.resume(throwing: CancellationError())
        task?.cancel()
        if !isExecuting {
            phase = .idle
            statusNote = nil
        }
    }

    /// Test entry. Production starts through `start`, which owns the task.
    func run(
        username: String,
        fetcher: any SubscriptionScanFetching,
        library: [Int: SubscriptionScanLibraryHint] = [:],
        insightsModelContainer: ModelContainer? = nil
    ) async {
        guard !isExecuting else { return }
        self.insightsModelContainer = insightsModelContainer
        isExecuting = true
        let token = SubscriptionScanRun(generation: generation, scope: store.authenticationScope)
        defer {
            if generation == token.generation, store.authenticationScope == token.scope {
                isExecuting = false
            }
        }
        await loop(username: username, fetcher: fetcher, library: library, token: token)
    }

    private func reloadStore() {
        do {
            file = try store.load()
            storeLocked = false
        } catch {
            file = .empty(scope: store.authenticationScope)
            storeLocked = true
            statusNote = "Saved scan data for this account couldn't be read."
        }
    }

    private func loop(
        username: String,
        fetcher: any SubscriptionScanFetching,
        library: [Int: SubscriptionScanLibraryHint],
        token: SubscriptionScanRun
    ) async {
        // A queued loop can start after `adopt`. Touch nothing of the new account.
        guard accepts(token) else { return }
        self.username = username
        self.library = library
        checked = 0
        total = 0
        remaining = nil
        statusNote = storeLocked ? statusNote : nil
        requestSamples = []
        stopRequested = false
        pauseRequested = false
        didRequest = false
        phase = .running
        Log.network.info("Subscription scan starting")
        do {
            statusNote = "Reading your subscriptions…"
            let follows = try await loadFollows(fetcher, token: token)
            try await checkpoint(token)
            if statusNote == "Reading your subscriptions…" { statusNote = nil }
            try ensure(token)
            file.followedWorkIDs = follows.map(\.workID)
            persist(token)
            total = follows.count
            try await checkAll(follows, fetcher: fetcher, token: token)
            try ensure(token)
            phase = stopRequested ? .idle : .finished
            if phase == .finished, statusNote == "Reading your subscriptions…" { statusNote = nil }
            remaining = phase == .finished ? .zero : remaining
        } catch is CancellationError {
            guard accepts(token) else { return }
            phase = .idle
        } catch {
            guard accepts(token) else { return }
            phase = .stopped
            statusNote = Self.message(for: error)
            remaining = nil
            Log.network.info("Subscription scan stopped: \(self.statusNote ?? "", privacy: .public)")
        }
    }

    private func loadFollows(
        _ fetcher: any SubscriptionScanFetching,
        token: SubscriptionScanRun
    ) async throws -> [SubscriptionScanFollow] {
        var page = 1
        var follows: [SubscriptionScanFollow] = []
        var seen = Set<Int>()
        var requested = false
        while page <= Self.maxSubscriptionPages {
            try await checkpoint(token)
            if requested { try await pauseBetween(token) }
            let started = timing.now()
            let listed = try await perform(token: token) { try await fetcher.subscriptionPage(page) }
            try await checkpoint(token)
            recordSample(since: started)
            requested = true
            didRequest = true
            if listed.works.isEmpty { break }
            var added = 0
            for work in listed.works where seen.insert(work.workID).inserted {
                follows.append(work)
                added += 1
            }
            if added == 0 || page >= max(listed.totalPages, 1) { break }
            if page == Self.maxSubscriptionPages {
                statusNote = "Stopped after \(Self.maxSubscriptionPages) subscription pages."
                break
            }
            page += 1
        }
        return follows
    }

    private func checkAll(
        _ follows: [SubscriptionScanFollow],
        fetcher: any SubscriptionScanFetching,
        token: SubscriptionScanRun
    ) async throws {
        if fetcher.supportsBatchSearch {
            try await checkAllBatched(follows, fetcher: fetcher, token: token)
            return
        }
        for (index, follow) in follows.enumerated() {
            try await checkpoint(token)
            if shouldSkip(follow.workID) {
                checked += 1
                refreshRemaining(follows, after: index)
                continue
            }
            if didRequest { try await pauseBetween(token) }
            try await checkpoint(token)
            try await checkOne(follow, fetcher: fetcher, token: token)
            didRequest = true
            checked += 1
            refreshRemaining(follows, after: index)
        }
    }

    private func checkOne(
        _ follow: SubscriptionScanFollow,
        fetcher: any SubscriptionScanFetching,
        clearSeenBySearch: Bool = false,
        token: SubscriptionScanRun
    ) async throws {
        let started = timing.now()
        do {
            let facts = try await perform(token: token) { try await fetcher.workFacts(workID: follow.workID) }
            // Cancel during this request: do not keep its facts.
            try await checkpoint(token)
            recordSample(since: started)
            try recordFacts(
                facts,
                for: follow,
                seenBySearch: clearSeenBySearch ? false : nil,
                token: token
            )
        } catch AO3Error.notFound {
            try await checkpoint(token)
            recordSample(since: started)
            try ensure(token)
            file.upsert(SubscriptionScanJudge.gone(
                follow: follow,
                previous: file.snapshot(for: follow.workID),
                now: timing.now()
            ))
            persist(token)
        }
    }

    private func perform<T>(
        token: SubscriptionScanRun,
        _ body: () async throws -> T
    ) async throws -> T {
        var waits = 0
        while true {
            try await checkpoint(token)
            do {
                return try await coordinator.withSlot { try await body() }
            } catch let error as AO3Error {
                guard case let .rateLimited(retryAfter) = error else { throw error }
                waits += 1
                if waits > Self.maxRateLimitWaits { throw error }
                try await wait(for: retryAfter, token: token)
            }
        }
    }

    private func wait(for retryAfter: TimeInterval?, token: SubscriptionScanRun) async throws {
        try ensure(token)
        let pause = SubscriptionScanClock.seconds(timing.pause)
        let seconds = max(retryAfter ?? pause, pause)
        statusNote = "AO3 asked us to wait."
        try await timing.sleep(SubscriptionScanClock.duration(seconds: seconds))
        try await checkpoint(token)
        if statusNote == "AO3 asked us to wait." { statusNote = nil }
    }

    private func pauseBetween(_ token: SubscriptionScanRun) async throws {
        try await checkpoint(token)
        guard SubscriptionScanClock.seconds(timing.pause) > 0 else { return }
        try await timing.sleep(timing.pause)
        try await checkpoint(token)
    }

    private func accepts(_ token: SubscriptionScanRun) -> Bool {
        token.generation == generation && token.scope == store.authenticationScope
    }

    private func ensure(_ token: SubscriptionScanRun) throws {
        if !accepts(token) { throw CancellationError() }
    }

    private func checkpoint(_ token: SubscriptionScanRun) async throws {
        try ensure(token)
        if stopRequested { throw CancellationError() }
        try Task.checkCancellation()
        guard pauseRequested else { return }
        phase = .paused
        try await withCheckedThrowingContinuation { continuation in
            resumeContinuation = continuation
        }
        resumeContinuation = nil
        try ensure(token)
        if stopRequested { throw CancellationError() }
        try Task.checkCancellation()
        phase = .running
    }

    private func shouldSkip(_ workID: Int) -> Bool {
        if isFresh(file.snapshot(for: workID)?.checkedAt) { return true }
        if isFresh(library[workID]?.lastChecked) { return true }
        return false
    }

    private func isFresh(_ date: Date?) -> Bool {
        guard let date else { return false }
        return timing.now().timeIntervalSince(date) < WorkUpdateChecker.minInterval
    }

    private func recordSample(since start: Date) {
        let elapsed = timing.now().timeIntervalSince(start)
        guard elapsed >= 0 else { return }
        requestSamples.append(elapsed)
    }

    private func refreshRemaining(_ follows: [SubscriptionScanFollow], after index: Int) {
        let left = follows.suffix(from: follows.index(after: index)).filter { !shouldSkip($0.workID) }.count
        refreshRemaining(dueLeft: left)
    }

    private func refreshRemaining(dueLeft: Int) {
        guard let mean = meanSample else {
            remaining = nil
            return
        }
        let each = mean + SubscriptionScanClock.seconds(timing.pause)
        remaining = SubscriptionScanClock.duration(seconds: each * Double(max(0, dueLeft)))
    }

    private var meanSample: TimeInterval? {
        guard !requestSamples.isEmpty else { return nil }
        return requestSamples.reduce(0, +) / Double(requestSamples.count)
    }

    private func trimUpdates() {
        let limit = SubscriptionUpdateState.limit
        guard file.updates.count > limit else { return }
        file.updates = Array(file.updates.suffix(limit))
    }

    @discardableResult
    private func persist(_ token: SubscriptionScanRun) -> Bool {
        guard accepts(token), !storeLocked else { return false }
        do {
            try store.save(file)
            return true
        } catch {
            statusNote = "Couldn't save this scan on this device."
            return false
        }
    }

    private static func message(for error: Error) -> String {
        if let ao3 = error as? AO3Error {
            return ao3.errorDescription ?? "The scan stopped."
        }
        return error.localizedDescription
    }
}

private extension SubscriptionScanService {
    func checkAllBatched(
        _ follows: [SubscriptionScanFollow],
        fetcher: any SubscriptionScanFetching,
        token: SubscriptionScanRun
    ) async throws {
        var followByID: [Int: SubscriptionScanFollow] = [:]
        var candidates: [AO3WorkUpdateSearch.Candidate] = []
        var seenBySearch = Set<Int>()
        var probedBySearch = Set<Int>()

        for follow in follows {
            try await checkpoint(token)
            if shouldSkip(follow.workID) {
                checked += 1
                continue
            }
            followByID[follow.workID] = follow
            let previous = file.snapshot(for: follow.workID)
            let lastChecked: Date? = (previous != nil && previous?.gone == false) ? previous?.checkedAt : nil
            candidates.append(AO3WorkUpdateSearch.Candidate(workID: follow.workID, lastChecked: lastChecked))
            if previous?.gone == false, let seen = previous?.seenBySearch {
                probedBySearch.insert(follow.workID)
                if seen {
                    seenBySearch.insert(follow.workID)
                }
            }
        }
        var remainingDue = candidates.count
        refreshRemaining(dueLeft: remainingDue)
        guard !candidates.isEmpty else { return }

        for batch in AO3WorkUpdateSearch.batches(for: candidates, probedWorkIDs: probedBySearch) {
            try await processBatch(
                batch,
                followByID: followByID,
                seenBySearch: seenBySearch,
                remainingDue: &remainingDue,
                fetcher: fetcher,
                token: token
            )
        }
    }

    // swiftlint:disable:next function_parameter_count
    func processBatch(
        _ batch: AO3WorkUpdateSearch.Batch,
        followByID: [Int: SubscriptionScanFollow],
        seenBySearch: Set<Int>,
        remainingDue: inout Int,
        fetcher: any SubscriptionScanFetching,
        token: SubscriptionScanRun
    ) async throws {
        try await checkpoint(token)
        if didRequest { try await pauseBetween(token) }
        try await checkpoint(token)

        let batchSearch = try await runSearchBatch(batch, fetcher: fetcher, token: token)
        didRequest = true

        guard let batchSearch else {
            try await runFallbackChecks(
                ids: batch.workIDs,
                followByID: followByID,
                clearSeenBySearch: false,
                remainingDue: &remainingDue,
                fetcher: fetcher,
                token: token
            )
            return
        }

        let fallbackIDs = try applyBatchResolution(
            AO3WorkUpdateSearch.resolve(
                batch: batch,
                results: batchSearch.results,
                seenBySearch: seenBySearch,
                isTruncated: batchSearch.isTruncated
            ),
            batch: batch,
            followByID: followByID,
            remainingDue: &remainingDue,
            token: token
        )
        refreshRemaining(dueLeft: remainingDue)

        let clearSeen = AO3WorkUpdateSearch.filterDate(for: batch.sinceDate) == nil && !batchSearch.isTruncated
        try await runFallbackChecks(
            ids: fallbackIDs,
            followByID: followByID,
            clearSeenBySearch: clearSeen,
            remainingDue: &remainingDue,
            fetcher: fetcher,
            token: token
        )
    }

    func applyBatchResolution(
        _ resolution: AO3WorkUpdateSearch.BatchResolution,
        batch: AO3WorkUpdateSearch.Batch,
        followByID: [Int: SubscriptionScanFollow],
        remainingDue: inout Int,
        token: SubscriptionScanRun
    ) throws -> [Int] {
        let unchangedSet = Set(resolution.unchangedWorkIDs)
        var fallbackIDs = resolution.fallbackWorkIDs
        for id in batch.workIDs {
            guard let follow = followByID[id] else { continue }
            if let summary = resolution.matched[id] {
                let facts = SubscriptionScanWorkFacts(summary: summary)
                if facts.chaptersPosted == nil {
                    if !fallbackIDs.contains(id) { fallbackIDs.append(id) }
                } else {
                    try recordFacts(facts, for: follow, seenBySearch: true, token: token)
                    checked += 1
                    remainingDue -= 1
                }
            } else if unchangedSet.contains(id) {
                if var previous = file.snapshot(for: id) {
                    try ensure(token)
                    previous.checkedAt = timing.now()
                    file.upsert(previous)
                    persist(token)
                    checked += 1
                    remainingDue -= 1
                } else if !fallbackIDs.contains(id) {
                    fallbackIDs.append(id)
                }
            }
        }
        return fallbackIDs
    }

    // swiftlint:disable:next function_parameter_count
    func runFallbackChecks(
        ids: [Int],
        followByID: [Int: SubscriptionScanFollow],
        clearSeenBySearch: Bool,
        remainingDue: inout Int,
        fetcher: any SubscriptionScanFetching,
        token: SubscriptionScanRun
    ) async throws {
        for id in ids {
            guard let follow = followByID[id] else { continue }
            try await checkpoint(token)
            if didRequest { try await pauseBetween(token) }
            try await checkpoint(token)
            try await checkOne(
                follow,
                fetcher: fetcher,
                clearSeenBySearch: clearSeenBySearch,
                token: token
            )
            didRequest = true
            checked += 1
            remainingDue -= 1
            refreshRemaining(dueLeft: remainingDue)
        }
    }

    func runSearchBatch(
        _ batch: AO3WorkUpdateSearch.Batch,
        fetcher: any SubscriptionScanFetching,
        token: SubscriptionScanRun
    ) async throws -> (results: [AO3WorkSummary], isTruncated: Bool)? {
        let started = timing.now()
        let page1: AO3SearchPage
        do {
            page1 = try await perform(token: token) { try await fetcher.searchWorkBatch(batch, page: 1) }
        } catch let error where Self.isFatalBatchError(error) {
            throw error
        } catch {
            return nil
        }
        try await checkpoint(token)
        recordSample(since: started)

        var results = page1.works
        var isTruncated = false
        // Live AO3 serves 20 works/page while a batch holds up to 25 IDs; fetch
        // page 2 only when more than one page matched and IDs remain unseen.
        let matchedOnPage1 = Set(page1.works.map(\.id)).intersection(batch.workIDs)
        if page1.totalPages > 1, matchedOnPage1.count < batch.workIDs.count {
            try await pauseBetween(token)
            try await checkpoint(token)
            let page2Started = timing.now()
            do {
                let page2 = try await perform(token: token) {
                    try await fetcher.searchWorkBatch(batch, page: 2)
                }
                try await checkpoint(token)
                recordSample(since: page2Started)
                results.append(contentsOf: page2.works)
                isTruncated = page1.totalPages > 2
            } catch let error where Self.isFatalBatchError(error) {
                throw error
            } catch {
                isTruncated = true
            }
        }
        return (results: results, isTruncated: isTruncated)
    }

    func recordFacts(
        _ facts: SubscriptionScanWorkFacts,
        for follow: SubscriptionScanFollow,
        seenBySearch: Bool?,
        token: SubscriptionScanRun
    ) throws {
        let previous = file.snapshot(for: follow.workID)
        var decision = SubscriptionScanJudge.decide(
            follow: follow,
            previous: previous,
            facts: facts,
            localPosted: library[follow.workID]?.postedChapters,
            now: timing.now(),
            nextUpdateUID: file.nextUpdateUID
        )
        if let seenBySearch {
            decision.snapshot.seenBySearch = seenBySearch
        }
        try ensure(token)
        file.upsert(decision.snapshot)
        file.nextUpdateUID = decision.nextUpdateUID
        file.restampSymbols(workID: follow.workID, from: facts)
        if let update = decision.update {
            file.updates.append(update)
            trimUpdates()
        }
        if persist(token), let insightsModelContainer {
            InsightsEventStore.recordScan(
                ao3WorkID: follow.workID, previous: previous?.chaptersPosted,
                localPosted: library[follow.workID]?.postedChapters, facts: facts,
                detectedAt: decision.snapshot.checkedAt, in: insightsModelContainer
            )
        }
    }
}

extension SubscriptionScanService {
    /// Not private: `AO3SparseWorkEnricherBatchTests` holds `AO3SparseWorkEnricher.stopsFallback` to this same set.
    static func isFatalBatchError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        guard let ao3 = error as? AO3Error else { return false }
        switch ao3 {
        case .maintenance, .forbidden, .authenticationRequired, .rateLimited:
            return true
        default:
            return false
        }
    }
}
