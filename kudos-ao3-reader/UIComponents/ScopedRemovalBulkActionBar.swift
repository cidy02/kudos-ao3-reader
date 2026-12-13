import SwiftData
import SwiftUI

/// The bulk-action bar for a single Reading Queue's or Collection's selection mode.
/// Shaped like `WorkBulkActionBar` (an "Actions" menu of secondary actions plus a
/// Done checkmark), but the primary action is scoped membership removal rather than
/// a library-wide delete — removing works from one queue/collection doesn't delete
/// or unsave them, so it gets its own confirmation copy and its own removal call
/// rather than reusing `WorkBulkActionBar`'s hardcoded Delete/soft-delete path.
struct ScopedRemovalBulkActionBar: View {
    let selectedWorks: [SavedWork]
    /// e.g. "Remove from Queue" / "Remove from Collection".
    let removeLabel: String
    /// e.g. "queue" / "collection" — used in the confirmation copy.
    let scopeName: String
    /// Performs the scoped removal for every selected work. Called only after the
    /// user confirms.
    var onRemove: ([SavedWork]) -> Void
    /// Called after a confirmed removal, and when the checkmark exits selection
    /// mode without removing anything.
    var onDone: () -> Void = {}
    /// 1bg: a queue's bar puts "the four things a queue can do to a selection" —
    /// Download · Move to · Tag · Remove — up front, with the rest in a "…" menu.
    /// Collections keep the Remove + Actions menu layout.
    var showsQueueActions = false
    var sourceQueueID: UUID?

    @Environment(\.modelContext) private var context
    @Environment(DownloadQueue.self) private var downloadQueue
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @State private var pendingRemove: Set<UUID>?
    @State private var showingAddToQueue = false
    @State private var showingAddToCollection = false
    @State private var showingTagSheet = false
    /// 1bg's Move to. Same destination picker as Add to Queue — the difference is
    /// what happens after, so it is one flag rather than a second sheet.
    @State private var showingMoveToQueue = false
    @State private var isDownloading = false

    private var works: [SavedWork] {
        LibraryWorkSwipePrivacy.actionableWorks(selectedWorks, gate: gate, hideMature: hideMature)
    }

    private func allows(_ work: SavedWork) -> Bool {
        work.modelContext != nil
            && LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
    }

    private func removalTargets(_ ids: Set<UUID>) -> [SavedWork]? {
        LibraryWorkSwipePrivacy.confirmationTargets(ids, in: selectedWorks, gate: gate, hideMature: hideMature)
    }

    private var confirmableRemoval: Binding<Set<UUID>?> {
        Binding(
            get: { pendingRemove.flatMap { removalTargets($0) == nil ? nil : $0 } },
            set: { pendingRemove = $0 }
        )
    }

    private var allFavorited: Bool {
        !works.isEmpty && works.allSatisfy(\.isFavorite)
    }

    private var allSavedForLater: Bool {
        !works.isEmpty && works.allSatisfy(\.isInSavedForLaterQueue)
    }

    private var allFinished: Bool {
        !works.isEmpty && works.allSatisfy(\.isFinished)
    }

