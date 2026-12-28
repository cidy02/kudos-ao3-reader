import SwiftData
import SwiftUI

enum LocalWorkDestination: Hashable {
    case reader(SavedWork, remote: AO3WorkSummary? = nil)
    /// The reader, then Read Aloud from its current position once the book is ready.
    case readerReadAloud(SavedWork)
    case detail(SavedWork, remote: AO3WorkSummary? = nil)
}

enum LocalWorkRowOpenMode {
    case detail
    case reader
}

struct LocalWorkDestinationView: View {
    let destination: LocalWorkDestination
    var onReaderOpen: (SavedWork) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @Environment(AppRouter.self) private var router
    /// Pairs with the card this was pushed from — see `WorkCardZoomTransition.swift`.
    @Environment(\.workCardTransitionNamespace) private var zoomNamespace
    /// Set once, on this view's genuine first `.onAppear` — never updated again, so a
    /// later re-appearance (e.g. Back from a pushed Author Profile revealing this view)
    /// is never mistaken for a fresh, possibly-spurious push.
    @State private var appearedAt: Date?

    /// The card this screen was opened from — the other half of the zoom pair. See
    /// `WorkZoomKey`: a raw `SavedWork.id` would never match a remote card's advertised
    /// source, since a remote card only ever knows the AO3 id.
    private var zoomKey: WorkZoomKey {
        switch destination {
        case let .reader(work, _), let .readerReadAloud(work), let .detail(work, _): work.pushedZoomKey
        }
    }

    var body: some View {
        Group {
            switch destination {
            case let .reader(work, remote):
                LocalWorkReaderDestination(work: work, remote: remote, onOpen: onReaderOpen)
            case let .readerReadAloud(work):
                LocalWorkReaderDestination(work: work, startsReadAloud: true, onOpen: onReaderOpen)
            case let .detail(work, remote):
                WorkDetailView(work: work, remote: remote)
            }
        }
        // On the *pushed view as a whole*, not inside the switch: the transition
        // describes this screen's own push, so a modifier buried on one branch of a
        // `Group` never registers it.
        .workCardZoomDestination(zoomKey, in: zoomNamespace)
        // Author byline taps can also activate the row NavigationLink. Dismiss must
        // be async — SwiftUI often ignores dismiss() inside the same navigation
        // transaction as the push (profile stayed buried until the user pressed Back).
        // Only the first appearance can be that spurious push, so only it sets
        // `appearedAt` / runs the check — a later re-appearance (Back from a child)
        // must never re-trigger it.
        .onAppear {
            if appearedAt == nil {
                appearedAt = Date()
                dismissIfAuthorBylineConflict()
            }
        }
        .onChange(of: router.cardNavigationSuppressed) { _, suppressed in
            if suppressed { dismissIfAuthorBylineConflict() }
        }
    }

    private func dismissIfAuthorBylineConflict() {
        guard router.shouldSuppressCardNavigation else { return }
        // Only a same-touch race at this view's own genuine push can make it the
        // spurious duplicate `cardNavigationSuppressed` guards against. Without this,
        // tapping this already-settled screen's own author byline flips the same
        // global flag and this handler dismissed the very screen the user is on.
        guard let appearedAt, Date().timeIntervalSince(appearedAt) < 0.5 else { return }
        Task { @MainActor in
            await Task.yield()
            guard router.shouldSuppressCardNavigation else { return }
            dismiss()
        }
    }
}

/// The reader for the copy that Read opens, kept until the reader leaves it: an Update
/// from inside the book can change which copy opens next, not the one on screen.
struct OpenedCopyReader: View {
    let work: SavedWork
    var remote: AO3WorkSummary?
    var startsReadAloud = false
    var opensContents = false
    /// A chapter link's chapter, in the EPUB and in the HTML copy.
    var initialSpineIndex: Int?
    var startChapter: Int?
    @State private var shown: WorkReaderPreparation.Copy?

    var body: some View {
        if WorkReaderPreparation.copyToRead(for: work, shown: shown) == .html {
            HTMLReaderView(
                work: work, remote: remote, requestedReadAloud: startsReadAloud,
                opensContents: opensContents, startChapter: startChapter
            )
            .onAppear { shown = .html }
        } else {
            BookReaderView(
                work: work, startsReadAloud: startsReadAloud, initialSpineIndex: initialSpineIndex, remote: remote
            )
            .onAppear { shown = .epub }
        }
    }
}

private struct LocalWorkReaderDestination: View {
    let work: SavedWork
    var remote: AO3WorkSummary?
    var startsReadAloud = false
    let onOpen: (SavedWork) -> Void

    @Environment(\.modelContext) private var context
    @State private var phase: Phase = .opening
    @State private var didPrepare = false
    /// Counts cancelled opens, so the page tries again if it is still wanted.
    @State private var retries = 0
    @State private var shown: WorkReaderPreparation.Copy?

    private enum Phase: Equatable {
        case opening
        case restoring
        case failed(String)
    }

    var body: some View {
        // A copy that arrived elsewhere (from Work Details, after this open failed) takes
        // over the failure page; HTML copies live outside the model, so ask for them.
        _ = AO3HTMLLibraryActivity.shared.revision
        return Group {
            // Dropped while this page waited behind the download that made it, which got no
            // copy. Nothing may read it now: reading a deleted model is a crash.
            switch work.modelContext == nil ? nil : WorkReaderPreparation.copyToRead(for: work, shown: shown) {
            case .epub:
                BookReaderView(work: work, startsReadAloud: startsReadAloud, remote: remote)
                    .onAppear {
                        shown = .epub
                        onOpen(work)
                    }
            case .html:
                HTMLReaderView(work: work, remote: remote, requestedReadAloud: startsReadAloud)
                    .onAppear {
                        shown = .html
                        onOpen(work)
                    }
            case nil where work.modelContext == nil:
                droppedView
            case nil:
                restorationView.workPrivacyBoundary(.work(CanonicalWork(local: work, remote: remote)))
            }
        }
        .task(id: "\(canPrepare)|\(retries)") { if canPrepare { await prepareForReading() } }
        .holdsWorkRecords([work])
    }

    private var privacy = WorkPresentationPrivacy()
    private var canPrepare: Bool {
        work.modelContext != nil && privacy.allows(.work(CanonicalWork(local: work, remote: remote)))
    }

    private var droppedView: some View {
        ContentUnavailableView(
            "Couldn't Open Reader", systemImage: "exclamationmark.triangle",
            description: Text("The download didn't finish, so the work isn't in your library. Go back and try again.")
        )
    }

    @ViewBuilder
    private var restorationView: some View {
        switch phase {
        case .opening, .restoring:
            // Same themed page skeleton as Readium's open path — never
            // `.systemBackground`, which flashes Light/Dark under Sepia/OLED.
            ReaderOpeningSkeleton(
                accessibilityLabel: phase == .restoring ? "Downloading work" : "Opening"
            )
        case let .failed(message):
            ContentUnavailableView {
                Label("Couldn't Open Reader", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                NavigationLink(value: LocalWorkDestination.detail(work, remote: remote)) {
                    Label("Work Details", systemImage: "info.circle")
                }
            }
        }
    }

    @MainActor
    private func prepareForReading() async {
        guard !didPrepare else { return }
        didPrepare = true
        onOpen(work)
        if AO3HTMLLibraryStore.hasReadableHTML(for: work), !WorkReaderPreparation.hasReadableEPUB(for: work) {
            return
        }
        guard !WorkReaderPreparation.hasReadableEPUB(for: work) else {
            if work.chapterWordCountsJSON.isEmpty {
                Task {
                    await AO3EPUBChapterWordCounter.populate(for: work)
                    context.saveBestEffort(reason: "Saving chapter word counts failed")
                }
            }
            return
        }
        phase = .restoring

        do {
            try await WorkReaderPreparation.restoreReadableEPUB(for: work, in: context)
            phase = .opening
        } catch is CancellationError {
            didPrepare = false
            // Hidden and shown again while the download ran: the second try saw this one
            // still at work and left it to it.
            if Task.isCancelled { retries += 1 }
            // The view's own task ending is silent. A download that stopped by itself
            // (a sign-out, say) says so, or the page would wait forever.
            phase = Task.isCancelled
                ? .opening : .failed("The download stopped before it finished. Try opening the work again.")
        } catch {
            phase = .failed(WorkCardActionError.message(for: error))
        }
    }
}

/// Pushed when a card for a work the library does not have yet should *read* it:
/// import it from AO3 first, then open the reader.
///
/// The Account tab's lists (bookmarks, subscriptions, the account works lists) are the
/// caller. A card there was a route to Work Details, which meant reading something you
/// had bookmarked took two screens and a second decision; tapping the card now does the
/// obvious thing instead. Importing on tap is a real side effect — the work joins the
/// library — but that is what "open this" has to mean for a work stored on AO3.
struct RemoteWorkReaderRoute: Hashable {
    let work: AO3WorkSummary
}

/// Resolves `RemoteWorkReaderRoute` to a local work, then hands off to the same reader
/// destination a local card uses, so restore/skeleton/failure behaviour is shared
/// rather than reimplemented for remote works.
struct RemoteWorkReaderDestination: View {
    let summary: AO3WorkSummary

