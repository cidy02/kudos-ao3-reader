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
        rawSourceToDiscard: URL? = nil,
        attributeSibling: URL? = nil,
        computesDigest: Bool = true
    ) throws -> CommitOutcome {
        let sanitizedData = try AO3HTMLDownloadSanitizer.sanitize(rawHTMLData)
        let decision = try decide(sanitizedData: sanitizedData)

        switch decision {
        case let .reject(reason):
            return .rejected(reason, preservedUpdatedAt: previousUpdatedAt)

        case let .commit(accepted):
            try installDurableHTMLFile(sanitizedData, at: destinationURL, attributeSibling: attributeSibling)
            if let rawSourceToDiscard,
               rawSourceToDiscard.standardizedFileURL != destinationURL.standardizedFileURL {
                try? FileManager.default.removeItem(at: rawSourceToDiscard)
            }
            // Reading the whole file back costs time on a big work; the phone build's
            // install doesn't use the digest.
            let digest = computesDigest ? Storage.fileDigest(at: destinationURL) ?? "" : ""
            return .committed(CommittedFile(
                updatedAt: updatedAt,
                chapterIndex: accepted.chapterIndex,
                chapterIndexJSON: accepted.chapterIndexJSON,
                digest: digest
            ))
        }
    }

    // MARK: - Atomic Durable File Installation

    /// `DESIGN.md` "Storage": until RM-63 picks a protection class, the HTML file carries
    /// the same `isExcludedFromBackup` and file-protection values as the EPUB beside it,
    /// read off that EPUB. With no EPUB beside it, nothing is set, so the file gets what
    /// `ReadingQueueService.replaceEPUB` gives a new EPUB in the same folder: the folder's
    /// defaults. Only the scratch directory is excluded from backup.
    struct FileAttributes: Equatable, Sendable {
        let isExcludedFromBackup: Bool?
        let fileProtection: FileProtectionType?

        static func read(_ url: URL) -> FileAttributes? {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let values = try? url.resourceValues(forKeys: [.isExcludedFromBackupKey, .fileProtectionKey])
            return FileAttributes(
                isExcludedFromBackup: values?.isExcludedFromBackup,
                fileProtection: values?.fileProtection.map { FileProtectionType(rawValue: $0.rawValue) }
            )
        }

        func apply(to url: URL) throws {
            var values = URLResourceValues()
            if let isExcludedFromBackup { values.isExcludedFromBackup = isExcludedFromBackup }
            var mutableURL = url
            try mutableURL.setResourceValues(values)
            if let fileProtection {
                try FileManager.default.setAttributes(
                    [.protectionKey: fileProtection], ofItemAtPath: url.path
                )
            }
        }
    }

    private static func installDurableHTMLFile(_ data: Data, at destinationURL: URL, attributeSibling: URL?) throws {
        let fileManager = FileManager.default
        let parentDirectory = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

        let replacementDirectory = try fileManager.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: parentDirectory,
            create: true
        )
        defer { try? fileManager.removeItem(at: replacementDirectory) }

        var scratchValues = URLResourceValues()
        scratchValues.isExcludedFromBackup = true
        var mutableReplacementDirectory = replacementDirectory
        try? mutableReplacementDirectory.setResourceValues(scratchValues)

        let stagedURL = replacementDirectory.appendingPathComponent(destinationURL.lastPathComponent)
        try data.write(to: stagedURL, options: .withoutOverwriting)

        let siblingAttributes = attributeSibling.flatMap(FileAttributes.read)

        let hadPrevious = fileManager.fileExists(atPath: destinationURL.path)
        // Kept until the attributes are confirmed on the installed file. A metadata
        // failure after replaceItemAt must not report a failed commit while the
        // previous bytes are already gone.
        let rollbackURL = replacementDirectory.appendingPathComponent("previous.html")
        if hadPrevious {
            try fileManager.copyItem(at: destinationURL, to: rollbackURL)
        }

        if hadPrevious {
            _ = try fileManager.replaceItemAt(
                destinationURL,
                withItemAt: stagedURL,
                backupItemName: nil,
                options: .usingNewMetadataOnly
            )
        } else {
            do {
                try fileManager.moveItem(at: stagedURL, to: destinationURL)
            } catch CocoaError.fileWriteFileExists {
                // Another download of the same work landed first. Its copy goes;
                // the newer bytes win, as they would with a previous file.
                _ = try fileManager.replaceItemAt(
                    destinationURL,
                    withItemAt: stagedURL,
                    backupItemName: nil,
                    options: .usingNewMetadataOnly
                )
            }
        }

        do {
            if let siblingAttributes {
                try siblingAttributes.apply(to: destinationURL)
            } else {
                // The staged file was written inside the excluded scratch directory;
                // make sure the installed file did not keep a scratch value.
                var values = URLResourceValues()
                values.isExcludedFromBackup = false
                var mutableDestination = destinationURL
                if (try? mutableDestination.resourceValues(forKeys: [.isExcludedFromBackupKey]))?
                    .isExcludedFromBackup == true {
                    try mutableDestination.setResourceValues(values)
                }
            }
        } catch {
            try restorePreviousHTMLFile(
                hadPrevious: hadPrevious,
                rollbackURL: rollbackURL,
                destinationURL: destinationURL
            )
            throw error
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
