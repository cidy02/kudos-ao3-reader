import Foundation
import SwiftData

/// One-time correction of the chapter count on works imported before imports
/// counted story chapters only (owner, 2026-12-25: "Add the fix").
///
/// An import with no chapter figure of its own (a converted PDF, a plain EPUB) took
/// its chapter count from the EPUB's spine, which includes front matter such as a
/// converted PDF's "Preface". The chapter bars measure story chapters only, so those
/// works drew one extra bar, and "Ch N of M" counted the Preface. New imports count
/// story chapters (`UserEPUBInspection.localChapterCount`); this brings the older
/// ones in line, once per device.
///
/// It changes a work only when its count is exactly the one an older import wrote
/// from the spine ("N/N" with N the spine's length) and the measured story chapters
/// are fewer. A count from anywhere else (a calibre or FanFicFare metadata page, an
/// edit) only matches that shape by coincidence, and then the measured story chapters
/// still have to be fewer. AO3 works are left alone entirely, since AO3 sets theirs.
///
/// Local and derived, like `SavedWorkChapterWordCountBackfill`: it never calls
/// `markModified()`, so Folder Sync timestamps don't move; every device runs the same
/// correction on its own copy of the file.
@ModelActor
actor ImportedChapterCountCorrection {
    static let doneKey = "importedChapterCountCorrection.v1.done"

    /// The corrected count, or nil when this work's count must stay as it is.
    nonisolated static func correctedChapters(current: String, spineCount: Int, storyCount: Int?) -> String? {
        let parts = current.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let posted = Int(parts[0]), let total = Int(parts[1]),
              posted == total, posted == spineCount, posted > 1,
              let storyCount, storyCount > 0, storyCount < posted
        else { return nil }
        return "\(storyCount)/\(storyCount)"
    }

    /// Whether the work came from somewhere that sets its own chapter count.
    nonisolated static func isAO3(_ origin: WorkOrigin) -> Bool {
        origin == .archiveOfOurOwn || origin == .archiveOfOurOwnMirror
    }

    /// Runs once. Leaves the flag unset when the pass could not run or did not
    /// finish, so the next launch tries again.
    func run(defaults: UserDefaults = .standard) async throws {
        guard !defaults.bool(forKey: Self.doneKey) else { return }
        guard await MainActor.run(body: { PersistenceOperationGate.begin(.migration) }) else { return }
        do {
            let descriptor = FetchDescriptor<SavedWork>(
                predicate: #Predicate { $0.hasEPUB && !$0.isPendingDeletion && $0.ao3WorkID == nil }
            )
            let candidates = try modelContext.fetch(descriptor)
            var changed = false
            for work in candidates where !Self.isAO3(work.origin) && !work.chapters.isEmpty {
                await Task.yield()
                let fileURL = work.fileURL
                guard FileManager.default.fileExists(atPath: fileURL.path),
                      let package = try? EPUBDocument.inspectPackage(ofEPUBAt: fileURL)
                else { continue }
                // The cheap check first: only a count that equals the spine's length can
                // be one an older import wrote. Measuring opens the whole file.
                let spine = package.readableItemCount
                guard Self.correctedChapters(current: work.chapters, spineCount: spine, storyCount: spine - 1) != nil
                else { continue }
                let story = (try? EPUBDocument.storyChapterLengths(ofEPUBAt: fileURL))?.words.count
                guard let corrected = Self.correctedChapters(
                    current: work.chapters, spineCount: spine, storyCount: story
                ) else { continue }
                work.chapters = corrected
                changed = true
            }
            if changed { try modelContext.save() }
            defaults.set(true, forKey: Self.doneKey)
        } catch {
            await MainActor.run { PersistenceOperationGate.end(.migration) }
            throw error
        }
        await MainActor.run { PersistenceOperationGate.end(.migration) }
    }
}
