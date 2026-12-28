import Foundation
import OSLog
import SwiftData
import SwiftUI

/// Serially downloads several AO3 works (e.g. a whole series) and imports them,
/// reusing the already-serialized `AO3Client` so the network stays polite. Injected
/// at the app root; views enqueue work and the tab accessory shows progress.
@MainActor
@Observable
final class DownloadQueue {
    struct Item: Identifiable, Equatable {
        let id: Int // AO3 work id
        let title: String
        let sourceURL: URL?
        let isComplete: Bool
        let seriesURL: String
        var rating: String?
        var requiresOfflineQueue = false
        /// Insights D8: how the reader asked for this work, recorded once if the download
        /// creates the library copy. nil = the path does not know.
        var importSource: WorkImportSource?
        /// AO3's listing for a work not in the library yet, so its record gets an
        /// author and summary (the HTML path reads no EPUB metadata).
        var summary: AO3WorkSummary?
        var status: Status = .queued
        var startedAt: Date?
    }

    enum Status: Equatable { case queued, downloading, done, skipped, failed }

    private(set) var items: [Item] = []
    private(set) var isRunning = false
    /// Why the last run stopped early (pushback, offline), for one notice.
    private(set) var stopNotice: String?
    /// A bulk Download (`WorkDownload.downloadCopies`, phone test build) shown in this
    /// accessory too, with its count and Cancel.
    private(set) var bulkRun: (done: Int, total: Int)?
    @ObservationIgnored private var bulkCancel: (() -> Void)?
    /// How many of the bulk run's works privacy hides now: they leave its count.
    @ObservationIgnored private var bulkHiddenCount: (() -> Int)?

    func beginBulkRun(total: Int, hiddenCount: (() -> Int)? = nil, cancel: @escaping () -> Void) {
        bulkRun = (0, total)
        bulkHiddenCount = hiddenCount
        bulkCancel = cancel
    }

    func noteBulkWorkDone() {
        if let run = bulkRun { bulkRun = (min(run.done + 1, run.total), run.total) }
    }

    func endBulkRun() {
        bulkRun = nil
        bulkCancel = nil
        bulkHiddenCount = nil
    }

    var showsAccessory: Bool { isRunning || (bulkRun.map { $0.done < $0.total } ?? false) }
    /// While the run waits out AO3's 429 hold, when the hold ends.
    private(set) var holdingUntil: Date?
    /// Transfer ticks must not invalidate observers of the queue's items or activity.
    private var reportedFraction: Double?
    private var currentPrivacyTarget: WorkPrivacyTarget?
    @ObservationIgnored private var transferToken: UUID?
    /// Downloads of a work whose file was already here (`WorkDownload.perform`
    /// keeps it at once): when each one's short fill started, by `SavedWork.id`.
    private(set) var instantDownloads: [UUID: Date] = [:]

    /// An in-place chapter update. `enqueue` skips a work that already has its
    /// EPUB, so this is the only way the Resume circle's fraction moves.
    private var updateDownloads: [UUID: UpdateTrack] = [:]

    private struct UpdateTrack {
        var fraction: Double
        var startedAt: Date
        /// The `beginUpdateDownload` call that created this entry. A later
        /// `endUpdateDownload` removes the entry only when it presents this.
        var token: UUID
    }

    /// The fill a download with nothing to fetch still shows (owner, 2026-10-01).
    static let instantDuration: TimeInterval = 0.7

    /// Minimum gap between the start of one queued EPUB download and the next,
    /// matching series preservation's 2 s per work (`preservationRequestPauseNanos`).
    nonisolated static let batchStartSpacing: TimeInterval =
        TimeInterval(ReadingQueueService.preservationRequestPauseNanos) / 1_000_000_000

    typealias EPUBDownload = @MainActor (Int, @escaping @Sendable (Double) -> Void) async throws -> URL
    typealias AvailabilityVerifier = @MainActor (SavedWork, ModelContext) async -> Void
    typealias Clock = @MainActor () -> Date
    typealias Sleeper = @MainActor (TimeInterval) async throws -> Void

    /// The client's shared 429 hold as the queue sees it: the seconds left, and the wait
    /// for its end. A hold from any feature stops this queue, so a queue with its own
    /// downloader (tests) has its own hold too, and none unless it is given one.
    struct RateLimitHold: Sendable {
        var remaining: @Sendable () async -> TimeInterval?
        var waitOut: @Sendable () async throws -> Void