    private var privacy = WorkPresentationPrivacy()
    @Environment(\.modelContext) private var context
    @Environment(\.queueMembershipOrigin) private var queueOrigin
    @State private var resolved: SavedWork?
    @State private var failure: String?

    var body: some View {
        Group {
            if let resolved, resolved.modelContext != nil {
                LocalWorkDestinationView(destination: .reader(resolved, remote: summary))
            } else if let failure = failure ?? (resolved == nil ? nil : Self.droppedMessage) {
                ContentUnavailableView {
                    Label("Couldn't Open Work", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    NavigationLink(value: summary) {
                        Label("Work Details", systemImage: "info.circle")
                    }
                }
                // Back from Work Details, where the work may have been downloaded.
                .onAppear {
                    guard mayResolve, let work = existingWork(forSource: summary.workURL, in: context),
                          !work.isPendingDeletion, WorkReaderPreparation.hasReadableCopy(for: work) else { return }
                    self.failure = nil
                    resolved = work
                }
            } else {
                // Same themed skeleton a local open / restore shows, so import,
                // restore, and Readium open hand off without a theme flash.
                ReaderOpeningSkeleton(accessibilityLabel: "Downloading work")
            }
        }
        .task(id: mayResolve) { if mayResolve { await resolve() } }
        .workPrivacyBoundary(privacyTarget)
    }

    /// The record went while this page waited behind the download that made it.
    private static let droppedMessage = "The download didn't finish. Try opening the work again."

    private var privacyTarget: WorkPrivacyTarget {
        let shown = resolved?.modelContext == nil ? nil : resolved
        let local = shown ?? existingWork(forSource: summary.workURL, in: context)
        return .work(CanonicalWork(local: local?.isPendingDeletion == true ? nil : local, remote: summary))
    }

    private var mayResolve: Bool {
        privacy.allows(privacyTarget)
    }

    @MainActor
    private func resolve() async {
        guard resolved == nil, failure == nil else { return }
        do {
            // Reuses the queue's importer, so a work opened this way is indexed,
            // deduplicated against an existing copy, and preserved exactly like one
            // added through any other path.
            if AO3HTMLLibraryGate.isEnabled {
                // Phone test build: make the library record from the listing, then let
                // the reader destination read AO3's download menu and save EPUB or HTML.
                var recordUndo = DownloadRecordUndo(
                    existing: ReadingQueueService.existingWork(for: summary, in: context)
                )
                let work = try ReadingQueueService.ensureLocalMetadata(
                    for: summary, importSource: WorkImportSource(origin: queueOrigin), origin: queueOrigin, in: context
                )
                recordUndo.begin(work, in: context)
                // A record this open made, or brought back from Recently Deleted, gets its
                // copy here first, so a failed or abandoned download leaves no record
                // behind (one from Recently Deleted goes back there with its own dates).
                if recordUndo.changedLibrary, !WorkReaderPreparation.hasReadableCopy(for: work) {
                    do {
                        try await WorkReaderPreparation.restoreReadableEPUB(for: work, in: context)
                    } catch {
                        recordUndo.undo(work, in: context)
                        throw error
                    }
                }
                resolved = work
                return
            }
            resolved = try await ReadingQueueService.resolveLocalWork(
                for: summary, importSource: WorkImportSource(origin: queueOrigin), origin: queueOrigin, in: context
            )
        } catch is CancellationError {
            // The view's own task ending is silent; a download that stopped by itself
            // says so, or the skeleton would wait forever.
            if !Task.isCancelled {
                failure = "The download stopped before it finished. Try opening the work again."
            }
            return
        } catch {
            failure = WorkCardActionError.message(for: error)
        }
    }
}

/// A compact work card's tap: open the work.
///
/// One rule app-wide, not a per-screen choice — a card in a carousel, on the Account
/// tab, or on an author profile all do the same thing, and the ⓘ in the corner is how
/// you get to Work Details from any of them. A remote work is imported on the way.
///
/// Note the concrete types. An earlier version returned an `AnyHashable` so one
/// `NavigationLink` could cover both a detail and a reader destination, and every card
/// stopped opening: `navigationDestination(for:)` matches on the value's **static**
/// type, so an erased value matches nothing and the tap silently does nothing.
enum WorkCardTap {
    static func destination(for work: SavedWork) -> LocalWorkDestination { .reader(work) }
    static func destination(for remote: AO3WorkSummary) -> RemoteWorkReaderRoute {
        RemoteWorkReaderRoute(work: remote)
    }
}

/// Label/icon pairs for work-lifecycle toggles duplicated across card context
/// menus, work detail, and the bulk-action bar.
enum WorkActionLabels {
    static func finished(isFinished: Bool) -> (title: String, systemImage: String) {
        isFinished
            ? ("Mark as Still Reading", "arrow.uturn.backward.circle")
            : ("Mark as Finished", "checkmark.circle")
    }

    /// Clock — not bookmark. Bookmark is reserved for AO3 bookmarks; Download
    /// (permanent EPUB retention) uses the arrow.down.circle family.
    static func savedForLater(isQueued: Bool) -> (title: String, systemImage: String) {
        isQueued
            ? ("Remove from Want to Read", "clock.badge.xmark")
            : ("Want to Read", "clock")
    }

    /// Filled clock for "this *is* Saved for Later" states (queue glyph, badges).
    static let savedForLaterSymbol = "clock.fill"
    /// Outline clock for empty/idle Saved for Later affordances.
    static let savedForLaterEmptySymbol = "clock"

    static func favorite(isFavorite: Bool) -> (title: String, systemImage: String) {
        isFavorite
            ? ("Unfavorite", "star.slash")
            : ("Favorite", "star")
    }

    /// "Downloaded" keeps a work's EPUB from ever being freed. Distinct from Delete
    /// (removes the work) and from Saved for Later (the reading queue). Bookmark is
    /// reserved for AO3 bookmarks.
    static func saved(isSaved: Bool) -> (title: String, systemImage: String) {
        isSaved
            ? ("Remove Download", "arrow.down.circle.badge.xmark")
            : ("Download", "arrow.down.circle")
    }

    /// Filled download mark for "this *is* kept offline" badges/state chips.
    static let downloadedSymbol = "arrow.down.circle.fill"
    /// Outline download mark for empty/idle Download affordances.
    static let downloadEmptySymbol = "arrow.down.circle"
}

enum WorkReaderPreparation {
    @MainActor
    /// False for a work whose reader opens its HTML copy instead (its EPUB stays).
    static func hasReadableEPUB(for work: SavedWork) -> Bool {
        // A chosen HTML copy that can't be read (emptied) gives way to the EPUB.
        work.hasEPUB && FileManager.default.fileExists(atPath: work.fileURL.path)
            && !(AO3HTMLLibraryStore.opensHTML(forWorkID: work.id) && AO3HTMLLibraryStore.hasReadableHTML(for: work))
    }

    /// An EPUB, or (phone test build, gate on) a saved HTML download.
    @MainActor
    static func hasReadableCopy(for work: SavedWork) -> Bool {
        hasReadableEPUB(for: work) || AO3HTMLLibraryStore.hasReadableHTML(for: work)
    }

    enum Copy { case epub, html }

