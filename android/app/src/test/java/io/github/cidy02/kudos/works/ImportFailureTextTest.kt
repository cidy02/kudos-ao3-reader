package io.github.cidy02.kudos.works

import android.content.Context
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.util.zip.ZipException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * SHELL-13 fix round 1, review P3-2: a failed file's reason is Kudos's own copy or Foundation's
 * sentence naming the file (what iOS's `error.localizedDescription` shows), never a raw system
 * exception string.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ImportFailureTextTest {
    @Test fun systemErrorsReadAsFoundationsSentencesNamingTheFile() {
        assertEquals(
            "The file “a.epub” couldn’t be opened because you don’t have permission to view it.",
            ImportFailureText.forError(SecurityException("Permission Denial: opening provider x uid 10123"), "a.epub")
        )
        assertEquals(
            "The file “a.epub” couldn’t be opened because there is no such file.",
            ImportFailureText.forError(FileNotFoundException("/data/x: open failed: ENOENT"), "a.epub")
        )
        listOf(IOException("EIO"), ZipException("zip END header not found"), IllegalStateException("boom"),
            IllegalArgumentException("Unknown URI content://x"), RuntimeException()).forEach { error ->
            assertEquals("The file “a.epub” couldn’t be opened.", ImportFailureText.forError(error, "a.epub"))
        }
        assertEquals("The file couldn’t be opened.", ImportFailureText.forError(IOException("EIO"), null))
        assertEquals("The file “b.txt” couldn’t be opened.", ImportFailureText.couldNotOpen("primary:Download/b.txt"))
    }

    @Test fun kudosOwnRefusalsReadAsTheyAre() {
        assertEquals("The selected file was empty.",
            ImportFailureText.forError(DocumentImportRefusal("The selected file was empty."), "a.epub"))
        val tooLarge = runCatching {
            PickedDocumentReader.readBytes(ByteArray(0).inputStream(), PickedDocumentReader.MAX_BYTES + 1)
        }.exceptionOrNull()!!
        assertEquals("This file is too large to import on this device (limit: 32 MB).",
            ImportFailureText.forError(tooLarge, "a.epub"))
    }

    @Test fun aFileThatCannotBeReadIsNamedInPreparation() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val missing = Uri.fromFile(File(context.cacheDir, "missing-story.epub"))
        val preparation = prepareDocumentImports(context, listOf(missing))
        val failure = preparation.failedFiles.single()
        assertEquals("missing-story.epub", failure.fileName)
        assertTrue(failure.message, failure.message.startsWith("The file “missing-story.epub” couldn’t be opened"))
        assertFalse(failure.message, failure.message.contains("ENOENT"))
    }
}
