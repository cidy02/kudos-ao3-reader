import Foundation
import OSLog
import SwiftData

/// Phone test build: HTML copies in a `.kudosbackup` file (docs/KUDOSBACKUP_FORMAT.md, `HTML/`;
/// docs/html-library/DESIGN.md, "Backups"). The copies have no field in the library's records,
/// so they travel as entries of their own, which Android and older builds of this app skip.
/// The Sync Folder doesn't have them: nothing here is reached from `FolderSyncService`.
nonisolated enum KudosBackupHTMLCopies {
    /// What the device keeps beside the file: where the reader is, how many chapters AO3 had
    /// when the copy came, and which copy Read opens.
    struct State: Codable, Equatable, Sendable {
        var progress: AO3HTMLLibraryStore.Progress?
        var chapters: AO3HTMLLibraryStore.CopyChapters?
        var opensHTML: Bool
        /// Pictures still to be fetched when the backup was made.
        var wantedPictures: [AO3HTMLPictures.Picture]?

        /// How many chapters the copy had there. The file isn't asked: a place is checked
        /// against the copy it was in, and `moved(toChapters:)` finds it in another. Nil for a
        /// place from the first test builds, which has only its page.
        var chapterCount: Int? { (chapters?.count ?? progress?.chapterCount).map { min(max($0, 0), Self.maxChapters) } }
        var checkedProgress: AO3HTMLLibraryStore.Progress? {
            progress?.checked(chapterCount: chapterCount ?? Self.maxChapters)
        }
        private static let maxChapters = 100_000
    }

    static let maxStateBytes = 1024 * 1024
    private static let directory = "HTML/"
    private static let copySuffix = ".html"
    /// In every backup file from a build that puts copies in, so that a Replace knows a work
    /// without one had none.
    static let markerName = "\(directory)about.json"

    static func copyName(_ id: UUID) -> String { "\(directory)\(id.uuidString)\(copySuffix)" }
    static func stateName(_ id: UUID) -> String { "\(directory)\(id.uuidString).json" }
    static func pictureName(_ name: String, of id: UUID) -> String {
        "\(directory)\(id.uuidString).pictures/\(name)"
    }

    static func workID(ofCopy entryName: String) -> UUID? {
        guard entryName.hasPrefix(directory), entryName.hasSuffix(copySuffix) else { return nil }
        let id = UUID(uuidString: String(entryName.dropFirst(directory.count).dropLast(copySuffix.count)))
        // One spelling only, the one the other entries of this copy are looked up by.
        return id.flatMap { copyName($0) == entryName ? $0 : nil }
    }

    static func picture(_ entryName: String) -> (workID: UUID, name: String)? {
        guard entryName.hasPrefix(directory), let slash = entryName.lastIndex(of: "/"),
              let id = UUID(uuidString: String(entryName.dropFirst(directory.count).prefix(36))) else { return nil }
        let name = String(entryName[entryName.index(after: slash)...])
        return AO3HTMLPictures.isName(name) && pictureName(name, of: id) == entryName ? (id, name) : nil
    }

    // MARK: Export

    /// Every HTML copy here with its state and its pictures, a work's together.
    @MainActor
    static func assets(for works: [SavedWork]) throws -> [KudosBackupExportPlan.Asset] {
        var seen = Set<UUID>()
        return try works.flatMap { work -> [KudosBackupExportPlan.Asset] in
            guard AO3HTMLLibraryStore.hasReadableHTML(for: work), seen.insert(work.id).inserted else { return [] }
            let copy = AO3HTMLLibraryStore.htmlURL(for: work)
            let entryName = copyName(work.id)
            let wanted = AO3HTMLPictures.wanted(besideCopy: copy)
            let state = State(
                progress: AO3HTMLLibraryStore.progress(forWorkID: work.id),
                chapters: AO3HTMLLibraryStore.copyChapters(forWorkID: work.id),
                opensHTML: work.opensHTMLCopy,
                wantedPictures: wanted.isEmpty ? nil : wanted
            )
            var assets: [KudosBackupExportPlan.Asset] = [.init(entryName: entryName, fileURL: copy)]
            assets.append(.init(
                entryName: stateName(work.id), fileURL: nil,
                data: try KudosBackupContents.makeEncoder().encode(state), requiresEntry: entryName
            ))
            let folder = AO3HTMLPictures.folder(besideCopy: copy)
            for name in AO3HTMLPictures.savedNames(besideCopy: copy).sorted() {
                assets.append(.init(
                    entryName: pictureName(name, of: work.id), fileURL: folder.appendingPathComponent(name),
                    requiresEntry: entryName
                ))
            }
            return assets
        }
    }

    // MARK: Restore

    /// One copy in a backup file, and how it comes in.
    struct Incoming: Sendable {
        let archivedID: UUID
        let contents: KudosBackupContents
        /// The pictures the file has for it.
        let pictures: Set<String>
        /// Replace: the backup's place and choice win over the ones here. Otherwise they only
        /// fill in what this device doesn't have.
        let replaces: Bool
        /// The place and the choice went in before the files (`AO3HTMLLibraryStore.take`).
        var stateIsIn = false
        /// The work's record is this device's own, not the backup's.
        var wasHere = false

        func entry(_ name: String, maxBytes: Int) -> Data? { contents.htmlEntry(named: name, maxBytes: maxBytes) }
    }

    /// One copy after its files were dealt with.
    struct Placed: Sendable {
        let state: State?
        /// The chapters of the copy that is on the device now, nil when there is none.
        let chapterTitles: [String]?
        /// The backup's copy went in. False when the one that was here stays, or it failed.
        var isInstalled = false
        /// Pictures still to be fetched.
        var picturesLeft = 0
        /// Pictures the copy shows and the backup has, which couldn't be saved.
        var picturesFailed = 0
        var error: (any Error)?
    }

    static func state(of archivedID: UUID, in contents: KudosBackupContents) -> State? {
        contents.htmlEntry(named: stateName(archivedID), maxBytes: maxStateBytes)
            .flatMap { try? KudosBackupContents.makeDecoder().decode(State.self, from: $0) }
    }

    /// Puts one copy and its pictures beside the works. Call it off the main actor.
    /// A copy that is here already gives way only to one with more chapters, because AO3 may
    /// not have the old ones any more, and in a Merge not at all.
    static func place(_ incoming: Incoming, at destination: URL, attributeSibling epub: URL?) -> Placed {
        let state = state(of: incoming.archivedID, in: incoming.contents)
        func titlesHere() -> [String]? {
            guard AO3HTMLLibraryStore.isUsableCopyFile(at: destination),
                  let data = try? Data(contentsOf: destination) else { return nil }
            return (try? AO3HTMLDownloadParser.chapterIndex(in: data))?.map(\.title)
        }
        /// The copy that is here stays, with the pictures it lacks and the backup has: an
        /// earlier import can have run out of space for them.
        func staying() -> Placed {
            var failed = 0
            if !incoming.pictures.isSubset(of: AO3HTMLPictures.savedNames(besideCopy: destination)),
               let book = try? AO3HTMLBook(contentsOf: destination) {
                let shown = book.pages.indices.flatMap { book.pictureNames(at: $0) }
                addPictures(shown, from: incoming, besideCopy: destination)
                _ = try? AO3HTMLPictures.settleRestored(shown, wanted: [], besideCopy: destination)
                failed = unsaved(shown)
            }
            return Placed(state: state, chapterTitles: titlesHere(), picturesFailed: failed)
        }
        func unsaved(_ shown: [String]) -> Int {
            incoming.pictures.intersection(shown)
                .subtracting(AO3HTMLPictures.savedNames(besideCopy: destination)).count
        }
        if !incoming.replaces, AO3HTMLLibraryStore.isUsableCopyFile(at: destination) { return staying() }
        do {
            let new = try checkedCopy(incoming)
            func isWanted() -> Bool {
                guard AO3HTMLLibraryStore.isUsableCopyFile(at: destination) else { return true }
                return incoming.replaces && titlesHere()?.count ?? 0 < new.chapterTitles.count
            }
            guard isWanted() else { return staying() }
            let isReplacing = AO3HTMLLibraryStore.isUsableCopyFile(at: destination)
            addPictures(new.pictures, from: incoming, besideCopy: destination)
            do {
                // Asked again: an Update can have finished while the pictures were unpacked.
                guard try AO3HTMLDownloadCommit.install(
                    checked: new.file, at: destination, attributeSibling: epub, isWanted: isWanted
                ) else { return staying() }
            } catch {
                if !isReplacing { AO3HTMLPictures.remove(besideCopy: destination) }
                throw error
            }
            // The text stands without its pictures.
            let left = (try? AO3HTMLPictures.settleRestored(
                new.pictures, wanted: state?.wantedPictures ?? [], besideCopy: destination
            )) ?? 0
            return Placed(
                state: state, chapterTitles: new.chapterTitles, isInstalled: true, picturesLeft: left,
                picturesFailed: unsaved(new.pictures)
            )
        } catch {
            return Placed(state: state, chapterTitles: titlesHere(), error: error)
        }
    }

    private static func addPictures(_ names: [String], from incoming: Incoming, besideCopy copy: URL) {
        AO3HTMLPictures.addRestored(names, besideCopy: copy) { name in
            incoming.entry(pictureName(name, of: incoming.archivedID), maxBytes: AO3HTMLPictures.maxBytes)
        }
    }

    private struct CheckedCopy {
        let file: Data
        let chapterTitles: [String]
        let pictures: [String]
    }

    /// The file may not be one this app wrote. Its text goes in only when it is what the
    /// sanitiser writes, the check the reader makes too (`AO3HTMLBook`), and everything around
    /// the text is written again.
    private static func checkedCopy(_ incoming: Incoming) throws -> CheckedCopy {
        guard let file = incoming.entry(
            copyName(incoming.archivedID), maxBytes: AO3HTMLDownloadSanitizer.maxDocumentBytes
        ) else { throw AO3HTMLBook.LoadError.unreadable }
        let book = try AO3HTMLBook(data: file)
        let copy = try AO3HTMLDownloadSanitizer.rebuilt(file)
        guard case let .commit(accepted) = try AO3HTMLDownloadCommit.decide(sanitizedData: copy) else {
            throw AO3HTMLBook.LoadError.noText
        }
        return CheckedCopy(
            file: copy, chapterTitles: accepted.chapterIndex.map(\.title),
            pictures: book.pages.indices.flatMap { book.pictureNames(at: $0) }
        )
    }
}