    /// The copy a reader shows. The one on screen (`shown`) stays while its file is there: an
    /// Update that ends meanwhile can change which one Read opens next.
    @MainActor
    static func copyToRead(for work: SavedWork, shown: Copy?) -> Copy? {
        let hasHTML = AO3HTMLLibraryStore.hasReadableHTML(for: work)
        if shown == .html, hasHTML { return .html }
        if shown == .epub, work.hasEPUB, FileManager.default.fileExists(atPath: work.fileURL.path) { return .epub }
        if hasReadableEPUB(for: work) { return .epub }
        return hasHTML ? .html : nil
    }

    /// Works whose download-menu fetch is running, with the callers waiting on it.
    /// A second tap (Home and Work Details, or a bulk run) waits for the first
    /// instead of sending a second request for the same work.
    @MainActor private static var restoresInFlight: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    @MainActor static func isFetchingCopy(forWorkID id: UUID) -> Bool { restoresInFlight[id] != nil }

    @MainActor
    static func restoreReadableEPUB(
        for work: SavedWork,
        in context: ModelContext,
        downloadEPUB: ((Int) async throws -> URL)? = nil,
        signedIn: Bool = true,
        forReading: Bool = true,
        replacesHTMLCopy: Bool = false,
        requests: AO3DownloadPlan.Requests = .live,
        allowsWork: (SavedWork) -> Bool = { _ in true }
    ) async throws {
        guard allowsWork(work) else { throw CancellationError() }
        guard let id = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) else {
            throw WorkReaderPreparationError.missingAO3ID
        }

        // Phone test build: read AO3's download menu and take EPUB or HTML. An
        // injected `downloadEPUB` (tests) keeps the EPUB-only path and never reaches AO3.
        if AO3HTMLLibraryGate.isEnabled, downloadEPUB == nil {
            let workUUID = work.id
            var waited = false
            while restoresInFlight[workUUID] != nil {
                waited = true
                await withCheckedContinuation { restoresInFlight[workUUID, default: []].append($0) }
            }
            if waited {
                try Task.checkCancellation()
                guard work.modelContext != nil, !work.isPendingDeletion, allowsWork(work) else {
                    throw CancellationError()
                }
                // An Update that waited goes on to fetch its newer copy.
                if hasReadableCopy(for: work), !replacesHTMLCopy {
                    // A Read that waited behind a Download still starts the work again.
                    if forReading, work.isFinished {
                        work.isFinished = false
                        work.markModified()
                        try context.save()
                    }
                    return
                }
            }
            // A copy that landed while this one waited (an EPUB from a Read, or HTML).
            // Update on an HTML copy fetches the newer one over it.
            let replacing = replacesHTMLCopy && !hasReadableEPUB(for: work)
            if hasReadableCopy(for: work), !replacing { return }
            restoresInFlight[workUUID] = []
            defer { restoresInFlight.removeValue(forKey: workUUID)?.forEach { $0.resume() } }
            // `signedIn: false` (bulk) keeps a run of many works off the account.
            let ratingBefore = work.rating
            let acquired: AO3DownloadPlan.Acquired
            do {
                acquired = try await AO3DownloadPlan.acquire(
                    workID: id, auth: signedIn ? AO3AuthWindows.shared.anySignedIn() : nil,
                    fetchWorkPage: requests.workPage, downloadHTML: requests.html, downloadEPUB: requests.epub,
                    prefersHTML: replacing,
                    onTrustedRating: { saveTrustedRating($0, for: work, ao3ID: id, in: context) },
                    stillAllowed: { allowsWork(work) }
                )
            } catch is CancellationError where work.modelContext != nil && !allowsWork(work) {
                // Hidden by the rating AO3 just showed: only a changed rating is "rated up".
                throw work.rating != ratingBefore ? WorkDownloadHiddenError.ratedUp : CancellationError()
            }
            guard work.modelContext != nil, !work.isPendingDeletion else {
                if case let .epub(temp) = acquired { try? FileManager.default.removeItem(at: temp) }
                throw CancellationError()
            }
            guard allowsWork(work) else {
                if case let .epub(temp) = acquired { try? FileManager.default.removeItem(at: temp) }
                // Hidden now. Only a changed rating means AO3 rated it up; any other
                // reason (a setting, a removed queue item) is a quiet stop.
                throw work.rating != ratingBefore ? WorkDownloadHiddenError.ratedUp : CancellationError()
            }
            switch acquired {
            case let .epub(temp):
                // An HTML copy read here already stays the one that opens: the EPUB
                // (AO3 sent no HTML this time) shows in the copy menu instead.
                let readsHTML = AO3HTMLLibraryStore.hasReadableHTML(for: work)
                    && AO3HTMLLibraryStore.hasProgress(forWorkID: workUUID)
                try await installRestoredEPUB(temp, for: work, in: context, forReading: forReading)
                if readsHTML, work.modelContext != nil {
                    AO3HTMLLibraryStore.setOpensHTML(true, forWorkID: workUUID)
                }
            case let .html(data, updatedAt):
                let hadCopy = AO3HTMLLibraryStore.hasCopy(forWorkID: workUUID)
                let hadEPUBFile = work.hasEPUB && FileManager.default.fileExists(atPath: work.fileURL.path)
                let chapterCount = try await AO3HTMLLibraryStore.install(
                    data, updatedAt: updatedAt, for: work, seedingFromChapters: epubChapterCount(of: work)
                )
                // Deleted or hidden while the file was written: take a new copy back out.
                // A copy that was already there (Update) stays with a work in Recently
                // Deleted, as any copy does, so Restore brings it back.
                guard work.modelContext != nil, !work.isPendingDeletion, allowsWork(work) else {
                    if !hadCopy || work.modelContext == nil { AO3HTMLLibraryStore.removeCopy(forWorkID: workUUID) }
                    throw CancellationError()
                }
                // With no EPUB, this copy is the one that opens from now on: an EPUB that
                // arrives later (Folder Sync, a restored backup) shows in the copy menu
                // instead of taking over the reader and its place.
                if !hadEPUBFile { AO3HTMLLibraryStore.setOpensHTML(true, forWorkID: workUUID) }
                // Download (not Read) leaves Finished as it is.
                if forReading { work.isFinished = false }
                // The copy holds the chapters it has: no "new chapters" for those. A work
                // that came without a count (an update mail) starts with this one.
                work.noteHTMLChapters(chapterCount)
                // As an EPUB import does: the first copy's date. A first HTML copy of a work
                // whose EPUB was freed counts as a new download: that date syncs, and it is
                // how another device knows the work may be read here (Clear Reading History).
                let firstHTML = LocalDataClearDialogs.firstHTMLDownloads
                if !hadCopy, !hadEPUBFile, (work.downloadedAt ?? .distantPast) < firstHTML {
                    work.downloadedAt = Date()
                } else if work.downloadedAt == nil {
                    work.downloadedAt = Date()
                }
                // The queue's preservation status stays as it is: it describes the
                // EPUB, and this build adds no HTML state to the store. The copy is in
                // place, so a failed save (a full disk) doesn't make the download fail.
                work.markModified()
                context.saveBestEffort(reason: "Saving after an HTML download failed")
            }
            // A trusted download menu means the work is on AO3.
            WorkAvailability.record(.present, on: work, in: context)
            return
        }

        let temp = try await fetchedEPUB(id, downloadEPUB: downloadEPUB, onProgress: nil)
        guard work.modelContext != nil, !work.isPendingDeletion, allowsWork(work) else {
            try? FileManager.default.removeItem(at: temp)
            throw CancellationError()
        }
        try await installRestoredEPUB(temp, for: work, in: context, forReading: forReading)
    }

