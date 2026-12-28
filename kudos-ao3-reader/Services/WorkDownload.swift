import Foundation
import SwiftData

/// Download / Remove Download follow what the reader chose to keep (owner,
/// 2026-10-01, reversing 2026-09-28's "follow the file"): a copy fetched only to
/// read a work is not a download, so that work offers Download — which, with
/// the file already here, keeps it at once. Download still fetches a missing
/// file. Remove Download only stops keeping it (owner, 2026-10-01: "only Delete
/// may remove an EPUB"), so the file stays and the work becomes a reading copy.
enum WorkDownload {
    enum Action: Equatable {
        /// Not kept: fetches the file if it is missing, then keeps it.
        case download
        /// Kept by Download (or "Keep works you read"), and nothing else is
        /// keeping it. Clears the keep; the file stays.
        case removeDownload
        /// On this device because a Keep-offline queue or collection holds it —
        /// removing the file there would only be fetched back.
        case keptBy(String)
    }

    /// Nil when there is nothing to offer: an imported work (no AO3 copy to
    /// fetch, and always kept), or one not on the device with no AO3 id.
    @MainActor
    static func action(for work: SavedWork) -> Action? {
        let hasFile = WorkReaderPreparation.hasReadableCopy(for: work)
        if work.ao3WorkID == nil, hasFile { return nil }
        if hasFile {
            if let holder = keeper(of: work) { return .keptBy(holder) }
            if work.isDownloaded { return .removeDownload }
            return .download
        }
        guard work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) != nil else { return nil }
        return .download
    }

    /// The first Keep-offline container holding this work, by name.
    static func keeper(of work: SavedWork) -> String? {
        if let queue = work.activeQueueMemberships.compactMap(\.queue)
            .first(where: { $0.kind != .smart && KeepOffline.queueKeeps($0.keepsWorksOffline) }) {
            return queue.displayName
        }
        return work.activeCollections
            .first { KeepOffline.collectionKeeps($0.keepsWorksOffline) }?
            .name
    }

    static func label(_ action: Action) -> (title: String, systemImage: String) {
        switch action {
        case .download: ("Download", WorkActionLabels.downloadEmptySymbol)
        case .removeDownload: ("Remove Download", "arrow.down.circle.badge.xmark")
        case let .keptBy(name): ("Kept Offline by \(name)", WorkActionLabels.downloadedSymbol)
        }
    }

    /// Download fetches the EPUB and keeps it; Remove Download clears the keep
    /// flag and leaves the file (only Delete removes one). `keptBy` does nothing.
    /// With a `queue`, Download goes through the app's `DownloadQueue`, whose
    /// banner shows it running and says if it failed; without one it fetches
    /// inline and throws.
    @MainActor
    static func perform(
        _ action: Action, on work: SavedWork, in context: ModelContext, queue: DownloadQueue? = nil,
        allowsWork: ((SavedWork) -> Bool)? = nil
    ) async throws {
        guard allowsWork?(work) ?? true else { return }
        switch action {
        case .download:
            let hasFile = WorkReaderPreparation.hasReadableCopy(for: work)
            // Phone test build: the queue only knows EPUB, which AO3 has turned
            // off, so Download reads the work's download menu instead, and marks the
            // work saved only once the copy is in.
            if AO3HTMLLibraryGate.isEnabled, !hasFile {
                try await downloadCopy(
                    for: work, in: context, queue: queue, marksSaved: true,
                    allowsWork: { allowsWork?($0) ?? true }
                )
                return
            }
            WorkLifecycle.setSaved(work, true, in: context)
            if hasFile {
                // Nothing to fetch; the ring still shows a short fill so the tap
                // reads as a download (owner, 2026-10-01: 0.7 s).
                queue?.showInstantDownload(for: work)
                return
            }
            if let queue {
                enqueue([work], in: context, queue: queue, allowsWork: allowsWork)
                return
            }
            try await WorkReaderPreparation.restoreReadableEPUB(
                for: work, in: context, allowsWork: { allowsWork?($0) ?? true }
            )
        case .removeDownload:
            WorkLifecycle.setSaved(work, false, in: context)
        case .keptBy:
            return
        }
    }

    @MainActor
    static func enqueue(
        _ works: [SavedWork], in context: ModelContext, queue: DownloadQueue,
        allowsWork: ((SavedWork) -> Bool)? = nil
    ) {
        let targets = works.filter { $0.modelContext != nil && (allowsWork?($0) ?? true) }
        let items = KeepOffline.downloadItems(for: targets)
        guard !items.isEmpty else { return }
        let byID = Dictionary(targets.compactMap { work in
            (work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL)).map { ($0, work) }
        }, uniquingKeysWith: { first, _ in first })
        queue.enqueue(items, into: context, allowsItem: allowsWork.map { allowsWork in
            { id in byID[id].map { $0.modelContext != nil && !$0.isPendingDeletion && allowsWork($0) } ?? false }
        })
    }

    // MARK: Bulk

    /// Remove Downloads when every selected work is downloaded (one a queue or
    /// collection keeps is skipped); otherwise Download, which keeps the rest and
    /// fetches only the missing ones.
    @MainActor
    static func bulkAction(for works: [SavedWork]) -> Action? {
        guard !works.isEmpty else { return nil }
        if works.allSatisfy(\.isDownloaded) {
            return works.contains { keeper(of: $0) == nil } ? .removeDownload : nil
        }
        return .download
    }

    static func bulkLabel(_ action: Action) -> (title: String, systemImage: String) {
        action == .removeDownload ? ("Remove Downloads", label(action).systemImage) : label(action)
    }

    // MARK: Phone test build (gate on)

    /// Works whose Download was tapped while another run was already fetching their copy.
    @MainActor private static var keepWhenDone: Set<UUID> = []

    /// One work's copy, from its download menu. Download leaves Finished and the
    /// shelf as they were. The ring shows it as an update download; a second tap
    /// while it runs does nothing. `marksSaved` saves the work once the copy is in.
    @MainActor
    static func downloadCopy(
        for work: SavedWork, in context: ModelContext, queue: DownloadQueue?,
        signedIn: Bool = true, marksSaved: Bool, requests: AO3DownloadPlan.Requests = .live,
        allowsWork: @escaping (SavedWork) -> Bool
    ) async throws {
        let token = UUID()
        // Captured once: the defer runs after an await, when the work may be deleted.
        let workUUID = work.id
        if let queue, !queue.beginUpdateDownload(for: workUUID, token: token) {
            // Already on its way (a bulk run, say, that wouldn't keep it): keep it when it lands.
            if marksSaved { keepWhenDone.insert(workUUID) }
            return
        }
        defer {
            queue?.endUpdateDownload(for: workUUID, token: token)
            keepWhenDone.remove(workUUID)
        }
        try await WorkReaderPreparation.restoreReadableEPUB(
            for: work, in: context, signedIn: signedIn, forReading: false, requests: requests,
            allowsWork: allowsWork
        )
        guard marksSaved || keepWhenDone.contains(workUUID),
              work.modelContext != nil, !work.isPendingDeletion, allowsWork(work) else { return }
        WorkLifecycle.setSaved(work, true, in: context)
    }

    /// A run over many works (DESIGN.md: no new bulk exception): anonymous, 2 s
    /// between works, and it stops when AO3 pushes back or the phone is offline.
    /// Returns how many copies were saved and whether the run stopped early.
    /// One run at a time, app-wide: a second tap while one runs would fetch the same
    /// works twice and break the gap between works.
    @MainActor private static var isRunningBulk = false
    @MainActor static var isRunningBulkDownloads: Bool { isRunningBulk }

    @MainActor
    @discardableResult
    static func downloadCopies(
        _ works: [SavedWork], in context: ModelContext, queue: DownloadQueue?,
        marksSaved: Bool, report: ActionToastCenter? = nil, requests: AO3DownloadPlan.Requests = .live,
        allowsWork: @escaping (SavedWork) -> Bool
    ) async -> (saved: Int, stoppedBy: Error?) {
        guard !isRunningBulk else {
            report?.showNotice("Downloads are already running. They go one work at a time.")
            return (0, nil)
        }
        isRunningBulk = true
        defer { isRunningBulk = false }
        // Its own task, so the accessory's Cancel can stop it wherever it was started.
        let run = Task {
            await runDownloadCopies(
                works, in: context, queue: queue, marksSaved: marksSaved, requests: requests,
                allowsWork: allowsWork,
                onWorkDone: { queue?.noteBulkWorkDone() }
            )
        }
        queue?.beginBulkRun(
            total: works.count,
            hiddenCount: { works.count(where: { $0.modelContext != nil && !allowsWork($0) }) },
            cancel: { run.cancel() }
        )
        let outcome = await withTaskCancellationHandler {
            await run.value
        } onCancel: {
            run.cancel()
        }
        queue?.endBulkRun()
        if outcome.stoppedBy is CancellationError, outcome.saved > 0 || outcome.failed > 0 {
            // No total: works hidden since the run started would be told by it.
            report?.showNotice(stoppedNotice(saved: outcome.saved, reason: "Cancelled."))
        } else if let stop = outcome.stoppedBy, !(stop is CancellationError) {
            report?.showNotice(stoppedNotice(saved: outcome.saved, reason: runStopReason(stop)))
        } else if outcome.stoppedBy == nil, outcome.failed > 0 {
            // Works skipped one by one (restricted, downloads off, a cut-off copy) are
            // otherwise silent. Works deleted, hidden or already downloading on their
            // own aren't counted as failures.
            var notice = failedNotice(saved: outcome.saved, failed: outcome.failed)
            if outcome.signInOnly {
                notice += " " + registeredWorksHint(
                    signedIn: AO3AuthWindows.shared.anySignedIn() != nil, count: outcome.failed
                )
            }
            report?.showNotice(notice)
        }
        return (outcome.saved, outcome.stoppedBy)
    }

    /// Why a run over many works stopped. A page that isn't a work, or refused
    /// downloads in a row, mean AO3 is likely checking traffic: signing in can't help
    /// a run, which is always anonymous.
    static func runStopReason(_ error: Error) -> String {
        switch error as? AO3DownloadPlan.PlanError {
        case .notAWorkPage?, .refused?:
            return "AO3 sent a page that wasn't a work (it may be checking traffic). Try again later."
        default:
            return (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
        }
    }

    nonisolated static func stoppedNotice(saved: Int, total: Int? = nil, reason: String) -> String {
        guard saved > 0 else { return "Downloads stopped. \(reason)" }
        let count = total.map { "\(saved) of \($0)" } ?? "\(saved)"
        let noun = (total ?? saved) == 1 ? "work" : "works"
        return "Downloads stopped: \(count) \(noun) downloaded. \(reason)"
    }

    nonisolated static func failedNotice(saved: Int, failed: Int) -> String {
        guard saved > 0 else {
            return failed == 1 ? "Couldn't download the work." : "Couldn't download any of the \(failed) works."
        }
        let missed = failed == 1 ? "1 couldn't be downloaded." : "\(failed) couldn't be downloaded."
        return "Downloaded \(saved) of \(saved + failed) works. " + missed
    }

    /// Works for registered users skip a run, which is anonymous.
    nonisolated static func registeredWorksHint(signedIn: Bool, count: Int = 2) -> String {
        if count == 1 {
            return signedIn
                ? "It's for registered users: download it from its Work Details."
                : "It's for registered users. Sign in, then download it from its Work Details."
        }
        return signedIn
            ? "They're for registered users: download them one at a time, from Work Details."
            : "They're for registered users. Sign in, then download them one at a time from Work Details."
    }

    /// The work is for registered users, so a signed-in download of it alone can work.
    nonisolated static func needsSignIn(_ error: Error) -> Bool {
        (error as? AO3Error) == .authenticationRequired
            || (error as? AO3DownloadPlan.PlanError) == .loginRequired
    }

    /// Past this many refused downloads in a row, the run stops: AO3 is likely sending
    /// a challenge page for every download, and each work costs two GETs.
    nonisolated static let bulkRefusalsInARowLimit = 2

    /// What a bulk run made, and what ended it early (nil when it reached the end).
    private struct CopiesOutcome {
        var saved: Int
        var failed: Int
        /// Every failure was a work for registered users.
        var signInOnly: Bool
        var stoppedBy: Error?
    }

    @MainActor
    private static func runDownloadCopies(
        _ works: [SavedWork], in context: ModelContext, queue: DownloadQueue?,
        marksSaved: Bool, requests: AO3DownloadPlan.Requests, allowsWork: @escaping (SavedWork) -> Bool,
        onWorkDone: () -> Void = {}
    ) async -> CopiesOutcome {
        var saved = 0
        var failed = 0
        var signInFailures = 0
        var refusalsInARow = 0
        var isFirst = true
        func outcome(_ stop: Error?) -> CopiesOutcome {
            CopiesOutcome(
                saved: saved, failed: failed,
                signInOnly: failed > 0 && signInFailures == failed, stoppedBy: stop
            )
        }
        for work in works {
            defer { onWorkDone() }
            guard allowsWork(work), work.modelContext != nil, !work.isPendingDeletion,
                  !WorkReaderPreparation.hasReadableCopy(for: work) else { continue }
            if !isFirst {
                do {
                    try await Task.sleep(nanoseconds: ReadingQueueService.preservationRequestPauseNanos)
                } catch {
                    return outcome(CancellationError())
                }
            }
            isFirst = false
            // The pause is long enough for a Read, a delete or a hide to land.
            guard allowsWork(work), work.modelContext != nil, !work.isPendingDeletion,
                  !WorkReaderPreparation.hasReadableCopy(for: work) else { continue }
            do {
                try await downloadCopy(
                    for: work, in: context, queue: queue, signedIn: false, marksSaved: marksSaved,
                    requests: requests, allowsWork: allowsWork
                )
                if WorkReaderPreparation.hasReadableCopy(for: work) { saved += 1 }
                refusalsInARow = 0
            } catch is CancellationError {
                // One work deleted or hidden mid-download skips that work only.
                if Task.isCancelled { return outcome(CancellationError()) }
            } catch is WorkDownloadHiddenError {
                // Hidden by the rating its page just showed: a skip, not a failure.
                continue
            } catch {
                guard bulkDownloadContinues(after: error) else { return outcome(error) }
                failed += 1
                if needsSignIn(error) { signInFailures += 1 }
                if case .refused? = error as? AO3DownloadPlan.PlanError {
                    refusalsInARow += 1
                    if refusalsInARow >= bulkRefusalsInARowLimit { return outcome(error) }
                } else {
                    refusalsInARow = 0
                }
            }
        }
        return outcome(nil)
    }

    /// A problem with one work skips that work, including a restricted work that AO3
    /// answers with its sign-in page. AO3 asking us to slow down, being
    /// down, refusing us (including a challenge page that is not a work page), or
    /// the phone being offline stops the whole run.
    nonisolated static func bulkDownloadContinues(after error: Error) -> Bool {
        switch error {
        case is CancellationError:
            return false
        case let ao3 as AO3Error:
            switch ao3 {
            case .rateLimited, .maintenance, .forbidden, .server, .network, .untrustedHost: return false
            case .notFound, .http, .parse, .authenticationRequired: return true
            }
        case let plan as AO3DownloadPlan.PlanError:
            // A restricted work only skips; any other page that isn't the work
            // (a challenge page) stops the run.
            return plan != .notAWorkPage
        case let install as AO3HTMLLibraryStore.InstallError:
            // A full disk fails every work the same way, two requests each.
            return install != .couldNotSave && install != .oldCopyAtRisk
        case let url as URLError:
            let stops: Set<URLError.Code> = [
                .notConnectedToInternet, .networkConnectionLost, .timedOut,
                .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed,
                .internationalRoamingOff, .cancelled, .secureConnectionFailed, .badServerResponse,
                .cannotLoadFromNetwork
            ]
            return !stops.contains(url.code)
        default:
            return true
        }
    }

    /// One at a time: the same AO3 endpoint per work, never a burst.
    @MainActor
    static func performBulk(
        _ action: Action, on works: [SavedWork], in context: ModelContext, queue: DownloadQueue? = nil,
        report: ActionToastCenter? = nil, allowsWork: ((SavedWork) -> Bool)? = nil
    ) async {
        if AO3HTMLLibraryGate.isEnabled, action == .download {
            let allowed: (SavedWork) -> Bool = { allowsWork?($0) ?? true }
            var toFetch: [SavedWork] = []
            for work in works where allowed(work) {
                if case .download = self.action(for: work), !WorkReaderPreparation.hasReadableCopy(for: work) {
                    toFetch.append(work)
                } else if self.action(for: work) != nil {
                    WorkLifecycle.setSaved(work, true, in: context)
                }
            }
            // Every work already had its copy: nothing to run, and nothing to report.
            guard !toFetch.isEmpty else { return }
            await downloadCopies(
                toFetch, in: context, queue: queue, marksSaved: true, report: report, allowsWork: allowed
            )
            return
        }
        for work in works {
            guard allowsWork?(work) ?? true, let own = self.action(for: work) else { continue }
            switch (action, own) {
            case (.download, .download), (.removeDownload, .removeDownload):
                try? await perform(own, on: work, in: context, queue: queue, allowsWork: allowsWork)
            case (.download, .removeDownload), (.download, .keptBy):
                WorkLifecycle.setSaved(work, true, in: context)
            default:
                continue
            }
        }
    }
}
