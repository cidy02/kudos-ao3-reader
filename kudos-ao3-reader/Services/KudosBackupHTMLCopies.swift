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
    }

    static let maxStateBytes = 1024 * 1024
    private static let directory = "HTML/"
    private static let copySuffix = ".html"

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
        /// fill in what this device doesn't have, and an EPUB that was here goes on opening.
        let replaces: Bool
        var opensEPUB = false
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
        var picturesLeft = 0
        var error: (any Error)?
    }

    /// Puts one copy and its pictures beside the works. Call it off the main actor.
    /// A copy that is here already gives way only to one with more chapters, because AO3 may
    /// not have the old ones any more, and in a Merge not at all.
    static func place(_ incoming: Incoming, at destination: URL, attributeSibling epub: URL?) -> Placed {
        let state = incoming.entry(stateName(incoming.archivedID), maxBytes: maxStateBytes)
            .flatMap { try? KudosBackupContents.makeDecoder().decode(State.self, from: $0) }
        func titlesHere() -> [String]? {
            guard AO3HTMLLibraryStore.isUsableCopyFile(at: destination),
                  let data = try? Data(contentsOf: destination) else { return nil }
            return (try? AO3HTMLDownloadParser.chapterIndex(in: data))?.map(\.title)
        }
        /// The copy that is here stays, with the pictures it lacks and the backup has: an
        /// earlier import can have run out of space for them.
        func staying() -> Placed {
            if !incoming.pictures.isSubset(of: AO3HTMLPictures.savedNames(besideCopy: destination)),
               let book = try? AO3HTMLBook(contentsOf: destination) {
                let shown = book.pages.indices.flatMap { book.pictureNames(at: $0) }
                addPictures(shown, from: incoming, besideCopy: destination)
                _ = try? AO3HTMLPictures.settleRestored(shown, wanted: [], besideCopy: destination)
            }
            return Placed(state: state, chapterTitles: titlesHere())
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
            return Placed(state: state, chapterTitles: new.chapterTitles, isInstalled: true, picturesLeft: left)
        } catch {
            return Placed(state: state, chapterTitles: titlesHere(), error: error)
        }
    }

    private static func addPictures(_ names: [String], from incoming: Incoming, besideCopy copy: URL) {
        AO3HTMLPictures.addRestored(names, besideCopy: copy) { name in
            incoming.entry(pictureName(name, of: incoming.archivedID), maxBytes: AO3HTMLPictures.maxBytes)
        }
    }

    /// The file may not be one this app wrote. Its text goes in only when it is what the
    /// sanitiser writes, the check the reader makes too (`AO3HTMLBook`), and everything around
    /// the text is written again.
    private static func checkedCopy(
        _ incoming: Incoming
    ) throws -> (file: Data, chapterTitles: [String], pictures: [String]) {
        guard let file = incoming.entry(
            copyName(incoming.archivedID), maxBytes: AO3HTMLDownloadSanitizer.maxDocumentBytes
        ) else { throw AO3HTMLBook.LoadError.unreadable }
        let book = try AO3HTMLBook(data: file)
        let copy = try AO3HTMLDownloadSanitizer.rebuilt(file)
        guard case let .commit(accepted) = try AO3HTMLDownloadCommit.decide(sanitizedData: copy) else {
            throw AO3HTMLBook.LoadError.noText
        }
        return (copy, accepted.chapterIndex.map(\.title), book.pages.indices.flatMap { book.pictureNames(at: $0) })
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
        // Merge leaves a work that is here as it is: its EPUB goes on opening.
        let wereHere: [SavedWork] = replaces || copies.isEmpty
            ? [] : (try? context.fetch(FetchDescriptor<SavedWork>())) ?? []
        let hereIDs = Set(wereHere.map(\.id))
        let opensEPUB = Set(wereHere.filter {
            $0.hasEPUB && FileManager.default.fileExists(atPath: $0.fileURL.path)
        }.map(\.id))
        var summary = try restore(contents, into: context, defaults: defaults, mode: mode)
        if replaces { keepCopiesTheBackupLacks(copies, summary: summary, in: context) }
        let picturesByWork = copies.isEmpty ? [:] : contents.htmlPictureNames
        for archivedID in copies {
            let pictures = picturesByWork[archivedID] ?? []
            guard let id = summary.workIDsByArchivedID[archivedID], let work = libraryWork(id, in: context),
                  // Merge has nothing to add to a whole copy that was read here.
                  replaces || !AO3HTMLLibraryStore.hasReadableHTML(for: work)
                  || AO3HTMLLibraryStore.progress(forWorkID: id)?.readAt == nil
                  || !pictures.isSubset(of: AO3HTMLPictures.savedNames(besideCopy: AO3HTMLLibraryStore.htmlURL(for: work)))
            else { continue }
            do {
                let incoming = KudosBackupHTMLCopies.Incoming(
                    archivedID: archivedID, contents: contents, pictures: pictures, replaces: replaces,
                    opensEPUB: opensEPUB.contains(id), wasHere: hereIDs.contains(id)
                )
                if try await AO3HTMLLibraryStore.restoreCopy(incoming, for: work) { summary.restoredHTMLCopies += 1 }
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
    /// place. The copy stays, in the copy menu, and the only one still opens.
    private static func keepCopiesTheBackupLacks(
        _ copies: [UUID], summary: KudosBackupRestoreSummary, in context: ModelContext
    ) {
        guard AO3HTMLLibraryGate.isEnabled else { return }
        let restored = Set(summary.workIDsByArchivedID.values)
        for id in restored.subtracting(copies.compactMap { summary.workIDsByArchivedID[$0] })
        where AO3HTMLLibraryStore.hasCopy(forWorkID: id) {
            AO3HTMLLibraryStore.setOpensHTML(false, forWorkID: id)
            // `restore` put the backup's date back.
            if let work = libraryWork(id, in: context) { WorkReaderPreparation.noteHTMLDownload(of: work) }
        }
        AO3HTMLLibraryActivity.shared.noteChange()
        context.saveBestEffort(reason: "Saving after a Replace with HTML copies failed")
    }

    private static func libraryWork(_ id: UUID, in context: ModelContext) -> SavedWork? {
        var descriptor = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }
}

extension AO3HTMLLibraryStore {
    /// One copy from a backup file, for a work that is in the library, and what goes with it.
    /// Returns whether the backup's copy went in; throws when it should have and couldn't.
    static func restoreCopy(_ incoming: KudosBackupHTMLCopies.Incoming, for work: SavedWork) async throws -> Bool {
        // Read the model before the wait: the work can be deleted while the files are written.
        let id = work.id
        let destination = htmlURL(for: work)
        let epub = work.hasEPUB ? work.fileURL : nil
        let hadCopy = hasReadableHTML(for: work)
        let placed = await Task.detached(priority: .userInitiated) {
            KudosBackupHTMLCopies.place(incoming, at: destination, attributeSibling: epub)
        }.value
        guard work.modelContext != nil else {
            removeCopy(forWorkID: id)
            throw CancellationError()
        }
        setIndexed(id, FileManager.default.fileExists(atPath: destination.path))

        let before = progress(forWorkID: id)
        let place = restoredPlace(from: placed, over: before, for: work, replaces: incoming.replaces)
        #if os(iOS)
        // Read Aloud going from this copy, or a reader open on it, would save its own place again.
        if hadCopy, placed.isInstalled || place != before {
            NotificationCenter.default.post(
                name: .kudosWorkEPUBWillChange, object: id,
                userInfo: [Notification.Name.changedCopyKey: ReaderCopy.html]
            )
        }
        #endif
        if place != before { setProgress(place, forWorkID: id) }
        if incoming.replaces || !incoming.opensEPUB && !hadCopy, let state = placed.state {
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
        return placed.isInstalled
    }

    /// The place after a restore. Without a copy to put it in (the file couldn't be restored),
    /// it waits for the next one: `install` keeps a place that was read to.
    private static func restoredPlace(
        from placed: KudosBackupHTMLCopies.Placed, over here: Progress?, for work: SavedWork, replaces: Bool
    ) -> Progress? {
        guard let state = placed.state else { return here }
        // Checked against the copy it was in; `moved` finds it in one with fewer chapters.
        let count = state.chapters?.count ?? state.progress?.chapterCount ?? placed.chapterTitles?.count ?? 0
        let incoming = state.progress?.checked(chapterCount: min(max(count, 0), 100_000))
        if !replaces {
            guard let incoming, here?.readAt == nil else { return here }
            // A place carried over from an EPUB that was read later than the backup's.
            if here?.isPlace == true, work.lastReadDate ?? .distantPast > incoming.readAt ?? .distantPast { return here }
        }
        guard let titles = placed.chapterTitles else { return incoming }
        return incoming?.moved(toChapters: titles)
    }
}

nonisolated extension AO3HTMLLibraryStore.Progress {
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