extension KudosBackupService {
    /// A restore from a backup file: the library first, as `restore` merges it, then the HTML
    /// copies, one at a time and off the main actor, since checking a long work takes a while.
    /// A copy that can't be restored costs only itself, and its place waits for the next one.
    /// Hold `PersistenceOperationGate` around it: the launch sweep takes a copy whose work it
    /// doesn't know.
    static func restoreFile(
        _ contents: KudosBackupContents,
        into context: ModelContext,
        defaults: UserDefaults = .standard,
        mode: BackupImportMode
    ) async throws -> KudosBackupRestoreSummary {
        let copies = AO3HTMLLibraryGate.isEnabled ? contents.htmlCopyIDs : []
        let replaces = mode == .replaceLibrary
        let wereHere: [SavedWork] = replaces || copies.isEmpty
            ? [] : (try? context.fetch(FetchDescriptor<SavedWork>())) ?? []
        let hereIDs = Set(wereHere.map(\.id))
        let opensEPUB = Set(wereHere.filter {
            $0.hasEPUB && FileManager.default.fileExists(atPath: $0.fileURL.path)
        }.map(\.id))
        var workIDs: [UUID: UUID] = [:]
        var summary = try restore(contents, into: context, defaults: defaults, mode: mode) { workIDs = $0 }
        if replaces {
            keepCopiesTheBackupLacks(copies, workIDs: workIDs, clearsPlaces: contents.carriesHTMLCopies, in: context)
        }
        let ordered = latestReadFirst(copies, workIDs: workIDs, in: contents)

        // Places and choices first, before anything waits. A work that is opened or downloaded
        // while the files go in then goes on from its place, and so does the next import when
        // the app is closed halfway.
        var stateIsIn = Set<UUID>()
        for archivedID in ordered {
            guard let id = workIDs[archivedID], let work = libraryWork(id, in: context),
                  !AO3HTMLLibraryStore.hasReadableHTML(for: work), stateIsIn.insert(id).inserted else { continue }
            guard let state = KudosBackupHTMLCopies.state(of: archivedID, in: contents) else {
                summary.failedHTMLPlaces += 1
                continue
            }
            AO3HTMLLibraryStore.take(
                state, for: work, replaces: replaces, wasHere: hereIDs.contains(id), opensEPUB: opensEPUB.contains(id)
            )
        }

        let picturesByWork = copies.isEmpty ? [:] : contents.htmlPictureNames
        for archivedID in ordered {
            let pictures = picturesByWork[archivedID] ?? []
            guard let id = workIDs[archivedID], let work = libraryWork(id, in: context),
                  // Merge has nothing to add to a whole copy that was read here.
                  replaces || !AO3HTMLLibraryStore.hasReadableHTML(for: work)
                  || !AO3HTMLLibraryStore.isRead(AO3HTMLLibraryStore.progress(forWorkID: id))
                  || !pictures.isSubset(of: AO3HTMLPictures.savedNames(
                      besideCopy: AO3HTMLLibraryStore.htmlURL(for: work)
                  ))
            else { continue }
            // In a Replace, a second record of the same work only brings a longer copy.
            let isFirst = stateIsIn.insert(id).inserted
            do {
                let incoming = KudosBackupHTMLCopies.Incoming(
                    archivedID: archivedID, contents: contents, pictures: pictures, replaces: replaces,
                    stateIsIn: !isFirst, wasHere: hereIDs.contains(id)
                )
                let placed = try await AO3HTMLLibraryStore.restoreCopy(incoming, for: work)
                if placed.isInstalled { summary.restoredHTMLCopies += 1 }
                if isFirst, placed.state == nil { summary.failedHTMLPlaces += 1 }
                summary.failedHTMLPictures += placed.picturesFailed
            } catch is CancellationError {
                // Deleted while its copy was being written.
            } catch {
                summary.failedHTMLCopies += 1
                Log.library.error(
                    "An HTML copy in a backup wasn't restored: \(String(describing: error), privacy: .private)"
                )
            }
        }
        if !copies.isEmpty { context.saveBestEffort(reason: "Saving after restoring HTML copies failed") }
        return summary
    }

