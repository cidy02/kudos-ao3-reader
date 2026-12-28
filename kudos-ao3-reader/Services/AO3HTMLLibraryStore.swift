import CryptoKit
import Foundation
import Observation
import OSLog
import SwiftData

/// Where an HTML download lives and how far it has been read (T-677, PHONE TEST
/// BUILD). No SwiftData schema change: the file is `Works/<work uuid>.html`, beside
/// the EPUBs, and the reading place is kept in `UserDefaults` by work id, so this
/// build can be installed over a normal one and back again. Folder Sync and the
/// footprint sweep only touch `.epub` names, so they leave these files alone. A backup
/// file carries the copy, its pictures and its place (`KudosBackupHTMLCopies`).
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
        /// For a place carried over from the EPUB: which place that was.
        var seededFrom: String?
        /// And how many chapters the EPUB was taken to have then. The work's own count can
        /// include chapters that only this copy has.
        var seededChapterCount: Int?
        /// When the place was cleared on purpose, so Read Aloud playing with the reader
        /// closed doesn't put it back.
        var clearedAt: Date?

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
        case tooLong
        case unreadable
        case couldNotSave
        case oldCopyAtRisk

        var errorDescription: String? {
            switch self {
            case .noReadableChapters: "AO3's download had no chapter text this app can show, so nothing was saved."
            case .tooLong: "This work is too long to save as HTML."
            case .unreadable: "AO3's download couldn't be read, so nothing was saved."
            case .couldNotSave:
                "The copy couldn't be saved on this device. Check that there's free space, then try again."
            case .oldCopyAtRisk: "The new copy couldn't be saved, and the earlier one may be gone. Try again."
            }
        }

        /// The sanitiser's errors name bytes, nodes and markup, and the file system's name paths;
        /// a reader is told what happened.
        init(_ error: Error) {
            self = switch error {
            case let error as AO3HTMLDownloadSanitizer.SanitizeError:
                switch error {
                case .documentTooLarge, .regionTooLarge, .tooManyNodes: .tooLong
                case .emptyDocument, .markupTooDeep, .invalidUTF8, .invalidDocumentShape, .invalidMarkup: .unreadable
                }
            case is AO3HTMLDownloadCommit.RecoveryError: .oldCopyAtRisk
            default: .couldNotSave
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

    nonisolated static func setIndexed(_ id: UUID, _ present: Bool) {
        indexLock.lock()
        defer { indexLock.unlock() }
        if indexedCopies == nil { indexedCopies = scanCopies() }
        if present { indexedCopies?.insert(id) } else { indexedCopies?.remove(id) }
    }

    nonisolated private static func scanCopies(suffix: String = ".html") -> Set<UUID> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Storage.worksDirectory.path)) ?? []
        return Set(names.compactMap { name in
            name.hasSuffix(suffix) ? UUID(uuidString: String(name.dropLast(suffix.count))) : nil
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
        let posted = work.postedChapterCount
        let hadCopy = FileManager.default.fileExists(atPath: destination.path)
        let epub = work.hasEPUB ? work.fileURL : nil
        // Only a place has to find its chapter again, and that means reading the old copy.
        let hasPlace = hadCopy && cachedProgress(workUUID)?.isPlace == true
        let savesPictures = AO3HTMLPictures.isOn
        if savesPictures { await AO3HTMLPictureSaver.shared.expect(workUUID) }
        let outcome: AO3HTMLDownloadCommit.CommitOutcome
        let before: [AO3HTMLDownloadParser.ChapterIndexEntry]
        do {
            (before, outcome) = try await Task.detached(priority: .userInitiated) {
                let before = hasPlace
                    ? (try? AO3HTMLDownloadParser.chapterIndex(in: Data(contentsOf: destination))) ?? [] : []
                return try (before, AO3HTMLDownloadCommit.commit(
                    rawHTMLData: data, destinationURL: destination, updatedAt: updatedAt,
                    attributeSibling: epub, savesPictures: savesPictures
                ))
            }.value
        } catch {
            Log.library.error("Saving an HTML copy failed: \(String(describing: error), privacy: .private)")
            setIndexed(workUUID, FileManager.default.fileExists(atPath: destination.path))
            throw InstallError(error)
        }
        guard case let .committed(file) = outcome else { throw InstallError.noReadableChapters }
        setIndexed(workUUID, true)
        #if os(iOS)
        if hadCopy {
            // Read Aloud going from the old copy ends, as it does when an EPUB is replaced:
            // the reader's next open is on pages the session doesn't have.
            NotificationCenter.default.post(
                name: .kudosWorkEPUBWillChange, object: workUUID,
                userInfo: [Notification.Name.changedCopyKey: ReaderCopy.html]
            )
        }
        #endif
        let since = hadCopy ? copyChapters(forWorkID: workUUID)?.since : Date()
        setCopyChapters(
            CopyChapters(count: file.chapterIndex.count, postedThen: posted, since: since), forWorkID: workUUID
        )
        // A fresh copy starts at the beginning. Replacing an earlier copy keeps its place,
        // in the chapters the new one has, so the shelves' progress is right.
        let titles = file.chapterIndex.map(\.title)
        let place = cachedProgress(workUUID)
        // A place read to in this copy stays, also when the file itself was lost.
        if !hadCopy, place?.readAt == nil {
            // An EPUB place (from another device, or a freed EPUB) carries over by its
            // chapter, so the first HTML open goes on from there, not chapter 1.
            let count = epubChapterCount(of: work, in: titles.count)
            var seeded = seededPlace(from: work, chapterTitles: titles, epubChapters: count)
            seeded?.seededFrom = epubPlaceMark(of: work)
            seeded?.seededChapterCount = count
            setProgress(seeded, forWorkID: workUUID)
        } else if let place, place.isPlace, !titles.isEmpty {
            let moves = before.isEmpty ? nil : AO3HTMLChapterMoves(from: before, to: file.chapterIndex)
            let moved = place.moved(toChapters: titles, by: moves)
            if moved != place { setProgress(moved, forWorkID: workUUID) }
        }
        AO3HTMLLibraryActivity.shared.noteChange()
        if savesPictures { await AO3HTMLPictureSaver.shared.save(forWorkID: workUUID) }
        return file.chapterIndex.count
    }

    /// The HTML place for a work's EPUB place: the same page of the book and as far
    /// through it, since both copies hold the same text. Nil when the EPUB has no place.
    /// Read after the install's wait, so a work deleted meanwhile gets none.
    static func seededPlace(
        from work: SavedWork, chapterTitles: [String], epubChapters: Int? = nil
    ) -> Progress? {
        let count = chapterTitles.count
        guard work.modelContext != nil, count > 0, hasEPUBPlace(work) else { return nil }
        let hadChapters = min(epubChapters ?? epubChapterCount(of: work, in: count), count)

        let title = WorkReadingPosition.title(from: work.readiumLocator) ?? ""
        var fraction = WorkReadingPosition.chapterProgress(from: work.readiumLocator) ?? 0
        let overall = work.publicationProgress
        func place(inChapter number: Int?, _ fraction: Double) -> Progress {
            let chapter = number ?? count
            // The end of the book too, not only of the first page of a chapter that AO3 split.
            if number == hadChapters, fraction >= Progress.chapterEnd, count > hadChapters, overall ?? 1 >= 0.9 {
                return Progress(afterChapter: hadChapters, of: count)
            }
            return Progress(
                inChapter: chapter, title: chapterTitles[chapter - 1], fraction: number == nil ? 1 : fraction,
                chapterCount: count
            )
        }

        let meaning = ReaderChapterTitles.meaning(of: title)
        switch meaning {
        case .preface:
            let isPreface = ReaderChapterTitles.folded(title) == "preface"
            return Progress(chapter: 0, fraction: isPreface ? fraction : 0, chapterCount: count, chaptersBefore: 0)
        case .afterword:
            return Progress(
                chapter: hadChapters + 1, fraction: fraction, chapterCount: count, chaptersBefore: hadChapters
            )
        case .numbered, .onlyChapter, .unknown:
            break
        }
        var isOnlyChapter = hadChapters == 1
        // A count that is behind the place itself.
        if case let .numbered(number, _) = meaning, number > 1, number <= count { isOnlyChapter = false }
        if meaning != .unknown, isOnlyChapter || title == work.title {
            // AO3 splits a long chapter over several pages of an EPUB, and only the first has
            // the title: how far through the book says more than how far through that page.
            if let overall, overall < fraction * 0.7 { fraction = overall }
            return place(inChapter: 1, fraction)
        }
        if case .numbered = meaning {
            return place(inChapter: ReaderChapterTitles(chapterTitles).number(for: title), fraction)
        }
        // No chapter to go by, only how far through the book. An old place on a Mac has only
        // its page: the title page comes first, so page 3 is chapter 3 or a little after it.
        guard let overall else {
            guard work.lastSpineIndex > 0 else { return nil }
            return place(inChapter: min(work.lastSpineIndex, hadChapters), 0)
        }
        if hadChapters == 1 { return place(inChapter: 1, overall) }
        // By their lengths: one long chapter is much of the book.
        let number = ChapterBarGeometry.readingChapter(
            posted: hadChapters, progress: overall, weights: work.chapterWordCounts.map(Double.init)
        )
        return place(inChapter: number, overall >= 0.98 && number == hadChapters ? 1 : 0)
    }

    /// How many chapters the EPUB holds: a copy with `count` of them can have more. Counted in
    /// the file where it has been, since the work's own count moves on when AO3's does.
    static func epubChapterCount(of work: SavedWork, in count: Int) -> Int {
        let counted = work.chapterWordCounts.count
        let known = counted > 0 ? counted : work.knownChapterCount
        return known > 0 ? min(known, count) : count
    }

    /// Where the reader opens this copy. Until it has been read, that is still where the
    /// EPUB is, which can have moved on since the copy was saved.
    static func placeToOpen(for work: SavedWork, chapterTitles: [String]) -> Progress? {
        let stored = cachedProgress(work.id)
        // The work's chapter count moves on once the copy is in, so a place already counted
        // against the EPUB's own chapters stands until the EPUB's place changes.
        guard stored?.readAt == nil, work.modelContext != nil else { return stored }
        let mark = epubPlaceMark(of: work)
        guard stored == nil || stored?.seededFrom != mark else { return stored }
        let count = (work.chapterWordCounts.isEmpty ? stored?.seededChapterCount : nil)
            ?? epubChapterCount(of: work, in: chapterTitles.count)
        guard var seeded = seededPlace(from: work, chapterTitles: chapterTitles, epubChapters: count) else {
            // The EPUB's place was cleared, on another device say: there is none to bring.
            guard stored?.seededFrom != nil, !hasEPUBPlace(work) else { return stored }
            setProgress(nil, forWorkID: work.id)
            return nil
        }
        seeded.seededFrom = mark
        seeded.seededChapterCount = count
        setProgress(seeded, forWorkID: work.id)
        return seeded
    }

    private static func hasEPUBPlace(_ work: SavedWork) -> Bool {
        !work.readiumLocator.isEmpty || work.lastSpineIndex > 0 || work.lastScrollFraction > 0
    }

    /// Tells one EPUB place from another. Nil once the work is gone.
    private static func epubPlaceMark(of work: SavedWork) -> String? {
        work.modelContext == nil ? nil : placeMark(work.epubPlaceKey)
    }

    nonisolated private static func placeMark(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether the copy's place is the one to show for the work. One carried over from the
    /// EPUB stands in for it only until the EPUB is read on, here or on another device.
    nonisolated static func placeStands(forWorkID id: UUID, epubPlaceKey: @autoclosure () -> String) -> Bool {
        guard AO3HTMLLibraryGate.isEnabled, let place = cachedProgress(id) else { return false }
        guard place.readAt == nil, let seededFrom = place.seededFrom else { return true }
        return seededFrom == placeMark(epubPlaceKey())
    }

    // MARK: Remove

    /// Delete and permanent removal call this with the work's id. Safe to call when
    /// there is no copy.
    nonisolated static func removeCopy(forWorkID id: UUID) {
        AO3HTMLPictures.remove(besideCopy: htmlURL(forWorkID: id))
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
        // A save or a removal cut short left the pictures without their copy.
        let pictures = scanCopies(suffix: ".pictures")
        let copies = scanCopies()
        for id in pictures.subtracting(copies) {
            let copy = htmlURL(forWorkID: id)
            // One being saved now has its folder first; look again.
            if !FileManager.default.fileExists(atPath: copy.path) { AO3HTMLPictures.remove(besideCopy: copy) }
        }
        var orphans = copies.subtracting(live)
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
        // A place can wait for its copy, after a restore say. It holds no chapters.
        guard hasCopy(forWorkID: id), let count = cachedProgress(id)?.chapterCount, count > 0 else { return nil }
        return CopyChapters(count: count, postedThen: nil, since: nil)
    }

    nonisolated static func setCopyChapters(_ chapters: CopyChapters?, forWorkID id: UUID) {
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
        AO3HTMLLibraryGate.isEnabled && cachedProgress(id)?.isPlace == true
    }

    /// When the HTML reader last read this work on this device. Off with the gate.
    nonisolated static func lastRead(forWorkID id: UUID) -> Date? {
        guard AO3HTMLLibraryGate.isEnabled else { return nil }
        return cachedProgress(id)?.readAt
    }

    /// When this copy's place last changed, for Read Aloud with the reader closed: a change
    /// it didn't make wins over what it is about to save.
    nonisolated static func placeStamp(forWorkID id: UUID) -> Date? {
        guard AO3HTMLLibraryGate.isEnabled, let place = cachedProgress(id) else { return nil }
        return [place.readAt, place.clearedAt].compactMap(\.self).max()
    }

    nonisolated static func progress(forWorkID id: UUID) -> Progress? {
        cachedProgress(id)
    }

    /// The reader opened the copy: it counts as read now. `install` counts a place against the
    /// chapters of the file it puts in; a book that was open before that has the old number.
    static func noteOpened(forWorkID id: UUID, chapterCount: Int, at date: Date = Date()) {
        var place = cachedProgress(id) ?? Progress(chapter: 0, fraction: 0)
        place.readAt = date
        if place.isPlace, place.chapterCount == nil { place.chapterCount = chapterCount }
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
        setProgress(
            readAt.map { Progress(chapter: 0, fraction: 0, readAt: $0, clearedAt: Date()) }, forWorkID: id
        )
    }
}

/// Changes when an HTML copy or its reading place changes. Shelves that sort by the
/// local read time fold it into their revision, since none of this touches SwiftData.
@Observable
final class AO3HTMLLibraryActivity {
    static let shared = AO3HTMLLibraryActivity()
    private(set) var revision = 0
    /// Changes when a copy's pictures have arrived, for covers that use one.
    private(set) var picturesRevision = 0

    func noteChange() { revision &+= 1 }
    func notePictures() { picturesRevision &+= 1 }
}
