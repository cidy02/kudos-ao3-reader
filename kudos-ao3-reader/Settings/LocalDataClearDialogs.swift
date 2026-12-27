import SwiftData
import SwiftUI

/// Which clear a `LocalDataClearDialogs` asks about.
enum LocalDataClearQuestion {
    case history, downloads, positions, browseCache
}

/// The confirmations behind Privacy and local data's clear actions, shared by
/// that page and the Privacy settings page (board 51) so a clear asks the same
/// question, with the same words, wherever it is started from. Goes on the button
/// that asks, because the question opens from the view it is on.
struct LocalDataClearDialogs: ViewModifier {
    let question: LocalDataClearQuestion
    let works: [SavedWork]
    @Binding var isPresented: Bool
    @Binding var browseCacheCleared: Bool
    /// The cache size as the host prints it ("118 MB", or an em dash before the scan).
    let cacheLabel: String
    /// Re-measure after a clear that changes bytes on disk.
    let onMeasure: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?

    /// Works whose file was already freed — the local reading history the
    /// "Clear Reading History" action moves to Recently Deleted. Gated on
    /// `isProtected`: saved, favourited, imported and AO3-404'd works are not
    /// history and the dialog promises they stay.
    static func freedHistory(from works: [SavedWork]) -> [SavedWork] {
        works.filter { !$0.hasEPUB && !$0.isProtected }
    }

    private var freedHistory: [SavedWork] { Self.freedHistory(from: works) }
    private var freeable: [SavedWork] { LocalDataClearing.selectFreeableDownloads(from: works) }
    private var positioned: [SavedWork] { LocalDataClearing.selectReadingPositions(from: works) }

    private func countLabel(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        switch question {
        case .history:
            content.confirmationDialog(
                "Clear Reading History?",
                isPresented: $isPresented,
                titleVisibility: .visible
            ) {
                Button("Clear \(countLabel(freedHistory.count, "Work"))", role: .destructive) {
                    let outcome = WorkActionUndo.softDelete(freedHistory, in: context)
                    toastCenter?.show(outcome, in: context)
                    Haptics.deleted()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Moves works that only remain in your reading history to Recently Deleted for "
                    + "\(PreservedWorkService.recoveryWindowText). Your saved and downloaded works "
                    + "stay where they are, and you can download these works from AO3 again.")
            }
        case .downloads:
            content.confirmationDialog(
                "Free Up Space?",
                isPresented: $isPresented,
                titleVisibility: .visible
            ) {
                Button("Free \(countLabel(freeable.count, "File"))", role: .destructive) {
                    LocalDataClearing.clearFreeableDownloads(from: works, in: context)
                    onMeasure()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes the copies of works you've finished reading and didn't download, "
                    + "favourite or queue. Kudos gets them again from AO3 if you open them.")
            }
        case .positions:
            content.confirmationDialog(
                "Clear Reading Positions?",
                isPresented: $isPresented,
                titleVisibility: .visible
            ) {
                Button("Clear \(countLabel(positioned.count, "Position"))", role: .destructive) {
                    LocalDataClearing.clearReadingPositions(from: works, in: context)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears your place in every work. Your works and their order in Continue Reading "
                    + "stay the same.")
            }
        case .browseCache:
            content.confirmationDialog(
                "Clear Browse Cache?",
                isPresented: $isPresented,
                titleVisibility: .visible
            ) {
                Button("Clear \(cacheLabel)", role: .destructive) {
                    FandomCatalog.shared.clearCache()
                    browseCacheCleared = true
                    onMeasure()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes saved fandom and category lists. Your reading, saved works, and "
                    + "downloads stay untouched; Browse rebuilds the lists next time you open it.")
            }
        }
    }
}