    var body: some View {
        if showsQueueActions {
            queueActions
        } else {
            removeButton

            Spacer()

            Menu {
                libraryActions
                // 1bg's Move to. Its own note calls this two verbs — add AND remove —
                // which is why it reuses the destination picker and then runs the
                // scoped removal this bar already owns, rather than being a variant
                // of Add to Queue that quietly leaves the work in both places.
                Button(action: startMove) {
                    Label("Move to Queue", systemImage: "arrow.right.square")
                }
                // 1bg names Tag as one of the four things a queue can do to a
                // selection. The sheet already existed for 1af and is already wired
                // into Library's own bar; both surfaces that mount this bar — a queue
                // and a collection — hold local works, so it applies to each.
                Button {
                    if !works.isEmpty { showingTagSheet = true }
                } label: {
                    Label("Tag", systemImage: "tag")
                }
                // 1bg's Download. The "Download" item above it sets `isSaved`, which
                // only stops an EPUB being freed — for a work whose copy is already
                // gone it changes a flag and downloads nothing. This fetches.
                Button {
                    Task { await bulkDownload() }
                } label: {
                    Label("Download Missing Copies", systemImage: WorkActionLabels.downloadEmptySymbol)
                }
                .disabled(isDownloading || missingCopies.isEmpty)
                finishedAction
            } label: {
                Text("Actions")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
            }
            .disabled(works.isEmpty)
        }

        Spacer()

        Button {
            onDone()
        } label: {
            Image(systemName: "checkmark")
        }
        .accessibilityLabel("Done")
        .sheet(isPresented: $showingAddToQueue) {
            AddToQueueView(works: works, origin: ReadingQueueMembershipOrigin(kind: .manual))
        }
        .sheet(isPresented: $showingMoveToQueue) {
            AddToQueueView(works: works, origin: ReadingQueueMembershipOrigin(kind: .manual), sourceQueueID: sourceQueueID) { moved in
                let targets = moved.filter(allows)
                guard !targets.isEmpty else { return }
                onRemove(targets)
                onDone()
            }
        }
        .sheet(isPresented: $showingAddToCollection) {
            AddToCollectionView(works: works)
        }
        .sheet(isPresented: $showingTagSheet) {
            WorkBulkTagSheet(works: works)
        }
        .destructiveConfirmation(
            for: confirmableRemoval,
            style: .dialog,
            title: "Remove \(pendingRemove?.count ?? 0) work\(pendingRemove?.count == 1 ? "" : "s")?",
            confirmLabel: "Remove",
            message: { _ in
                "Kudos will remove the selected works from this \(scopeName). They will stay in your Library."
            },
            perform: { ids in
                guard let targets = removalTargets(ids) else { return }
                onRemove(targets)
                onDone()
            }
        )
        .onChange(of: confirmableRemoval.wrappedValue) { _, ids in
            if ids == nil { pendingRemove = nil }
        }
        .onChange(of: works.map(\.id)) { _, _ in
            showingMoveToQueue = false
            showingAddToQueue = false
            showingAddToCollection = false
            showingTagSheet = false
        }
    }

