import Foundation
import Observation
import OSLog
import SwiftData

/// Where an HTML download lives and how far it has been read (T-677, PHONE TEST
/// BUILD). No SwiftData schema change: the file is `Works/<work uuid>.html`, beside
/// the EPUBs, and the reading place is kept in `UserDefaults` by work id, so this
/// build can be installed over a normal one and back again. Backup, Folder Sync and
/// the footprint sweep only touch `.epub` names, so they leave these files alone;
/// the copy and its place stay on this device.
enum AO3HTMLLibraryStore {
    nonisolated struct Progress: Codable, Equatable, Sendable {
        var chapter: Int
        var fraction: Double
        /// When this device last read the copy. Orders the shelves for an HTML work
        /// without writing the synced `lastReadDate`.
        var readAt: Date?
        /// The chapter's number (1-based, story chapters only) and how many there are,
        /// so the shelves and Work Details can show progress outside the reader.
        /// Nil in places saved by earlier builds.
        var chapterNumber: Int? = nil
        var chapterCount: Int? = nil
        /// On a section that isn't a chapter (preface, Afterword): how many chapters
        /// come before it, so the end of a work reads as the end, not chapter one.
        var chaptersBefore: Int? = nil
        /// The part of a long section on screen, how many parts it had, and the place
        /// in that part, so a place at a part's very end reopens there.
        var part: Int? = nil
        var partCount: Int? = nil
        var partFraction: Double? = nil
        /// A place carried over from the EPUB: when that had last been read. A later read of
        /// it moves the place, until the copy itself is read.
        var epubReadAt: Date? = nil

        /// The chapter to name on a card: this one, or the last one read.
        var displayChapter: Int? {
            chapterNumber ?? chaptersBefore.flatMap { $0 > 0 ? $0 : nil }
        }

        /// 0…1 through the story, when the chapter numbers are known.
        var storyFraction: Double? {
            if chapterNumber == nil, let chaptersBefore, chaptersBefore > 0, let chapterCount, chapterCount > 0 {
                return min(1, Double(chaptersBefore) / Double(chapterCount))
            }
            guard let chapterNumber, let chapterCount, chapterCount > 0, chapterNumber > 0 else { return nil }
            return min(1, (Double(chapterNumber - 1) + min(max(fraction, 0), 1)) / Double(chapterCount))
        }
    }

    /// What this device's copy holds, for "new chapters": `knownChapterCount` syncs and
    /// the copy doesn't, so another device's Update would hide this copy's own.
    nonisolated struct CopyChapters: Codable, Equatable, Sendable {
        var count: Int
        /// AO3's posted count, as the library had it when this copy came. A copy that came
        /// shorter than that (chapters taken down since) is not behind until AO3's count
        /// moves. Nil for a copy from an earlier build.
        var postedThen: Int?
        /// When this device's first HTML copy came: sittings from then on may be in it.
        var since: Date?

        /// How many chapters AO3 has that this copy lacks.
        func missing(posted: Int) -> Int {
            posted == postedThen ? 0 : max(0, posted - count)
        }
    }

    enum InstallError: LocalizedError, Equatable {
        case noReadableChapters
        /// Writing the file failed (a full disk, say). The system's own error names
        /// file paths, which the reader should never see.
        case couldNotSave

        var errorDescription: String? {
            switch self {
            case .noReadableChapters:
                "AO3's download had no chapter text this app can show, so nothing was saved."
            case .couldNotSave:
                "The copy couldn't be saved on this device. Check that there's free space, then try again."
            }
        }
    }

    nonisolated static func htmlURL(forWorkID id: UUID) -> URL {
        Storage.worksDirectory.appendingPathComponent("\(id.uuidString).html")
    }

    static func htmlURL(for work: SavedWork) -> URL {
        htmlURL(forWorkID: work.id)
    }

    static func hasReadableHTML(for work: SavedWork) -> Bool {
        // The in-memory index first: most works have no copy, and lists ask for every row.
        hasCopy(forWorkID: work.id) && isUsableCopyFile(at: htmlURL(for: work))
    }