    /// DESIGN.md: the rating comes from the page just verified, not the row, so a work
    /// rated up on AO3 is hidden before its copy can open. Written as soon as the page is
    /// read, so a download that then fails still keeps it, and to every record of the
    /// work, so a second copy doesn't go on showing it. A blank rating is never written:
    /// this build has no unverified-rating flag, and blank would hide less than a known
    /// adult rating.
    @MainActor
    private static func saveTrustedRating(
        _ rating: String, for work: SavedWork, ao3ID id: Int, in context: ModelContext
    ) {
        guard !rating.isEmpty else { return }
        let target: Int? = id
        let sameWork = FetchDescriptor<SavedWork>(predicate: #Predicate<SavedWork> { $0.ao3WorkID == target })
        let twins = (try? context.fetch(sameWork)) ?? []
        var changed = false
        for record in [work] + twins
            where record.modelContext != nil && !record.isPendingDeletion && record.rating != rating {
            record.rating = rating
            record.markModified()
            changed = true
        }
        if changed { context.saveBestEffort(reason: "Saving a work's rating from AO3 failed") }
    }

    @MainActor
    private static func installRestoredEPUB(
        _ temp: URL, for work: SavedWork, in context: ModelContext, forReading: Bool = true
    ) async throws {
        do {
            try ReadingQueueService.replaceEPUB(for: work, with: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
        work.hasEPUB = true
        if forReading { work.isFinished = false }
        if work.isQueuedForLater {
            work.epubPreservationStatus = .preserved
            work.preservedAt = Date()
        }
        // Read starts the fresh copy at the beginning. A download that isn't a Read
        // (Download, Keep offline, Want to Read) keeps a place synced from another device.
        if forReading {
            work.lastSpineIndex = 0
            // The intra-chapter fraction pairs with the spine index — clear both so
            // the fresh copy doesn't restore mid-chapter-one from a stale fraction.
            work.lastScrollFraction = 0
            work.legacyReaderProgress = nil
        }
        await AO3EPUBChapterWordCounter.populate(for: work)
        // As an EPUB import does, and as the HTML branch does: the first copy's date.
        if AO3HTMLLibraryGate.isEnabled, work.downloadedAt == nil { work.downloadedAt = Date() }
        work.markModified()
        try context.save()
    }

    /// Replaces the EPUB when AO3 has posted chapters this copy has not taken.
    /// Reading position stays. A missing file is `restoreReadableEPUB`, which
    /// restarts the work, so this returns without downloading when the copy
    /// is not readable. A file freed or swept while AO3 is sending is left
    /// for the normal Download path. A failed download throws before
    /// `replaceEPUB`. `replaceEPUB` validates the package before it touches
    /// the installed file, and a throw from that replace removes the temp.
    /// True when the new chapters came as an HTML copy (phone test build).
    @MainActor
    @discardableResult
    static func updateDownloadedEPUB(
        for work: SavedWork,
        in context: ModelContext,
        downloadEPUB: ((Int) async throws -> URL)? = nil,
        requests: AO3DownloadPlan.Requests = .live,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Bool {
        guard work.modelContext != nil, work.hasUpdate, hasReadableEPUB(for: work) else { return false }
        guard let id = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) else {
            throw WorkReaderPreparationError.missingAO3ID
        }

        let temp: URL
        if AO3HTMLLibraryGate.isEnabled, downloadEPUB == nil {
            // Phone test build: the EPUB link alone answers /404, so read the menu.
            // An HTML-only answer brings the new chapters as an HTML copy, which the
            // reader opens from then on; the EPUB and its highlights stay (owner, Dec 25).
            let acquired = try await AO3DownloadPlan.acquire(
                workID: id, auth: AO3AuthWindows.shared.anySignedIn(),
                fetchWorkPage: requests.workPage, downloadHTML: requests.html, downloadEPUB: requests.epub,
                onTrustedRating: { saveTrustedRating($0, for: work, ao3ID: id, in: context) }
            )
            switch acquired {
            case let .epub(url): temp = url
            case let .html(data, updatedAt):
                onProgress?(1)
                try await switchToHTMLCopy(data, updatedAt: updatedAt, for: work, ao3ID: id, in: context)
                return true
            }
            onProgress?(1)
        } else {
            temp = try await fetchedEPUB(id, downloadEPUB: downloadEPUB, onProgress: onProgress)
        }
        // The installed file is still the previous copy. Drop the temp if the
        // record was deleted, or the file was freed or swept, while AO3 was
        // sending. Do not touch the copy. A freed work gets new chapters
        // through the normal Download path.
        guard work.modelContext != nil, !work.isPendingDeletion, hasReadableEPUB(for: work) else {
            try? FileManager.default.removeItem(at: temp)
            return false
        }
        do {
            try ReadingQueueService.replaceEPUB(for: work, with: temp)
        } catch {
            // Invalid package, or replaceItemAt failing, must not leave the
            // temp behind. Success has already moved it into place.
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
        let observationWorkID = InsightsEventIdentity.ao3ID(for: work) == id ? work.id : nil
        let previous = work.knownChapterCount
        let posted = work.postedChapterCount
        work.knownChapterCount = posted
        if work.isQueuedForLater {
            work.epubPreservationStatus = .preserved
            work.preservedAt = Date()
        }
        await recomputePublicationProgress(for: work)
        await AO3EPUBChapterWordCounter.populate(for: work, force: true)
        work.markModified()
        try context.save()
        if let observationWorkID {
            InsightsEventStore.recordChapters(
                ao3WorkID: id, workID: observationWorkID, previous: previous,
                posted: posted, detectedAt: Date(), postedDate: nil, in: context.container
            )
        }
        return false
    }

    /// How many chapters the EPUB held, also after its file was freed: its place is counted
    /// against those, not against the ones the new copy has. Counted in the file where it has
    /// been, since the work's own count moves on when AO3's does.
    @MainActor
    static func epubChapterCount(of work: SavedWork) -> Int? {
        let counted = work.chapterWordCounts.count
        if counted > 0 { return counted }
        return work.knownChapterCount > 0 ? work.knownChapterCount : nil
    }

    /// Phone test build: an EPUB work's Update that AO3 answered with HTML. The copy
    /// is installed beside the EPUB, its first place carried over from the EPUB's.
    /// The first such copy becomes the one Read opens (owner, Dec 25); after that the
    /// choice in Work Details stays as the reader left it.
    @MainActor
    private static func switchToHTMLCopy(
        _ data: Data, updatedAt: Int64, for work: SavedWork, ao3ID id: Int, in context: ModelContext
    ) async throws {
        guard work.modelContext != nil, !work.isPendingDeletion else { throw CancellationError() }
        let workUUID = work.id
        let previous = work.seenChapterCount
        let hadCopy = AO3HTMLLibraryStore.hasCopy(forWorkID: workUUID)
        let chapterCount = try await AO3HTMLLibraryStore.install(
            data, updatedAt: updatedAt, for: work, seedingFromChapters: epubChapterCount(of: work)
        )
        guard work.modelContext != nil, !work.isPendingDeletion else {
            if !hadCopy || work.modelContext == nil { AO3HTMLLibraryStore.removeCopy(forWorkID: workUUID) }
            throw CancellationError()
        }
        if !hadCopy {
            AO3HTMLLibraryStore.setOpensHTML(true, forWorkID: workUUID)
            // A new download, as above: once a device frees its EPUB, only this date tells
            // it that the work may be read as HTML here.
            if (work.downloadedAt ?? .distantPast) < LocalDataClearDialogs.firstHTMLDownloads {
                work.downloadedAt = Date()
            }
        }
        AO3HTMLLibraryActivity.shared.noteChange()
        let observationWorkID = InsightsEventIdentity.ao3ID(for: work) == id ? work.id : nil
        let posted = max(work.postedChapterCount, chapterCount)
        work.noteHTMLChapters(posted)
        work.markModified()
        context.saveBestEffort(reason: "Saving after switching to an HTML copy failed")
        WorkAvailability.record(.present, on: work, in: context)
        if let observationWorkID {
            InsightsEventStore.recordChapters(
                ao3WorkID: id, workID: observationWorkID, previous: previous,
                posted: posted, detectedAt: Date(), postedDate: nil, in: context.container
            )
        }
    }

    /// Phone test build: Update on a work read from an HTML copy. Downloads the work
    /// again from its menu over the copy (signed in, one work), which keeps the place.
    @MainActor
    static func updateHTMLCopy(
        for work: SavedWork, in context: ModelContext, requests: AO3DownloadPlan.Requests = .live
    ) async throws {
        guard AO3HTMLLibraryGate.isEnabled, work.modelContext != nil, work.hasUpdate,
              !hasReadableEPUB(for: work), AO3HTMLLibraryStore.hasReadableHTML(for: work) else { return }
        let previous = work.seenChapterCount
        let copyURL = AO3HTMLLibraryStore.htmlURL(for: work)
        func copyDate() -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: copyURL.path))?[.modificationDate] as? Date
        }
        let before = copyDate()
        try await restoreReadableEPUB(
            for: work, in: context, forReading: false, replacesHTMLCopy: true, requests: requests
        )
        guard work.modelContext != nil, !work.isPendingDeletion else { return }
        // Only an HTML copy actually written counts its chapters as seen: an EPUB that
        // came instead sits beside it, in the copy menu, and the copy that opens is
        // still behind.
        guard copyDate() != before else { return }
        // The chapters the copy holds, which AO3's last count may trail or lead. The
        // download above already counted them (`noteHTMLChapters`).
        let posted = max(previous, work.seenChapterCount)
        work.markModified()
        context.saveBestEffort(reason: "Saving an updated HTML copy failed")
        if let id = work.ao3WorkID, InsightsEventIdentity.ao3ID(for: work) == id {
            InsightsEventStore.recordChapters(
                ao3WorkID: id, workID: work.id, previous: previous,
                posted: posted, detectedAt: Date(), postedDate: nil, in: context.container
            )
        }
    }

    /// Rescales whole-book percents (`locations.totalProgression` and non-nil
    /// `legacyReaderProgress`) to the newly installed EPUB's spine weights while
    /// keeping the resume place untouched. Leaves either value as it was when the
    /// book cannot be opened or its spine has no length for that chapter.
    @MainActor
    private static func recomputePublicationProgress(for work: SavedWork) async {
        guard work.modelContext != nil, hasReadableEPUB(for: work) else { return }
        let locatorBefore = work.readiumLocator
        let locatorPosition = locatorHrefAndProgression(in: locatorBefore)
        let legacyBefore = work.legacyReaderProgress
        let spineIndex = work.lastSpineIndex
        let scrollFraction = work.lastScrollFraction
        guard locatorPosition != nil || legacyBefore != nil else { return }

        let fileURL = work.fileURL
        let digestBefore = work.epubDigest
        let layout = await Task.detached(priority: .utility) {
            spineLayout(ofEPUBAt: fileURL)
        }.value
        guard let layout,
              work.modelContext != nil,
              hasReadableEPUB(for: work),
              work.epubDigest == digestBefore
        else { return }

        if let locatorPosition,
           work.readiumLocator == locatorBefore,
           let index = Self.spineIndex(forHref: locatorPosition.href, in: layout.hrefs),
           let total = WorkReadingPosition.publicationProgress(
               spineIndex: index,
               chapterFraction: locatorPosition.progression,
               resourceLengths: layout.lengths
           ) {
            work.readiumLocator = locatorSettingTotalProgression(total, in: locatorBefore)
        }

        if legacyBefore != nil,
           work.legacyReaderProgress == legacyBefore,
           work.lastSpineIndex == spineIndex,
           work.lastScrollFraction == scrollFraction,
           let total = WorkReadingPosition.publicationProgress(
               spineIndex: spineIndex,
               chapterFraction: scrollFraction,
               resourceLengths: layout.lengths
           ) {
            work.legacyReaderProgress = total
        }
    }

    nonisolated private static func spineLayout(
        ofEPUBAt epubURL: URL
    ) -> (hrefs: [String], lengths: [Int?])? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-progress-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let document = try EPUBDocument.open(epubURL: epubURL, into: directory)
            let root = directory.standardizedFileURL.path + "/"
            let hrefs = document.spineURLs.map { url -> String in
                let path = url.standardizedFileURL.path
                return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : url.lastPathComponent
            }
            return (hrefs, document.spineEntryLengths)
        } catch {
            return nil
        }
    }

