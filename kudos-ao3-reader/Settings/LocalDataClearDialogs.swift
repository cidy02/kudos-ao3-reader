import SwiftData
import SwiftUI

/// The four confirmations behind Privacy and local data's clear actions, shared by
/// that page and the Privacy settings page (board 51) so a clear asks the same
/// question, with the same words, wherever it is started from.
struct LocalDataClearDialogs: ViewModifier {
    let works: [SavedWork]
    @Binding var confirmHistory: Bool
    @Binding var confirmDownloads: Bool
    @Binding var confirmPositions: Bool
    @Binding var confirmBrowseCache: Bool
    @Binding var browseCacheCleared: Bool
    /// The cache size as the host prints it ("118 MB", or an em dash before the scan).
    let cacheLabel: String
    /// Re-measure after a clear that changes bytes on disk.
    let onMeasure: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?

    /// Works that are here only because they were read: the local reading history the
    /// "Clear Reading History" action moves to Recently Deleted, on every synced device.
    /// The dialog promises that everything else stays:
    /// - saved, favourited, imported and AO3-404'd works (`isProtected`);
    /// - works in a queue or collection, whether or not it keeps downloads;
    /// - works never opened (added from a list, so there was never a file to free);
    /// - works whose file hasn't arrived from another device yet;
    /// - works another device may still be reading as HTML (`mayHaveCopyElsewhere`).
    static func freedHistory(from works: [SavedWork]) -> [SavedWork] {
        works.filter { work in
            !work.hasLocalCopy && !work.remoteEPUBPending && !work.isProtected && !mayHaveCopyElsewhere(work)
                && (work.hasStartedReading || work.isFinished)
                && work.activeQueueMemberships.isEmpty && work.activeCollections.isEmpty
        }
    }

    /// AO3 stopped sending EPUBs on 2026-12-04. HTML copies date from then, and they and
    /// their places stay on the device that made them.
    static let firstHTMLDownloads = Date(timeIntervalSince1970: 1_796_342_400)

    /// A work downloaded since then: another device may be reading its HTML copy, which
    /// nothing here can see. Clearing it here would sync and take it off that device too.
    static func mayHaveCopyElsewhere(_ work: SavedWork) -> Bool {
        guard AO3HTMLLibraryGate.isEnabled, let downloaded = work.downloadedAt else { return false }
        return downloaded >= firstHTMLDownloads
    }

    private var freedHistory: [SavedWork] { Self.freedHistory(from: works) }
    private var freeable: [SavedWork] { LocalDataClearing.selectFreeableDownloads(from: works) }
    private var positioned: [SavedWork] { LocalDataClearing.selectReadingPositions(from: works) }

    private func countLabel(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                "Clear Reading History?",
                isPresented: $confirmHistory,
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
                    + "\(PreservedWorkService.recoveryWindowText), on the other devices you sync Kudos "
                    + "with too. Works you saved, downloaded, or put in a queue or collection stay "
                    + "where they are, and you can download these works from AO3 again.")
            }
            .confirmationDialog(
                "Free Up Space?",
                isPresented: $confirmDownloads,
                titleVisibility: .visible
            ) {
                Button("Free \(countLabel(freeable.count, "File"))", role: .destructive) {
                    LocalDataClearing.clearFreeableDownloads(from: works, in: context)
                    onMeasure()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(AO3HTMLLibraryStore.mentionsHTMLCopies
                    ? "Removes the EPUB copies of works you've finished reading and didn't download, "
                        + "favourite or queue. If you open one again, AO3 may send it as HTML. HTML downloads stay."
                    : "Removes the copies of works you've finished reading and didn't download, "
                        + "favourite or queue. Kudos gets them again from AO3 if you open them.")
            }
            .confirmationDialog(
                "Clear Reading Positions?",
                isPresented: $confirmPositions,
                titleVisibility: .visible
            ) {
                Button("Clear \(countLabel(positioned.count, "Position"))", role: .destructive) {
                    LocalDataClearing.clearReadingPositions(from: works, in: context)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears your place in every work, on this device and on the others you sync Kudos with."
                    + (AO3HTMLLibraryStore.mentionsHTMLCopies
                        ? " Your place in an HTML download on another device stays." : "")
                    + " Your works and their order in Continue Reading stay the same.")
            }
            .confirmationDialog(
                "Clear Browse Cache?",
                isPresented: $confirmBrowseCache,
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