    /// After a Replace, a work whose copy here isn't in the backup (one made before the copy
    /// came, or by an older build) is read as it was then: from its EPUB, at the backup's
    /// place. The copy stays, in the copy menu, without a place of its own. `clearsPlaces`: the
    /// backup says the work had no copy, so one that is the only copy goes on from the backup's
    /// place too. Otherwise that one stays where it was.
    private static func keepCopiesTheBackupLacks(
        _ copies: [UUID], workIDs: [UUID: UUID], clearsPlaces: Bool, in context: ModelContext
    ) {
        guard AO3HTMLLibraryGate.isEnabled else { return }
        for id in Set(workIDs.values).subtracting(copies.compactMap { workIDs[$0] })
        where AO3HTMLLibraryStore.hasCopy(forWorkID: id) {
            AO3HTMLLibraryStore.setOpensHTML(false, forWorkID: id)
            guard let work = libraryWork(id, in: context) else { continue }
            // The shelves count a place in either copy.
            if clearsPlaces || !work.opensHTMLCopy { AO3HTMLLibraryStore.setProgress(nil, forWorkID: id) }
            // `restore` put the backup's date back.
            WorkReaderPreparation.noteHTMLDownload(of: work)
        }
        AO3HTMLLibraryActivity.shared.noteChange()
        context.saveBestEffort(reason: "Saving after a Replace with HTML copies failed")
    }

