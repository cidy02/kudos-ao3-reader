import Foundation
import Synchronization
import Testing
@testable import Kudos

struct AO3HTMLDownloadCommitTests {
    private func rawFixtureData(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).html")
        return try Data(contentsOf: url)
    }

    private func makeScratchDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ao3-html-commit-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func singleChapterDownload(userstuffInnerHTML: String) -> Data {
        let html = """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">
        <head>
          <meta charset="utf-8" />
          <title>Image Work - Riley - Original Work</title>
        </head>
        <body>
        <div id="preface">
          <h2 class="toc-heading">Preface</h2>
          <p class="message">Posted at <a href="https://archiveofourown.org/works/900000099">work</a>.</p>
        </div>
        <div id="chapters" class="userstuff">
          <h2 class="toc-heading">Image Work</h2>
          <div class="userstuff">
            \(userstuffInnerHTML)
          </div>
        </div>
        <div id="afterword">
          <h2 class="toc-heading">Afterword</h2>
          <p class="message">Comment.</p>
        </div>
        </body>
        </html>
        """
        return Data(html.utf8)
    }

    @Test func skeletonFailsDecideAndDoesNotWriteOrReplacePreviousFile() throws {
        let skeletonRaw = try rawFixtureData("ao3_download_no_chapters")
        let sanitizedSkeleton = try AO3HTMLDownloadSanitizer.sanitize(skeletonRaw)
        let decision = try AO3HTMLDownloadCommit.decide(sanitizedData: sanitizedSkeleton)
        #expect(decision == .reject(.noReadableChapters))

        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Fresh destination: nothing written.
        let freshDestination = dir.appendingPathComponent("fresh.html")
        let freshOutcome = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: skeletonRaw,
            destinationURL: freshDestination,
            updatedAt: 1_724_025_600,
            previousUpdatedAt: 0
        )
        #expect(freshOutcome == .rejected(.noReadableChapters, preservedUpdatedAt: 0))
        #expect(!FileManager.default.fileExists(atPath: freshDestination.path))

        // 2. Existing previous file: bytes and timestamp stay untouched.
        let existingDestination = dir.appendingPathComponent("existing.html")
        let initialOutcome = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: try rawFixtureData("ao3_download_one_chapter"),
            destinationURL: existingDestination,
            updatedAt: 1_712_016_000,
            previousUpdatedAt: 0
        )
        guard case let .committed(initialCommit) = initialOutcome else {
            Issue.record("Expected initial one-chapter download to commit")
            return
        }
        let previousBytes = try Data(contentsOf: existingDestination)
        let oneChapterRaw = try rawFixtureData("ao3_download_one_chapter")
        let sanitizedOneChapter = try AO3HTMLDownloadSanitizer.sanitize(oneChapterRaw)
        #expect(previousBytes == sanitizedOneChapter)
        #expect(previousBytes != oneChapterRaw)
        #expect(initialCommit.updatedAt == 1_712_016_000)

        let replaceAttempt = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: skeletonRaw,
            destinationURL: existingDestination,
            updatedAt: 1_730_000_000,
            previousUpdatedAt: initialCommit.updatedAt
        )
        #expect(replaceAttempt == .rejected(.noReadableChapters, preservedUpdatedAt: 1_712_016_000))
        #expect(try Data(contentsOf: existingDestination) == previousBytes)
    }

    @Test func imageOnlyChapterWithEmptyAltFailsDecideAndPreservesPreviousFile() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appendingPathComponent("work.html")
        _ = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: try rawFixtureData("ao3_download_one_chapter"),
            destinationURL: destination,
            updatedAt: 1_712_016_000,
            previousUpdatedAt: 0
        )
        let previousBytes = try Data(contentsOf: destination)

        for emptyAltMarkup in [
            "<p><img src=\"https://cdn.example.org/plate.png\" alt=\"\" /></p>",
            "<p><img src=\"https://cdn.example.org/plate.png\" alt=\"   \n\t \" /></p>",
            "<p><img src=\"https://cdn.example.org/plate.png\" /></p>"
        ] {
            let raw = singleChapterDownload(userstuffInnerHTML: emptyAltMarkup)
            let sanitized = try AO3HTMLDownloadSanitizer.sanitize(raw)
            #expect(try AO3HTMLDownloadCommit.decide(sanitizedData: sanitized) == .reject(.noReadableChapters))

            let outcome = try AO3HTMLDownloadCommit.commit(
                rawHTMLData: raw,
                destinationURL: destination,
                updatedAt: 1_730_000_000,
                previousUpdatedAt: 1_712_016_000
            )
            #expect(outcome == .rejected(.noReadableChapters, preservedUpdatedAt: 1_712_016_000))
            #expect(try Data(contentsOf: destination) == previousBytes)
        }
    }

    @Test func imageOnlyChapterWithMeaningfulAltPassesDecideAndCommitsDurably() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appendingPathComponent("image-work.html")
        let tempRaw = dir.appendingPathComponent("download-temp.html")
        let raw = singleChapterDownload(
            userstuffInnerHTML: "<p><img src=\"https://cdn.example.org/sketch.png\" alt=\"Charcoal sketch of the pier\" /></p>"
        )
        try raw.write(to: tempRaw)

        let sanitized = try AO3HTMLDownloadSanitizer.sanitize(raw)
        let decision = try AO3HTMLDownloadCommit.decide(sanitizedData: sanitized)
        guard case let .commit(accepted) = decision else {
            Issue.record("Expected meaningful-alt image chapter to pass decide")
            return
        }
        try #require(accepted.chapterIndex.count == 1)
        #expect(accepted.chapterIndex[0].title == "Image Work")

        let outcome = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: raw,
            destinationURL: destination,
            updatedAt: 1_724_025_600,
            previousUpdatedAt: 1_712_016_000,
            rawSourceToDiscard: tempRaw
        )
        guard case let .committed(committed) = outcome else {
            Issue.record("Expected commit outcome to be .committed")
            return
        }

        #expect(committed.updatedAt == 1_724_025_600)
        #expect(committed.chapterIndex == accepted.chapterIndex)
        #expect(!committed.digest.isEmpty)
        #expect(committed.digest == Storage.fileDigest(at: destination))
        let installed = try Data(contentsOf: destination)
        #expect(installed == sanitized)
        #expect(installed != raw)
        #expect(!FileManager.default.fileExists(atPath: tempRaw.path))

        let resourceValues = try destination.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(resourceValues.isExcludedFromBackup == false)
    }

    /// Read from the disk each time: a URL keeps the values it was asked for before.
    private func isExcludedFromBackup(_ url: URL) throws -> Bool? {
        var fresh = URL(fileURLWithPath: url.path)
        fresh.removeAllCachedResourceValues()
        return try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
    }

    /// The two copies of a work move together, whatever the EPUB's settings are: on a first
    /// save, over an earlier copy, and when a replacement fails and the earlier copy comes back.
    @Test func theCopyTakesOnTheEPUBsBackupChoice() throws {
        typealias Attributes = AO3HTMLDownloadCommit.FileAttributes
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let destination = dir.appendingPathComponent("work.html")
        func save(beside epub: URL?, operations: AO3HTMLDownloadCommit.FileOperations = .live) throws {
            _ = try AO3HTMLDownloadCommit.commit(
                rawHTMLData: try rawFixtureData("ao3_download_one_chapter"), destinationURL: destination,
                updatedAt: 1_712_016_000, attributeSibling: epub, operations: operations
            )
        }
        for isExcluded in [true, false, true] {
            var epub = dir.appendingPathComponent("work-\(isExcluded).epub")
            try Data("epub".utf8).write(to: epub)
            var values = URLResourceValues()
            values.isExcludedFromBackup = isExcluded
            try epub.setResourceValues(values)
            try save(beside: epub)
            #expect(try #require(Attributes.read(destination)) == #require(Attributes.read(epub)))
            #expect(Attributes.read(destination)?.isExcludedFromBackup == isExcluded)
            // Both sides above read through the app's own code; the disk says it too.
            #expect(try isExcludedFromBackup(destination) == isExcluded)
        }
        var failing = AO3HTMLDownloadCommit.FileOperations.live
        failing.verify = { _, _ in throw CocoaError(.fileWriteUnknown) }
        #expect(throws: CocoaError.self) {
            try save(beside: dir.appendingPathComponent("work-true.epub"), operations: failing)
        }
        #expect(Attributes.read(destination)?.isExcludedFromBackup == true)
        // An EPUB that isn't there: what a new file in the folder gets.
        try save(beside: dir.appendingPathComponent("freed.epub"))
        #expect(Attributes.read(destination)?.isExcludedFromBackup == false)
    }

    @Test func unsupportedWrapperDoesNotBecomeAChapterOrReplacePreviousFile() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appendingPathComponent("work.html")
        let initial = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: try rawFixtureData("ao3_download_one_chapter"),
            destinationURL: destination,
            updatedAt: 1_712_016_000,
            previousUpdatedAt: 0
        )
        guard case .committed = initial else {
            Issue.record("Expected the one-chapter fixture to commit")
            return
        }
        let previousBytes = try Data(contentsOf: destination)

        let wrapped = """
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Wrapped - Author - Fandom</title></head>
        <body>
        <div id="preface"><h2 class="toc-heading">Preface</h2><p class="message">Preface.</p></div>
        <div id="chapters" class="userstuff">
          <article>
            <div class="meta group"><h2 class="heading">Chapter 1</h2></div>
            <div class="userstuff"><p>Promoted prose must not replace the previous copy.</p></div>
          </article>
        </div>
        <div id="afterword"><h2 class="toc-heading">Afterword</h2><p class="message">After.</p></div>
        </body>
        </html>
        """
        for container in ["article", "table"] {
            let raw = Data(wrapped.replacingOccurrences(of: "article", with: container).utf8)
            #expect(throws: AO3HTMLDownloadSanitizer.SanitizeError.invalidDocumentShape) {
                _ = try AO3HTMLDownloadCommit.commit(
                    rawHTMLData: raw,
                    destinationURL: destination,
                    updatedAt: 1_730_000_000,
                    previousUpdatedAt: 1_712_016_000
                )
            }
            #expect(try Data(contentsOf: destination) == previousBytes)
        }
    }

    @Test func replacingDestinationNamedPreviousHTMLInstallsTheNewBytes() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appendingPathComponent("previous.html")
        let initial = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: try rawFixtureData("ao3_download_one_chapter"),
            destinationURL: destination,
            updatedAt: 1_712_016_000,
            previousUpdatedAt: 0
        )
        guard case .committed = initial else {
            Issue.record("Expected the first commit to create previous.html")
            return
        }
        let previousBytes = try Data(contentsOf: destination)

        let replacement = singleChapterDownload(
            userstuffInnerHTML: "<p>Replacement prose for the file named previous.html.</p>"
        )
        let outcome = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: replacement,
            destinationURL: destination,
            updatedAt: 1_730_000_000,
            previousUpdatedAt: 1_712_016_000
        )
        guard case .committed = outcome else {
            Issue.record("Expected replacing previous.html to commit")
            return
        }
        let installed = try Data(contentsOf: destination)
        let expected = try AO3HTMLDownloadSanitizer.sanitize(replacement)
        #expect(installed == expected)
        #expect(installed != previousBytes)
        // contentsOfDirectory includes hidden files, including recovery copies.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["previous.html"])
    }

    nonisolated private enum Injected: Error, Equatable { case install, verification, recovery, timeout }

    @Test func failedFirstInstallLeavesCompetingFileAndRawSource() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let destination = dir.appendingPathComponent("winner.html")
        let rawURL = dir.appendingPathComponent("raw.html")
        let raw = singleChapterDownload(userstuffInnerHTML: "<p>Candidate</p>")
        try raw.write(to: rawURL)
        let winner = Data("winner".utf8)
        var operations = AO3HTMLDownloadCommit.FileOperations.live
        let install = operations.install
        operations.install = { staged, target, replacing in
            #expect(!replacing)
            try winner.write(to: target, options: .withoutOverwriting)
            try install(staged, target, replacing)
        }
        #expect(throws: (any Error).self) {
            _ = try AO3HTMLDownloadCommit.commit(
                rawHTMLData: raw, destinationURL: destination, updatedAt: 2,
                rawSourceToDiscard: rawURL, operations: operations
            )
        }
        #expect(try Data(contentsOf: destination) == winner)
        #expect(try Data(contentsOf: rawURL) == raw)
    }

    @Test func failedFirstInstallPreservesTheOriginalErrorWhenIdentityLookupFails() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let destination = dir.appendingPathComponent("work.html")
        var operations = AO3HTMLDownloadCommit.FileOperations.live
        operations.install = { _, target, _ in
            // A directory makes fileID throw instead of returning a regular inode.
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            throw Injected.install
        }
        #expect(throws: Injected.install) {
            _ = try AO3HTMLDownloadCommit.commit(
                rawHTMLData: singleChapterDownload(userstuffInnerHTML: "<p>Candidate</p>"),
                destinationURL: destination, updatedAt: 2, operations: operations
            )
        }
        #expect(try destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
    }

    @Test func failedVerificationRemovesOnlyOurFirstInstall() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = singleChapterDownload(userstuffInnerHTML: "<p>Candidate</p>")
        let winner = Data("winner".utf8)
        for changed in [false, true] {
            let destination = dir.appendingPathComponent("\(changed).html")
            var operations = AO3HTMLDownloadCommit.FileOperations.live
            operations.verify = { target, _ in
                if changed { try winner.write(to: target, options: .atomic) }
                throw Injected.verification
            }
            #expect(throws: Injected.verification) {
                _ = try AO3HTMLDownloadCommit.commit(
                    rawHTMLData: raw, destinationURL: destination, updatedAt: 2, operations: operations
                )
            }
            if changed {
                #expect(try Data(contentsOf: destination) == winner)
            } else {
                #expect(!FileManager.default.fileExists(atPath: destination.path))
            }
        }
    }

    @Test func replacementAndMetadataErrorsRestoreThePreviousBytes() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let destination = dir.appendingPathComponent("work.html")
        let rawURL = dir.appendingPathComponent("raw.html")
        let raw = singleChapterDownload(userstuffInnerHTML: "<p>Candidate</p>")
        try raw.write(to: rawURL)
        let previous = Data("previous copy".utf8)
        try previous.write(to: destination)
        enum FailurePoint: CaseIterable { case before, missing, after, metadata }
        for point in FailurePoint.allCases {
            var operations = AO3HTMLDownloadCommit.FileOperations.live
            let install = operations.install
            operations.install = { staged, target, replacing in
                #expect(replacing)
                if point == .before { throw Injected.install }
                if point == .missing {
                    try FileManager.default.removeItem(at: target)
                    throw Injected.install
                }
                try install(staged, target, replacing)
                if point == .after { throw Injected.install }
            }
            operations.verify = { _, _ in throw Injected.verification }
            let expected: Injected = point == .metadata ? .verification : .install
            #expect(throws: expected) {
                _ = try AO3HTMLDownloadCommit.commit(
                    rawHTMLData: raw, destinationURL: destination, updatedAt: 2,
                    rawSourceToDiscard: rawURL, operations: operations
                )
            }
            #expect(try Data(contentsOf: destination) == previous)
            #expect(try Data(contentsOf: rawURL) == raw)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["raw.html", "work.html"])
        }
    }

    @Test func failedReplacementNeverRestoresOverAnotherWritersFile() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let destination = dir.appendingPathComponent("work.html")
        let previous = Data("previous copy".utf8)
        let foreign = Data("another writer".utf8)
        try previous.write(to: destination)
        var operations = AO3HTMLDownloadCommit.FileOperations.live
        operations.verify = { target, _ in
            try foreign.write(to: target, options: .atomic)
            throw Injected.verification
        }
        do {
            _ = try AO3HTMLDownloadCommit.commit(
                rawHTMLData: singleChapterDownload(userstuffInnerHTML: "<p>Candidate</p>"),
                destinationURL: destination, updatedAt: 2, operations: operations
            )
            Issue.record("Expected a recovery conflict")
        } catch let failure as AO3HTMLDownloadCommit.RecoveryError {
            defer { try? FileManager.default.removeItem(at: failure.rollbackURL) }
            #expect(failure.installationError as? Injected == .verification)
            #expect(failure.destinationState == .anotherWriter)
            #expect((failure.recoveryError as? CocoaError)?.code == .fileWriteFileExists)
            #expect(try Data(contentsOf: failure.rollbackURL) == previous)
        }
        #expect(try Data(contentsOf: destination) == foreign)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["work.html"])
    }

    @Test func failedRestoreReportsAnIndependentSurvivingCopy() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let destination = dir.appendingPathComponent("work.html")
        let previous = Data("previous copy".utf8)
        try previous.write(to: destination)
        var operations = AO3HTMLDownloadCommit.FileOperations.live
        operations.verify = { _, _ in throw Injected.verification }
        operations.restore = { source, _, _ in
            // Even a restore that consumes its input must leave another copy.
            try FileManager.default.removeItem(at: source)
            throw Injected.recovery
        }
        do {
            _ = try AO3HTMLDownloadCommit.commit(
                rawHTMLData: singleChapterDownload(userstuffInnerHTML: "<p>New</p>"),
                destinationURL: destination, updatedAt: 2, operations: operations
            )
            Issue.record("Expected a recovery error")
        } catch let failure as AO3HTMLDownloadCommit.RecoveryError {
            defer { try? FileManager.default.removeItem(at: failure.rollbackURL) }
            #expect(failure.installationError as? Injected == .verification)
            #expect(failure.destinationState == .newFile)
            #expect(failure.recoveryError as? Injected == .recovery)
            #expect(failure.localizedDescription.contains(failure.rollbackURL.path))
            #expect(try Data(contentsOf: failure.rollbackURL) == previous)
        }
    }

    @Test func failedRestoreReportsTheDestinationAfterTheLastFileOperation() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let previous = Data("previous copy".utf8)
        typealias State = AO3HTMLDownloadCommit.RecoveryError.DestinationState
        for state in [State.missing, .previousFile, .unknown] {
            let destination = dir.appendingPathComponent(UUID().uuidString)
            try previous.write(to: destination)
            var operations = AO3HTMLDownloadCommit.FileOperations.live
            let restore = operations.restore
            operations.verify = { _, _ in throw Injected.verification }
            operations.restore = { source, target, replacing in
                if state == .previousFile {
                    try restore(source, target, replacing)
                } else {
                    try FileManager.default.removeItem(at: target)
                    if state == .unknown {
                        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                    }
                }
                throw Injected.recovery
            }
            do {
                _ = try AO3HTMLDownloadCommit.commit(
                    rawHTMLData: singleChapterDownload(userstuffInnerHTML: "<p>New</p>"),
                    destinationURL: destination, updatedAt: 2, operations: operations
                )
                Issue.record("Expected a recovery error")
            } catch let failure as AO3HTMLDownloadCommit.RecoveryError {
                defer { try? FileManager.default.removeItem(at: failure.rollbackURL) }
                #expect(failure.destinationState == state)
                #expect(failure.recoveryError as? Injected == .recovery)
                #expect(try Data(contentsOf: failure.rollbackURL) == previous)
                if state == .previousFile { #expect(try Data(contentsOf: destination) == previous) }
            }
        }
    }

    @Test func writersToTheSameDestinationSerializeThroughVerification() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let destination = dir.appendingPathComponent("work.html")
        let first = singleChapterDownload(userstuffInnerHTML: "<p>First</p>")
        let second = singleChapterDownload(userstuffInnerHTML: "<p>Second</p>")
        let verifying = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let secondStarted = DispatchSemaphore(value: 0)
        let installing = DispatchSemaphore(value: 0)
        let writers = DispatchGroup()
        let results = Mutex<[Result<AO3HTMLDownloadCommit.CommitOutcome, Error>]>([])
        defer { _ = writers.wait(timeout: .now() + 10) }
        DispatchQueue.global().async(group: writers) {
            var operations = AO3HTMLDownloadCommit.FileOperations.live
            operations.verify = { _, _ in
                verifying.signal()
                guard resume.wait(timeout: .now() + 10) == .success else { throw Injected.timeout }
            }
            let result = Result {
                try AO3HTMLDownloadCommit.commit(
                    rawHTMLData: first, destinationURL: destination, updatedAt: 1, operations: operations
                )
            }
            results.withLock { $0.append(result) }
        }
        do {
            defer { resume.signal() }
            try #require(verifying.wait(timeout: .now() + 5) == .success)
            DispatchQueue.global().async(group: writers) {
                var operations = AO3HTMLDownloadCommit.FileOperations.live
                let install = operations.install
                operations.install = { source, target, replacing in
                    installing.signal()
                    try install(source, target, replacing)
                }
                secondStarted.signal()
                let result = Result {
                    try AO3HTMLDownloadCommit.commit(
                        rawHTMLData: second, destinationURL: destination, updatedAt: 2, operations: operations
                    )
                }
                results.withLock { $0.append(result) }
            }
            try #require(secondStarted.wait(timeout: .now() + 5) == .success)
            #expect(installing.wait(timeout: .now() + 0.5) == .timedOut)
        }
        try #require(writers.wait(timeout: .now() + 10) == .success)
        let completed = results.withLock { $0 }
        try #require(completed.count == 2)
        for result in completed {
            guard case .committed = try result.get() else {
                Issue.record("Writer rejected a readable chapter")
                return
            }
        }
        #expect(installing.wait(timeout: .now()) == .success)
        let expected = try AO3HTMLDownloadSanitizer.sanitize(second)
        #expect(try Data(contentsOf: destination) == expected)
    }

    @Test func sourceAliasThroughAParentSymlinkCannotRemoveTheInstalledFile() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("real", isDirectory: true)
        let alias = dir.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        let destination = real.appendingPathComponent("work.html")
        let raw = singleChapterDownload(userstuffInnerHTML: "<p>Kept</p>")
        _ = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: raw, destinationURL: destination, updatedAt: 1,
            rawSourceToDiscard: alias.appendingPathComponent("work.html")
        )
        let expected = try AO3HTMLDownloadSanitizer.sanitize(raw)
        #expect(try Data(contentsOf: destination) == expected)
    }
}
