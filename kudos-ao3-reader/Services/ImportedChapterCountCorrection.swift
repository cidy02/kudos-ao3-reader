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
/// spine items is a failed split, not a correction. It is recorded like any other
/// look that changed nothing, so it does not take a slot at every later launch.
///
/// It runs at each launch. A work is opened again until the file that was measured
/// (its size and modification date) is recorded against the count it had then, so a
/// replaced EPUB with the same "N/N" is not skipped. The record is written only after
/// a package that parsed, saved after each work, and pruned of works that are gone.
/// A plain string left by an older build is not a check. A file that fails to open
/// or to measure is tried again, and after three failures of that same size and date
/// it waits until the file changes. A file that changes between the measurement and
/// the save is left for a later launch. A correction moves the work's clock just past
/// its own last change (`clockStep`), so Folder Sync carries the corrected count
/// instead of bringing the old, equally dated one back, while a real edit made on
/// another device since still wins. The files are opened outside the migration gate.
/// The gate is taken before the fresh read, held through the save, and released on
/// every way out, so a sync that finishes in between cannot be overwritten.
@ModelActor
actor ImportedChapterCountCorrection {
    /// Work id → the file (chapter string, size, modification date) last measured.
    static let checkedKey = "importedChapterCountCorrection.checked"
    /// Runs while a file is opened, outside the migration gate. Nil except in tests.
    nonisolated(unsafe) static var duringMeasureForTesting: (@MainActor () -> Void)?
    /// Runs after a file is measured and before the migration gate is taken, so a
    /// test can change the work or the file in that window. Nil except in tests.
    nonisolated(unsafe) static var beforeSaveForTesting: (@MainActor (URL) -> Void)?
    /// Runs inside the migration gate, immediately before the fresh read. Nil except in tests.
    nonisolated(unsafe) static var duringRereadForTesting: (@MainActor () -> Void)?

    /// What was measured. An older entry is a plain string; that is not a check.
    nonisolated struct CheckedFile: Equatable {
        var chapters: String
        var bytes: Int
        var modified: TimeInterval
        /// Failed opens of this same file. Zero means the file was read.
        var failures: Int = 0

        /// A finished look, or three failed opens of this file, is not opened again.
        func alreadyChecked(chapters: String, bytes: Int, modified: TimeInterval) -> Bool {
            guard self.chapters == chapters, self.bytes == bytes, self.modified == modified else { return false }
            return failures == 0 || failures >= ImportedChapterCountCorrection.failedOpenLimit
        }
    }
    /// Files opened per launch at most, so a large library spreads the cost.
    static let filesPerPass = 30
    /// Failed opens of one unchanged file before it waits for the file to change.
    static let failedOpenLimit = 3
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

    /// A stored check, or nil. A plain string (the record an older build wrote) and
    /// anything else that is not a measurement read as "not checked", and do not crash.
    nonisolated static func checkedFile(stored value: Any) -> CheckedFile? {
        guard let fields = value as? [String: Any],
              let chapters = fields["chapters"] as? String,
              let bytes = fields["bytes"] as? Int,
              let modified = fields["modified"] as? Double
        else { return nil }
        return CheckedFile(
            chapters: chapters, bytes: bytes, modified: modified, failures: fields["failures"] as? Int ?? 0
        )
    }

    /// The file's size and modification date, captured before it is read.
    /// `URL.resourceValues` keeps the first answer on the URL value, so a second
    /// call after the file is replaced still reports the old size. Read the
    /// attributes directly.
    nonisolated static func fileStamp(at url: URL) -> (bytes: Int, modified: TimeInterval)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = (attributes[.size] as? NSNumber)?.intValue,
              let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970
        else { return nil }
        return (bytes, modified)
    }

    private nonisolated static func loadChecked(_ defaults: UserDefaults) -> [String: CheckedFile] {
        guard let raw = defaults.dictionary(forKey: checkedKey) else { return [:] }
        var checked: [String: CheckedFile] = [:]
        for (id, value) in raw {
            if let file = checkedFile(stored: value) { checked[id] = file }
        }
        return checked
    }

    private nonisolated static func store(_ checked: [String: CheckedFile], defaults: UserDefaults) {
        var raw: [String: [String: Any]] = [:]
        for (id, file) in checked {
            raw[id] = [
                "chapters": file.chapters, "bytes": file.bytes, "modified": file.modified, "failures": file.failures
            ]
        }
        defaults.set(raw, forKey: checkedKey)
    }

    /// Records the file just measured, unless it changed while it was being read.
    private func remember(
        _ key: String,
        chapters: String,
        stamp: (bytes: Int, modified: TimeInterval),
        fileURL: URL,
        checked: inout [String: CheckedFile],
        defaults: UserDefaults
    ) {
        guard let now = Self.fileStamp(at: fileURL), now.bytes == stamp.bytes, now.modified == stamp.modified else { return }
        checked[key] = CheckedFile(chapters: chapters, bytes: stamp.bytes, modified: stamp.modified)
        Self.store(checked, defaults: defaults)
    }

    /// Counts a failed open of this file. A different size or date starts again at one.
    private func rememberFailure(
        _ key: String,
        chapters: String,
        stamp: (bytes: Int, modified: TimeInterval),
        checked: inout [String: CheckedFile],
        defaults: UserDefaults
    ) {
        let previous = checked[key]
        let sameFile = previous?.chapters == chapters && previous?.bytes == stamp.bytes
            && previous?.modified == stamp.modified
        let count = sameFile ? (previous?.failures ?? 0) + 1 : 1
        checked[key] = CheckedFile(
            chapters: chapters, bytes: stamp.bytes, modified: stamp.modified, failures: count
        )
        Self.store(checked, defaults: defaults)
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
        var checked = Self.loadChecked(defaults)
        let descriptor = FetchDescriptor<SavedWork>(
            predicate: #Predicate { $0.hasEPUB && !$0.isPendingDeletion && $0.ao3WorkID == nil }
        )
        let candidates = try modelContext.fetch(descriptor).filter { work in
            !Self.isAO3(work.origin) && Self.spineShapedCount(work.chapters) != nil
        }.sorted { $0.dateAdded < $1.dateAdded }
        var opened = 0
        for work in candidates {
            guard opened < Self.filesPerPass else { break }
            await Task.yield()
            let fileURL = work.fileURL
            // No file yet (still downloading from another device): check it later.
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            // Captured before the read. A replace during the read, or a later replace
            // that leaves the chapter string alone, does not match this and is opened again.
            guard let stamp = Self.fileStamp(at: fileURL) else { continue }
            let key = work.id.uuidString
            if checked[key]?.alreadyChecked(
                chapters: work.chapters, bytes: stamp.bytes, modified: stamp.modified
            ) == true {
                continue
            }
            opened += 1
            // The file is opened outside the migration gate, so a launch sync is not
            // turned away for the length of these reads. The gate is taken later,
            // around the fresh read and the save.
            await MainActor.run { Self.duringMeasureForTesting?() }
            // A file that is present but fails to open is counted against this size
            // and date. The same file is tried three times, then left until it changes.
            guard let package = try? EPUBDocument.inspectPackage(ofEPUBAt: fileURL) else {
                rememberFailure(key, chapters: work.chapters, stamp: stamp, checked: &checked, defaults: defaults)
                continue
            }
            let spine = package.readableItemCount
            guard Self.spineShapedCount(work.chapters) == spine,
                  ImportedEPUBStatedChapters.chapters(inEPUBAt: fileURL).isEmpty
            else {
                remember(
                    key, chapters: work.chapters, stamp: stamp, fileURL: fileURL,
                    checked: &checked, defaults: defaults
                )
                continue
            }
            let story = (try? EPUBDocument.storyChapterLengths(ofEPUBAt: fileURL))?.words.count
            // One titled chapter and untitled spine items measure as 1. That is the
            // failed split the chapter bars already refuse, not a real single-chapter
            // book, so the count stays. Record the look: the size and date mean a
            // file that changes later is opened again. A measurement that didn't
            // finish is a failed open, counted like one.
            guard let story else {
                rememberFailure(key, chapters: work.chapters, stamp: stamp, checked: &checked, defaults: defaults)
                continue
            }
            guard let corrected = Self.correctedChapters(
                current: work.chapters, spineCount: spine, storyCount: story
            ) else {
                remember(
                    key, chapters: work.chapters, stamp: stamp, fileURL: fileURL,
                    checked: &checked, defaults: defaults
                )
                continue
            }
            await MainActor.run { Self.beforeSaveForTesting?(fileURL) }
            await saveMeasured(
                id: work.id, chapters: work.chapters, corrected: corrected, stamp: stamp,
                fileURL: fileURL, key: key, checked: &checked, defaults: defaults
            )
        }
        let libraryIDs = Set(try modelContext.fetch(FetchDescriptor<SavedWork>()).map(\.id.uuidString))
        let pruned = checked.filter { libraryIDs.contains($0.key) }
        let storedCount = defaults.dictionary(forKey: Self.checkedKey)?.count ?? 0
        if pruned.count != checked.count || storedCount != pruned.count {
            Self.store(pruned, defaults: defaults)
        }
    }

    /// The gate is held from the fresh read through the save, and released on every
    /// way out. A sync that already holds the gate leaves this work for a later launch.
    private func saveMeasured(
        id: UUID,
        chapters: String,
        corrected: String,
        stamp: (bytes: Int, modified: TimeInterval),
        fileURL: URL,
        key: String,
        checked: inout [String: CheckedFile],
        defaults: UserDefaults
    ) async {
        guard await MainActor.run(body: { PersistenceOperationGate.begin(.migration) }) else { return }
        do {
            try await writeMeasured(
                id: id, chapters: chapters, corrected: corrected, stamp: stamp,
                fileURL: fileURL, key: key, checked: &checked, defaults: defaults
            )
        } catch {
            // The gate is released below, whether the save landed or not.
        }
        await MainActor.run { PersistenceOperationGate.end(.migration) }
    }

    /// Reads the work now and writes the correction from that read. Caller holds the gate.
    private func writeMeasured(
        id: UUID,
        chapters: String,
        corrected: String,
        stamp: (bytes: Int, modified: TimeInterval),
        fileURL: URL,
        key: String,
        checked: inout [String: CheckedFile],
        defaults: UserDefaults
    ) async throws {
        await MainActor.run { Self.duringRereadForTesting?() }
        // A file replaced since the measurement, or a count changed since, is not
        // this measurement. Leave it unchecked so the next launch reads it again.
        guard let live = try currentWork(id: id), !live.work.isPendingDeletion,
              live.work.chapters == chapters,
              let now = Self.fileStamp(at: fileURL),
              now.bytes == stamp.bytes, now.modified == stamp.modified
        else { return }
        live.work.chapters = corrected
        live.work.markModified(live.work.lastModifiedAt.addingTimeInterval(Self.clockStep))
        try live.context.save()
        // Dirty and the check are stored before the gate is released. Dirty is set
        // first: a kill after that still has the upload requested.
        nonisolated(unsafe) let syncDefaults = defaults
        await MainActor.run { FolderSyncService.markDirty(defaults: syncDefaults) }
        checked[key] = CheckedFile(chapters: corrected, bytes: stamp.bytes, modified: stamp.modified)
        Self.store(checked, defaults: defaults)
    }
}