    static func spineIndex(forHref href: String, in spineHrefs: [String]) -> Int? {
        let targetPath = normalizedHrefPath(href)
        guard !targetPath.isEmpty, !targetPath.hasSuffix("/") else { return nil }
        if let exact = spineHrefs.firstIndex(where: { normalizedHrefPath($0) == targetPath }) {
            return exact
        }
        // A full path that is not in the new book is left alone (the old percent stays). Only a bare
        // file name may match by name, and only when exactly one spine item has it.
        guard !targetPath.contains("/") else { return nil }
        let matches = spineHrefs.indices.filter {
            (normalizedHrefPath(spineHrefs[$0]) as NSString).lastPathComponent == targetPath
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func normalizedHrefPath(_ href: String) -> String {
        var trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cut = trimmed.firstIndex(where: { $0 == "#" || $0 == "?" }) {
            trimmed = String(trimmed[..<cut])
        }
        if let scheme = trimmed.range(of: "://") {
            let afterScheme = trimmed[scheme.upperBound...]
            if let slash = afterScheme.firstIndex(of: "/") {
                trimmed = String(afterScheme[afterScheme.index(after: slash)...])
            } else {
                trimmed = ""
            }
        }
        while trimmed.hasPrefix("/") { trimmed.removeFirst() }
        // Case kept: an EPUB is a ZIP, and `Text/` and `text/` are different entries.
        return trimmed.removingPercentEncoding ?? trimmed
    }

    private static func locatorHrefAndProgression(
        in locator: String
    ) -> (href: String, progression: Double)? {
        guard !locator.isEmpty,
              let data = locator.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let href = object["href"] as? String,
              let locations = object["locations"] as? [String: Any],
              let rawProgression = locations["progression"],
              !(rawProgression is Bool),
              let progression = rawProgression as? Double,
              progression.isFinite
        else { return nil }
        return (href, progression)
    }

    private static func locatorSettingTotalProgression(_ total: Double, in locator: String) -> String {
        guard total.isFinite,
              let data = locator.data(using: .utf8),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var locations = object["locations"] as? [String: Any]
        else { return locator }
        if !(locations["totalProgression"] is Bool),
           (locations["totalProgression"] as? Double) == total {
            return locator
        }
        locations["totalProgression"] = total
        object["locations"] = locations
        guard JSONSerialization.isValidJSONObject(object),
              let out = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: out, encoding: .utf8)
        else { return locator }
        return string
    }

    /// Test seam matches `ReadingQueueService.preserve`: nil uses the one
    /// EPUB download (`AO3Client.downloadEPUB` — pacing, UA, no second client).
    @MainActor
    private static func fetchedEPUB(
        _ id: Int,
        downloadEPUB: ((Int) async throws -> URL)?,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> URL {
        if let downloadEPUB {
            return try await downloadEPUB(id)
        }
        return try await AO3Client.shared.downloadEPUB(workID: id, onProgress: onProgress)
    }
}

/// A download stopped because the rating AO3's page gave hides the work. Not a
/// pushback, so a run over many works goes on to the next work.
enum WorkDownloadHiddenError: LocalizedError {
    case ratedUp

    var errorDescription: String? {
        "Its AO3 rating is one your settings hide, so it wasn't downloaded."
    }
}

/// Update on this build when AO3 offers only an HTML download: the EPUB stays.
enum WorkUpdateError: LocalizedError {
    case onlyHTMLOffered

    var errorDescription: String? {
        "AO3 offers only an HTML download of this work right now, so your EPUB wasn't updated."
    }
}

private enum WorkReaderPreparationError: LocalizedError {
    case missingAO3ID

    var errorDescription: String? {
        switch self {
        case .missingAO3ID:
            "This work can't be re-downloaded automatically. Open Work Details for more options."
        }
    }
}

private enum WorkCardActionError {
    static func message(for error: Error) -> String {
        if let ao3 = error as? AO3Error, let description = ao3.errorDescription {
            return description
        }
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return UserFacingError.message(for: error)
    }
}

struct LocalWorkContextMenuModifier: ViewModifier {
    let work: SavedWork
    var remote: AO3WorkSummary?
    private var privacy = WorkPresentationPrivacy()
    private var privacyTarget: WorkPrivacyTarget { .work(CanonicalWork(local: work, remote: remote)) }
    var onSelect: (() -> Void)?
    /// The container this card sits in ("Remove from Queue"), above Delete —
    /// a grid of the same works must offer what its list rows swipe to.
    var scopedRemoval: ScopedRemoval?
    /// Queue rows lead with To Top, To Bottom and Share. Nil everywhere else,
    /// so a library or home menu stays as it was.
    var queueMenu: QueueItemMenuActions?

    @Environment(\.modelContext) private var context
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    @AppStorage("confirmBeforeDelete") private var confirmBeforeDelete = true
    @State private var showingAddToQueue = false
    @State private var showingAddToCollection = false
    @State private var showingComments = false
    /// Insights-Stopped's sheet (T-610).
    @State private var showingStopped = false
    @State private var rebuildError: String?
    @State private var confirmingRebuild = false
    @State private var pendingDelete: SavedWork?

    private var commentsWorkID: Int? {
        work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL)
    }

    private var isConcealed: Bool { !privacy.allows(privacyTarget) }

    func stoppedSheet() -> InsightsStoppedSheet {
        InsightsStoppedSheet(work: work, remote: remote) {}
    }

    /// Long press lifts the card itself, slightly enlarged, as Apple Books does (owner,
    /// 2026-11-03), rather than swapping it for a text preview; a blurred card lifts blurred.
    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous).inset(by: -6))
            #endif
            .contextMenu {
                // A blurred work offers nothing until it is revealed: Read and Work Details
                // here opened it, past the blur and past a required Face ID (audit A19-6).
                if !isConcealed {
                    if let queueMenu {
                        MenuTopRow {
                            NavigationLink(value: LocalWorkDestination.reader(work, remote: remote)) {
                                Label("Read", systemImage: "book")
                            }
                            if let sortIntoLine = queueMenu.sortIntoLine {
                                Button(action: sortIntoLine) {
                                    Label("Sort into line", systemImage: "text.insert")
                                }
                                .accessibilityLabel("Sort into line")
                            }
                            if let moveToTop = queueMenu.moveToTop {
                                Button(action: moveToTop) {
                                    Label("To Top", systemImage: "arrow.up.to.line")
                                }
                                .accessibilityLabel("Move to Top")
                            }
                            if let moveToBottom = queueMenu.moveToBottom {
                                Button(action: moveToBottom) {
                                    Label("To Bottom", systemImage: "arrow.down.to.line")
                                }
                                .accessibilityLabel("Move to Bottom")
                            }
                            if let shareURL = queueMenu.shareURL {
                                ShareLink(item: shareURL) {
                                    Label("Share", systemImage: "square.and.arrow.up")
                                }
                            }
                        }
                    } else {
                        // Board 20: a work menu leads with its icon row.
                        MenuTopRow {
                            NavigationLink(value: LocalWorkDestination.reader(work, remote: remote)) {
                                Label("Read", systemImage: "book")
                            }
                            let fav = MenuTopRowRules.favorite(isFavorite: work.isFavorite)
                            Button(action: toggleFavorite) {
                                Label(fav.title, systemImage: fav.systemImage)
                            }
                            .accessibilityLabel(fav.accessibilityLabel)
                            let later = MenuTopRowRules.wantToRead(isQueued: work.isInSavedForLaterQueue)
                            Button(action: toggleSavedForLater) {
                                Label(later.title, systemImage: later.systemImage)
                            }
                            .accessibilityLabel(later.accessibilityLabel)
                            if let share = WorkShareLink.url(for: work) {
                                ShareLink(item: share) {
                                    Label("Share", systemImage: "square.and.arrow.up")
                                }
                            }
                        }
                    }

                    if let queueMenu, queueMenu.moveUp != nil || queueMenu.moveDown != nil {
                        Section {
                            if let moveUp = queueMenu.moveUp {
                                Button(action: moveUp) {
                                    Label("Move Up", systemImage: "arrow.up")
                                }
                                .accessibilityLabel("Move Up")
                            }
                            if let moveDown = queueMenu.moveDown {
                                Button(action: moveDown) {
                                    Label("Move Down", systemImage: "arrow.down")
                                }
                                .accessibilityLabel("Move Down")
                            }
                        }
                    }

                    if commentsWorkID != nil {
                        Button {
                            showingComments = true
                        } label: {
                            Label("Comments", systemImage: "bubble.left.and.bubble.right")
                        }
                    }

                    if let onSelect {
                        Button(action: onSelect) {
                            Label("Select", systemImage: "checklist")
                        }
                    }

                    // Save and Delete are different axes, so both are always offered.
                    // Previously this was an either/or — saved works got Delete, unsaved
                    // works got Save — which meant a work the user had never explicitly
                    // saved (an imported file, say) had **no way to delete it from this
                    // menu at all**. Delete now lives at the bottom, where a destructive
                    // action belongs.
                    WorkDownloadButton(work: work, allowsAction: { !isConcealed })

                    // Outside a queue these two lead the icon row above.
                    if queueMenu != nil {
                        Button {
                            toggleFavorite()
                        } label: {
                            let labels = WorkActionLabels.favorite(isFavorite: work.isFavorite)
                            Label(labels.title, systemImage: labels.systemImage)
                        }

                        Button {
                            toggleSavedForLater()
                        } label: {
                            let labels = WorkActionLabels.savedForLater(isQueued: work.isInSavedForLaterQueue)
                            Label(labels.title, systemImage: labels.systemImage)
                        }
                    }

                    Button {
                        showingAddToQueue = true
                    } label: {
                        Label("Add to Queue", systemImage: "list.bullet.rectangle")
                    }

                    Button {
                        toggleFinished()
                    } label: {
                        let labels = WorkActionLabels.finished(isFinished: work.isFinished)
                        Label(labels.title, systemImage: labels.systemImage)
                    }

                    if InsightsStoppedSheet.canOfferStoppedReading(for: work) {
                        Button {
                            guard !isConcealed, InsightsStoppedSheet.canOfferStoppedReading(for: work) else { return }
                            showingStopped = true
                        } label: {
                            Label(InsightsStoppedSheet.menuTitle(for: work), systemImage: "xmark.circle")
                        }
                    }

                    Button {
                        showingAddToCollection = true
                    } label: {
                        Label("Add to Collection", systemImage: "square.stack")
                    }

                    // Offered for any converted import, not just a stale one: a rebuild also
                    // applies *importer* fixes the converter version cannot know about, so an
                    // up-to-date work still has a reason to be rebuilt. A redundant rebuild
                    // asks first, since it costs time and changes the file.
                    if let rebuildable = WorkReconversion.candidate(for: work) {
                        Button {
                            if rebuildable.isStale {
                                Task { await rebuildFromOriginal() }
                            } else {
                                confirmingRebuild = true
                            }
                        } label: {
                            Label("Rebuild from Original", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }

                    NavigationLink(value: LocalWorkDestination.detail(work, remote: remote)) {
                        Label("Work Details", systemImage: "info.circle")
                    }

                    Divider()

                    if let scopedRemoval {
                        Button(role: .destructive) {
                            if !isConcealed { scopedRemoval.action() }
                        } label: {
                            Label(scopedRemoval.title, systemImage: "minus.circle")
                        }
                    }

                    Button(role: .destructive) {
                        guard !isConcealed else { return }
                        if PreservedWorkService.shouldConfirmDelete(work, settingOn: confirmBeforeDelete) {
                            pendingDelete = work
                        } else {
                            let outcome = WorkActionUndo.softDelete(work, in: context)
                            toastCenter?.show(outcome, in: context)
                            Haptics.deleted()
                        }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            // Neutral, not the ambient accent (red) — matches WorkListMoreMenu.
            // Destructive items (Delete above) keep their system red regardless,
            // since `role: .destructive` overrides ambient tint.
            .tint(Color.primary)
            .sheet(isPresented: $showingAddToQueue) {
                AddToQueueView(work: work, origin: ReadingQueueMembershipOrigin(kind: .manual), remote: remote)
            }
            .sheet(isPresented: $showingAddToCollection) {
                AddToCollectionView(work: work, remote: remote)
            }
            .sheet(isPresented: $showingStopped) {
                stoppedSheet()
            }
            .commentsSheet(
                isPresented: $showingComments,
                workID: commentsWorkID ?? 0,
                context: remote.map(AO3CommentsWorkContext.init(remote:)) ?? .init(savedWork: work)
            )
            .onChange(of: isConcealed) { _, concealed in
                if concealed {
                    pendingDelete = nil
                    confirmingRebuild = false
                    rebuildError = nil
                }
            }
            .deleteConfirmation(
                for: $pendingDelete,
                title: "Delete this work?",
                confirmLabel: "Delete",
                message: { isConcealed ? "" : PreservedWorkService.deleteConfirmationMessage(for: $0) },
                perform: {
                    guard privacy.allows(privacyTarget) else { return }
                    let outcome = WorkActionUndo.softDelete($0, in: context)
                    toastCenter?.show(outcome, in: context)
                    Haptics.deleted()
                }
            )
            .confirmationDialog(
                "Rebuild this work?",
                isPresented: $confirmingRebuild,
                titleVisibility: .visible
            ) {
                Button("Rebuild") { Task { await rebuildFromOriginal() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This work already uses the latest version, so rebuilding probably won't change it. "
                    + "Try rebuilding if its text or details look wrong. Kudos will use the original "
                    + "file you imported.")
            }
            .alert(
                "Couldn't Rebuild This Work",
                isPresented: Binding(
                    get: { rebuildError != nil },
                    set: { if !$0 { rebuildError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { rebuildError = nil }
            } message: {
                Text(rebuildError ?? "")
            }
    }

    /// Rebuilds the EPUB from the archived original. Failure is surfaced through the
    /// same notice the card's other actions use rather than swallowed — a rebuild that
    /// silently did nothing would be worse than one that says why it could not.
    @MainActor
    private func rebuildFromOriginal() async {
        guard !isConcealed else { return }
        do {
            try await WorkReconversion.reconvert(work, in: context)
        } catch {
            rebuildError = WorkCardActionError.message(for: error)
        }
    }

    @MainActor
    private func toggleFavorite() {
        guard !isConcealed else { return }
        Haptics.selection()
        work.isFavorite.toggle()
        work.markModified()
        try? context.save()
    }

    @MainActor
    private func toggleFinished() {
        guard !isConcealed else { return }
        Haptics.selection()
        if work.isFinished {
            WorkLifecycle.markStillReading(work, in: context)
        } else {
            WorkLifecycle.markFinished(work, in: context)
        }
    }

    @MainActor
    private func toggleSavedForLater() {
        guard !isConcealed else { return }
        Haptics.selection()
        let outcome = ReadingQueueService.toggleSavedForLater(work, in: context)
        toastCenter?.show(outcome, in: context)
    }
}

private struct RemoteWorkContextMenuModifier: ViewModifier {
    let work: AO3WorkSummary
    var quickQueue: (() -> Void)?
    private var privacy = WorkPresentationPrivacy()
    private var isConcealed: Bool {
        !privacy.allows(.work(CanonicalWork(local: existingLocalWork, remote: work)))
    }

    @Environment(\.modelContext) private var context
    @Environment(\.accentFill) private var accentFill
    @Environment(\.queueMembershipOrigin) private var queueOrigin
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    @AppStorage("confirmBeforeDelete") private var confirmBeforeDelete = true
    // A soft-deleted (pending Recently Deleted) work must not match here — the
    // remote card should offer a fresh "Save" rather than "Delete" for a work
    // that's scheduled to disappear.
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }, sort: \SavedWork.dateAdded, order: .reverse)
    private var savedWorks: [SavedWork]

    @State private var working = false
    @State private var actionError: String?
    @State private var readerWork: SavedWork?
    @State private var queueWork: SavedWork?
    @State private var collectionWork: SavedWork?
    @State private var showingComments = false
    @State private var pendingDelete: SavedWork?

    private var existingLocalWork: SavedWork? {
        WorkIdentityIndex(savedWorks).existingWork(for: work)
    }

    func body(content: Content) -> some View {
        content
            // Inline, not a modifier taking `existingLocalWork` as a parameter.
            // That lookup builds a `WorkIdentityIndex` over the *entire* library
            // (three dictionaries, with URL parsing per work), and passing it as
            // a parameter forced it to run for every visible card on every body
            // pass. Referenced only inside these closures it keeps the same
            // deferred cost profile `.contextMenu` below already relies on.
            // A full swipe takes the first action — fine for Download, not for
            // Remove Download, which un-keeps a work.
            .swipeActions(
                edge: .leading,
                allowsFullSwipe: quickQueue != nil
                    || (existingLocalWork.map { WorkDownload.action(for: $0) != .removeDownload } ?? true)
            ) {
                if let quickQueue {
                    Button(action: quickQueue) {
                        Label("Add to Queue", systemImage: "list.bullet.rectangle")
                    }
                    .tint(accentFill)
                }
                // A work already here, even as a copy fetched only to read, takes
                // the shared control: Download keeps it, Remove Download un-keeps it.
                if let existingLocalWork, WorkDownload.action(for: existingLocalWork) != nil {
                    WorkDownloadButton(work: existingLocalWork, allowsAction: { allowsAction(on: existingLocalWork) })
                } else {
                    Button(action: save) {
                        Label(
                            WorkActionLabels.saved(isSaved: false).title,
                            systemImage: WorkActionLabels.saved(isSaved: false).systemImage
                        )
                    }
                    .tint(.blue)
                    .disabled(working)
                }

                Button(action: toggleSavedForLater) {
                    let labels = WorkActionLabels.savedForLater(
                        isQueued: existingLocalWork?.isInSavedForLaterQueue == true
                    )
                    Label(labels.title, systemImage: labels.systemImage)
                }
                .tint(.indigo)
                .disabled(working)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                // Delete only exists once the work is actually in the library —
                // there is nothing to delete for a listing not taken yet. Full
                // swipe stays off so a flick can't destroy a saved work.
                if let existingLocalWork, existingLocalWork.isSaved {
                    Button(role: .destructive) {
                        guard !isConcealed else { return }
                        if PreservedWorkService.shouldConfirmDelete(
                            existingLocalWork,
                            settingOn: confirmBeforeDelete
                        ) {
                            pendingDelete = existingLocalWork
                        } else {
                            let outcome = WorkActionUndo.softDelete(existingLocalWork, in: context)
                            toastCenter?.show(outcome, in: context)
                            Haptics.deleted()
                        }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .disabled(working)
                }

                Button(action: addToQueue) {
                    Label("Choose Queue", systemImage: "list.bullet.rectangle")
                }
                .tint(.orange)
                .disabled(working)
            }
            // The card itself lifts on long press (see LocalWorkContextMenuModifier).
            #if os(iOS)
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous).inset(by: -6))
            #endif
            .contextMenu {
                // Board 20: a work menu leads with its icon row.
                MenuTopRow {
                    Button {
                        read()
                    } label: {
                        Label("Read", systemImage: "book")
                    }
                    .disabled(working)

                    Button {
                        showingComments = true
                    } label: {
                        Label("Comments", systemImage: "bubble.left.and.bubble.right")
                    }

                    let later = MenuTopRowRules.wantToRead(
                        isQueued: existingLocalWork?.isInSavedForLaterQueue == true
                    )
                    Button {
                        toggleSavedForLater()
                    } label: {
                        Label(later.title, systemImage: later.systemImage)
                    }
                    .accessibilityLabel(later.accessibilityLabel)
                    .disabled(working)

                    ShareLink(item: AO3AuthService.workURL(work.id)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }

                if let existingLocalWork, existingLocalWork.isSaved {
                    Button(role: .destructive) {
                        guard !isConcealed else { return }
                        if PreservedWorkService.shouldConfirmDelete(
                            existingLocalWork,
                            settingOn: confirmBeforeDelete
                        ) {
                            pendingDelete = existingLocalWork
                        } else {
                            let outcome = WorkActionUndo.softDelete(existingLocalWork, in: context)
                            toastCenter?.show(outcome, in: context)
                            Haptics.deleted()
                        }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .disabled(working)
                }
                if let existingLocalWork, WorkDownload.action(for: existingLocalWork) != nil {
                    WorkDownloadButton(work: existingLocalWork, allowsAction: { allowsAction(on: existingLocalWork) })
                } else {
                    Button {
                        save()
                    } label: {
                        Label(
                            WorkActionLabels.saved(isSaved: false).title,
                            systemImage: WorkActionLabels.saved(isSaved: false).systemImage
                        )
                    }
                    .disabled(working)
                }

                Button {
                    if let quickQueue { quickQueue() } else { addToQueue() }
                } label: {
                    Label("Add to Queue", systemImage: "list.bullet.rectangle")
                }
                .disabled(working)

                Button {
                    toggleFinished()
                } label: {
                    let labels = WorkActionLabels.finished(isFinished: existingLocalWork?.isFinished == true)
                    Label(labels.title, systemImage: labels.systemImage)
                }
                .disabled(working)

                Button {
                    addToCollection()
                } label: {
                    Label("Add to Collection", systemImage: "square.stack")
                }
                .disabled(working)

                NavigationLink(value: work) {
                    Label("Work Details", systemImage: "info.circle")
                }
            }
            // Neutral, not the ambient accent (red) — matches WorkListMoreMenu /
            // LocalWorkContextMenuModifier. Delete keeps its system red regardless.
            .tint(Color.primary)
            .navigationDestination(item: $readerWork) { saved in
                OpenedCopyReader(work: saved, remote: work)
            }
            .sheet(item: $queueWork) {
                AddToQueueView(
                    work: $0,
                    origin: queueOrigin ?? ReadingQueueMembershipOrigin(kind: .manual),
                    remote: work
                )
            }
            .sheet(item: $collectionWork) { AddToCollectionView(work: $0, remote: work) }
            .commentsSheet(
                isPresented: $showingComments,
                workID: work.id,
                context: .init(remote: work)
            )
            .deleteConfirmation(
                for: Binding(
                    get: { pendingDelete.flatMap { item in
                        privacy.allows(.work(CanonicalWork(local: item, remote: work))) ? item : nil
                    } },
                    set: { pendingDelete = $0 }
                ),
                title: "Delete this work?",
                confirmLabel: "Delete",
                message: { isConcealed ? "" : PreservedWorkService.deleteConfirmationMessage(for: $0) },
                perform: {
                    guard !isConcealed else { return }
                    let outcome = WorkActionUndo.softDelete($0, in: context)
                    toastCenter?.show(outcome, in: context)
                    Haptics.deleted()
                }
            )
            .alert(
                "Action Failed",
                isPresented: Binding(
                    get: { actionError != nil },
                    set: { if !$0 { actionError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { actionError = nil }
            } message: {
                Text(actionError ?? "")
            }
    }

    private func read() {
        // Read still needs a real EPUB — only this path waits on download/import.
        performRemoteAction(requireEPUB: true) { saved in
            if !WorkReaderPreparation.hasReadableCopy(for: saved) {
                try await WorkReaderPreparation.restoreReadableEPUB(for: saved, in: context)
            }
            readerWork = saved
        }
    }

    /// "Download" fetches the EPUB (owner, 2026-09-28): it used to flip the
    /// keep flag on a metadata row and download nothing.
    private func save() {
        performRemoteAction(requireEPUB: true) { saved in
            if !WorkReaderPreparation.hasReadableCopy(for: saved) {
                // Download, not Read: a Finished work stays Finished.
                try await WorkReaderPreparation.restoreReadableEPUB(for: saved, in: context, forReading: false,
                                                                     allowsWork: { allowsAction(on: $0) })
            }
            guard allowsAction(on: saved) else { return }
            WorkLifecycle.setSaved(saved, true, in: context)
        }
    }

    private func allowsAction(on saved: SavedWork?) -> Bool {
        privacy.allows(.work(CanonicalWork(local: saved, remote: work)))
    }

    private func addToQueue() {
        guard !isConcealed else { return }
        // Present the picker immediately — EPUB preserve runs when the user joins a queue.
        // Fast path: already-local works skip even metadata ensure (and its full-library fetch).
        if let existing = existingLocalWork {
            if existing.isPendingDeletion {
                PreservedWorkService.restore(existing, in: context)
            }
            queueWork = existing
            return
        }
        performRemoteAction(requireEPUB: false) { saved in
            queueWork = saved
        }
    }

    private func toggleSavedForLater() {
        Haptics.selection()
        performRemoteAction(requireEPUB: false) { saved in
            if saved.isInSavedForLaterQueue {
                let outcome = WorkActionUndo.removeFromQueue(
                    saved,
                    from: ReadingQueueService.ensureSavedForLaterQueue(in: context),
                    deleteIfQueueOnly: true,
                    in: context
                )
                toastCenter?.show(outcome, in: context)
            } else {
                _ = await ReadingQueueService.addToSavedForLater(
                    saved,
                    state: .inLine,
                    origin: queueOrigin ?? ReadingQueueMembershipOrigin(kind: .manual),
                    in: context,
                    // One work the user asked for: their session can see a restricted work.
                    fetchMetadata: WorkAvailability.signedInFetch,
                    signedInDownload: true
                )
            }
        }
    }

    private func addToCollection() {
        guard !isConcealed else { return }
        if let existing = existingLocalWork {
            if existing.isPendingDeletion {
                PreservedWorkService.restore(existing, in: context)
            }
            collectionWork = existing
            return
        }
        performRemoteAction(requireEPUB: false) { saved in
            collectionWork = saved
        }
    }

    private func toggleFinished() {
        Haptics.selection()
        performRemoteAction(requireEPUB: false) { saved in
            if saved.isFinished {
                WorkLifecycle.markStillReading(saved, in: context)
            } else {
                WorkLifecycle.markFinished(saved, in: context)
            }
        }
    }

    /// - Parameter requireEPUB: `true` only for Read (and similar). Queue/Collection
    ///   sheets and flag toggles use metadata-only localization so the UI never waits
    ///   on AO3 download before presenting.
    private func performRemoteAction(
        requireEPUB: Bool,
        _ action: @MainActor @escaping (SavedWork) async throws -> Void
    ) {
        guard !working else { return }
        Task { @MainActor in
            guard !isConcealed else { return }
            working = true
            actionError = nil
            defer { working = false }

            // Phone test build: what this tap did to the library is taken back when the
            // action fails, so a failed Read or Download leaves no stub to sync or back up,
            // and a work from Recently Deleted goes back there.
            var recordUndo: DownloadRecordUndo?
            var localized: SavedWork?
            @MainActor func takeBack() {
                if let recordUndo, let localized { recordUndo.undo(localized, in: context) }
            }
            do {
                let saved: SavedWork
                // Phone test build: AO3's EPUB downloads are off, so the copy comes from
                // `restoreReadableEPUB`'s download plan in the action, not from here.
                if requireEPUB, !AO3HTMLLibraryGate.isEnabled {
                    saved = try await ReadingQueueService.resolveLocalWork(
                        for: work, importSource: WorkImportSource(origin: queueOrigin), origin: queueOrigin,
                        in: context, allowsWork: allowsAction(on:)
                    )
                } else {
                    var undo = DownloadRecordUndo(
                        existing: ReadingQueueService.existingWork(for: work, in: context)
                    )
                    saved = try ReadingQueueService.ensureLocalMetadata(
                        for: work, importSource: WorkImportSource(origin: queueOrigin), origin: queueOrigin, in: context
                    )
                    undo.begin(saved, in: context)
                    recordUndo = undo
                    localized = saved
                }
                guard privacy.allows(.work(CanonicalWork(local: saved, remote: work))) else {
                    takeBack()
                    return
                }
                try await action(saved)
            } catch is CancellationError {
                takeBack()
                return
            } catch {
                takeBack()
                actionError = WorkCardActionError.message(for: error)
            }
        }
    }
}

extension View {
    func localWorkContextMenu(
        work: SavedWork,
        onSelect: (() -> Void)? = nil,
        scopedRemoval: ScopedRemoval? = nil,
        queueMenu: QueueItemMenuActions? = nil,
        remote: AO3WorkSummary? = nil
    ) -> some View {
        modifier(LocalWorkContextMenuModifier(
            work: work, remote: remote, onSelect: onSelect, scopedRemoval: scopedRemoval, queueMenu: queueMenu
        ))
    }

    func remoteWorkContextMenu(work: AO3WorkSummary, quickQueue: (() -> Void)? = nil) -> some View {
        modifier(RemoteWorkContextMenuModifier(work: work, quickQueue: quickQueue))
    }
}

/// A card's removal from the container it is shown in — a queue, a collection —
/// as opposed to Delete, which removes the work from Kudos.
struct ScopedRemoval {
    let title: String
    let action: () -> Void
}

/// Leading actions on a queue row's menu. Share is omitted when `shareURL` is
/// nil — there is nothing to hand on — the same rule as the reader's fan.
struct QueueItemMenuActions {
    var sortIntoLine: (() -> Void)?
    var moveToTop: (() -> Void)?
    var moveUp: (() -> Void)?
    var moveDown: (() -> Void)?
    var moveToBottom: (() -> Void)?
    var shareURL: URL?
}