    /// A copy file that is there and not empty. An emptied file (a damaged disk, an
    /// interrupted restore) counts as no copy, so Download fetches it again; the
    /// install keeps the work's place.
    nonisolated static func isUsableCopyFile(at url: URL) -> Bool {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        else { return false }
        return size.int64Value > 0
    }

    // MARK: Copy index

    /// Which works have a copy, read from the folder once and kept in step by
    /// `install` and `removeCopy`, so model properties a list reads for every row
    /// (`readingState`, `isDownloaded`) can ask without touching the disk.
    nonisolated private static let indexLock = NSLock()
    nonisolated(unsafe) private static var indexedCopies: Set<UUID>?

    nonisolated static func hasCopy(forWorkID id: UUID) -> Bool {
        guard AO3HTMLLibraryGate.isEnabled else { return false }
        indexLock.lock()
        defer { indexLock.unlock() }
        if indexedCopies == nil { indexedCopies = scanCopies() }
        return indexedCopies?.contains(id) == true
    }

    /// Any HTML copy on this device, for messages that say what stays here.
    nonisolated static var hasAnyCopy: Bool {
        guard AO3HTMLLibraryGate.isEnabled else { return false }
        indexLock.lock()
        defer { indexLock.unlock() }
        if indexedCopies == nil { indexedCopies = scanCopies() }
        return indexedCopies?.isEmpty == false
    }

    /// Whether text about HTML copies applies: some are here, or AO3 is sending them.
    @MainActor static var mentionsHTMLCopies: Bool { hasAnyCopy || AO3DownloadPlan.epubLikelyRefused }

    nonisolated private static func setIndexed(_ id: UUID, _ present: Bool) {
        indexLock.lock()
        defer { indexLock.unlock() }
        if indexedCopies == nil { indexedCopies = scanCopies() }
        if present { indexedCopies?.insert(id) } else { indexedCopies?.remove(id) }
    }

