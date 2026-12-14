import CryptoKit
import Foundation

/// Post-sanitiser commit decision and atomic durable file installation for AO3 HTML
/// downloads (`docs/html-library/DESIGN.md`, "Content guard" & "Storage").
///
/// Requires at least one readable chapter (non-whitespace prose in `div.userstuff`,
/// or a preserved meaningful image `alt` in `span.kudos-missing-image`). When zero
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
    static func commit(
        rawHTMLData: Data,
        destinationURL: URL,
        updatedAt: Int64,
        previousUpdatedAt: Int64 = 0,
        rawSourceToDiscard: URL? = nil
    ) throws -> CommitOutcome {
        let sanitizedData = try AO3HTMLDownloadSanitizer.sanitize(rawHTMLData)
        let decision = try decide(sanitizedData: sanitizedData)

        switch decision {
        case let .reject(reason):
            return .rejected(reason, preservedUpdatedAt: previousUpdatedAt)

        case let .commit(accepted):
            try installDurableHTMLFile(sanitizedData, at: destinationURL)
            if let rawSourceToDiscard,
               rawSourceToDiscard.standardizedFileURL != destinationURL.standardizedFileURL {
                try? FileManager.default.removeItem(at: rawSourceToDiscard)
            }
            return .committed(CommittedFile(
                updatedAt: updatedAt,
                chapterIndex: accepted.chapterIndex,
                chapterIndexJSON: accepted.chapterIndexJSON,
                digest: sha256Hex(sanitizedData)
            ))
        }
    }

    // MARK: - Atomic Durable File Installation

    private static func installDurableHTMLFile(_ data: Data, at destinationURL: URL) throws {
        let fileManager = FileManager.default
        let parentDirectory = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

        let replacementDirectory = try fileManager.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: parentDirectory,
            create: true
        )
        var preserveReplacementDirectory = false
        defer {
            if !preserveReplacementDirectory {
                try? fileManager.removeItem(at: replacementDirectory)
            }
        }

        var scratchValues = URLResourceValues()
        scratchValues.isExcludedFromBackup = true
        var mutableReplacementDirectory = replacementDirectory
        try? mutableReplacementDirectory.setResourceValues(scratchValues)

        // Scratch names stay distinct from each other. Reusing the destination's
        // filename made both paths `previous.html` when that was the file on disk.
        let stagedURL = replacementDirectory.appendingPathComponent("staged.html")
        try data.write(to: stagedURL, options: .withoutOverwriting)

        var durableValues = URLResourceValues()
        durableValues.isExcludedFromBackup = false
        var mutableStagedURL = stagedURL
        try mutableStagedURL.setResourceValues(durableValues)

        let hadPrevious = fileManager.fileExists(atPath: destinationURL.path)
        // Kept until the backup-inclusion flag is confirmed on the installed file.
        // A metadata failure after replaceItemAt must not report a failed commit
        // while the previous bytes are already gone.
        let rollbackURL = replacementDirectory.appendingPathComponent("previous.html")
        if hadPrevious {
            try fileManager.copyItem(at: destinationURL, to: rollbackURL)
        }

        do {
            if hadPrevious {
                _ = try fileManager.replaceItemAt(
                    destinationURL,
                    withItemAt: stagedURL,
                    backupItemName: nil,
                    options: .usingNewMetadataOnly
                )
            } else {
                try fileManager.moveItem(at: stagedURL, to: destinationURL)
            }
            try confirmIncludedInBackup(destinationURL, values: durableValues)
        } catch {
            do {
                try restorePreviousHTMLFile(
                    hadPrevious: hadPrevious,
                    rollbackURL: rollbackURL,
                    destinationURL: destinationURL
                )
            } catch {
                // The rollback copy still lives in this directory.
                preserveReplacementDirectory = true
                throw error
            }
            throw error
        }
    }

    /// Same hex SHA-256 `Storage.fileDigest` writes, from the bytes just installed.
    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func confirmIncludedInBackup(_ destinationURL: URL, values: URLResourceValues) throws {
        var mutableDestination = destinationURL
        let current = try mutableDestination.resourceValues(forKeys: [.isExcludedFromBackupKey])
        if current.isExcludedFromBackup != false {
            try mutableDestination.setResourceValues(values)
        }
    }

    private static func restorePreviousHTMLFile(
        hadPrevious: Bool,
        rollbackURL: URL,
        destinationURL: URL
    ) throws {
        let fileManager = FileManager.default
        if hadPrevious {
            if fileManager.fileExists(atPath: destinationURL.path) {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: rollbackURL)
            } else {
                try fileManager.moveItem(at: rollbackURL, to: destinationURL)
            }
        } else if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
    }
}
