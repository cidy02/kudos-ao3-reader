package io.github.cidy02.kudos.works

import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.PatternMatcher
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.w3c.dom.Element

/**
 * SHELL-13: which files reach Kudos from another app, and how they are queued. The manifest's own
 * filters are read and matched with the platform's [IntentFilter], so this is the routing a phone
 * does, short of the package manager itself. iOS claims the same families as Alternate document
 * types (EPUB, HTML, plain text and Markdown, ZIP; the project's Info.plist build phase); Android
 * leaves out Word and RTF, which its importer does not convert yet.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ExternalImportRoutingTest {
    private val android = "http://schemas.android.com/apk/res/android"
    private val filters: List<IntentFilter> by lazy { mainActivityFilters() }

    @Before fun clearQueue() { ExternalFileImport.consume() }
    @After fun clearQueueAfter() { ExternalFileImport.consume() }

    private fun mainActivityFilters(): List<IntentFilter> {
        val manifest = listOf(File("src/main/AndroidManifest.xml"), File("app/src/main/AndroidManifest.xml"),
            File("android/app/src/main/AndroidManifest.xml")).first { it.isFile }
        val document = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
            .newDocumentBuilder().parse(manifest)
        val activities = document.getElementsByTagName("activity")
        val main = (0 until activities.length).map { activities.item(it) as Element }
            .single { it.getAttributeNS(android, "name") == ".MainActivity" }
        val nodes = main.getElementsByTagName("intent-filter")
        return (0 until nodes.length).map { index ->
            val node = nodes.item(index) as Element
            IntentFilter().apply {
                children(node, "action").forEach { addAction(it.getAttributeNS(android, "name")) }
                children(node, "category").forEach { addCategory(it.getAttributeNS(android, "name")) }
                children(node, "data").forEach { data ->
                    data.attr("mimeType")?.let { addDataType(it) }
                    data.attr("scheme")?.let { addDataScheme(it) }
                    data.attr("host")?.let { addDataAuthority(it, null) }
                    // aapt reads the XML escape "\\." as "\.", PatternMatcher's literal dot.
                    data.attr("pathPattern")?.let { addDataPath(it.replace("\\\\", "\\"), PatternMatcher.PATTERN_SIMPLE_GLOB) }
                }
            }
        }
    }

    private fun Element.attr(name: String): String? = getAttributeNS(android, name).takeIf { it.isNotEmpty() }

    private fun children(element: Element, tag: String): List<Element> {
        val list = element.getElementsByTagName(tag)
        return (0 until list.length).map { list.item(it) as Element }
    }

    private fun opens(action: String, type: String?, data: Uri?): Boolean = filters.any { filter ->
        filter.match(action, type, data?.scheme, data, setOf(Intent.CATEGORY_DEFAULT), "test") >= 0
    }

    private val document = Uri.parse("content://com.example.documents/document/1234")

    @Test fun everyFormatTheImporterReadsOpensWithKudos() {
        listOf(
            "application/epub+zip", "application/pdf", "text/html", "application/xhtml+xml",
            "text/plain", "text/markdown", "text/x-markdown", "application/zip", "application/x-zip-compressed"
        ).forEach { type ->
            assertTrue("Open with Kudos should offer $type", opens(Intent.ACTION_VIEW, type, document))
        }
    }

    @Test fun formatsTheImporterRefusesAreNotAdvertised() {
        listOf(
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "application/msword",
            "application/rtf", "text/rtf", "application/x-mobipocket-ebook", "image/png", "application/octet-stream"
        ).forEach { type ->
            assertFalse("$type is not imported end to end yet", opens(Intent.ACTION_VIEW, type, document))
        }
    }

    @Test fun aWebLinkNeverOpensKudosHere() {
        val work = Uri.parse("https://archiveofourown.org/works/12345")
        assertFalse(opens(Intent.ACTION_VIEW, null, work))
        assertFalse(opens(Intent.ACTION_VIEW, "text/html", work))
        assertFalse(opens(Intent.ACTION_VIEW, "application/epub+zip", Uri.parse("https://example.com/a.epub")))
    }

    @Test fun sharingAFileWorksButASharedLinkOrSnippetDoesNotOfferKudos() {
        assertTrue(opens(Intent.ACTION_SEND, "application/epub+zip", null))
        assertTrue(opens(Intent.ACTION_SEND, "application/pdf", null))
        assertTrue(opens(Intent.ACTION_SEND, "application/zip", null))
        assertFalse(opens(Intent.ACTION_SEND, "text/plain", null))
        assertFalse(opens(Intent.ACTION_SEND, "text/html", null))
    }

    @Test fun aBackupOpensByItsNameButAnUnknownFileDoesNot() {
        val octet = "application/octet-stream"
        val named = Uri.parse("content://com.android.externalstorage.documents/document/primary%3ADownload%2FKudos-2026-12-24.kudosbackup")
        assertTrue(opens(Intent.ACTION_VIEW, octet, named))
        val dotted = Uri.parse("content://com.example.files/root/my.library.v2.kudosbackup")
        assertTrue(opens(Intent.ACTION_VIEW, octet, dotted))
        assertFalse(opens(Intent.ACTION_VIEW, octet, Uri.parse("content://com.example.files/root/notes.bin")))
        assertFalse(opens(Intent.ACTION_VIEW, octet, document))
        // Kudos writes its backups as application/zip, which the ZIP entry already covers.
        assertTrue(opens(Intent.ACTION_VIEW, "application/zip", document))
    }

    @Test fun onlyLocalFilesAreTakenFromAnIntent() {
        val web = Intent(Intent.ACTION_VIEW, Uri.parse("https://archiveofourown.org/works/1"))
        assertTrue(ExternalFileImport.extractUris(web).isEmpty())
        val local = Intent(Intent.ACTION_VIEW).setDataAndType(document, "application/epub+zip")
        assertEquals(listOf(document), ExternalFileImport.extractUris(local))
        val shared = Intent(Intent.ACTION_SEND).setType("application/pdf").putExtra(Intent.EXTRA_STREAM, document)
        assertEquals(listOf(document), ExternalFileImport.extractUris(shared))
    }

    @Test fun aFileOfferedTwiceBeforeItIsTakenIsQueuedOnce() {
        val other = Uri.parse("content://com.example.documents/document/5678")
        ExternalFileImport.offer(listOf(document, document))
        ExternalFileImport.offer(Intent(Intent.ACTION_VIEW).setDataAndType(document, "application/epub+zip"))
        ExternalFileImport.offer(listOf(other, document))
        assertEquals(listOf(document, other), ExternalFileImport.consume())
        // Once taken, the same file may be opened again (a second, deliberate import).
        ExternalFileImport.offer(listOf(document))
        assertEquals(listOf(document), ExternalFileImport.pending.value)
    }

    @Test fun aLaunchIntentIsOfferedOnceAndNeverFromRecents() {
        val open = Intent(Intent.ACTION_VIEW).setDataAndType(document, "application/epub+zip")
        assertTrue(ExternalFileImport.offersLaunchIntent(open, restoring = false))
        assertFalse(ExternalFileImport.offersLaunchIntent(open, restoring = true))
        val fromRecents = Intent(open).addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY)
        assertFalse(ExternalFileImport.offersLaunchIntent(fromRecents, restoring = false))
        assertFalse(ExternalFileImport.offersLaunchIntent(null, restoring = false))
    }
}