        static let live = RateLimitHold(
            remaining: { await AO3Client.shared.rateLimitHoldRemaining },
            waitOut: { try await AO3Client.shared.waitOutRateLimitHold() }
        )
        static let none = RateLimitHold(remaining: { nil }, waitOut: {})
    }

    @ObservationIgnored private let downloadEPUB: EPUBDownload
    /// Phone test build (gate on, no injected downloader): a work already in the
    /// library is fetched through AO3's download menu (EPUB, or HTML), since the EPUB
    /// link alone answers /404.
    @ObservationIgnored private let usesDownloadMenu: Bool
    /// The menu path's GETs (tests give their own).
    @ObservationIgnored private let menuRequests: AO3DownloadPlan.Requests
    @ObservationIgnored private let verifyAvailability: AvailabilityVerifier
    @ObservationIgnored private let now: Clock
    @ObservationIgnored private let sleep: Sleeper
    @ObservationIgnored private let rateLimitHold: RateLimitHold
    @ObservationIgnored private var lastDownloadStartedAt: Date?
    @ObservationIgnored private var spacingTask: Task<Void, Error>?
    /// The wait for AO3's 429 hold to end, so Cancel can stop it at once instead of
    /// leaving the run (and the accessory) up until the hold ends.
    @ObservationIgnored private var holdTask: Task<Void, Error>?
    /// Cancel was tapped while the current item was downloading: a 429 on it doesn't put
    /// it back in line, or the run would come back after the hold.
    @ObservationIgnored private var cancelledDuringItem = false