    /// Two records can be one work here: the one read last comes first, and its place counts.
    private static func latestReadFirst(
        _ copies: [UUID], workIDs: [UUID: UUID], in contents: KudosBackupContents
    ) -> [UUID] {
        guard Set(copies.compactMap { workIDs[$0] }).count < copies.count else { return copies }
        let readAt = Dictionary(uniqueKeysWithValues: copies.map {
            ($0, KudosBackupHTMLCopies.state(of: $0, in: contents)?.progress?.readAt ?? .distantPast)
        })
        return copies.sorted { readAt[$0] ?? .distantPast > readAt[$1] ?? .distantPast }
    }

    private static func libraryWork(_ id: UUID, in context: ModelContext) -> SavedWork? {
        var descriptor = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }
}

extension AO3HTMLLibraryStore {
    /// The place and the choice of copy from a backup, for a work without an HTML copy here.
    /// They wait for the copy: `install` keeps a place that was read to.
    ///
    /// In a Merge, what was read here later stays the place. `opensEPUB`: the work's EPUB was
    /// here already. It goes on opening, unless the backup's copy was read later or has more
    /// chapters, when Update here would have switched too.
    static func take(
        _ state: KudosBackupHTMLCopies.State, for work: SavedWork, replaces: Bool, wasHere: Bool, opensEPUB: Bool
    ) {
        let here = progress(forWorkID: work.id)
        var place = state.checkedProgress
        var opensHTML = state.opensHTML
        if wasHere, !replaces {
            let goesOn = isReadLater(place, than: work)
            if opensEPUB, let count = state.chapterCount {
                opensHTML = opensHTML && (goesOn || epubChapterCount(of: work, in: count) < count)
            } else if opensEPUB {
                opensHTML = opensHTML && goesOn
            }
            // An unread copy opens where the EPUB is (`placeToOpen`), and a copy that was only
            // opened there has no place to bring.
            if hasEPUBPlace(work), !goesOn, opensHTML || place?.isInStory != true { place = nil }
        }
        if replaces || (!isRead(here) && place != nil) { setProgress(place, forWorkID: work.id) }
        setOpensHTML(opensHTML, forWorkID: work.id)
    }