    /// 1bg's four, then "…" holding everything the Actions menu has that they
    /// don't — nothing the Collections layout offers is lost here.
    @ViewBuilder
    private var queueActions: some View {
        Button {
            Task { await bulkDownload() }
        } label: {
            Label("Download", systemImage: WorkActionLabels.downloadEmptySymbol)
        }
        .disabled(isDownloading || missingCopies.isEmpty)
        Spacer()
        Button(action: startMove) {
            Label("Move To", systemImage: "arrow.right.square")
        }
        .disabled(works.isEmpty)
        Spacer()
        Button {
            if !works.isEmpty { showingTagSheet = true }
        } label: {
            Label("Tag", systemImage: "tag")
        }
        .disabled(works.isEmpty)
        Spacer()
        removeButton
        Spacer()
        Menu {
            libraryActions
            finishedAction
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .disabled(works.isEmpty)
    }

    private var removeButton: some View {
        Button(role: .destructive) {
            if !works.isEmpty { pendingRemove = Set(works.map(\.id)) }
        } label: {
            Label(removeLabel, systemImage: "minus.circle")
        }
        .disabled(works.isEmpty)
    }

    /// Save, Favorite, Saved for Later, Add to Queue, Add to Collection — the
    /// same five, in the same order, in both layouts' menus.
    @ViewBuilder
    private var libraryActions: some View {
        if let download = WorkDownload.bulkAction(for: works) {
            Button {
                Task {
                    await WorkDownload.performBulk(
                        download, on: works, in: context, queue: downloadQueue, allowsWork: allows
                    )
                }
            } label: {
                let label = WorkDownload.bulkLabel(download)
                Label(label.title, systemImage: label.systemImage)
            }
        }
        Button {
            bulkFavorite()
        } label: {
            Label(allFavorited ? "Favorited" : "Favorite", systemImage: allFavorited ? "star.fill" : "star")
        }
        Button {
            bulkToggleSavedForLater()
        } label: {
            Label(
                WorkActionLabels.savedForLater(isQueued: allSavedForLater).title,
                systemImage: WorkActionLabels.savedForLater(isQueued: allSavedForLater).systemImage
            )
        }
        Button {
            if !works.isEmpty { showingAddToQueue = true }
        } label: {
            Label("Add to Queue", systemImage: "list.bullet.rectangle")
        }
        Button {
            if !works.isEmpty { showingAddToCollection = true }
        } label: {
            Label("Add to Collection", systemImage: "square.stack")
        }
    }

    private var finishedAction: some View {
        Button {
            bulkToggleFinished()
        } label: {
            let labels = WorkActionLabels.finished(isFinished: allFinished)
            Label(labels.title, systemImage: labels.systemImage)
        }
    }

    private func startMove() {
        guard !works.isEmpty else { return }
        showingMoveToQueue = true
    }

    /// Works whose EPUB is gone — the only ones a download can do anything for.
    /// Re-fetching a work that already has one would reset its reading position
    /// for no gain.
    private var missingCopies: [SavedWork] {
        works.filter { !WorkReaderPreparation.hasReadableCopy(for: $0) }
    }

    /// Sequential, not concurrent: this is the same AO3 endpoint per work, and a
    /// parallel burst over a large selection is the kind of thing that gets an
    /// app rate-limited. A failure on one work does not stop the rest — the work
    /// simply still has no copy, which is the state it was already in — except AO3
    /// asking us to wait (429) or being down: then the rest are not asked for.
    private func bulkDownload() async {
        guard !isDownloading else { return }
        isDownloading = true
        defer { isDownloading = false }
        var isFirst = true
        for work in missingCopies {
            guard allows(work) else { continue }
            // A gap between works, as the queue's preservation runs keep, so a long
            // selection does not spend AO3's request budget in one burst.
            if !isFirst {
                do {
                    try await Task.sleep(nanoseconds: ReadingQueueService.preservationRequestPauseNanos)
                } catch {
                    return
                }
            }
            isFirst = false
            do {
                try await WorkReaderPreparation.restoreReadableEPUB(
                    for: work, in: context, signedIn: false, allowsWork: allows
                )
            } catch {
                guard Self.bulkDownloadContinues(after: error) else { return }
            }
        }
    }

    /// A problem with one work skips that work. AO3 asking us to slow down, being
    /// down, refusing us, or the phone being offline stops the whole run.
    nonisolated static func bulkDownloadContinues(after error: Error) -> Bool {
        switch error {
        case is CancellationError:
            return false
        case let ao3 as AO3Error:
            switch ao3 {
            case .rateLimited, .maintenance, .forbidden, .server, .network, .untrustedHost: return false
            case .notFound, .http, .parse, .authenticationRequired: return true
            }
        case let url as URLError:
            let stops: Set<URLError.Code> = [
                .notConnectedToInternet, .networkConnectionLost, .timedOut,
                .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed,
                .internationalRoamingOff, .cancelled
            ]
            return !stops.contains(url.code)
        default:
            return true
        }
    }

    private func bulkFavorite() {
        let shouldFavorite = !allFavorited
        let now = Date()
        for work in works {
            work.isFavorite = shouldFavorite
            work.markModified(now)
        }
        try? context.save()
    }

    private func bulkToggleSavedForLater() {
        guard !works.isEmpty else { return }
        let shouldSave = !allSavedForLater
        if shouldSave {
            let targets = works
            Task { @MainActor in
                for work in targets {
                    guard allows(work), !work.isInSavedForLaterQueue else { continue }
                    _ = await ReadingQueueService.addToSavedForLater(
                        work,
                        state: .new,
                        origin: ReadingQueueMembershipOrigin(kind: .manual),
                        in: context,
                        allowsPreservation: allows
                    )
                }
            }
        } else {
            let queued = works.filter(\.isInSavedForLaterQueue)
            let outcome = WorkActionUndo.removeFromQueue(
                queued,
                from: ReadingQueueService.ensureSavedForLaterQueue(in: context),
                deleteIfQueueOnly: true,
                in: context
            )
            toastCenter?.show(outcome, in: context, allowsUndo: { queued.allSatisfy(allows) })
        }
    }

    private func bulkToggleFinished() {
        let shouldFinish = !allFinished
        for work in works {
            if shouldFinish {
                WorkLifecycle.markFinished(work, in: context)
            } else {
                WorkLifecycle.markStillReading(work, in: context)
            }
        }
    }
}