    init(
        downloadEPUB: EPUBDownload? = nil,
        verifyAvailability: @escaping AvailabilityVerifier = { work, context in
            // Anonymous: the queue runs over many works (DESIGN.md).
            await WorkAvailability.verify(work, in: context, signedIn: false)
        },
        now: @escaping Clock = { Date() },
        sleep: @escaping Sleeper = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        },
        rateLimitHold: RateLimitHold? = nil,
        menuRequests: AO3DownloadPlan.Requests? = nil
    ) {
        self.rateLimitHold = rateLimitHold ?? (downloadEPUB == nil && menuRequests == nil ? .live : .none)
        self.menuRequests = menuRequests ?? .live
        self.usesDownloadMenu = downloadEPUB == nil && AO3HTMLLibraryGate.isEnabled
        self.downloadEPUB = downloadEPUB ?? { workID, onProgress in
            try await AO3Client.shared.downloadEPUB(workID: workID, onProgress: onProgress)
        }
        self.verifyAvailability = verifyAvailability
        self.now = now
        self.sleep = sleep
    }

    private var context: ModelContext?
    private var itemPermissions: [Int: (Int) -> Bool] = [:]
    /// Works already in Recently Deleted when their download was asked for: only these
    /// come back with it. One deleted while it waits stays deleted, here and on every device.
    private var deletedWhenAsked: Set<Int> = []

    private func allowsItem(_ item: Item) -> Bool {
        itemPermissions[item.id]?(item.id) ?? true
    }

    private var visibleItems: [Item] { items.filter(allowsItem) }

    /// Works still to process (queued or in flight).
    var pendingCount: Int {
        visibleItems.count(where: { $0.status == .queued || $0.status == .downloading })
    }

    var finishedCount: Int {
        visibleItems.count - pendingCount
    }

    var total: Int {
        visibleItems.count
    }

    var failedCount: Int {
        visibleItems.count(where: { $0.status == .failed })
    }

    var isActive: Bool {
        pendingCount > 0
    }

    struct Feedback {
        let title: String
        let subtitle: String?
        fileprivate let finishedCount: Int
        fileprivate let totalCount: Int
        fileprivate let hasVisibleTransfer: Bool

        var accessibilityLabel: String {
            [title, subtitle].compactMap { $0 }.joined(separator: ", ")
        }
    }

    enum AccessoryProgress: Equatable {
        case indeterminate
        case fraction(Double)

        var accessibilityValue: String {
            guard case .fraction(let fraction) = self else { return "" }
            return fraction.formatted(.percent.precision(.fractionLength(0)))
        }
    }

    /// The stop notice, once: the app shows it and it is cleared.
    func takeStopNotice() -> String? {
        defer { stopNotice = nil }
        return stopNotice
    }

    func feedback(gate: PrivacyGate, privacyEnabled: Bool) -> Feedback? {
        if let queued = queueFeedback(gate: gate, privacyEnabled: privacyEnabled) { return queued }
        guard let bulkRun, bulkRun.done < bulkRun.total else { return nil }
        // As the queue's own count does: works hidden since the run started aren't told.
        let total = bulkRun.total - (bulkHiddenCount?() ?? 0)
        let done = min(bulkRun.done, total - 1)
        return Feedback(
            title: total > 0 ? "Downloading \(done + 1) of \(total)" : "Downloading",
            subtitle: "Paced for AO3",
            finishedCount: max(done, 0),
            totalCount: max(total, 1),
            hasVisibleTransfer: false
        )
    }

    private func queueFeedback(gate: PrivacyGate, privacyEnabled: Bool) -> Feedback? {
        let visible = visibleItems
        let finished = visible.count { $0.status != .queued && $0.status != .downloading }
        guard finished < visible.count else { return nil }
        let current = visible.first { $0.status == .downloading }
        let subtitle = current.flatMap { item -> String? in
            guard let target = currentPrivacyTarget,
                  WorkPresentationPrivacy.allows(target, gate: gate, enabled: privacyEnabled) else { return nil }
            return "\(item.title) · paced for AO3"
        }
        if current == nil, let holdingUntil {
            return Feedback(
                title: "Waiting for AO3",
                subtitle: Self.holdSubtitle(until: holdingUntil),
                finishedCount: finished,
                totalCount: visible.count,
                hasVisibleTransfer: false
            )
        }
        return Feedback(
            title: "Downloading \(finished + 1) of \(visible.count)",
            subtitle: subtitle,
            finishedCount: finished,
            totalCount: visible.count,
            hasVisibleTransfer: current != nil
        )
    }

    /// The wait's line: a clock time, which stays right while nothing redraws. No Int
    /// conversion, so a huge or infinite wait from AO3 can't trap.
    nonisolated static func holdSubtitle(until: Date, now: Date = Date()) -> String {
        let remaining = until.timeIntervalSince(now)
        guard remaining.isFinite, remaining <= 86_400 else { return "Try again later" }
        return remaining <= 60 ? "About a minute"
            : "Until \(until.formatted(date: .omitted, time: .shortened))"
    }

    func accessoryProgress(for feedback: Feedback) -> AccessoryProgress {
        guard feedback.hasVisibleTransfer, let reportedFraction else { return .indeterminate }
        return .fraction((Double(feedback.finishedCount) + reportedFraction) / Double(feedback.totalCount))
    }

    /// Enqueues works that aren't already queued and starts processing. A fresh run
    /// (nothing in flight) first clears the previous run's finished rows.
    func enqueue(_ newItems: [Item], into context: ModelContext, allowsItem: ((Int) -> Bool)? = nil) {
        self.context = context
        if !isRunning {
            items.removeAll()
            itemPermissions.removeAll()
            deletedWhenAsked.removeAll()
        }
        deletedWhenAsked.formUnion(Self.deletedWorkIDs(in: context).intersection(newItems.map(\.id)))
        for item in newItems {
            let status = items.first { $0.id == item.id }?.status
            if status == .queued || status == .downloading {
                // Either live request can authorize a shared download.
                if let prior = itemPermissions[item.id] {
                    itemPermissions[item.id] = allowsItem.map { next in { prior($0) || next($0) } }
                }
            } else {
                itemPermissions[item.id] = allowsItem
            }
        }
        Self.merge(newItems, into: &items)
        if !isRunning, !items.isEmpty {
            isRunning = true // set synchronously so a rapid second enqueue appends
            Task { await run() }
        }
    }

    private static func deletedWorkIDs(in context: ModelContext) -> Set<Int> {
        let deleted = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.isPendingDeletion })
        return Set(((try? context.fetch(deleted)) ?? []).compactMap {
            $0.ao3WorkID ?? WorkTags.ao3WorkID(from: $0.sourceURL)
        })
    }

    static func merge(_ newItems: [Item], into items: inout [Item]) {
        for item in newItems {
            guard let index = items.firstIndex(where: { $0.id == item.id }) else {
                items.append(item)
                continue
            }
            switch items[index].status {
            case .queued, .downloading:
                if !item.requiresOfflineQueue { items[index].requiresOfflineQueue = false }
                if items[index].summary == nil { items[index].summary = item.summary }
            case .done, .skipped, .failed:
                items.remove(at: index)
                items.append(item)
            }
        }
    }

    /// The short fill for a work whose file was already here.
    func showInstantDownload(for work: SavedWork) {
        let id = work.id
        instantDownloads[id] = Date()
        Task {
            try? await Task.sleep(for: .seconds(Self.instantDuration))
            instantDownloads[id] = nil
        }
    }

    /// Whether `work`'s progress ring should show a download right now.
    func isDownloading(_ work: SavedWork) -> Bool {
        instantDownloads[work.id] != nil
            || updateDownloads[work.id] != nil
            || activeItem(for: work) != nil
    }

    /// Starts the fraction the Resume update circle reads. Returns false when
    /// this work already has an update in flight, so a second view does not
    /// start another request. `token` identifies the entry this call created.
    /// `at` is the creep's origin; production passes the default.
    @discardableResult
    func beginUpdateDownload(for id: UUID, token: UUID, at now: Date = Date()) -> Bool {
        guard updateDownloads[id] == nil else { return false }
        updateDownloads[id] = UpdateTrack(fraction: 0, startedAt: now, token: token)
        return true
    }

    /// True while this work's copy is being downloaded or updated.
    func isDownloadingCopy(of id: UUID) -> Bool { updateDownloads[id] != nil }

    /// AO3's reported fraction, when the response includes a size. Ignored
    /// once the update has ended, so a late callback cannot revive it.
    func noteUpdateDownloadProgress(_ fraction: Double, for id: UUID) {
        guard var track = updateDownloads[id] else { return }
        track.fraction = max(track.fraction, fraction)
        updateDownloads[id] = track
    }

    /// Removes the entry only when `token` is the one `beginUpdateDownload`
    /// stored. The view that lost the race must not clear the winner, and a
    /// late end must not clear an update that started after this one finished.
    func endUpdateDownload(for id: UUID, token: UUID) {
        guard updateDownloads[id]?.token == token else { return }
        updateDownloads[id] = nil
    }

    /// The download fill for `work`'s ring at `now`, or nil when it is not
    /// downloading. A real download shows the larger of AO3's own progress and a
    /// floor that creeps toward 90%, so the ring moves while AO3 paces the
    /// request or sends no file size; it reaches 100% when the file is in.
    func downloadFraction(for work: SavedWork, at now: Date) -> Double? {
        if let update = updateDownloads[work.id] {
            return Self.creepingFraction(from: update.startedAt, reported: update.fraction, at: now)
        }
        if let start = instantDownloads[work.id] {
            return min(1, now.timeIntervalSince(start) / Self.instantDuration)
        }
        guard let item = activeItem(for: work) else { return nil }
        guard let start = item.startedAt else { return 0 }
        return Self.creepingFraction(from: start, reported: reportedFraction ?? 0, at: now)
    }

    /// Shared by a queue row and an in-place update: AO3's fraction, or a floor
    /// that creeps toward 90% while the size is unknown.
    private static func creepingFraction(from start: Date, reported: Double, at now: Date) -> Double {
        let creep = 0.9 * (1 - exp(-now.timeIntervalSince(start) / 4))
        return max(reported, creep)
    }

    /// The fill a cover bar or Resume ring draws while `work` is downloading,
    /// or nil when it is not. A missing queue fraction reads as full so the
    /// control does not sit empty. Callers that need the bar to move pass
    /// `TimelineView`'s date.
    func liveDownloadFraction(for work: SavedWork, at now: Date) -> Double? {
        guard isDownloading(work) else { return nil }
        return downloadFraction(for: work, at: now) ?? 1
    }

    private func activeItem(for work: SavedWork) -> Item? {
        guard let ao3ID = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) else { return nil }
        return items.first { $0.id == ao3ID && ($0.status == .queued || $0.status == .downloading) }
    }

    func rowStatus(for work: SavedWork) -> String? {
        guard let item = activeItem(for: work), allowsItem(item) else { return nil }
        return item.status == .downloading ? "Downloading" : "Waiting"
    }

    private func index(of id: Int) -> Int? {
        items.firstIndex(where: { $0.id == id })
    }

    private func setFraction(_ fraction: Double, for token: UUID) {
        // URLSession's Progress stays at zero when the server supplies no size.
        guard token == transferToken, fraction.isFinite, fraction > 0 else { return }
        reportedFraction = min(1, max(reportedFraction ?? 0, fraction))
    }

    /// Cancels everything still queued. A download already in flight finishes;
    /// any spacing wait before the next queued download stops at once.
    func cancel() {
        bulkCancel?()
        for item in items where item.status == .queued { itemPermissions[item.id] = nil }
        items.removeAll { $0.status == .queued }
        spacingTask?.cancel()
        spacingTask = nil
        holdTask?.cancel()
        holdTask = nil
        cancelledDuringItem = true
    }

    /// What an already-existing match means for a queued item — separated from
    /// `run()` so the decision is a plain function a test can call directly,
    /// rather than one only observable by letting the loop reach a real network
    /// fetch. A test that never exercises this is a test that cannot fail when
    /// this disposition is wrong, which is exactly how the ordinary-match branch
    /// stayed unconditional after the comment above it said otherwise.
    enum ExistingMatchDisposition: Equatable {
        /// No existing match (or none was looked up) — proceed to download.
        case download
        /// An existing match with no EPUB — proceed to download, filling it in.
        case downloadOverMissingEPUB
        /// An existing, undeleted match that already has its EPUB.
        case skip
        /// A Recently Deleted match with its EPUB still on disk — restore it
        /// rather than re-fetching.
        case restoreThenSkip
    }

    static func disposition(for existing: SavedWork?) -> ExistingMatchDisposition {
        guard let existing else { return .download }
        if !existing.isPendingDeletion {
            return existing.hasLocalCopy ? .skip : .downloadOverMissingEPUB
        }
        return existing.hasLocalCopy ? .restoreThenSkip : .downloadOverMissingEPUB
    }

    static func shouldProcess(_ item: Item, existing: SavedWork?) -> Bool {
        guard item.requiresOfflineQueue else { return true }
        guard let existing, existing.modelContext != nil, !existing.isPendingDeletion else { return false }
        return existing.activeQueueMemberships.contains { membership in
            membership.queue.map { KeepOffline.queueKeeps($0.keepsWorksOffline) } == true
        }
    }

    private func run() async {
        defer { isRunning = false }
        guard let context else { return }
        let batch = WorkIdentityBatch(in: context)
        defer { batch.stopTrackingChanges() }

        var requeuedAfterHold = Set<Int>()
        // As a bulk run: refused downloads in a row (a challenge page on every one) stop it.
        var refusalsInARow = 0
        // For the end notice: works that failed without stopping the run.
        var savedThisRun = 0
        var failedThisRun = 0
        var signInFailuresThisRun = 0
        while items.contains(where: { $0.status == .queued }) {
            // A 429 holds every request for a while. Wait it out rather than fail
            // each item that is left. The list can change while waiting (a cancel),
            // so the next item is looked up after the wait.
            if await !waitOutRateLimitHold() {
                if Task.isCancelled { break }
                // Cancel stopped the wait: anything queued since waits for the hold again.
                continue
            }
            guard let index = items.firstIndex(where: { $0.status == .queued }) else { break }
            let id = items[index].id
            guard canStartDownload(at: index, using: batch, in: context) else { continue }
            guard let activeIndex = await readyIndexAfterSpacing(for: id, using: batch, in: context) else {
                if Task.isCancelled { break }
                continue
            }
            let item = items[activeIndex]
            let token = UUID()
            let startedAt = now()
            lastDownloadStartedAt = startedAt
            transferToken = token
            cancelledDuringItem = false
            currentPrivacyTarget = .ao3Work(id: id, rating: item.rating ?? "", in: context)
            items[activeIndex].status = .downloading
            items[activeIndex].startedAt = startedAt
            defer {
                transferToken = nil
                reportedFraction = nil
                currentPrivacyTarget = nil
            }
            do {
                if usesDownloadMenu, let source = item.sourceURL {
                    if let existing = batch.existingWork(forSource: source), existing.modelContext != nil {
                        try await downloadFromMenu(existing, for: id, in: context)
                    } else {
                        try await downloadNewWorkFromMenu(item, source: source, in: context)
                    }
                    if let current = self.index(of: id) { items[current].status = .done }
                    savedThisRun += 1
                    refusalsInARow = 0
                    continue
                }
                let temp = try await downloadEPUB(id) { [weak self] fraction in
                    Task { @MainActor [weak self] in self?.setFraction(fraction, for: token) }
                }
                guard let current = self.index(of: id),
                      isStillWanted(
                          items[current], existing: item.sourceURL.flatMap { batch.existingWork(forSource: $0) }
                      ) else {
                    try? FileManager.default.removeItem(at: temp)
                    if let current = self.index(of: id) { items[current].status = .skipped }
                    continue
                }
                let saved = try await importEPUB(
                    temp, source: item.sourceURL,
                    isComplete: item.isComplete, seriesURL: item.seriesURL,
                    importSource: item.importSource,
                    verifyAvailability: false,
                    canImport: {
                        guard let liveIndex = self.index(of: id) else { return false }
                        return self.isStillWanted(
                            self.items[liveIndex],
                            existing: item.sourceURL.flatMap { batch.existingWork(forSource: $0) }
                        )
                    }, using: batch, into: context
                )
                // The imported copy may now carry a rating the queue didn't have when it started.
                if case .works(let works) = currentPrivacyTarget, let remote = works.first?.remote,
                   saved.modelContext != nil, !saved.isPendingDeletion {
                    currentPrivacyTarget = .work(CanonicalWork(local: saved, remote: remote))
                }
                if let current = self.index(of: id), allowsItem(items[current]),
                   saved.modelContext != nil, !saved.isPendingDeletion {
                    await verifyAvailability(saved, context)
                    if let live = self.index(of: id), allowsItem(items[live]),
                       saved.modelContext != nil, !saved.isPendingDeletion {
                        Self.finishImportedWork(saved, in: context)
                    }
                }
                // A beat at 100% before the ring hands back to reading progress.
                setFraction(1, for: token)
                try? await Task.sleep(for: .milliseconds(300))
                if let current = self.index(of: id) { items[current].status = .done }
                savedThisRun += 1
                refusalsInARow = 0
            } catch {
                if case AO3Error.rateLimited = error, await rateLimitHold.remaining() != nil,
                   !requeuedAfterHold.contains(id), let current = self.index(of: id) {
                    // Back in line once; the loop waits out the hold before trying
                    // again. A second 429 on the same item fails that item.
                    requeuedAfterHold.insert(id)
                    items[current].status = cancelledDuringItem ? .skipped : .queued
                    continue
                }
                // Hidden by the rating its page just showed is a skip, not a failure.
                let isSkip = error is CancellationError || error is WorkDownloadHiddenError
                if let current = self.index(of: id) { items[current].status = isSkip ? .skipped : .failed }
                if isSkip { continue }
                failedThisRun += 1
                if WorkDownload.needsSignIn(error) { signInFailuresThisRun += 1 }
                // The download-menu path stops the run when AO3 pushes back or the phone
                // is offline, as every run over many works does (DESIGN.md).
                if case .refused? = error as? AO3DownloadPlan.PlanError {
                    refusalsInARow += 1
                } else {
                    refusalsInARow = 0
                }
                let tooManyRefusals = refusalsInARow >= WorkDownload.bulkRefusalsInARowLimit
                if usesDownloadMenu, tooManyRefusals || !WorkDownload.bulkDownloadContinues(after: error) {
                    // The work that stopped the run, and every work still waiting that
                    // privacy still shows: a count must not tell how many are hidden.
                    var left = 1
                    for index in items.indices where items[index].status == .queued {
                        if allowsItem(items[index]) { left += 1 }
                        items[index].status = .skipped
                    }
                    let reason = WorkDownload.runStopReason(error)
                    let rest = left == 1 ? "1 work wasn't downloaded." : "\(left) works weren't downloaded."
                    stopNotice = "Downloads stopped. \(rest) \(reason)"
                    break
                }
                let reason = error.localizedDescription
                Log.library.error(
                    "Queue download \(id, privacy: .private(mask: .hash)) failed: \(reason, privacy: .private)"
                )
            }
        }
        // A run that didn't stop still says which works didn't come (they leave no
        // record behind, so nothing else would show it).
        if usesDownloadMenu, stopNotice == nil, failedThisRun > 0, !Task.isCancelled {
            stopNotice = WorkDownload.failedNotice(saved: savedThisRun, failed: failedThisRun)
            if signInFailuresThisRun == failedThisRun {
                stopNotice?.append(" " + WorkDownload.registeredWorksHint(
                    signedIn: AO3AuthWindows.shared.anySignedIn() != nil, count: failedThisRun
                ))
            }
        }
        Log.library.info("Download queue finished: \(self.finishedCount) processed, \(self.failedCount) failed")
    }

    /// The library record for a queued work that isn't in the library yet. Its copy
    /// comes from the download menu; a metadata fetch fills the rest afterwards.
    static func newRecord(for item: Item, source: URL, in context: ModelContext) -> SavedWork {
        let work = SavedWork(
            title: item.title, author: "", summary: item.summary?.summary ?? "",
            sourceURL: source.absoluteString
        )
        work.ao3WorkID = item.id
        work.isComplete = item.isComplete
        work.seriesURL = item.seriesURL
        work.ao3SeriesID = ReadingQueueService.ao3SeriesID(from: item.seriesURL)
        work.hasEPUB = false
        if let summary = item.summary {
            work.knownChapterCount = SavedWork.postedChapterCount(from: summary.chapters)
            ReadingQueueService.applyRemoteMetadata(summary, to: work)
        }
        if let rating = item.rating, !rating.isEmpty {
            work.rating = AO3LearnedRatings.shared.current(rating, forWorkID: item.id)
        }
        work.recordImportSource(item.importSource, at: Date())
        context.insert(work)
        context.saveBestEffort(reason: "Saving a queued work's record failed")
        return work
    }

    static func finishImportedWork(_ work: SavedWork, in context: ModelContext) {
        ReadingQueueService.normalize(work)
        if work.isQueuedForLater {
            work.metadataSyncStatus = work.ao3Unavailable ? .failed
                : (!work.workTagsFetched || work.needsAO3Refresh ? .incomplete : .complete)
        }
        context.saveBestEffort(reason: "Saving queued import status failed")
    }
}

