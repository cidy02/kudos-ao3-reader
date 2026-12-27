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
/// It runs at each launch. A work is opened again until the file that was measured
/// (its size and modification date) is recorded against the count it had then, so a
/// replaced EPUB with the same "N/N" is not skipped. The record is written only after
/// a package that parsed, saved after each work, and pruned of works that are gone.
/// A plain string left by an older build is not a check. A file that fails to open,
/// or that changes between the measurement and the save, is left for a later launch.
/// A correction moves the work's clock just past its own last change (`clockStep`),
/// so Folder Sync carries the corrected count instead of bringing the old, equally
/// dated one back, while a real edit made on another device since still wins. The
/// migration gate is held only around each save, so opening the EPUBs does not make
/// a launch sync record a failure.
@ModelActor
actor ImportedChapterCountCorrection {
    /// Work id → the file (chapter string, size, modification date) last measured.
    static let checkedKey = "importedChapterCountCorrection.checked"
    /// Runs while a file is opened, outside the migration gate. Nil except in tests.
    nonisolated(unsafe) static var duringMeasureForTesting: (@MainActor () -> Void)?
    /// Runs after a file is measured and before it is saved, still outside the gate,
    /// so a test can replace the EPUB in that window. Nil except in tests.
    nonisolated(unsafe) static var beforeSaveForTesting: (@MainActor (URL) -> Void)?

    /// What was measured. An older entry is a plain string; that is not a check.
    nonisolated struct CheckedFile: Equatable {
        var chapters: String
        var bytes: Int
        var modified: TimeInterval

        func matches(chapters: String, bytes: Int, modified: TimeInterval) -> Bool {
            self.chapters == chapters && self.bytes == bytes && self.modified == modified
        }
    }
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

    /// A stored check, or nil. A plain string (the record an older build wrote) and
    /// anything else that is not a measurement read as "not checked", and do not crash.
    nonisolated static func checkedFile(stored value: Any) -> CheckedFile? {
        let fields: [String: Any]
        if let dictionary = value as? [String: Any] {
            fields = dictionary
        } else if let dictionary = value as? NSDictionary {
            var copy: [String: Any] = [:]
            for (key, object) in dictionary {
                guard let key = key as? String else { return nil }
                copy[key] = object
            }
            fields = copy
        } else {
            return nil
        }
        guard let chapters = fields["chapters"] as? String,
              let bytes = wholeNumber(fields["bytes"]),
              let modified = realNumber(fields["modified"])
        else { return nil }
        return CheckedFile(chapters: chapters, bytes: bytes, modified: modified)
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

    private nonisolated static func wholeNumber(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        return nil
    }

    private nonisolated static func realNumber(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let double = value as? Double { return double }
        return nil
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
            raw[id] = ["chapters": file.chapters, "bytes": file.bytes, "modified": file.modified]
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
        }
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
            if checked[key]?.matches(chapters: work.chapters, bytes: stamp.bytes, modified: stamp.modified) == true {
                continue
            }
            opened += 1
            // The file is opened outside the migration gate. The gate is taken only
            // around the save below, so a launch sync is not turned away for the
            // length of these reads.
            await MainActor.run { Self.duringMeasureForTesting?() }
            // A file that is present but fails to open is not recorded: it may be a
            // placeholder or a transient read, and a later launch has to try it again.
            guard let package = try? EPUBDocument.inspectPackage(ofEPUBAt: fileURL) else { continue }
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
            // book. Leave the count, and don't record the check, so a later parse can
            // still correct a real Preface. A measurement that didn't finish is not a
            // check either.
            guard let story else { continue }
            if story == 1, spine > 1 { continue }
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
            // Write from a fresh read, saved at once: the pass can take a while, and
            // the user may have opened or changed this work since it began. Stepping
            // a stale clock would move the record's clock backwards.
            // A file replaced since the measurement is not this measurement: leave it
            // unchecked so the new bytes are read next launch.
            guard let live = try? currentWork(id: work.id), !live.work.isPendingDeletion,
                  live.work.chapters == work.chapters,
                  let now = Self.fileStamp(at: fileURL),
                  now.bytes == stamp.bytes, now.modified == stamp.modified
            else { continue }
            live.work.chapters = corrected
            live.work.markModified(live.work.lastModifiedAt.addingTimeInterval(Self.clockStep))
            // One work's failed save, or a sync that already holds the gate, leaves it
            // for a later launch; the rest go on.
            let began = await MainActor.run { PersistenceOperationGate.begin(.migration) }
            guard began else { continue }
            do {
                try live.context.save()
            } catch {
                await MainActor.run { PersistenceOperationGate.end(.migration) }
                continue
            }
            // Dirty and the check are stored before the next file, and before the
            // gate is released. Dirty is set first: a kill after that still has
            // the upload requested, and the check is written on the next launch.
            nonisolated(unsafe) let syncDefaults = defaults
            await MainActor.run { FolderSyncService.markDirty(defaults: syncDefaults) }
            checked[key] = CheckedFile(chapters: corrected, bytes: stamp.bytes, modified: stamp.modified)
            Self.store(checked, defaults: defaults)
            await MainActor.run { PersistenceOperationGate.end(.migration) }
        }
        let libraryIDs = Set(try modelContext.fetch(FetchDescriptor<SavedWork>()).map(\.id.uuidString))
        let pruned = checked.filter { libraryIDs.contains($0.key) }
        let storedCount = defaults.dictionary(forKey: Self.checkedKey)?.count ?? 0
        if pruned.count != checked.count || storedCount != pruned.count {
            Self.store(pruned, defaults: defaults)
        }
    }
}