    nonisolated private static func scanCopies() -> Set<UUID> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Storage.worksDirectory.path)) ?? []
        return Set(names.compactMap { name in
            name.hasSuffix(".html") ? UUID(uuidString: String(name.dropLast(5))) : nil
        })
    }

    // MARK: Install

    /// Sanitises and atomically installs `data` as this work's copy. The sanitiser
    /// and the readable-chapter check run off the main actor. A download with no
    /// readable chapter writes nothing and keeps any earlier copy.
    /// Returns how many chapters the new copy holds. `seedingFromChapters`: how many
    /// chapters the EPUB whose place seeds the copy had, when that differs from the
    /// copy's (an Update that brings new chapters).
    @discardableResult
    static func install(
        _ data: Data, updatedAt: Int64, for work: SavedWork, seedingFromChapters: Int? = nil
    ) async throws -> Int {
        // Read the model before the wait: the work can be deleted while the file is written.
        let workUUID = work.id
        let destination = htmlURL(for: work)
        let sibling = work.fileURL
        let posted = work.postedChapterCount
        let hadCopy = FileManager.default.fileExists(atPath: destination.path)
        let outcome: AO3HTMLDownloadCommit.CommitOutcome
        do {
            outcome = try await Task.detached(priority: .userInitiated) {
                try AO3HTMLDownloadCommit.commit(
                    rawHTMLData: data, destinationURL: destination, updatedAt: updatedAt, attributeSibling: sibling,
                    computesDigest: false
                )
            }.value
        } catch let error as CocoaError {
            // A file error's own text names paths, which the reader should never see.
            Log.library.error("HTML copy write failed: \(error.localizedDescription, privacy: .private)")
            throw InstallError.couldNotSave
        } catch let error as POSIXError {
            Log.library.error("HTML copy write failed: \(error.localizedDescription, privacy: .private)")
            throw InstallError.couldNotSave
        }
        guard case let .committed(file) = outcome else { throw InstallError.noReadableChapters }
        setIndexed(workUUID, true)
        let since = hadCopy ? copyChapters(forWorkID: workUUID)?.since : Date()
        setCopyChapters(
            CopyChapters(count: file.chapterIndex.count, postedThen: posted, since: since), forWorkID: workUUID
        )
        // A fresh copy starts at the beginning. Replacing an earlier copy keeps its place,
        // counted against the new number of chapters so the shelves' progress is right.
        if !hadCopy {
            setProgress(
                carriedPlace(of: work, copyChapters: file.chapterIndex.count, epubChapters: seedingFromChapters),
                forWorkID: workUUID
            )
        } else if var place = cachedProgress(workUUID), !file.chapterIndex.isEmpty,
                  place.chapterCount != nil, place.chapterCount != file.chapterIndex.count {
            let count = file.chapterIndex.count
            let old = place.chapterCount ?? count
            place.chapterCount = count
            // Fewer chapters (some taken down): the place stays inside the copy.
            place.chapterNumber = place.chapterNumber.map { min($0, count) }
            place.chaptersBefore = place.chaptersBefore.map { min($0, count) }
            // At the end of what was the last chapter: the top of the first new one.
            if count > old, place.chapterNumber == old, place.fraction >= 0.95 {
                place = Progress(
                    chapter: place.chapter, fraction: 0, readAt: place.readAt, chapterNumber: nil,
                    chapterCount: count, chaptersBefore: old, epubReadAt: place.epubReadAt
                )
            }
            setProgress(place, forWorkID: workUUID)
        }
        AO3HTMLLibraryActivity.shared.noteChange()
        return file.chapterIndex.count
    }

    /// The EPUB's place, for a copy of `count` chapters that has none of its own.
    private static func carriedPlace(of work: SavedWork, copyChapters count: Int, epubChapters: Int?) -> Progress? {
        // An EPUB place (from another device, or a freed EPUB) carries over by its
        // chapter, so the first HTML open goes on from there, not chapter 1.
        var seeded = seededPlace(from: work, chapterCount: epubChapters ?? count)
        if let old = epubChapters, var place = seeded {
            place.chapterCount = count
            // Fewer chapters now (some taken down): the place stays inside the copy.
            place.chapterNumber = place.chapterNumber.map { min($0, count) }
            // The end of the EPUB's last chapter (its last page starts a little short
            // of 1): the top of the first new one.
            if place.chapterNumber == old, place.fraction >= 0.95, count > old {
                place = Progress(
                    chapter: place.chapter, fraction: 0, readAt: nil, chapterNumber: nil,
                    chapterCount: count, chaptersBefore: old
                )
            }
            seeded = place
        }
        seeded?.epubReadAt = work.lastReadDate
        return seeded
    }

    /// Whether the EPUB was read on, here or on another device, since this unread copy took
    /// its place over.
    nonisolated static func hasOlderPlace(forWorkID id: UUID, thanEPUBReadAt date: Date?) -> Bool {
        guard let date, let place = cachedProgress(id), place.readAt == nil else { return false }
        return place.epubReadAt != date
    }

    /// The place to open the copy at. Until the copy itself was read, that is where the EPUB
    /// is, which can have been read on since the copy came: Update from inside a book leaves
    /// that book open.
    static func placeToOpen(for work: SavedWork) -> Progress? {
        let stored = cachedProgress(work.id)
        if work.modelContext != nil, let stored, stored.readAt == nil, stored.epubReadAt != nil,
           work.readiumLocator.isEmpty, work.lastSpineIndex == 0, work.lastScrollFraction == 0 {
            // The EPUB's place was cleared since, on another device say: there is none to bring.
            setProgress(nil, forWorkID: work.id)
            return nil
        }
        guard work.modelContext != nil, let read = work.lastReadDate,
              stored == nil || hasOlderPlace(forWorkID: work.id, thanEPUBReadAt: read),
              let copy = copyChapters(forWorkID: work.id),
              let place = carriedPlace(
                of: work, copyChapters: copy.count, epubChapters: WorkReaderPreparation.epubChapterCount(of: work)
              )
        else { return stored }
        setProgress(place, forWorkID: work.id)
        return place
    }

    /// The HTML place for a work's EPUB place, by chapter number, or nil when it has
    /// none. Read after the install's wait, so a work deleted meanwhile gets none.
    static func seededPlace(from work: SavedWork, chapterCount: Int) -> Progress? {
        guard work.modelContext != nil, chapterCount > 0,
              !work.readiumLocator.isEmpty || work.lastSpineIndex > 0 || work.lastScrollFraction > 0
        else { return nil }
        var number: Int?
        var fromTitle = false
        if let title = WorkReadingPosition.title(from: work.readiumLocator),
           let match = title.range(of: #"(?i)\bch(?:apter)?\s*(\d+)"#, options: .regularExpression) {
            number = Int(title[match].filter(\.isNumber))
            fromTitle = number != nil
        }
        var overallAtEnd = false
        if number == nil, let overall = work.publicationProgress {
            number = ChapterBarGeometry.readingChapter(posted: chapterCount, progress: overall, weights: nil)
            overallAtEnd = overall >= 0.98
        }
        guard let number, number > 0 else { return nil }
        let chapter = min(number, chapterCount)
        // The place inside the chapter only when the EPUB was in that chapter: a
        // Preface or Afterword page's place says nothing about a chapter.
        let inChapter = fromTitle ? WorkReadingPosition.chapterProgress(from: work.readiumLocator) ?? 0
            : (overallAtEnd && chapter == chapterCount ? 1 : 0)
        // `chapter` is a section index only as a hint: the reader finds the place by its
        // chapter number.
        return Progress(
            chapter: chapter, fraction: min(max(inChapter, 0), 1), readAt: nil,
            chapterNumber: chapter, chapterCount: chapterCount
        )
    }

    // MARK: Remove

    /// Delete and permanent removal call this with the work's id. Safe to call when
    /// there is no copy.
    nonisolated static func removeCopy(forWorkID id: UUID) {
        try? FileManager.default.removeItem(at: htmlURL(forWorkID: id))
        setIndexed(id, false)
        UserDefaults.standard.removeObject(forKey: progressKey(id))
        UserDefaults.standard.removeObject(forKey: opensHTMLKey(id))
        setCopyChapters(nil, forWorkID: id)
        cacheProgress(nil, for: id)
        Task { @MainActor in AO3HTMLLibraryActivity.shared.noteChange() }
    }

    /// Copies and places whose work no longer exists: a work deleted for good on a
    /// build without this test (whose delete leaves the file), or an app killed
    /// between the delete and the file removal. Run once at launch. An empty or
    /// unreadable library removes nothing, so a store that failed to load can't
    /// take every copy with it.
    static func removeOrphanedCopies(in context: ModelContext) {
        guard AO3HTMLLibraryGate.isEnabled, PersistenceOperationGate.active == nil else { return }
        let orphans = orphanedCopies(in: context)
        for id in orphans { removeCopy(forWorkID: id) }
        if !orphans.isEmpty {
            Log.library.info("Removed \(orphans.count, privacy: .public) HTML copies whose work is gone")
        }
    }

    /// The works `removeOrphanedCopies` would clean up after.
    static func orphanedCopies(in context: ModelContext) -> Set<UUID> {
        // Nothing to look for (no copy, no place): skip fetching every work at launch.
        let prefix = "htmlReader.progress."
        let placeKeys = UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        guard hasAnyCopy || !placeKeys.isEmpty else { return [] }
        var descriptor = FetchDescriptor<SavedWork>()
        descriptor.propertiesToFetch = [\.id]
        guard let works = try? context.fetch(descriptor), !works.isEmpty else { return [] }
        let live = Set(works.map(\.id))
        var orphans = scanCopies().subtracting(live)
        for key in placeKeys {
            if let id = UUID(uuidString: String(key.dropFirst(prefix.count))), !live.contains(id) {
                orphans.insert(id)
            }
        }
        return orphans
    }

    // MARK: Reading place

    nonisolated private static func progressKey(_ id: UUID) -> String { "htmlReader.progress.\(id.uuidString)" }
    nonisolated private static func opensHTMLKey(_ id: UUID) -> String { "htmlReader.opensHTML.\(id.uuidString)" }

    /// True when the reader opens this work's HTML copy though an EPUB is there too:
    /// Update got its new chapters as HTML while AO3 refused EPUBs (owner, Dec 25).
    /// The EPUB file stays. Off with the gate or without the copy.
    nonisolated static func opensHTML(forWorkID id: UUID) -> Bool {
        hasCopy(forWorkID: id) && UserDefaults.standard.bool(forKey: opensHTMLKey(id))
    }

    /// Phone test build: call before an EPUB is written for a work that had none (a
    /// restored backup, Folder Sync). True when its HTML copy is what the reader has been
    /// opening, so `keepOpeningHTML` keeps it so after the EPUB lands.
    static func readsHTMLWithoutEPUB(_ work: SavedWork) -> Bool {
        AO3HTMLLibraryGate.isEnabled && hasReadableHTML(for: work)
            && !(work.hasEPUB && FileManager.default.fileExists(atPath: work.fileURL.path))
    }

    /// The EPUB that arrived shows in the copy menu instead of taking over the reader.
    static func keepOpeningHTML(_ work: SavedWork, if readsHTML: Bool) {
        guard readsHTML, work.modelContext != nil else { return }
        setOpensHTML(true, forWorkID: work.id)
    }

    nonisolated static func setOpensHTML(_ opens: Bool, forWorkID id: UUID) {
        if opens {
            UserDefaults.standard.set(true, forKey: opensHTMLKey(id))
        } else {
            UserDefaults.standard.removeObject(forKey: opensHTMLKey(id))
        }
    }
    static let fontScaleKey = "htmlReader.fontScale"

    /// Places read once from `UserDefaults` and kept in step by `setProgress`, so the
    /// shelves can sort by them without a lookup and a decode per comparison.
    nonisolated private static let progressLock = NSLock()
    nonisolated(unsafe) private static var progressCache: [UUID: Progress?] = [:]

    nonisolated private static func cachedProgress(_ id: UUID) -> Progress? {
        progressLock.lock()
        defer { progressLock.unlock() }
        if let cached = progressCache[id] { return cached }
        let decoded = UserDefaults.standard.data(forKey: progressKey(id))
            .flatMap { try? JSONDecoder().decode(Progress.self, from: $0) }
        progressCache[id] = .some(decoded)
        return decoded
    }

    nonisolated private static func cacheProgress(_ progress: Progress?, for id: UUID) {
        progressLock.lock()
        defer { progressLock.unlock() }
        progressCache[id] = .some(progress)
    }

    nonisolated private static func copyChaptersKey(_ id: UUID) -> String { "htmlReader.chapters.\(id.uuidString)" }
    nonisolated(unsafe) private static var copyChaptersCache: [UUID: CopyChapters?] = [:]

    /// The chapters of this work's copy here, or nil when there is none (or it came with an
    /// earlier build and was never opened).
    nonisolated static func copyChapters(forWorkID id: UUID) -> CopyChapters? {
        guard hasCopy(forWorkID: id) else { return nil }
        progressLock.lock()
        let cached = copyChaptersCache[id]
        progressLock.unlock()
        if let cached { return cached ?? earlierCopyChapters(id) }
        let decoded = UserDefaults.standard.data(forKey: copyChaptersKey(id))
            .flatMap { try? JSONDecoder().decode(CopyChapters.self, from: $0) }
        progressLock.lock()
        copyChaptersCache[id] = .some(decoded)
        progressLock.unlock()
        return decoded ?? earlierCopyChapters(id)
    }

    /// A copy from an earlier build: its place knows how many chapters it has.
    nonisolated private static func earlierCopyChapters(_ id: UUID) -> CopyChapters? {
        guard let count = cachedProgress(id)?.chapterCount, count > 0 else { return nil }
        return CopyChapters(count: count, postedThen: nil, since: nil)
    }

    nonisolated private static func setCopyChapters(_ chapters: CopyChapters?, forWorkID id: UUID) {
        if let chapters, let data = try? JSONEncoder().encode(chapters) {
            UserDefaults.standard.set(data, forKey: copyChaptersKey(id))
        } else {
            UserDefaults.standard.removeObject(forKey: copyChaptersKey(id))
        }
        progressLock.lock()
        copyChaptersCache[id] = .some(chapters)
        progressLock.unlock()
    }

    /// Test seam: forgets what is held in memory, as a relaunch does.
    nonisolated static func forgetCaches() {
        indexLock.lock()
        indexedCopies = nil
        indexLock.unlock()
        progressLock.lock()
        progressCache = [:]
        copyChaptersCache = [:]
        progressLock.unlock()
    }

    /// True when the HTML reader has a record for this work on this device: a place,
    /// or only when it was last read. Off with the gate, so release builds read
    /// nothing new.
    nonisolated static func hasProgress(forWorkID id: UUID) -> Bool {
        AO3HTMLLibraryGate.isEnabled && cachedProgress(id) != nil
    }

    /// True when there is a place inside the work to go back to.
    nonisolated static func hasPlace(forWorkID id: UUID) -> Bool {
        guard AO3HTMLLibraryGate.isEnabled, let progress = cachedProgress(id) else { return false }
        // The top of About This Work is a place too (it counts no chapters before it).
        return progress.chapter > 0 || progress.fraction > 0 || progress.chaptersBefore != nil
    }

    /// When the HTML reader last read this work on this device. Off with the gate.
    nonisolated static func lastRead(forWorkID id: UUID) -> Date? {
        guard AO3HTMLLibraryGate.isEnabled else { return nil }
        return cachedProgress(id)?.readAt
    }

    nonisolated static func progress(forWorkID id: UUID) -> Progress? {
        cachedProgress(id)
    }

    static func setProgress(_ progress: Progress?, forWorkID id: UUID) {
        let previous = cachedProgress(id)
        if let progress, let data = try? JSONEncoder().encode(progress) {
            UserDefaults.standard.set(data, forKey: progressKey(id))
            cacheProgress(progress, for: id)
        } else {
            UserDefaults.standard.removeObject(forKey: progressKey(id))
            cacheProgress(nil, for: id)
        }
        // Shelves re-sort on a change, so a save that moves only the scroll place (each
        // chapter turn, each app switch) doesn't redraw them; the reader notes one
        // more change when it closes.
        if Self.changesShelves(from: previous, to: progress) { AO3HTMLLibraryActivity.shared.noteChange() }
    }

    nonisolated static func changesShelves(from old: Progress?, to new: Progress?) -> Bool {
        guard let old, let new else { return (old == nil) != (new == nil) }
        if old.chapter != new.chapter || old.chapterNumber != new.chapterNumber || old.part != new.part
            || old.chapterCount != new.chapterCount || old.chaptersBefore != new.chaptersBefore
            || (old.fraction > 0) != (new.fraction > 0) {
            return true
        }
        switch (old.readAt, new.readAt) {
        case let (before?, after?): return abs(after.timeIntervalSince(before)) > 300
        case (nil, nil): return false
        default: return true
        }
    }

    /// Clear Reading Positions: forget the place but keep when it was read, as the
    /// EPUB side keeps `lastReadDate`, so no shelf empties.
    static func clearPlace(forWorkID id: UUID) {
        let readAt = cachedProgress(id)?.readAt
        setProgress(readAt.map { Progress(chapter: 0, fraction: 0, readAt: $0) }, forWorkID: id)
    }
}

/// Changes when an HTML copy or its reading place changes. Shelves that sort by the
/// local read time fold it into their revision, since none of this touches SwiftData.
@Observable
final class AO3HTMLLibraryActivity {
    static let shared = AO3HTMLLibraryActivity()
    private(set) var revision = 0

    func noteChange() { revision &+= 1 }
}