private extension DownloadQueue {
    /// Waits for a 429 hold to end, if one is running. False when the wait was cancelled,
    /// or when a Cancel left nothing queued: the loop looks at the list again.
    func waitOutRateLimitHold() async -> Bool {
        guard let remaining = await rateLimitHold.remaining() else { return true }
        // A Cancel during that await leaves nothing to wait for.
        guard items.contains(where: { $0.status == .queued }) else { return false }
        holdingUntil = Date().addingTimeInterval(remaining)
        let waitOut = rateLimitHold.waitOut
        let hold = Task { try await waitOut() }
        holdTask = hold
        defer {
            holdingUntil = nil
            if holdTask == hold { holdTask = nil }
        }
        do {
            try await withTaskCancellationHandler {
                try await hold.value
            } onCancel: {
                hold.cancel()
            }
            return true
        } catch {
            return false
        }
    }

    /// A copy for a work already in the library, from AO3's download menu. Anonymous,
    /// like every run over many works (DESIGN.md).
    func downloadFromMenu(_ existing: SavedWork, for id: Int, in context: ModelContext) async throws {
        // A match in Recently Deleted comes back, as the EPUB import does,
        // rather than getting a second record beside it.
        var recordUndo = DownloadRecordUndo(existing: existing)
        if existing.isPendingDeletion { PreservedWorkService.restore(existing, in: context) }
        recordUndo.begin(existing, in: context)
        do {
            try await WorkReaderPreparation.restoreReadableEPUB(
                for: existing, in: context, signedIn: false, forReading: false, requests: menuRequests,
                allowsWork: { [weak self] work in
                    guard let self, let live = self.index(of: id) else { return false }
                    // Moved out of a keep-offline queue meanwhile: skip it.
                    return self.allowsItem(self.items[live])
                        && Self.shouldProcess(self.items[live], existing: work)
                }
            )
        } catch {
            // Back to Recently Deleted, with its own dates, if no copy came.
            recordUndo.undo(existing, in: context)
            throw error
        }
    }