    /// Whether a place in an HTML copy goes past the one in the work's EPUB: read later, or in
    /// a chapter the EPUB doesn't have. Opening the EPUB moves its date, so the date alone
    /// would lose that chapter.
    private static func isReadLater(_ place: Progress?, than work: SavedWork) -> Bool {
        guard let place, place.isInStory else { return false }
        if let chapter = place.displayChapter, chapter > epubChapterCount(of: work, in: chapter) { return true }
        return place.readAt ?? .distantPast > work.lastReadDate ?? .distantPast
    }

    /// Whether this device has a place of its own in the copy. Clearing it is one. Opening the
    /// copy isn't: it is then at the start (the Mac's reader saves that as chapter 1), or still
    /// where the EPUB was.
    static func isRead(_ place: Progress?) -> Bool {
        guard let place, place.readAt != nil else { return false }
        if place.clearedAt != nil { return true }
        let isAtStart = place.chapterNumber == 1 && place.fraction <= 0
        return place.isInStory && !isAtStart && place.seededFrom == nil
    }

    /// One copy from a backup file, for a work that is in the library, and what goes with it.
    /// Throws when the backup's copy should have gone in and couldn't.
    static func restoreCopy(
        _ incoming: KudosBackupHTMLCopies.Incoming, for work: SavedWork
    ) async throws -> KudosBackupHTMLCopies.Placed {
        // Read the model before the wait: the work can be deleted while the files are written.
        let id = work.id
        let destination = htmlURL(for: work)
        let epub = work.hasEPUB ? work.fileURL : nil
        #if os(iOS)
        let hadCopy = hasReadableHTML(for: work)
        #endif
        let placed = await Task.detached(priority: .userInitiated) {
            KudosBackupHTMLCopies.place(incoming, at: destination, attributeSibling: epub)
        }.value
        guard work.modelContext != nil else {
            removeCopy(forWorkID: id)
            throw CancellationError()
        }
        setIndexed(id, FileManager.default.fileExists(atPath: destination.path))

        let before = progress(forWorkID: id)
        let place = restoredPlace(incoming, placed, over: before, for: work)
        #if os(iOS)
        // Read Aloud going from this copy would save its own place again.
        if hadCopy, placed.isInstalled || place != before {
            NotificationCenter.default.post(
                name: .kudosWorkEPUBWillChange, object: id,
                userInfo: [Notification.Name.changedCopyKey: ReaderCopy.html]
            )
        }
        #endif
        if place != before { setProgress(place, forWorkID: id) }
        if incoming.replaces, !incoming.stateIsIn, let state = placed.state {
            setOpensHTML(state.opensHTML, forWorkID: id)
        }
        if placed.isInstalled, let count = placed.chapterTitles?.count {
            let chapters = placed.state?.chapters
            setCopyChapters(
                CopyChapters(count: count, postedThen: chapters?.postedThen, since: chapters?.since), forWorkID: id
            )
            work.noteHTMLChapters(count)
            let downloaded = work.downloadedAt
            WorkReaderPreparation.noteHTMLDownload(of: work)
            // A record that came with the backup keeps the backup's date: marked as changed now,
            // its old flags would win over newer ones on the reader's other devices.
            if incoming.wasHere, work.downloadedAt != downloaded { work.markModified() }
        }
        AO3HTMLLibraryActivity.shared.noteChange()
        // Fetched the next time the app looks for unfinished ones, not in a burst now.
        if placed.picturesLeft > 0 { await AO3HTMLPictureSaver.shared.expect(id) }
        if let error = placed.error { throw error }
        return placed
    }

