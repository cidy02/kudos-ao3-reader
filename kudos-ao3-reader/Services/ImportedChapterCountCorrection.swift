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
/// story chapters are fewer but more than one. A part of the book is known not to be
/// story only when the file's own contents list names it Preface, Summary or Afterword;
/// if that list leaves out any part (it may be a chapter), the count stays as it is. So
/// does a single measured chapter, which is a failed split. Both are recorded like any
/// other look that changed nothing, so they do not take a slot at every later launch.
///
/// A work the reader is past the first part of, or has started without a stored
/// position in the whole book, keeps its old count: its place counts the Preface too,
/// and against the smaller total it would look one chapter further along, or finished.
/// It isn't opened or recorded, so it is corrected if that place is ever cleared.
///
/// It runs at each launch. A work is opened again until the file that was measured
/// (its size and modification date) is recorded against the count it had then, so a
/// replaced EPUB with the same "N/N" is not skipped. The record is written only after
/// a package that parsed, saved after each work, and pruned of works that are gone.
/// A plain string left by an older build is not a check. A file that fails to open
/// or to measure is tried again. After three failures of that same size and date it
/// rests for seven days (`failureRest`), then takes a slot again; a changed size or
/// date is tried at once. A file that changes between the measurement and the save,
/// a work that has become an AO3 work, or one the app holds an unsaved change of, is
/// left for a later launch.
///
/// The files are opened outside the migration gate. The correction itself is one
/// synchronous block on the main actor, with no await in it: take the gate, read the
/// work again, apply the same eligibility rule, mark Folder Sync dirty, save, write
/// the record, and let go of the gate. Reconversion, import and backup restore write
/// the library EPUB on the main actor, so none of them can replace the file or change
/// the work inside that block, and a sync or backup cannot see the gate held. A
/// correction moves the work's clock just past its own last change (`clockStep`), so
/// Folder Sync carries the corrected count instead of bringing the old, equally dated
/// one back, while a real edit made on another device since still wins. Dirty is set
/// before the save, so a kill between them still asks for the upload. After a pass that
/// corrected anything, the usual delayed upload is asked for once, if Folder Sync is on.
@ModelActor
actor ImportedChapterCountCorrection {
    /// Work id → the file (chapter string, size, modification date) last measured.
    static let checkedKey = "importedChapterCountCorrection.checked"
    /// Runs while a file is opened, outside the migration gate. Nil except in tests.
    nonisolated(unsafe) static var duringMeasureForTesting: (@MainActor () -> Void)?
    /// Runs after a file is measured and before the migration gate is taken, so a
    /// test can change the work or the file in that window. Nil except in tests.
    nonisolated(unsafe) static var beforeSaveForTesting: (@MainActor (URL) -> Void)?
    /// Runs inside the final block, after the gate is taken and before the fresh read.
    /// Nil except in tests.
    nonisolated(unsafe) static var duringRereadForTesting: (@MainActor () -> Void)?
    /// Replaces the context save inside the final block. Nil except in tests.
    nonisolated(unsafe) static var saveForTesting: (@MainActor (ModelContext) throws -> Void)?

    /// Size and modification date of the file that was opened.
    nonisolated struct FileStamp: Equatable, Sendable {
        var bytes: Int
        var modified: TimeInterval
    }

    /// One measured file: the count it had, where it was, and what it measured as.
    private nonisolated struct Measured: Sendable {
        var id: UUID
        var chapters: String
        var corrected: String
        var stamp: FileStamp
        var fileURL: URL
        var key: String
    }

    /// The fields the eligibility rule reads. One value, so the first filter and the
    /// fresh read call the same function.
    private nonisolated struct WorkFacts {
        var hasEPUB: Bool
        var isPendingDeletion: Bool
        var ao3WorkID: Int?
        var origin: WorkOrigin
        var chapters: String
        var fileURL: URL
        /// The reader's place counts the Preface, so against the smaller total it would
        /// read one chapter too far: without a whole-book position in "% read", and past
        /// the first part always, in "Chapter N of M" and the caught-up check.
        var placeDependsOnCount: Bool

        init(_ work: SavedWork) {
            hasEPUB = work.hasEPUB
            isPendingDeletion = work.isPendingDeletion
            ao3WorkID = work.ao3WorkID
            origin = work.origin
            chapters = work.chapters
            fileURL = work.fileURL
            placeDependsOnCount = work.lastSpineIndex > 0
                || (work.hasStartedReading && work.publicationProgress == nil)
        }
    }

    /// What was measured. An older entry is a plain string; that is not a check.
    nonisolated struct CheckedFile: Equatable, Sendable {
        var chapters: String
        var bytes: Int
        var modified: TimeInterval
        /// Failed opens of this same file. Zero means the file was read.
        var failures: Int = 0
        /// When this file was last tried. Absent on a record written before rests existed.
        var tried: TimeInterval? = nil

        /// A finished look is not opened again. Three failures of this same file rest
        /// until `failureRest` has passed since the last try; without a try date, or
        /// before the third failure, it is opened.
        func skipsOpen(chapters: String, bytes: Int, modified: TimeInterval, now: Date) -> Bool {
            guard self.chapters == chapters, self.bytes == bytes, self.modified == modified else { return false }
            if failures == 0 { return true }
            guard failures >= ImportedChapterCountCorrection.failedOpenLimit, let tried else { return false }
            return now.timeIntervalSince1970 < tried + ImportedChapterCountCorrection.failureRest
        }
    }
    /// Files opened per launch at most, so a large library spreads the cost.
    static let filesPerPass = 30
    /// Failed opens of one unchanged file before it rests.
    static let failedOpenLimit = 3
    /// How long a file that failed `failedOpenLimit` times waits before the next try.
    static let failureRest: TimeInterval = 7 * 24 * 60 * 60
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

    /// The works this pass may change. The first filter and the fresh read both use it.
    private nonisolated static func canCorrect(_ work: WorkFacts) -> Bool {
        work.hasEPUB && !work.isPendingDeletion && work.ao3WorkID == nil
            && !isAO3(work.origin) && spineShapedCount(work.chapters) != nil
            && !work.placeDependsOnCount
    }

    /// The measured work is still that work: eligible, same count, same file.
    private nonisolated static func stillMeasured(
        _ work: WorkFacts, stamp: FileStamp?, _ measured: Measured
    ) -> Bool {
        canCorrect(work) && work.chapters == measured.chapters
            && work.fileURL == measured.fileURL && stamp == measured.stamp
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
            chapters: chapters, bytes: bytes, modified: modified,
            failures: fields["failures"] as? Int ?? 0, tried: fields["tried"] as? Double
        )
    }

    /// The file's size and modification date, captured before it is read.
    /// `URL.resourceValues` keeps the first answer on the URL value, so a second
    /// call after the file is replaced still reports the old size. Read the
    /// attributes directly.
    nonisolated static func fileStamp(at url: URL) -> FileStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = (attributes[.size] as? NSNumber)?.intValue,
              let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970
        else { return nil }
        return FileStamp(bytes: bytes, modified: modified)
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
            raw[id] = Self.fields(for: file)
        }
        defaults.set(raw, forKey: checkedKey)
    }

    private nonisolated static func fields(for file: CheckedFile) -> [String: Any] {
        var fields: [String: Any] = [
            "chapters": file.chapters, "bytes": file.bytes,
            "modified": file.modified, "failures": file.failures
        ]
        if let tried = file.tried { fields["tried"] = tried }
        return fields
    }

    /// Records the file just measured, unless it changed while it was being read.
    private func remember(
        _ measured: Measured,
        checked: inout [String: CheckedFile],
        defaults: UserDefaults
    ) {
        guard let now = Self.fileStamp(at: measured.fileURL), now == measured.stamp else { return }
        checked[measured.key] = CheckedFile(
            chapters: measured.chapters, bytes: measured.stamp.bytes, modified: measured.stamp.modified
        )
        Self.store(checked, defaults: defaults)
    }

    /// Counts a failed open of this file. A different size or date starts again at one.
    private func rememberFailure(
        _ measured: Measured,
        now: Date,
        checked: inout [String: CheckedFile],
        defaults: UserDefaults
    ) {
        let previous = checked[measured.key]
        let sameFile = previous?.chapters == measured.chapters && previous?.bytes == measured.stamp.bytes
            && previous?.modified == measured.stamp.modified
        let count = sameFile ? (previous?.failures ?? 0) + 1 : 1
        checked[measured.key] = CheckedFile(
            chapters: measured.chapters, bytes: measured.stamp.bytes, modified: measured.stamp.modified,
            failures: count, tried: now.timeIntervalSince1970
        )
        Self.store(checked, defaults: defaults)
    }

    /// The work as the store holds it now, fetched in `context`.
    private nonisolated static func storedWork(
        id: UUID, in context: ModelContext
    ) throws -> (work: SavedWork, context: ModelContext)? {
        var descriptor = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let work = try context.fetch(descriptor).first else { return nil }
        return (work, context)
    }

    func run(defaults: UserDefaults = .standard, now: Date = Date()) async throws {
        var checked = Self.loadChecked(defaults)
        let descriptor = FetchDescriptor<SavedWork>(
            predicate: #Predicate { $0.hasEPUB && !$0.isPendingDeletion && $0.ao3WorkID == nil }
        )
        let candidates = try modelContext.fetch(descriptor).filter { work in
            Self.canCorrect(WorkFacts(work))
        }.sorted { $0.dateAdded < $1.dateAdded }
        var opened = 0
        var corrections = 0
        for work in candidates {
            guard opened < Self.filesPerPass else { break }
            await Task.yield()
            let fileURL = work.fileURL
            // No file yet (still downloading from another device): check it later.
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            // Captured before the read. A replace during the read, or a later replace
            // that leaves the chapter string alone, does not match this and is opened again.
            guard let stamp = Self.fileStamp(at: fileURL) else { continue }
            var measured = Measured(
                id: work.id, chapters: work.chapters, corrected: "", stamp: stamp,
                fileURL: fileURL, key: work.id.uuidString
            )
            if checked[measured.key]?.skipsOpen(
                chapters: measured.chapters, bytes: stamp.bytes, modified: stamp.modified, now: now
            ) == true {
                continue
            }
            opened += 1
            // The file is opened outside the migration gate, so a launch sync is not
            // turned away for the length of these reads.
            await MainActor.run { Self.duringMeasureForTesting?() }
            // A file that is present but fails to open is counted against this size
            // and date. Three failures, then it rests for seven days.
            guard let package = try? EPUBDocument.inspectPackage(ofEPUBAt: fileURL) else {
                rememberFailure(measured, now: now, checked: &checked, defaults: defaults)
                continue
            }
            let spine = package.readableItemCount
            guard Self.spineShapedCount(work.chapters) == spine,
                  ImportedEPUBStatedChapters.chapters(inEPUBAt: fileURL).isEmpty
            else {
                remember(measured, checked: &checked, defaults: defaults)
                continue
            }
            // An incomplete contents list measures as nil, and a single story chapter is
            // a failed split the chapter bars already refuse, so the count stays. Record
            // the look: the size and date mean a file that changes later is opened again.
            // A measurement that didn't finish is a failed open, counted like one.
            let story: Int?
            do {
                story = try ImportedStoryChapters.count(inEPUBAt: fileURL)
            } catch {
                rememberFailure(measured, now: now, checked: &checked, defaults: defaults)
                continue
            }
            guard let corrected = Self.correctedChapters(
                current: work.chapters, spineCount: spine, storyCount: story
            ) else {
                remember(measured, checked: &checked, defaults: defaults)
                continue
            }
            await MainActor.run { Self.beforeSaveForTesting?(fileURL) }
            measured.corrected = corrected
            if let record = await commit(measured, defaults: defaults) {
                checked[measured.key] = record
                corrections += 1
            }
        }
        if corrections > 0 { await requestUpload(defaults: defaults) }
        let libraryIDs = Set(try modelContext.fetch(FetchDescriptor<SavedWork>()).map(\.id.uuidString))
        let pruned = checked.filter { libraryIDs.contains($0.key) }
        let storedCount = defaults.dictionary(forKey: Self.checkedKey)?.count ?? 0
        if pruned.count != checked.count || storedCount != pruned.count {
            Self.store(pruned, defaults: defaults)
        }
    }

    /// Asks `FolderSyncObserver` for its usual delayed upload. Its own check compares
    /// whole seconds and can't see `clockStep`, so without this the corrected counts
    /// would wait for the next change, or for the app to leave the screen.
    private func requestUpload(defaults: UserDefaults) async {
        await MainActor.run {
            let sync = FolderSyncService.snapshot(defaults: defaults)
            guard sync.isConnected, sync.autoSyncEnabled else { return }
            NotificationCenter.default.post(name: .kudosSyncRelevantSettingChanged, object: self)
        }
    }

    /// Gate, fresh read, dirty flag, save and record, with no await between them.
    /// A sync that already holds the gate leaves this work for a later launch.
    /// Reconversion, import and restore write the library EPUB on the main actor
    /// (`ReadingQueueService.replaceEPUB`, `copyImportedEPUB`), so they cannot run
    /// during this block. Folder sync's off-actor write goes to the sync folder.
    private func commit(_ measured: Measured, defaults: UserDefaults) async -> CheckedFile? {
        let container = modelContainer
        return await MainActor.run {
            guard PersistenceOperationGate.begin(.migration) else { return nil }
            defer { PersistenceOperationGate.end(.migration) }
            Self.duringRereadForTesting?()
            // An unsaved change of this work in the app's own context would write its old
            // count back when it is saved (a save stores every field), and may be the
            // reader's new place. Leave the work for a later launch.
            let appContext = container.mainContext
            guard !appContext.changedModelsArray.contains(where: { ($0 as? SavedWork)?.id == measured.id })
            else { return nil }
            guard let live = try? Self.storedWork(id: measured.id, in: ModelContext(container)),
                  Self.stillMeasured(
                    WorkFacts(live.work), stamp: Self.fileStamp(at: live.work.fileURL), measured
                  )
            else { return nil }
            // Before the save: a kill after the save still has the upload requested.
            // A failed save costs one needless sync.
            FolderSyncService.markDirty(defaults: defaults)
            live.work.chapters = measured.corrected
            live.work.markModified(live.work.lastModifiedAt.addingTimeInterval(Self.clockStep))
            do {
                if let save = Self.saveForTesting {
                    try save(live.context)
                } else {
                    try live.context.save()
                }
            } catch {
                return nil
            }
            // A copy the app already has loaded keeps the old count until it is fetched
            // again, and the next edit of it would store that count.
            _ = try? Self.storedWork(id: measured.id, in: appContext)
            let record = CheckedFile(
                chapters: measured.corrected, bytes: measured.stamp.bytes, modified: measured.stamp.modified
            )
            Self.writeRecord(measured.key, record, defaults: defaults)
            return record
        }
    }

    private nonisolated static func writeRecord(_ key: String, _ file: CheckedFile, defaults: UserDefaults) {
        var raw = defaults.dictionary(forKey: checkedKey) ?? [:]
        raw[key] = fields(for: file)
        defaults.set(raw, forKey: checkedKey)
    }
}