    /// A work not in the library yet (a series download): a record first, then the same
    /// menu path, since the EPUB link alone answers /404.
    func downloadNewWorkFromMenu(_ item: Item, source: URL, in context: ModelContext) async throws {
        let id = item.id
        var recordUndo = DownloadRecordUndo(existing: nil)
        let saved = Self.newRecord(for: item, source: source, in: context)
        recordUndo.begin(saved, in: context)
        // Its page may show a newer rating than the listing: the accessory asks the record.
        let listed = AO3WorkSummary.subscription(id: id, title: "", authors: [])
        currentPrivacyTarget = .work(CanonicalWork(local: saved, remote: item.summary ?? listed))
        do {
            try await WorkReaderPreparation.restoreReadableEPUB(
                for: saved, in: context, signedIn: false, forReading: false, requests: menuRequests,
                allowsWork: { [weak self] _ in
                    guard let self, let live = self.index(of: id) else { return false }
                    return self.allowsItem(self.items[live])
                }
            )
        } catch {
            // The accessory must not ask a record that is about to go.
            currentPrivacyTarget = nil
            recordUndo.undo(saved, in: context)
            throw error
        }
        guard let current = index(of: id), allowsItem(items[current]),
              saved.modelContext != nil, !saved.isPendingDeletion else { return }
        await verifyAvailability(saved, context)
        if let live = index(of: id), allowsItem(items[live]),
           saved.modelContext != nil, !saved.isPendingDeletion {
            Self.finishImportedWork(saved, in: context)
        }
    }

