import SwiftData
import SwiftUI

/// The bulk-action controls shown while a selection is active on any surface with
/// multiple local work cards, consistent everywhere it appears: Delete on the left
/// (always confirms — a batch, can't be undone), an "Actions" pill in the middle
/// holding every other bulk action (mirrors the single-item long-press context
/// menu, minus Read/Details which don't apply to a multi-selection), and a
/// checkmark on the right to exit selection mode without deleting anything.
struct WorkBulkActionBar: View {
    let selectedWorks: [SavedWork]
    /// Called after a confirmed bulk delete, so the caller can exit selection mode.
    var onDeleted: () -> Void = {}
    /// Called when the checkmark is tapped to exit selection mode without deleting.
    var onDone: () -> Void = {}
    #if os(iOS)
    /// Shelf lists host their sheet outside a Menu and provide this action.
    var onExportEPUB: (() -> Void)? = nil
    #endif

    @Environment(\.modelContext) private var context
    @Environment(DownloadQueue.self) private var downloadQueue
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    /// Optional so the bar can be built outside a view tree (its chrome test); with no gate it acts on nothing.
    @Environment(PrivacyGate.self) private var gate: PrivacyGate?
    @AppStorage("hideMatureContent") private var hideMature = true
    @State private var pendingDelete: Set<UUID>?
    @State private var showingAddToQueue = false
    @State private var showingAddToCollection = false
    @State private var showingTag = false
    #if os(iOS)
    @State private var showingEPUBExport = false
    #endif

