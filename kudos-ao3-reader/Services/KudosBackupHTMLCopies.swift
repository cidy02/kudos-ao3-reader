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

    /// What is on the device once a copy's files are in place.
    struct Placed: Sendable {
        let chapterTitles: [String]
        let state: State?
        /// False when the copy that was here stays.
        let isInstalled: Bool
        let picturesLeft: Int
    }

    /// Puts one copy and its pictures beside the works. Call it off the main actor.
    ///
    /// The file may not be one this app wrote. Its text goes in only when it is what the
    /// sanitiser writes, the check the reader makes too (`AO3HTMLBook`), and everything around
    /// the text is written again. A copy that is here already gives way only to one with more
    /// chapters: AO3 may not have the old ones any more.
    static func place(
        _ archivedID: UUID, from contents: KudosBackupContents, at destination: URL, attributeSibling epub: URL?
    ) throws -> Placed {
        guard let file = contents.htmlEntry(
            named: copyName(archivedID), maxBytes: AO3HTMLDownloadSanitizer.maxDocumentBytes
        ) else { throw AO3HTMLBook.LoadError.unreadable }
        let book = try AO3HTMLBook(data: file)
        let copy = try AO3HTMLDownloadSanitizer.rebuilt(file)
        guard case let .commit(accepted) = try AO3HTMLDownloadCommit.decide(sanitizedData: copy) else {
            throw AO3HTMLBook.LoadError.noText
        }
        let state = contents.htmlEntry(named: stateName(archivedID), maxBytes: maxStateBytes)
            .flatMap { try? KudosBackupContents.makeDecoder().decode(State.self, from: $0) }

        let isReplacing = AO3HTMLLibraryStore.isUsableCopyFile(at: destination)
        if isReplacing, let here = try? AO3HTMLDownloadParser.chapterIndex(in: Data(contentsOf: destination)),
           here.count >= accepted.chapterIndex.count {
            return Placed(chapterTitles: here.map(\.title), state: state, isInstalled: false, picturesLeft: 0)
        }

        let pictures = book.pages.indices.flatMap { book.pictureNames(at: $0) }
        AO3HTMLPictures.addRestored(pictures, besideCopy: destination) { name in
            contents.htmlEntry(named: pictureName(name, of: archivedID), maxBytes: AO3HTMLPictures.maxBytes)
        }
        do {
            try AO3HTMLDownloadCommit.install(checked: copy, at: destination, attributeSibling: epub)
        } catch {
            if !isReplacing { AO3HTMLPictures.remove(besideCopy: destination) }
            throw error
        }
        // The text stands without its pictures.
        let left = (try? AO3HTMLPictures.settleRestored(
            pictures, wanted: state?.wantedPictures ?? [], besideCopy: destination
        )) ?? 0
        return Placed(
            chapterTitles: accepted.chapterIndex.map(\.title), state: state, isInstalled: true, picturesLeft: left
        )
    }
}

extension KudosBackupService {
    /// A restore from a backup file: the library first, as `restore` merges it, then the HTML
    /// copies, one at a time and off the main actor, since checking a long work takes a while.
    /// A copy that can't be restored costs only itself. Hold `PersistenceOperationGate` around
    /// it: the launch sweep takes a copy whose work it doesn't know.
    static func restoreFile(
        _ contents: KudosBackupContents,
        into context: ModelContext,
        defaults: UserDefaults = .standard,
        mode: BackupImportMode
    ) async throws -> KudosBackupRestoreSummary {
        let copies = AO3HTMLLibraryGate.isEnabled ? contents.htmlCopyIDs : []
        // Merge leaves a work that is here as it is: its EPUB goes on opening.
        let opensEPUB: Set<UUID> = if mode == .replaceLibrary || copies.isEmpty {
            []
        } else {
            Set((try? context.fetch(FetchDescriptor<SavedWork>()))?.filter {
                $0.hasEPUB && FileManager.default.fileExists(atPath: $0.fileURL.path)
            }.map(\.id) ?? [])
        }
        var summary = try restore(contents, into: context, defaults: defaults, mode: mode)
        for archivedID in copies {
            guard let id = summary.workIDsByArchivedID[archivedID],
                  let work = libraryWork(id, in: context),
                  mode == .replaceLibrary || !AO3HTMLLibraryStore.hasReadableHTML(for: work) else { continue }
            do {
                try await AO3HTMLLibraryStore.restoreCopy(
                    archivedID, from: contents, for: work,
                    takesPlace: mode == .replaceLibrary, setsChoice: !opensEPUB.contains(id)
                )
                summary.restoredHTMLCopies += 1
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

    private static func libraryWork(_ id: UUID, in context: ModelContext) -> SavedWork? {
        var descriptor = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }
}

extension AO3HTMLLibraryStore {
    /// One copy from a backup file, for a work that is in the library. `takesPlace`: the
    /// backup's place wins over the one here (Replace). Otherwise a place read to on this
    /// device stays. `setsChoice`: Read opens the copy it opened where the backup was made.
    static func restoreCopy(
        _ archivedID: UUID, from contents: KudosBackupContents, for work: SavedWork,
        takesPlace: Bool, setsChoice: Bool
    ) async throws {
        // Read the model before the wait: the work can be deleted while the files are written.
        let id = work.id
        let destination = htmlURL(for: work)
        let epub = work.hasEPUB ? work.fileURL : nil
        let hadCopy = hasReadableHTML(for: work)
        let placed: KudosBackupHTMLCopies.Placed
        do {
            placed = try await Task.detached(priority: .userInitiated) {
                try KudosBackupHTMLCopies.place(archivedID, from: contents, at: destination, attributeSibling: epub)
            }.value
        } catch {
            setIndexed(id, FileManager.default.fileExists(atPath: destination.path))
            throw error
        }
        guard work.modelContext != nil else {
            removeCopy(forWorkID: id)
            throw CancellationError()
        }
        setIndexed(id, true)
        let count = placed.chapterTitles.count
        if placed.isInstalled {
            #if os(iOS)
            if hadCopy {
                NotificationCenter.default.post(
                    name: .kudosWorkEPUBWillChange, object: id,
                    userInfo: [Notification.Name.changedCopyKey: ReaderCopy.html]
                )
            }
            #endif
            setCopyChapters(CopyChapters(
                count: count, postedThen: placed.state?.chapters?.postedThen, since: placed.state?.chapters?.since
            ), forWorkID: id)
            work.noteHTMLChapters(count)
        }

        var place = progress(forWorkID: id)
        if let state = placed.state, takesPlace || place?.readAt == nil {
            let incoming = state.progress?.checked(chapterCount: count)
            place = takesPlace ? incoming : incoming ?? place
        }
        setProgress(place?.moved(toChapters: placed.chapterTitles), forWorkID: id)
        if setsChoice, let state = placed.state { setOpensHTML(state.opensHTML, forWorkID: id) }

        let downloaded = work.downloadedAt
        WorkReaderPreparation.noteHTMLDownload(of: work)
        if work.downloadedAt != downloaded { work.markModified() }
        AO3HTMLLibraryActivity.shared.noteChange()
        // Fetched the next time the app looks for unfinished ones, not in a burst now.
        if placed.picturesLeft > 0 { await AO3HTMLPictureSaver.shared.expect(id) }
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
