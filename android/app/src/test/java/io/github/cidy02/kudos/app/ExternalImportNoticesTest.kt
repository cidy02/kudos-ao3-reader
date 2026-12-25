package io.github.cidy02.kudos.app

import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.files.ImportedFileFormat
import io.github.cidy02.kudos.works.LocalImportOutcome
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * SHELL-13: the import result's copy, from iOS `ExternalFileImport.successNotice(for:)`
 * (Services/ExternalFileImport.swift) and `EPUBImportNoticeSummary` (Settings/SettingsImportPage.swift),
 * and which works the sheet covers (iOS `ConcealedWorkSweepTests.feedbackInHideMode` and
 * `unratedFeedbackStaysCovered` for `.importResult`).
 */
class ExternalImportNoticesTest {
    @Test fun aFreshImportIsAddedAndAConversionSaysFromWhat() {
        val plain = ExternalImportNotices.success("w1", LocalImportOutcome.Imported, null)
        assertEquals(ExternalImportNotice("Added to Your Library", "Your file was imported.", "w1"), plain)
        val html = ExternalImportNotices.success("w1", LocalImportOutcome.Imported, ImportedFileFormat.HTML)
        assertEquals("Converted from HTML. Kudos kept the original file.", html.message)
        val text = ExternalImportNotices.success("w1", LocalImportOutcome.Imported, ImportedFileFormat.TEXT)
        assertEquals("Converted from plain text. Kudos kept the original file.", text.message)
    }

    @Test fun aRestoredWorkSaysSoAndKeepsTheConversionSentence() {
        val restored = ExternalImportNotices.success("w2", LocalImportOutcome.Restored, null)
        assertEquals("Restored to Your Library", restored.title)
        assertEquals("This work was already in your library. Its file was restored.", restored.message)
        val converted = ExternalImportNotices.success("w2", LocalImportOutcome.Restored, ImportedFileFormat.ZIP)
        assertEquals(
            "This work was already in your library. Its file was restored. " +
                "Converted from ZIP archive. Kudos kept the original file.",
            converted.message
        )
    }

    @Test fun aDuplicateKeepsOneCopyAndSaysWhenItsOriginalWasUpdated() {
        val epub = ExternalImportNotices.success("w3", LocalImportOutcome.Duplicate, null)
        assertEquals("Already in Your Library", epub.title)
        assertEquals("This work is already in your library. Kudos kept one copy.", epub.message)
        assertEquals("w3", epub.workId)
        val pdf = ExternalImportNotices.success("w3", LocalImportOutcome.Duplicate, ImportedFileFormat.PDF)
        assertEquals(
            "This work is already in your library. Kudos kept one copy and updated its original file.",
            pdf.message
        )
    }

    @Test fun oneFileThatFailedNamesTheReasonAndNoWork() {
        val notice = ExternalImportNotices.forPass(listOf(ExternalImportFileResult.Failed("notes.docx", "Not yet.")))
        assertEquals(ExternalImportNotice("Couldn't Import This File", "notes.docx: Not yet.", null), notice)
        assertNull(ExternalImportNotices.forPass(emptyList()))
    }

    // Fix round 1, review P3-2: one failed file is named, and a system error's raw text never shows.
    @Test fun oneFailedFileIsNamedOnceAndNeverShowsRawSystemText() {
        val denied = io.github.cidy02.kudos.works.ImportFailureText.forError(
            SecurityException("Permission Denial: opening provider com.example.Docs from ProcessRecord uid 10123"),
            "Lanterns.epub"
        )
        val notice = ExternalImportNotices.forPass(listOf(ExternalImportFileResult.Failed("Lanterns.epub", denied)))!!
        assertEquals("Couldn't Import This File", notice.title)
        assertEquals(
            "The file “Lanterns.epub” couldn’t be opened because you don’t have permission to view it.",
            notice.message
        )
        // A file the provider gave no name keeps the reason alone, not "file: …".
        val unnamed = ExternalImportNotices.forPass(listOf(ExternalImportFileResult.Failed("file", "Not yet.")))!!
        assertEquals("Not yet.", unnamed.message)
    }

