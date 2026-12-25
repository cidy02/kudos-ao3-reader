import CryptoKit
import Darwin
import Foundation

/// Post-sanitiser commit decision and atomic durable file installation for AO3 HTML
/// downloads (`docs/html-library/DESIGN.md`, "Content guard" & "Storage").
///
/// Requires at least one readable chapter (non-whitespace prose in `div.userstuff`,
/// a picture that is kept, or a meaningful image `alt` in `span.kudos-missing-image`). When zero
/// chapters are readable, nothing is written, any previous file is preserved, and
/// the stored download timestamp does not move.
nonisolated enum AO3HTMLDownloadCommit {
    enum RejectionReason: Equatable, Sendable {
        case noReadableChapters
    }

    struct AcceptedDocument: Equatable, Sendable {
        let chapters: [AO3HTMLDownloadParser.Chapter]
        let chapterIndex: [AO3HTMLDownloadParser.ChapterIndexEntry]
        let chapterIndexJSON: String
    }

    enum Decision: Equatable, Sendable {
        case commit(AcceptedDocument)
        case reject(RejectionReason)
    }

    struct CommittedFile: Equatable, Sendable {
        let updatedAt: Int64
        let chapterIndex: [AO3HTMLDownloadParser.ChapterIndexEntry]
        let chapterIndexJSON: String
        let digest: String
        /// How many of its pictures are still to be fetched (`AO3HTMLPictureSaver`).
        var wantedPictures = 0
    }

    enum CommitOutcome: Equatable, Sendable {
        case committed(CommittedFile)
        case rejected(RejectionReason, preservedUpdatedAt: Int64)
    }

    /// Evaluates sanitised HTML bytes and accepts only when at least one posted
    /// chapter is readable (`DESIGN.md` line 45).
    static func decide(sanitizedHTML: String) throws -> Decision {
        try decide(sanitizedData: Data(sanitizedHTML.utf8))
    }

    static func decide(sanitizedData: Data) throws -> Decision {
        let chapters = try AO3HTMLDownloadParser.chapters(in: sanitizedData)
        guard chapters.contains(where: \.isReadable) else {
            return .reject(.noReadableChapters)
        }
        let index = chapters.map(\.indexEntry)
        let indexJSON = try AO3HTMLDownloadParser.encodeChapterIndex(index)
        return .commit(AcceptedDocument(
            chapters: chapters,
            chapterIndex: index,
            chapterIndexJSON: indexJSON
        ))
    }

    /// Sanitises `rawHTMLData`, runs `decide`, and atomically writes or replaces
    /// `destinationURL` only when accepted. Leaves `destinationURL` and
    /// `previousUpdatedAt` untouched on rejection, and discards `rawSourceToDiscard`
    /// only after a successful commit (`DESIGN.md` lines 45, 55, 83).
    /// With `savesPictures` the copy names files for its pictures and asks for them;
    /// without it, it keeps the ones the copy it replaces already has.
    static func commit(
        rawHTMLData: Data,
        destinationURL: URL,
        updatedAt: Int64,
        previousUpdatedAt: Int64 = 0,
        rawSourceToDiscard: URL? = nil,
        savesPictures: Bool = false,
        operations: FileOperations = .live
    ) throws -> CommitOutcome {
        var pictures = AO3HTMLPictures.Collector(
            asks: savesPictures, saved: AO3HTMLPictures.savedNames(besideCopy: destinationURL)
        )
        let sanitizedData = try AO3HTMLDownloadSanitizer.sanitize(rawHTMLData, pictures: &pictures)
        let decision = try decide(sanitizedData: sanitizedData)

        switch decision {
        case let .reject(reason):
            return .rejected(reason, preservedUpdatedAt: previousUpdatedAt)

        case let .commit(accepted):
            var committed = CommittedFile(
                updatedAt: updatedAt,
                chapterIndex: accepted.chapterIndex,
                chapterIndexJSON: accepted.chapterIndexJSON,
                digest: SHA256.hash(data: sanitizedData).map { String(format: "%02x", $0) }.joined()
            )
            return try installLock.withLock {
                try installDurableHTMLFile(sanitizedData, at: destinationURL, operations: operations)
                if let source = rawSourceToDiscard,
                   let sourceID = try? fileID(source),
                   let installedID = try? fileID(destinationURL),
                   sourceID != installedID {
                    // unlink cannot recursively remove a directory. Aliases of the
                    // installed file, including symlinked parents, are retained.
                    _ = Darwin.unlink(source.path)
                }
                // After the text, which stands without them: a folder that can't be written
                // leaves descriptions, not a failed save.
                committed.wantedPictures = (
                    try? AO3HTMLPictures.prepare(pictures.pictures, besideCopy: destinationURL)
                ) ?? 0
                return .committed(committed)
            }
        }
    }

    // MARK: - Atomic durable installation

    struct RecoveryError: LocalizedError {
        /// File identity observed after recovery failed, while still holding
        /// the install lock. Only previousFile agrees with the old index.
        enum DestinationState: Equatable, Sendable {
            case newFile, missing, anotherWriter, previousFile, unknown
        }

        let destinationState: DestinationState
        let rollbackURL: URL
        let installationError: Error
        let recoveryError: Error

        var errorDescription: String? {
            "The previous HTML file could not be restored. Its copy is at \(rollbackURL.path)."
        }
    }

    /// Fault injection is per invocation, never shared by concurrent writers.
    struct FileOperations {
        var install: (URL, URL, Bool) throws -> Void
        var verify: (URL) throws -> Void
        var restore: (URL, URL, Bool) throws -> Void

        static let live = FileOperations(
            install: atomicInstall,
            verify: confirmIncludedInBackup,
            restore: atomicInstall
        )
    }

    // First installs and replacements share a lock even if /var and /private/var
    // resolve differently before the destination exists. Parsing stays outside.
    private static let installLock = NSLock()

    private struct FileID: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    /// Only ENOENT is a first install. A permission or metadata error cannot
    /// silently turn replacement into first-install recovery.
    private static func fileID(_ url: URL) throws -> FileID? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileWriteInvalidFileName) }
        return FileID(device: info.st_dev, inode: info.st_ino)
    }

    private static func destinationState(
        at destination: URL, staged: FileID, previous: FileID, restored: FileID?
    ) -> RecoveryError.DestinationState {
        do {
            guard let current = try fileID(destination) else { return .missing }
            if current == staged { return .newFile }
            if current == previous || current == restored { return .previousFile }
            return .anotherWriter
        } catch {
            // An unreadable path is different from confirmed ENOENT.
            return .unknown
        }
    }

    private static func atomicInstall(_ source: URL, _ destination: URL, _ replacing: Bool) throws {
        // Same-volume rename preserves the staged file's identity and metadata.
        // An unexpected first-install collision must never overwrite the winner.
        let flags = replacing ? UInt32(0) : UInt32(RENAME_EXCL)
        guard renamex_np(source.path, destination.path, flags) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private static func confirmIncludedInBackup(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard values.isExcludedFromBackup == false else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func installDurableHTMLFile(
        _ data: Data, at destination: URL, operations: FileOperations
    ) throws {
        let manager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        var scratch = try manager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: parent, create: true
        )
        defer { try? manager.removeItem(at: scratch) }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try scratch.setResourceValues(values)
        var staged = scratch.appendingPathComponent("staged.html")
        try data.write(to: staged, options: .withoutOverwriting)
        values.isExcludedFromBackup = false
        try staged.setResourceValues(values)

        // Keep the inode alive until recovery finishes so it cannot be reused.
        let handle = try FileHandle(forReadingFrom: staged)
        defer { try? handle.close() }
        guard let stagedID = try fileID(staged) else { throw CocoaError(.fileNoSuchFile) }
        let previousID = try fileID(destination)
        // Keep the old inode alive too. A competing writer must not look like
        // the previous file merely because rename released its inode number.
        let previous = try previousID.map { _ in try FileHandle(forReadingFrom: destination) }
        defer { try? previous?.close() }
        // Separate from scratch so failed recovery can report a surviving copy.
        // A crash must not strand a large hidden sibling in the Works library.
        let rollback = manager.temporaryDirectory.appendingPathComponent(".kudos-recovery-\(UUID().uuidString)")
        var retainRollback = false
        defer {
            if previousID != nil && !retainRollback { try? manager.removeItem(at: rollback) }
        }
        if previousID != nil { try manager.copyItem(at: destination, to: rollback) }

        do {
            try operations.install(staged, destination, previousID != nil)
            try operations.verify(destination)
            guard try fileID(destination) == stagedID else { throw CocoaError(.fileWriteUnknown) }
        } catch let installationError {
            guard let previousID else {
                // Failure before the move, or a different winner, owns no path.
                if (try? fileID(destination)) == stagedID {
                    try manager.removeItem(at: destination)
                }
                throw installationError
            }
            var restoredID: FileID?
            var restoringHandle: FileHandle?
            defer { try? restoringHandle?.close() }
            do {
                let current = try fileID(destination)
                if current != previousID {
                    guard current == nil || current == stagedID else { throw CocoaError(.fileWriteFileExists) }
                    // Never hand the sole recovery copy to a fallible operation.
                    let restoring = scratch.appendingPathComponent("restoring.html")
                    try manager.copyItem(at: rollback, to: restoring)
                    // A restore may rename its source and then throw. Keep the
                    // inode alive for the destination snapshot in either case.
                    restoringHandle = try FileHandle(forReadingFrom: restoring)
                    restoredID = try fileID(restoring)
                    try operations.restore(restoring, destination, current != nil)
                    guard let restoredID, try fileID(destination) == restoredID else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
            } catch {
                retainRollback = true
                throw RecoveryError(
                    destinationState: destinationState(
                        at: destination, staged: stagedID, previous: previousID, restored: restoredID
                    ),
                    rollbackURL: rollback, installationError: installationError, recoveryError: error
                )
            }
            throw installationError
        }
    }
}