    /// Asked when a work's turn comes and again before its copy goes in.
    private func isStillWanted(_ item: Item, existing: SavedWork?) -> Bool {
        guard allowsItem(item), Self.shouldProcess(item, existing: existing) else { return false }
        guard let existing, existing.modelContext != nil, existing.isPendingDeletion else { return true }
        return deletedWhenAsked.contains(item.id)
    }

    func canStartDownload(at index: Int, using batch: WorkIdentityBatch, in context: ModelContext) -> Bool {
        let item = items[index]
        let existing = item.sourceURL.flatMap { batch.existingWork(forSource: $0) }
        guard isStillWanted(item, existing: existing) else {
            items[index].status = .skipped
            return false
        }
        switch Self.disposition(for: existing) {
        case .download, .downloadOverMissingEPUB:
            return true
        case .skip:
            items[index].status = .skipped
            return false
        case .restoreThenSkip:
            if let existing { PreservedWorkService.restore(existing, in: context) }
            items[index].status = .skipped
            return false
        }
    }

    func readyIndexAfterSpacing(for id: Int, using batch: WorkIdentityBatch, in context: ModelContext) async -> Int? {
        if let lastStart = lastDownloadStartedAt {
            let remaining = Self.batchStartSpacing - max(0, now().timeIntervalSince(lastStart))
            if remaining > 0 {
                guard await waitForBatchSpacing(remaining) else { return nil }
                guard let liveIndex = index(of: id),
                      items[liveIndex].status == .queued,
                      canStartDownload(at: liveIndex, using: batch, in: context)
                else { return nil }
                return liveIndex
            }
        }
        guard let liveIndex = index(of: id), items[liveIndex].status == .queued else { return nil }
        return liveIndex
    }

