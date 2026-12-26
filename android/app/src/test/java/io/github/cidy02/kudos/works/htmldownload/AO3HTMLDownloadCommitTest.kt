package io.github.cidy02.kudos.works.htmldownload

import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadCommit.Decision
import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadCommit.Prepared
import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadCommit.RejectionReason
import io.github.cidy02.kudos.works.htmldownload.AO3HTMLDownloadSanitizer.SanitizeError
import io.github.cidy02.kudos.works.htmldownload.HTMLDownloadFixtures.expectThrows
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * iOS `KudosTests/AO3HTMLDownloadCommitTests.swift` (T-676), the decision half. iOS's tests from
 * `replacingDestinationNamedPreviousHTMLInstallsTheNewBytes` on test the durable file install, which Android ports with
 * the store work (iOS T-677); see docs/android/parity-reviews/HTML-1.md. Where an iOS test commits and then reads the
 * installed file, this one checks the bytes [AO3HTMLDownloadCommit.prepare] hands to that install.
 */
class AO3HTMLDownloadCommitTest {
    private fun rawFixtureData(name: String) = HTMLDownloadFixtures.bytes(name)

    private fun singleChapterDownload(userstuffInnerHTML: String): ByteArray = """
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
    $userstuffInnerHTML
  </div>
</div>
<div id="afterword">
  <h2 class="toc-heading">Afterword</h2>
  <p class="message">Comment.</p>
</div>
</body>
</html>
""".removePrefix("\n").removeSuffix("\n").encodeToByteArray()

    private fun ready(prepared: Prepared): Prepared.Ready =
        prepared as? Prepared.Ready ?: throw AssertionError("expected Ready, got $prepared")

    @Test
    fun skeletonFailsDecideAndDoesNotWriteOrReplacePreviousFile() {
        val skeletonRaw = rawFixtureData("ao3_download_no_chapters")
        val sanitizedSkeleton = AO3HTMLDownloadSanitizer.sanitize(skeletonRaw)
        assertEquals(Decision.Reject(RejectionReason.NO_READABLE_CHAPTERS), AO3HTMLDownloadCommit.decide(sanitizedSkeleton))

        // 1. Fresh destination: nothing to write.
        assertEquals(
            Prepared.Rejected(RejectionReason.NO_READABLE_CHAPTERS, preservedUpdatedAt = 0),
            AO3HTMLDownloadCommit.prepare(skeletonRaw, updatedAt = 1_724_025_600, previousUpdatedAt = 0)
        )

        // 2. An existing previous copy: its timestamp is handed back unchanged.
        val oneChapterRaw = rawFixtureData("ao3_download_one_chapter")
        val initial = ready(AO3HTMLDownloadCommit.prepare(oneChapterRaw, updatedAt = 1_712_016_000, previousUpdatedAt = 0))
        val sanitizedOneChapter = AO3HTMLDownloadSanitizer.sanitize(oneChapterRaw)
        assertTrue(initial.sanitizedBytes.contentEquals(sanitizedOneChapter))
        assertFalse(initial.sanitizedBytes.contentEquals(oneChapterRaw))
        assertEquals(1_712_016_000L, initial.file.updatedAt)

        assertEquals(
            Prepared.Rejected(RejectionReason.NO_READABLE_CHAPTERS, preservedUpdatedAt = 1_712_016_000),
            AO3HTMLDownloadCommit.prepare(skeletonRaw, updatedAt = 1_730_000_000, previousUpdatedAt = initial.file.updatedAt)
        )
    }

    @Test
    fun imageOnlyChapterWithEmptyAltFailsDecideAndPreservesPreviousFile() {
        for (emptyAltMarkup in listOf(
            "<p><img src=\"https://cdn.example.org/plate.png\" alt=\"\" /></p>",
            "<p><img src=\"https://cdn.example.org/plate.png\" alt=\"   \n\t \" /></p>",
            "<p><img src=\"https://cdn.example.org/plate.png\" /></p>"
        )) {
            val raw = singleChapterDownload(emptyAltMarkup)
            val sanitized = AO3HTMLDownloadSanitizer.sanitize(raw)
            assertEquals(Decision.Reject(RejectionReason.NO_READABLE_CHAPTERS), AO3HTMLDownloadCommit.decide(sanitized))
            assertEquals(
                Prepared.Rejected(RejectionReason.NO_READABLE_CHAPTERS, preservedUpdatedAt = 1_712_016_000),
                AO3HTMLDownloadCommit.prepare(raw, updatedAt = 1_730_000_000, previousUpdatedAt = 1_712_016_000)
            )
        }
    }

    @Test
    fun imageOnlyChapterWithMeaningfulAltPassesDecideAndCommitsDurably() {
        val raw = singleChapterDownload(
            "<p><img src=\"https://cdn.example.org/sketch.png\" alt=\"Charcoal sketch of the pier\" /></p>"
        )
        val sanitized = AO3HTMLDownloadSanitizer.sanitize(raw)
        val decision = AO3HTMLDownloadCommit.decide(sanitized) as? Decision.Commit
            ?: throw AssertionError("Expected meaningful-alt image chapter to pass decide")
        assertEquals(1, decision.document.chapterIndex.size)
        assertEquals("Image Work", decision.document.chapterIndex[0].title)
        assertEquals(AO3HTMLDownloadParser.encodeChapterIndex(decision.document.chapterIndex), decision.document.chapterIndexJSON)

        val prepared = ready(
            AO3HTMLDownloadCommit.prepare(raw, updatedAt = 1_724_025_600, previousUpdatedAt = 1_712_016_000)
        )
        assertEquals(1_724_025_600L, prepared.file.updatedAt)
        assertEquals(decision.document.chapterIndex, prepared.file.chapterIndex)
        assertEquals(decision.document.chapterIndexJSON, prepared.file.chapterIndexJSON)
        // iOS compares the digest with `Storage.fileDigest` of the installed file: SHA-256 of these bytes.
        assertEquals(HTMLDownloadFixtures.passageDigest(sanitized.decodeToString()), prepared.file.digest)
        assertTrue(prepared.sanitizedBytes.contentEquals(sanitized))
        assertFalse(prepared.sanitizedBytes.contentEquals(raw))
    }

    @Test
    fun unsupportedWrapperDoesNotBecomeAChapterOrReplacePreviousFile() {
        val wrapped = """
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
""".removePrefix("\n").removeSuffix("\n")
        for (container in listOf("article", "table")) {
            val raw = wrapped.replace("article", container).encodeToByteArray()
            expectThrows(SanitizeError.InvalidDocumentShape, container) {
                AO3HTMLDownloadCommit.prepare(raw, updatedAt = 1_730_000_000, previousUpdatedAt = 1_712_016_000)
            }
        }
    }
}
