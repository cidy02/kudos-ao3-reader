import Foundation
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

        // DESIGN.md "Storage": no literal. With no EPUB beside it, the file gets what a
        // new file written straight into that folder gets.
        let plain = dir.appendingPathComponent("plain.bin")
        try Data("x".utf8).write(to: plain)
        #expect(AO3HTMLDownloadCommit.FileAttributes.read(destination)?.isExcludedFromBackup
            == AO3HTMLDownloadCommit.FileAttributes.read(plain)?.isExcludedFromBackup)
    }

    /// Read from the disk each time: a URL keeps the values it was asked for before.
    private func isExcludedFromBackup(_ url: URL) throws -> Bool? {
        var fresh = URL(fileURLWithPath: url.path)
        fresh.removeAllCachedResourceValues()
        return try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
    }

    /// Added in the phone-build review (unrun). The HTML copies the sibling EPUB's
    /// backup flag, whatever it is, so the two formats move together.
    @Test func installedFileCopiesTheSiblingEPUBsBackupFlag() throws {
        let dir = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sibling = dir.appendingPathComponent("work.epub")
        try Data("epub".utf8).write(to: sibling)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableSibling = sibling
        try mutableSibling.setResourceValues(values)

        let destination = dir.appendingPathComponent("work.html")
        let outcome = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: try rawFixtureData("ao3_download_one_chapter"),
            destinationURL: destination,
            updatedAt: 1_712_016_000,
            attributeSibling: sibling
        )
        guard case .committed = outcome else {
            Issue.record("Expected the one-chapter fixture to commit")
            return
        }
        #expect(AO3HTMLDownloadCommit.FileAttributes.read(destination)
            == AO3HTMLDownloadCommit.FileAttributes.read(sibling))
        // Both sides above read through the app's own code; the disk says it too.
        #expect(try isExcludedFromBackup(sibling) == true)
        #expect(try isExcludedFromBackup(destination) == true)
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
        let raw = Data(wrapped.utf8)
        let sanitized = try AO3HTMLDownloadSanitizer.sanitize(raw)
        let chapters = try AO3HTMLDownloadParser.chapters(in: sanitized)
        #expect(chapters.isEmpty)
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
