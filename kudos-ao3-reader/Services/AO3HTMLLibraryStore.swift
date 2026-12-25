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
        /// The Readium locator at this place, for the exact line. The other fields say the
        /// same place more roughly and outlive a copy whose text changed.
        var locator: String?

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

    enum InstallError: LocalizedError, Equatable {
        case noReadableChapters
        case tooLong
        case unreadable

        var errorDescription: String? {
            switch self {
            case .noReadableChapters: "AO3's download had no chapter text this app can show, so nothing was saved."
            case .tooLong: "This work is too long to save as HTML."
            case .unreadable: "AO3's download couldn't be read, so nothing was saved."
            }
        }

        /// The sanitiser's errors name bytes, nodes and markup; a reader is told what happened.
        init(_ error: AO3HTMLDownloadSanitizer.SanitizeError) {
            self = switch error {
            case .documentTooLarge, .regionTooLarge, .tooManyNodes: .tooLong
            case .emptyDocument, .markupTooDeep, .invalidUTF8, .invalidDocumentShape, .invalidMarkup: .unreadable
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
        AO3HTMLLibraryGate.isEnabled && FileManager.default.fileExists(atPath: htmlURL(for: work).path)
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
    /// Returns how many chapters the new copy holds.
    @discardableResult
    static func install(_ data: Data, updatedAt: Int64, for work: SavedWork) async throws -> Int {
        // Read the model before the wait: the work can be deleted while the file is written.
        let workUUID = work.id
        let destination = htmlURL(for: work)
        let hadCopy = FileManager.default.fileExists(atPath: destination.path)
        let outcome: AO3HTMLDownloadCommit.CommitOutcome
        do {
            outcome = try await Task.detached(priority: .userInitiated) {
                try AO3HTMLDownloadCommit.commit(
                    rawHTMLData: data, destinationURL: destination, updatedAt: updatedAt
                )
            }.value
        } catch let error as AO3HTMLDownloadSanitizer.SanitizeError {
            throw InstallError(error)
        }
        guard case let .committed(file) = outcome else { throw InstallError.noReadableChapters }
        setIndexed(workUUID, true)
        // A fresh copy starts at the beginning. Replacing an earlier copy keeps its place,
        // counted against the new number of chapters so the shelves' progress is right.
        if !hadCopy {
            // An EPUB place (from another device, or a freed EPUB) carries over by its
            // chapter, so the first HTML open goes on from there, not chapter 1.
            setProgress(seededPlace(from: work, chapterCount: file.chapterIndex.count), forWorkID: workUUID)
        } else if var place = cachedProgress(workUUID), !file.chapterIndex.isEmpty,
                  place.chapterCount != nil, place.chapterCount != file.chapterIndex.count {
            let count = file.chapterIndex.count
            place.chapterCount = count
            // Fewer chapters (some taken down): the place stays inside the copy.
            place.chapterNumber = place.chapterNumber.map { min($0, count) }
            place.chaptersBefore = place.chaptersBefore.map { min($0, count) }
            setProgress(place, forWorkID: workUUID)
        }
        AO3HTMLLibraryActivity.shared.noteChange()
        return file.chapterIndex.count
    }

    /// The HTML place for a work's EPUB place: the same page of the book and as far
    /// through it, since both copies hold the same text. Nil when the EPUB has no place.
    /// Read after the install's wait, so a work deleted meanwhile gets none.
    static func seededPlace(from work: SavedWork, chapterCount: Int) -> Progress? {
        guard work.modelContext != nil, chapterCount > 0,
              !work.readiumLocator.isEmpty || work.lastSpineIndex > 0 || work.lastScrollFraction > 0
        else { return nil }
        // The new copy can hold chapters the EPUB didn't.
        let hadChapters = work.knownChapterCount > 0 ? min(work.knownChapterCount, chapterCount) : chapterCount
        let title = WorkReadingPosition.title(from: work.readiumLocator) ?? ""
        let fraction = min(max(WorkReadingPosition.chapterProgress(from: work.readiumLocator) ?? 0, 0), 1)
        // `chapter` is a page index only as a hint: the reader finds the place by its
        // chapter number.
        func place(inChapter number: Int, _ fraction: Double) -> Progress {
            let chapter = min(number, chapterCount)
            return Progress(
                chapter: chapter, fraction: chapter == number ? fraction : 1, readAt: nil,
                chapterNumber: chapter, chapterCount: chapterCount
            )
        }

        switch title.lowercased() {
        case "preface":
            return Progress(chapter: 0, fraction: fraction, chapterCount: chapterCount, chaptersBefore: 0)
        case "summary":
            // A page of its own in some EPUBs; the preface holds it here.
            return Progress(chapter: 0, fraction: 0, chapterCount: chapterCount, chaptersBefore: 0)
        case "afterword":
            return Progress(
                chapter: hadChapters + 1, fraction: fraction, chapterCount: chapterCount, chaptersBefore: hadChapters
            )
        default: break
        }
        if let match = title.range(of: #"(?i)\bch(?:apter)?\s*(\d+)"#, options: .regularExpression),
           let number = Int(title[match].filter(\.isNumber)), number > 0 {
            return place(inChapter: number, fraction)
        }
        // A one-chapter work's only chapter goes by the work's own title.
        if !title.isEmpty, hadChapters == 1 || title == work.title { return place(inChapter: 1, fraction) }
        // No chapter to go by, only how far through the book.
        guard let overall = work.publicationProgress else { return nil }
        let number = ChapterBarGeometry.readingChapter(posted: hadChapters, progress: overall, weights: nil)
        guard number > 0 else { return nil }
        return place(inChapter: number, overall >= 0.98 && number == hadChapters ? 1 : 0)
    }

    // MARK: Remove

    /// Delete and permanent removal call this with the work's id. Safe to call when
    /// there is no copy.
    nonisolated static func removeCopy(forWorkID id: UUID) {
        try? FileManager.default.removeItem(at: htmlURL(forWorkID: id))
        setIndexed(id, false)
        UserDefaults.standard.removeObject(forKey: progressKey(id))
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
        // Nothing to look for (no copy, no place): skip fetching every work at launch.
        let prefix = "htmlReader.progress."
        let placeKeys = UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        guard hasAnyCopy || !placeKeys.isEmpty else { return }
        var descriptor = FetchDescriptor<SavedWork>()
        descriptor.propertiesToFetch = [\.id]
        guard let works = try? context.fetch(descriptor), !works.isEmpty else { return }
        let live = Set(works.map(\.id))
        var orphans = scanCopies().subtracting(live)
        for key in placeKeys {
            if let id = UUID(uuidString: String(key.dropFirst(prefix.count))), !live.contains(id) {
                orphans.insert(id)
            }
        }
        for id in orphans { removeCopy(forWorkID: id) }
        if !orphans.isEmpty {
            Log.library.info("Removed \(orphans.count, privacy: .public) HTML copies whose work is gone")
        }
    }

    // MARK: Reading place

    nonisolated private static func progressKey(_ id: UUID) -> String { "htmlReader.progress.\(id.uuidString)" }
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

    /// True when the HTML reader has a record for this work on this device: a place,
    /// or only when it was last read. Off with the gate, so release builds read
    /// nothing new.
    nonisolated static func hasProgress(forWorkID id: UUID) -> Bool {
        AO3HTMLLibraryGate.isEnabled && cachedProgress(id) != nil
    }

    /// True when there is a place inside the work to go back to.
    nonisolated static func hasPlace(forWorkID id: UUID) -> Bool {
        AO3HTMLLibraryGate.isEnabled && cachedProgress(id)?.isPlace == true
    }

    /// When the HTML reader last read this work on this device. Off with the gate.
    nonisolated static func lastRead(forWorkID id: UUID) -> Date? {
        guard AO3HTMLLibraryGate.isEnabled else { return nil }
        return cachedProgress(id)?.readAt
    }

    nonisolated static func progress(forWorkID id: UUID) -> Progress? {
        cachedProgress(id)
    }

    /// The reader opened the copy: it counts as read now, and its place against the
    /// chapters the copy really has.
    static func noteOpened(forWorkID id: UUID, chapterCount: Int, at date: Date = Date()) {
        var place = cachedProgress(id) ?? Progress(chapter: 0, fraction: 0)
        place.readAt = date
        if place.isPlace { place.chapterCount = chapterCount }
        setProgress(place, forWorkID: id)
    }

    /// Read again without moving.
    static func noteRead(forWorkID id: UUID, at date: Date) {
        guard var place = cachedProgress(id) else { return }
        place.readAt = date
        setProgress(place, forWorkID: id)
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