    /// The selection without any work under the privacy cover, re-read at every
    /// action: a single blurred work's Delete ask would print its title (T-609).
    private var works: [SavedWork] {
        guard let gate else { return [] }
        return LibraryWorkSwipePrivacy.actionableWorks(selectedWorks, gate: gate, hideMature: hideMature)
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

    private var confirmableDelete: Binding<Set<UUID>?> {
        Binding(
            get: { pendingDelete.flatMap { deleteTargets($0) == nil ? nil : $0 } },
            set: { pendingDelete = $0 }
        )
    }

    private func deleteTargets(_ ids: Set<UUID>) -> [SavedWork]? {
        guard let gate else { return nil }
        return LibraryWorkSwipePrivacy.confirmationTargets(ids, in: selectedWorks, gate: gate, hideMature: hideMature)
    }

    private func allows(_ work: SavedWork) -> Bool {
        guard work.modelContext != nil, let gate else { return false }
        return LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
    }

    var body: some View {
        Button(role: .destructive) {
            if !works.isEmpty { pendingDelete = Set(works.map(\.id)) }
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .disabled(works.isEmpty)

        Spacer()

        Menu {
            #if os(iOS)
            if works.contains(where: \.hasEPUB) {
                Button {
                    guard works.contains(where: \.hasEPUB) else { return }
                    if let onExportEPUB { onExportEPUB() } else { showingEPUBExport = true }
                } label: {
                    Label("Export EPUBs…", systemImage: "square.and.arrow.up")
                }
            }
            #endif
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
            Button {
                bulkToggleSavedForLater()
            } label: {
                let label = WorkActionLabels.savedForLater(isQueued: allSavedForLater)
                Label(label.title, systemImage: label.systemImage)
            }
            // 1af lists Tag among the four actions that must accept a set.
            // Tagging one work already existed in Work Detail; this is the same
            // local relationship applied to many.
            Button {
                if !works.isEmpty { showingTag = true }
            } label: {
                Label("Tag", systemImage: "tag")
            }
            Button {
                bulkToggleFinished()
            } label: {
                let labels = WorkActionLabels.finished(isFinished: allFinished)
                Label(labels.title, systemImage: labels.systemImage)
            }
            if let download = WorkDownload.bulkAction(for: works) {
                Button {
                    Task {
                        await WorkDownload.performBulk(
                            download, on: works, in: context, queue: downloadQueue, allowsWork: allows
                        )
                    }
                } label: {
                    let label = WorkDownload.bulkLabel(download)
                    Label(download == .download ? "Download All" : label.title, systemImage: label.systemImage)
                }
            }
            Button {
                bulkFavorite()
            } label: {
                Label(allFavorited ? "Favorited" : "Favorite", systemImage: allFavorited ? "star.fill" : "star")
            }
        } label: {
            Text("Actions")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
        }
        .disabled(works.isEmpty)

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
        .sheet(isPresented: $showingAddToCollection) {
            AddToCollectionView(works: works)
        }
        .sheet(isPresented: $showingTag) {
            WorkBulkTagSheet(works: works)
        }
        #if os(iOS)
        .sheet(isPresented: $showingEPUBExport) {
            WorkEPUBExportSheet(works: works.filter(\.hasEPUB))
        }
        #endif
        #if DEBUG
        .task { if DebugLaunchRoute.takeSheet("bulktag") { showingTag = true } }
        #endif
        .destructiveConfirmation(
            for: confirmableDelete,
            style: .dialog,
            title: "Delete \(pendingDelete?.count ?? 0) work\(pendingDelete?.count == 1 ? "" : "s")?",
            message: { ids in
                deleteTargets(ids).map { PreservedWorkService.deleteConfirmationMessage(for: $0) } ?? ""
            },
            perform: bulkDelete
        )
        .onChange(of: confirmableDelete.wrappedValue) { _, ids in
            if ids == nil { pendingDelete = nil }
        }
        .onChange(of: works.map(\.id)) { _, _ in
            showingAddToQueue = false
            showingAddToCollection = false
            showingTag = false
            #if os(iOS)
            showingEPUBExport = false
            #endif
        }
    }

    private func bulkDelete(_ ids: Set<UUID>) {
        guard let works = deleteTargets(ids) else { return }
        let outcome = WorkActionUndo.softDelete(works, in: context)
        toastCenter?.show(outcome, in: context, allowsUndo: { works.allSatisfy(allows) })
        Haptics.deleted()
        onDeleted()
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

/// "Select All"/"Deselect All" toggle — takes over the top-right slot that used to
/// hold "Done" now that Done lives in `WorkBulkActionBar`'s checkmark instead.
struct SelectAllButton: View {
    let allSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(allSelected ? "Deselect All" : "Select All", action: action)
    }
}

#if os(iOS)
/// FID53 select chrome: Select All on the leading edge, the shared bulk bar inside
/// the trailing ••• menu, and a filled Done. The EPUB sheet stays on the host —
/// a sheet presented from inside this menu does not appear.
struct LocalSelectModeActions: ToolbarContent {
    let selectedWorks: [SavedWork]
    let allSelected: Bool
    let canSelect: Bool
    let tint: Color
    let onSelectAll: () -> Void
    let onExit: () -> Void
    let onExportEPUB: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            SelectAllButton(allSelected: allSelected, action: onSelectAll)
                .disabled(!canSelect)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Self.bulkBar(
                    selectedWorks: selectedWorks,
                    onExit: onExit,
                    onExportEPUB: onExportEPUB
                )
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .disabled(selectedWorks.isEmpty)

            Button("Done", action: onExit)
                .fontWeight(.semibold)
                .buttonStyle(.borderedProminent)
                .tint(tint)
                .prominentLabel()
        }
    }

    /// Menu content. Callers pass the selection the bar will mutate; the bar
    /// drops concealed works again when the action runs.
    static func bulkBar(
        selectedWorks: [SavedWork],
        onExit: @escaping () -> Void,
        onExportEPUB: @escaping () -> Void
    ) -> WorkBulkActionBar {
        WorkBulkActionBar(
            selectedWorks: selectedWorks,
            onDeleted: onExit,
            onDone: onExit,
            onExportEPUB: onExportEPUB
        )
    }
}
#endif

/// What the title bar says while works are being selected — spec 1af: "Select
/// mode takes the title bar for a count". One function so Library's dashboard
/// and the pushed section lists count the same way.
enum WorkSelectionTitle {
    static func text(selectedCount: Int) -> String {
        selectedCount == 0 ? "Select Works" : "\(selectedCount) Selected"
    }
}