    @Test fun severalFilesReadAsTheSettingsSummaryWithNoWorkToOpen() {
        val notice = ExternalImportNotices.forPass(listOf(
            ExternalImportFileResult.Imported("a", LocalImportOutcome.Imported, ImportedFileFormat.HTML),
            ExternalImportFileResult.Imported("b", LocalImportOutcome.Imported, ImportedFileFormat.TEXT),
            ExternalImportFileResult.Imported("c", LocalImportOutcome.Imported, null),
            ExternalImportFileResult.Imported("d", LocalImportOutcome.Duplicate, null)
        ))!!
        assertEquals("Import Complete", notice.title)
        assertNull(notice.workId)
        assertEquals(
            "Imported 3. Converted 1 from HTML, 1 from plain text into readable downloads. " +
                "The original files were kept. Skipped 1 duplicate.",
            notice.message
        )
    }

    @Test fun theSummaryListsThreeFailuresAndCountsTheRest() {
        val summary = ExternalImportNotices.Summary(Locale.US)
        summary.record(LocalImportOutcome.Restored)
        summary.record(LocalImportOutcome.Duplicate, ImportedFileFormat.PDF)
        (1..5).forEach { summary.recordFailure("f$it.docx", "No.") }
        assertEquals("Import Finished", summary.title)
        assertEquals(
            "Restored 1 existing Library file. Updated 1 original file.\n\n" +
                "f1.docx: No.\nf2.docx: No.\nf3.docx: No.\n…and 2 more.",
            summary.message
        )
        val nothing = ExternalImportNotices.Summary(Locale.US).apply { recordFailure("x", "Bad.") }
        assertEquals("Nothing was imported.\n\nx: Bad.", nothing.message)
        assertEquals("No files were selected.", ExternalImportNotices.Summary(Locale.US).message)
    }

    private val hideOn = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Hide)
    private val blurOn = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Obscure)
    private val off = PrivacySettings(hideMatureContent = false)

    @Test fun anAdultWorkIsCoveredInBothModesUntilRevealed() {
        val work = SavedWork(id = "m", title = "Covered", author = "Someone", rating = "Explicit")
        assertTrue(ExternalImportNotices.conceals(work, hideOn, PrivacyRevealState()))
        assertTrue(ExternalImportNotices.conceals(work, blurOn, PrivacyRevealState()))
        assertFalse(ExternalImportNotices.conceals(work, hideOn, PrivacyRevealState(revealedIds = setOf("m"))))
        assertFalse(ExternalImportNotices.conceals(work, off, PrivacyRevealState()))
    }

    @Test fun anUnratedAO3CopyStaysCoveredButAnUnratedLocalFileDoesNot() {
        val ao3 = SavedWork(id = "u", title = "Unrated", author = "Someone", rating = "", sourceUrl = "https://archiveofourown.org/works/4242")
        assertTrue(ExternalImportNotices.conceals(ao3, hideOn, PrivacyRevealState()))
        assertTrue(ExternalImportNotices.conceals(ao3, blurOn, PrivacyRevealState()))
        assertFalse(ExternalImportNotices.conceals(ao3, hideOn, PrivacyRevealState(revealAll = true)))
        assertFalse(ExternalImportNotices.conceals(ao3, off, PrivacyRevealState()))
        // iOS `readNowOpensAnUnratedLocalFileFromContentViewsImportSheet`: no AO3 source, no cover.
        val local = SavedWork(id = "l", title = "Local", author = "Someone", rating = "")
        assertFalse(ExternalImportNotices.conceals(local, hideOn, PrivacyRevealState()))
        val general = SavedWork(id = "g", title = "General", author = "Someone", rating = "General Audiences")
        assertFalse(ExternalImportNotices.conceals(general, hideOn, PrivacyRevealState()))
    }

    @Test fun aNoticeSurvivesBeingSavedAndRestored() {
        val notice = ExternalImportNotice("Added to Your Library", "Your file was imported.", "w9")
        val saver = ExternalImportNotice.Saver
        val scope = androidx.compose.runtime.saveable.SaverScope { true }
        val saved = with(saver) { scope.save(notice) }!!
        assertEquals(notice, saver.restore(saved))
        val failure = ExternalImportNotice("Couldn't Import This File", "No.", null)
        assertEquals(failure, saver.restore(with(saver) { scope.save(failure) }!!))
    }
}