    /// The place after one copy: the backup's in a Replace, and in a Merge only where nothing
    /// was read here yet.
    private static func restoredPlace(
        _ incoming: KudosBackupHTMLCopies.Incoming, _ placed: KudosBackupHTMLCopies.Placed,
        over here: Progress?, for work: SavedWork
    ) -> Progress? {
        if incoming.stateIsIn {
            return placed.isInstalled ? here?.moved(toChapters: placed.chapterTitles ?? []) : here
        }
        guard let state = placed.state else { return here }
        let place = state.checkedProgress
        if !incoming.replaces {
            guard let place, place.isInStory, !isRead(here) else { return here }
            // The EPUB was read later than the backup's copy: an unread copy opens there.
            if here?.isPlace == true || hasEPUBPlace(work), !isReadLater(place, than: work) { return here }
        }
        guard let titles = placed.chapterTitles else { return place }
        return place?.moved(toChapters: titles)
    }
}

nonisolated extension AO3HTMLLibraryStore.Progress {
    /// Inside the story, not only opened. The first test builds kept a page and no chapter.
    var isInStory: Bool { displayChapter != nil || (chapterCount == nil && chapter > 0) }

    /// A place from a backup file, for a copy with `count` chapters. Its numbers may be
    /// anything: what can't be a place in this copy leaves only when it was read.
    func checked(chapterCount count: Int) -> Self {
        var place = self
        guard chapterNumber.map({ (1...max(count, 1)).contains($0) }) ?? true,
              chaptersBefore.map({ (0...count).contains($0) }) ?? true, fraction.isFinite
        else { return Self(chapter: 0, fraction: 0, readAt: readAt, clearedAt: clearedAt) }
        place.chapter = min(max(chapter, 0), count + 1)
        place.fraction = min(max(fraction, 0), 1)
        // Kept when it can be: a place at the end of all there was goes on from there in a copy
        // that has more (`moved(toChapters:)`).
        if let chapterCount, chapterCount < (chapterNumber ?? chaptersBefore ?? 1) || chapterCount > count {
            place.chapterCount = count
        }
        if let part, let partCount, part >= 0, part < partCount, partCount <= 100_000, (partFraction ?? 0).isFinite {
            place.partFraction = partFraction.map { min(max($0, 0), 1) }
        } else {
            (place.part, place.partCount, place.partFraction) = (nil, nil, nil)
        }
        if let locator, locator.utf8.count > 65_536 || ReaderCopy(locatorString: locator) != .html {
            place.locator = nil
        }
        if let seededFrom, seededFrom.utf8.count > 64 { place.seededFrom = nil }
        if let seededChapterCount, !(0...100_000).contains(seededChapterCount) { place.seededChapterCount = nil }
        return place
    }
}