    func waitForBatchSpacing(_ seconds: TimeInterval) async -> Bool {
        let sleep = self.sleep
        let task = Task { @MainActor in
            try Task.checkCancellation()
            try await sleep(seconds)
        }
        spacingTask = task
        defer {
            if spacingTask == task { spacingTask = nil }
        }
        do {
            try await task.value
            return true
        } catch {
            return false
        }
    }
}

/// The system tab accessory supplies the glass on iOS. The other platforms
/// keep their floating queue banner.
struct DownloadQueueProgressView: View {
    @Environment(DownloadQueue.self) private var queue
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true

    @ViewBuilder
    var body: some View {
        Group {
            if let feedback = queue.feedback(gate: gate, privacyEnabled: hideMature) {
                progress(feedback)
            }
        }
        #if !os(iOS)
        .animation(.snappy(duration: 0.25), value: queue.showsAccessory)
        #endif
    }

    private func progress(_ feedback: DownloadQueue.Feedback) -> some View {
        HStack(spacing: 10) {
            DownloadQueueAccessoryStatus(feedback: feedback)
            Spacer(minLength: 0)
            Button(action: queue.cancel) {
                Text("Cancel").frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.accentInk)
        }
        .padding(.horizontal, 12)
        #if !os(iOS)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        #endif
    }
}

private struct DownloadQueueAccessoryStatus: View {
    @Environment(DownloadQueue.self) private var queue
    @Environment(\.accentFill) private var accentFill
    let feedback: DownloadQueue.Feedback

    var body: some View {
        let progress = queue.accessoryProgress(for: feedback)
        HStack(spacing: 10) {
            Group {
                switch progress {
                case .indeterminate:
                    ProgressView().controlSize(.small).tint(accentFill)
                case .fraction(let fraction):
                    ZStack {
                        Circle().strokeBorder(accentFill.opacity(0.18), lineWidth: 2.5)
                        Circle().inset(by: 1.25)
                            .trim(from: 0, to: fraction)
                            .stroke(.accentFill, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                }
            }
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(feedback.title).font(.subheadline.weight(.medium))
                if let subtitle = feedback.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondaryInk)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(feedback.accessibilityLabel)
        .accessibilityValue(progress.accessibilityValue)
    }
}
