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
    @State private var confirmDelete = false
    @State private var showingAddToQueue = false
    @State private var showingAddToCollection = false
    @State private var showingTag = false
    #if os(iOS)
    @State private var showingEPUBExport = false
    #endif

    private var allFavorited: Bool {
        !selectedWorks.isEmpty && selectedWorks.allSatisfy(\.isFavorite)
    }

    private var allSavedForLater: Bool {
        !selectedWorks.isEmpty && selectedWorks.allSatisfy(\.isInSavedForLaterQueue)
    }

    private var allFinished: Bool {
        !selectedWorks.isEmpty && selectedWorks.allSatisfy(\.isFinished)
    }

    private var deleteMessage: String {
        PreservedWorkService.deleteConfirmationMessage(for: selectedWorks)
    }

    var body: some View {
        Button(role: .destructive) {
            confirmDelete = true
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .disabled(selectedWorks.isEmpty)

        Spacer()

        Menu {
            #if os(iOS)
            if selectedWorks.contains(where: \.hasEPUB) {
                Button {
                    if let onExportEPUB { onExportEPUB() } else { showingEPUBExport = true }
                } label: {
                    Label("Export EPUBs…", systemImage: "square.and.arrow.up")
                }
            }
            #endif
            Button {
                showingAddToQueue = true
            } label: {
                Label("Add to Queue", systemImage: "list.bullet.rectangle")
            }
            Button {
                showingAddToCollection = true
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
                showingTag = true
            } label: {
                Label("Tag", systemImage: "tag")
            }
            Button {
                bulkToggleFinished()
            } label: {
                let labels = WorkActionLabels.finished(isFinished: allFinished)
                Label(labels.title, systemImage: labels.systemImage)
            }
            if let download = WorkDownload.bulkAction(for: selectedWorks) {
                Button {
                    Task {
                        await WorkDownload.performBulk(download, on: selectedWorks, in: context, queue: downloadQueue)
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
        .disabled(selectedWorks.isEmpty)

        Spacer()

        Button {
            onDone()
        } label: {
            Image(systemName: "checkmark")
        }
        .accessibilityLabel("Done")
        .sheet(isPresented: $showingAddToQueue) {
            AddToQueueView(works: selectedWorks, origin: ReadingQueueMembershipOrigin(kind: .manual))
        }
        .sheet(isPresented: $showingAddToCollection) {
            AddToCollectionView(works: selectedWorks)
        }
        .sheet(isPresented: $showingTag) {
            WorkBulkTagSheet(works: selectedWorks)
        }
        #if os(iOS)
        .sheet(isPresented: $showingEPUBExport) {
            WorkEPUBExportSheet(works: selectedWorks.filter(\.hasEPUB))
        }
        #endif
        #if DEBUG
        .task { if DebugLaunchRoute.takeSheet("bulktag") { showingTag = true } }
        #endif
        .confirmationDialog(
            "Delete \(selectedWorks.count) work\(selectedWorks.count == 1 ? "" : "s")?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { bulkDelete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
    }

    private func bulkDelete() {
        let outcome = WorkActionUndo.softDelete(selectedWorks, in: context)
        toastCenter?.show(outcome, in: context)
        Haptics.deleted()
        onDeleted()
    }

    private func bulkFavorite() {
        let shouldFavorite = !allFavorited
        let now = Date()
        for work in selectedWorks {
            work.isFavorite = shouldFavorite
            work.markModified(now)
        }
        try? context.save()
    }

    private func bulkToggleSavedForLater() {
        let shouldSave = !allSavedForLater
        if shouldSave {
            for work in selectedWorks {
                guard !work.isInSavedForLaterQueue else { continue }
                // Discard membership: Task must not inherit a non-Sendable PersistentModel result.
                Task { @MainActor in
                    _ = await ReadingQueueService.addToSavedForLater(
                        work,
                        state: .new,
                        origin: ReadingQueueMembershipOrigin(kind: .manual),
                        in: context
                    )
                }
            }
        } else {
            let queued = selectedWorks.filter(\.isInSavedForLaterQueue)
            let outcome = WorkActionUndo.removeFromQueue(
                queued,
                from: ReadingQueueService.ensureSavedForLaterQueue(in: context),
                deleteIfQueueOnly: true,
                in: context
            )
            toastCenter?.show(outcome, in: context)
        }
    }

    private func bulkToggleFinished() {
        let shouldFinish = !allFinished
        for work in selectedWorks {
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

/// What the title bar says while works are being selected — spec 1af: "Select
/// mode takes the title bar for a count". One function so Library's dashboard
/// and the pushed section lists count the same way.
enum WorkSelectionTitle {
    static func text(selectedCount: Int) -> String {
        selectedCount == 0 ? "Select Works" : "\(selectedCount) Selected"
    }
}
