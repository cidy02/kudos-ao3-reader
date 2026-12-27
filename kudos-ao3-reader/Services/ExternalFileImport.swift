import Foundation
import OSLog
import SwiftData
import SwiftUI

/// Handles files handed to Kudos from *outside* the app — "Open in Kudos" from
/// Files, Safari's download menu, a Reddit or Discord attachment, AirDrop.
///
/// This is the path that actually matches how community copies travel. Before
/// this existed, the only way in was a picker buried in Settings, which means the
/// user had to know the feature was there and go looking for it; the natural
/// gesture is to tap the file where they found it.
///
/// Registered document types live in the Info.plist injection build phase (arrays
/// of dictionaries, which `INFOPLIST_KEY_*` cannot express).
@MainActor
@Observable
final class ExternalFileImport {
    /// The result of the last external import, for the root view to surface.
    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        /// Set when a work was actually added, so the notice can offer to open it.
        let workID: UUID?
    }

    private(set) var isImporting = false
    var notice: Notice?
    private(set) var pendingImport: PendingDocumentImport?
    /// Opened files that are not asked about yet, in the order they came.
    private(set) var waiting: [URL] = []

    /// Takes a file opened from outside the app. Several can come at once, and each
    /// is asked about on its own, one after the other.
    func handle(_ url: URL) async {
        enqueue(url)
        await startNext()
    }

    /// Record receipt before scheduling any asynchronous inspection.
    func enqueue(_ url: URL) {
        guard url.isFileURL else { return }
        waiting.append(url)
    }

    /// Inspects the next waiting file, then lets the root view ask the reader to
    /// confirm or change the detected download date. Does nothing while the file
    /// before it is still asked about, imported, or has a result nobody closed: the
    /// root view calls this again when a sheet of the import has closed.
    ///
    /// Files arriving this way are usually already local (iOS copies them into
    /// `Documents/Inbox` for a document type the app claims), but an iCloud Drive
    /// URL can still be a placeholder, which `UserDocumentImport` waits out.
    func startNext() async {
        guard !isImporting, pendingImport == nil, notice == nil, !waiting.isEmpty else { return }
        let url = waiting.removeFirst()
        isImporting = true
        defer { isImporting = false }

        // A URL delivered by the system may be security-scoped (a file the user
        // picked in another app) or may not (a copy already in our own Inbox).
        // Starting access is harmless in the second case; stopping it must be
        // paired only when it actually started.
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let detection = try await UserDocumentImport.detectDownloadDate(of: url)
            pendingImport = PendingDocumentImport(url: url, detection: detection)
        } catch {
            let fileName = url.lastPathComponent
            let reason = error.localizedDescription
            // A file's name is the reader's business, and the system's reason usually repeats it.
            Log.library.error("Opening \(fileName, privacy: .private) failed: \(reason, privacy: .private)")
            notice = Notice(
                title: "Couldn't Import This File",
                message: error.localizedDescription,
                workID: nil
            )
            removeInboxCopy(at: url)
        }
    }

    func confirm(_ selection: SelectedDocumentImport, in context: ModelContext) async {
        guard pendingImport?.url == selection.url, !isImporting else { return }
        pendingImport = nil
        isImporting = true
        var imported = false
        defer {
            isImporting = false
            // After a successful import Kudos owns a durable copy. On failure,
            // keep the Inbox file so the offered retry still has its input.
            if imported { removeInboxCopy(at: selection.url) }
        }

        let scoped = selection.url.startAccessingSecurityScopedResource()
        defer { if scoped { selection.url.stopAccessingSecurityScopedResource() } }
        do {
            let result = try await UserDocumentImport.perform(
                selection.url, downloadedAt: selection.downloadedAt, importSource: .shareSheet, into: context
            )
            imported = true
            notice = Self.successNotice(for: result)
        } catch {
            let fileName = selection.url.lastPathComponent
            let reason = error.localizedDescription
            // A file's name is the reader's business, and the system's reason usually repeats it.
            Log.library.error("Opening \(fileName, privacy: .private) failed: \(reason, privacy: .private)")
            notice = Notice(
                title: "Couldn't Import This File",
                message: error.localizedDescription,
                workID: nil
            )
        }
    }

    func cancelPendingImport() {
        if let url = pendingImport?.url { removeInboxCopy(at: url) }
        pendingImport = nil
    }

    static func successNotice(
        for result: (outcome: UserEPUBImportOutcome, convertedFrom: ImportedFileFormat?)
    ) -> Notice {
        let work = result.outcome.work
        let converted = result.convertedFrom.map { "Converted from \($0.displayName). Kudos kept the original file." }

        switch result.outcome {
        case .imported:
            return Notice(
                title: "Added to Your Library",
                message: converted ?? "Your file was imported.",
                workID: work.id
            )
        case .restored:
            return Notice(
                title: "Restored to Your Library",
                message: ["This work was already in your library. Its file was restored.", converted]
                    .compactMap { $0 }.joined(separator: " "),
                workID: work.id
            )
        case .duplicate:
            return Notice(
                title: "Already in Your Library",
                message: result.convertedFrom == nil
                    ? "This work is already in your library. Kudos kept one copy."
                    : "This work is already in your library. Kudos kept one copy and updated its original file.",
                workID: work.id
            )
        }
    }

    /// Deletes the system's inbox copy, but only if the URL really is inside our
    /// own container — never a file the user still owns somewhere else.
    private func removeInboxCopy(at url: URL) {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
        let parent = url.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().standardizedFileURL.path
            == inbox.resolvingSymlinksInPath().standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
