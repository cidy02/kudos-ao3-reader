import Foundation
import SwiftData

/// Corrects the chapter count on works imported before imports counted story
/// chapters only (owner, 2026-12-25: "Add the fix").
///
/// An import with no chapter figure of its own (a converted PDF, a plain EPUB) took
/// its chapter count from the EPUB's spine, which includes front matter such as a
/// converted PDF's "Preface". The chapter bars measure story chapters only, so those
/// works drew one extra bar, and "Ch N of M" counted the Preface. New imports count
/// story chapters (`UserEPUBInspection.localChapterCount`); this brings older ones in
/// line.
///
/// A work changes only when all of these hold, which is exactly what an older import
/// wrote: it isn't an AO3 work (AO3 sets its own count), its file states no chapter
/// figure of its own, its count is "N/N" with N the spine's length, and the measured
/// story chapters are fewer but more than one. One titled chapter against untitled
/// spine items is a failed split, not a correction, and is not recorded as checked.
///
/// It runs at each launch, but each work is looked at once for a given count: the
/// count it was checked at is remembered, so only works that are new here (restored,
/// synced in, a file that arrived since) or whose count changed are opened again. A
/// correction moves the work's clock just past its own last change (`clockStep`), so
/// Folder Sync carries the corrected count instead of bringing the old, equally dated
/// one back, while a real edit made on another device since still wins.
@ModelActor
actor ImportedChapterCountCorrection {
    /// Work id → the chapter count it was last checked at.
    static let checkedKey = "importedChapterCountCorrection.checked"
    /// Files opened per launch at most, so a large library spreads the cost.
    static let filesPerPass = 30
    /// How far a correction moves the work's clock: past an equal copy in the sync
    /// folder (stamps travel with millisecond precision), never past a real later edit.
    nonisolated static let clockStep: TimeInterval = 0.01

    /// The corrected count, or nil when this work's count must stay as it is.
    /// One story chapter against a longer spine is a failed split (the chapter bars
    /// draw equal bars for that), not a book that really has a single chapter, so it
    /// is not rewritten to "1/1".
    nonisolated static func correctedChapters(current: String, spineCount: Int, storyCount: Int?) -> String? {
        guard let posted = spineShapedCount(current), posted == spineCount,
              let storyCount, storyCount > 1, storyCount < posted
        else { return nil }
        return "\(storyCount)/\(storyCount)"
    }

    /// N for a count shaped "N/N" with N above 1, the only shape an older import wrote
    /// from the spine; nil otherwise. Needs no file, so it rules most works out first.
    nonisolated static func spineShapedCount(_ chapters: String) -> Int? {
        let parts = chapters.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let posted = Int(parts[0]), let total = Int(parts[1]),
              posted == total, posted > 1
        else { return nil }
        return posted
    }

    /// Whether the work came from somewhere that sets its own chapter count.
    nonisolated static func isAO3(_ origin: WorkOrigin) -> Bool {
        origin == .archiveOfOurOwn || origin == .archiveOfOurOwnMirror
    }

    /// The work as the store holds it now, in a context of its own, so nothing read
    /// earlier in the pass stands in for it.
    private func currentWork(id: UUID) throws -> (work: SavedWork, context: ModelContext)? {
        let context = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let work = try context.fetch(descriptor).first else { return nil }
        return (work, context)
    }

    func run(defaults: UserDefaults = .standard) async throws {
        guard await MainActor.run(body: { PersistenceOperationGate.begin(.migration) }) else { return }
        do {
            var checked = defaults.dictionary(forKey: Self.checkedKey) as? [String: String] ?? [:]
            let descriptor = FetchDescriptor<SavedWork>(
                predicate: #Predicate { $0.hasEPUB && !$0.isPendingDeletion && $0.ao3WorkID == nil }
            )
            let candidates = try modelContext.fetch(descriptor).filter { work in
                !Self.isAO3(work.origin) && Self.spineShapedCount(work.chapters) != nil
                    && checked[work.id.uuidString] != work.chapters
            }
            var opened = 0
            var changed = false
            for work in candidates {
                guard opened < Self.filesPerPass else { break }
                await Task.yield()
                let fileURL = work.fileURL
                // No file yet (still downloading from another device): check it later.
                guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
                opened += 1
                let key = work.id.uuidString
                // An unreadable file stays unreadable: record it, so it doesn't use up a
                // later launch's budget ahead of works that can be corrected.
                guard let package = try? EPUBDocument.inspectPackage(ofEPUBAt: fileURL) else {
                    checked[key] = work.chapters
                    continue
                }
                let spine = package.readableItemCount
                guard Self.spineShapedCount(work.chapters) == spine,
                      ImportedEPUBStatedChapters.chapters(inEPUBAt: fileURL).isEmpty
                else {
                    checked[key] = work.chapters
                    continue
                }
                let story = (try? EPUBDocument.storyChapterLengths(ofEPUBAt: fileURL))?.words.count
                // One titled chapter and untitled spine items measure as 1. That is the
                // failed split the chapter bars already refuse, not a real single-chapter
                // book. Leave the count, and don't record the check, so a later parse can
                // still correct a real Preface.
                if story == 1, spine > 1 { continue }
                guard let corrected = Self.correctedChapters(
                    current: work.chapters, spineCount: spine, storyCount: story
                ) else {
                    checked[key] = work.chapters
                    continue
                }
                // Write from a fresh read, saved at once: the pass can take a while, and
                // the user may have opened or changed this work since it began. Stepping
                // a stale clock would move the record's clock backwards.
                // A failed read, like a failed save, leaves this work for a later launch,
                // so corrections already saved this pass still get their sync upload.
                guard let live = try? currentWork(id: work.id), !live.work.isPendingDeletion,
                      live.work.chapters == work.chapters
                else { continue }
                live.work.chapters = corrected
                live.work.markModified(live.work.lastModifiedAt.addingTimeInterval(Self.clockStep))
                // One work's failed save leaves it for a later launch; the rest go on.
                do { try live.context.save() } catch { continue }
                checked[key] = corrected
                changed = true
            }
            if changed {
                // The sync observer looks only at row counts and whole-second stamps, so
                // a 10 ms step goes unseen: ask for the next upload directly, or another
                // device keeps reading the old count until something else changes here.
                nonisolated(unsafe) let syncDefaults = defaults
                await MainActor.run { FolderSyncService.markDirty(defaults: syncDefaults) }
            }
            defaults.set(checked, forKey: Self.checkedKey)
        } catch {
            await MainActor.run { PersistenceOperationGate.end(.migration) }
            throw error
        }
        await MainActor.run { PersistenceOperationGate.end(.migration) }
    }
}
