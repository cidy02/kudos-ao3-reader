import SwiftData
import SwiftUI

/// The one Download / Remove Download control rows and menus share, driven by
/// `WorkDownload`. Draws nothing when there is nothing to offer, and a work kept
/// by a queue or collection names its keeper instead of offering to remove it.
struct WorkDownloadButton: View {
    let work: SavedWork
    var allowsAction: () -> Bool = { true }
    @Environment(\.modelContext) private var context
    @Environment(DownloadQueue.self) private var downloadQueue
    /// Phone test build: the gate skips the queue's banner, and this button often
    /// sits in a menu that is gone by the time a download fails, so a failure is
    /// shown as an app-wide notice.
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?

    var body: some View {
        if let action = WorkDownload.action(for: work) {
            let label = WorkDownload.label(action)
            let toastCenter = toastCenter
            Button {
                guard work.modelContext != nil, !work.isPendingDeletion, allowsAction() else { return }
                Haptics.selection()
                // Through the queue, so the download banner shows it — and a failure.
                Task {
                    guard work.modelContext != nil, !work.isPendingDeletion else { return }
                    do {
                        try await WorkDownload.perform(
                            action, on: work, in: context, queue: downloadQueue, allowsWork: {
                                $0.modelContext != nil && !$0.isPendingDeletion && allowsAction()
                            }
                        )
                    } catch is CancellationError {
                    } catch {
                        let reason = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
                        // No title: the work may be hidden again by the time this shows.
                        toastCenter?.showNotice("Couldn't download this work. \(reason)")
                    }
                }
            } label: {
                Label(label.title, systemImage: label.systemImage)
            }
            .disabled(action.isInformational)
            .tint(.blue)
        }
    }
}

extension WorkDownload.Action {
    /// `keptBy` states why there is no Remove; it performs nothing.
    var isInformational: Bool {
        if case .keptBy = self { return true }
        return false
    }
}

/// Save for Later / Remove from Saved for Later as a row action — the swipe
/// 1ah, 1ai and 1aj draw first ("Queue").
struct SaveForLaterButton: View {
    let work: SavedWork
    var allowsAction: () -> Bool = { true }
    @Environment(\.modelContext) private var context
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?

    var body: some View {
        let label = WorkActionLabels.savedForLater(isQueued: work.isInSavedForLaterQueue)
        Button {
            guard allowsAction() else { return }
            Haptics.selection()
            let outcome = ReadingQueueService.toggleSavedForLater(work, in: context, allowsWork: { _ in allowsAction() })
            toastCenter?.show(outcome, in: context, allowsUndo: { work.modelContext != nil && allowsAction() })
        } label: {
            Label(label.title, systemImage: label.systemImage)
        }
        .tint(.indigo)
    }
}
