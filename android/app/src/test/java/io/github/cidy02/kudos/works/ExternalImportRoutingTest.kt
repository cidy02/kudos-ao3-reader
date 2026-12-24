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

    @Before fun clearQueue() { ExternalFileImport.resetForTest() }
    @After fun clearQueueAfter() { ExternalFileImport.resetForTest() }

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

    private val context: android.content.Context
        get() = androidx.test.core.app.ApplicationProvider.getApplicationContext()

    @Test fun onlyLocalFilesAreTakenFromAnIntent() {
        val web = Intent(Intent.ACTION_VIEW, Uri.parse("https://archiveofourown.org/works/1"))
        assertTrue(ExternalFileImport.extractUris(context, web).isEmpty())
        val local = Intent(Intent.ACTION_VIEW).setDataAndType(document, "application/epub+zip")
        assertEquals(listOf(document), ExternalFileImport.extractUris(context, local))
        val shared = Intent(Intent.ACTION_SEND).setType("application/pdf").putExtra(Intent.EXTRA_STREAM, document)
        assertEquals(listOf(document), ExternalFileImport.extractUris(context, shared))
    }

    // Fix round 1, review P2-1: another app may send MainActivity an explicit intent naming a file
    // inside Kudos's own folder, or one of Kudos's own providers; neither is ever read.
    @Test fun aFilePathIsNeverTakenFromAnIntent() {
        val own = Uri.parse("file:///data/data/${context.packageName}/shared_prefs/reading-log.xml")
        val shared = Uri.parse("file:///storage/emulated/0/Download/story.epub")
        listOf(own, shared).forEach { uri ->
            val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, "text/plain")
            assertTrue("$uri", ExternalFileImport.extractUris(context, view).isEmpty())
            val send = Intent(Intent.ACTION_SEND).setType("application/epub+zip").putExtra(Intent.EXTRA_STREAM, uri)
            assertTrue("$uri", ExternalFileImport.extractUris(context, send).isEmpty())
        }
        ExternalFileImport.offer(context, Intent(Intent.ACTION_VIEW).setDataAndType(own, "text/plain"))
        assertTrue(ExternalFileImport.pending.value.isEmpty())
        // The by-name backup filter names content: only now.
        val backup = Uri.parse("file:///data/data/${context.packageName}/files/safety/undo.kudosbackup")
        assertFalse(opens(Intent.ACTION_VIEW, "application/octet-stream", backup))
    }

    @Test fun kudosNeverImportsFromItsOwnProvidersThroughAnIntent() {
        val own = context.packageName
        listOf(
            "content://$own.fileprovider/works/work-1.epub",
            "content://$own.safetycopies/document/undo-1",
            "content://0@$own.safetycopies/document/undo-1",
            "content://$own.androidx-startup/x",
            "content://$own/anything",
            "content://${own.uppercase()}.FILEPROVIDER/works/work-1.epub",
            "content:///no-authority"
        ).map(Uri::parse).forEach { uri ->
            val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/epub+zip")
            assertTrue("$uri", ExternalFileImport.extractUris(context, view).isEmpty())
            val many = Intent(Intent.ACTION_SEND_MULTIPLE).setType("application/epub+zip")
                .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(uri, document))
            assertEquals("$uri", listOf(document), ExternalFileImport.extractUris(context, many))
        }
    }

    // Fix round 2, review N1: ContentResolver resolves the decoded authority, so percent escapes in
    // the authority must not hide Kudos's own providers from the check.
    @Test fun anEncodedAuthorityCannotHideKudosOwnProviders() {
        val own = context.packageName
        val dotsEncoded = own.replace(".", "%2E")
        val firstLetterEncoded = "%" + "%02X".format(own.first().code) + own.drop(1)
        listOf(
            // %2E for every dot, upper and lower case hex.
            "content://$dotsEncoded%2Efileprovider/recovery-copy/Recovered%20text.txt",
            "content://${own.replace(".", "%2e")}%2esafetycopies/document/undo-1",
            // %40 for the cross-user prefix's @.
            "content://0%40$own.safetycopies/document/undo-1",
            "content://10%40$dotsEncoded%2Efileprovider/works/work-1.epub",
            // Mixed: some dots and a letter encoded, the rest plain.
            "content://${own.replaceFirst(".", "%2E")}.fileprovider/works/work-1.epub",
            "content://$firstLetterEncoded.fileprovider/originals/a.txt",
            "content://0%40${own.uppercase().replace(".", "%2E")}%2EFILEPROVIDER/works/work-1.epub",
            // A trailing dot, plain or encoded.
            "content://$own.fileprovider./works/work-1.epub",
            "content://$own%2E/anything",
            "content://$dotsEncoded%2Efileprovider%2E/works/work-1.epub"
        ).map(Uri::parse).forEach { uri ->
            assertTrue("$uri", ExternalFileImport.isKudosOwnProvider(context, uri))
            val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, "text/plain")
            assertTrue("$uri", ExternalFileImport.extractUris(context, view).isEmpty())
            val many = Intent(Intent.ACTION_SEND_MULTIPLE).setType("application/epub+zip")
                .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(uri, document))
            assertEquals("$uri", listOf(document), ExternalFileImport.extractUris(context, many))
        }
        ExternalFileImport.offer(context, Intent(Intent.ACTION_VIEW)
            .setDataAndType(Uri.parse("content://$dotsEncoded%2Efileprovider/recovery-copy/Recovered%20text.txt"), "text/plain"))
        assertTrue(ExternalFileImport.pending.value.isEmpty())
    }

    @Test fun anAuthorityThatDoesNotDecodeCleanlyIsRefused() {
        listOf(
            "content://com.example%2Xdocuments/document/1", // not a hex escape
            "content://com.example.documents%/document/1", // escape cut short
            "content://com.example%C3.documents/document/1", // not UTF-8
            "content://com.example%252Edocuments/document/1", // a % left after decoding
            "content://com.example%20documents/document/1", // a space
            "content://com.example.documents%2Fx/document/1" // a slash
        ).map(Uri::parse).forEach { uri ->
            assertTrue("$uri", ExternalFileImport.isKudosOwnProvider(context, uri))
            val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/epub+zip")
            assertTrue("$uri", ExternalFileImport.extractUris(context, view).isEmpty())
        }
    }

    @Test fun anOrdinaryProvidersFileIsStillTaken() {
        val downloads = Uri.parse("content://com.android.providers.downloads.documents/document/msf%3A42")
        val drive = Uri.parse("content://com.google.android.apps.docs.storage/document/acc%3D1%3Bdoc%3D2")
        listOf(document, downloads, drive).forEach { uri ->
            val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/epub+zip")
            assertEquals(listOf(uri), ExternalFileImport.extractUris(context, view))
        }
        ExternalFileImport.offer(context, Intent(Intent.ACTION_VIEW).setDataAndType(downloads, "application/epub+zip"))
        assertEquals(listOf(downloads), ExternalFileImport.pending.value)
    }

    @Test fun aFileOfferedTwiceBeforeItIsTakenIsQueuedOnce() {
        val other = Uri.parse("content://com.example.documents/document/5678")
        ExternalFileImport.offer(listOf(document, document))
        ExternalFileImport.offer(context, Intent(Intent.ACTION_VIEW).setDataAndType(document, "application/epub+zip"))
        ExternalFileImport.offer(listOf(other, document))
        assertEquals(listOf(document, other), ExternalFileImport.consume())
        // Once taken, the same file may be opened again (a second, deliberate import).
        ExternalFileImport.offer(listOf(document))
        assertEquals(listOf(document), ExternalFileImport.pending.value)
    }

    // Fix round 1, review P3-3: two MainActivity instances share one queue and one running pass.
    @Test fun onePassRunsAtATimeForTheWholeProcess() {
        val first = Any()
        val second = Any()
        val other = Uri.parse("content://com.example.documents/document/5678")
        ExternalFileImport.offer(listOf(document))
        assertEquals(listOf(document), ExternalFileImport.startPass(first))
        assertTrue(ExternalFileImport.passRunning.value)

        // The same file opened from a second instance while its pass runs is imported once.
        ExternalFileImport.offer(context, Intent(Intent.ACTION_VIEW).setDataAndType(document, "application/epub+zip"))
        assertTrue(ExternalFileImport.pending.value.isEmpty())
        // Another file waits; the second instance can't start a pass of its own.
        ExternalFileImport.offer(listOf(other))
        assertEquals(null, ExternalFileImport.startPass(second))
        ExternalFileImport.holdPass(second)
        ExternalFileImport.endPass(second) // not the owner: changes nothing
        assertTrue(ExternalFileImport.passRunning.value)
        assertEquals(listOf(other), ExternalFileImport.pending.value)
        // Only the owner's start may take more (its own next pass, once it has shown its result).
        ExternalFileImport.endPass(first)
        assertFalse(ExternalFileImport.passRunning.value)
        assertEquals(listOf(other), ExternalFileImport.startPass(second))
        // Once the first pass is over, the same file may be opened again on purpose.
        ExternalFileImport.offer(listOf(document))
        assertEquals(listOf(document), ExternalFileImport.pending.value)
        ExternalFileImport.endPass(second)
        assertFalse(ExternalFileImport.passRunning.value)
    }

    @Test fun aRestoredResultSheetHoldsThePassOnlyWhenItIsFree() {
        val restored = Any()
        val running = Any()
        ExternalFileImport.holdPass(restored)
        assertTrue(ExternalFileImport.passRunning.value)
        ExternalFileImport.offer(listOf(document))
        assertEquals(null, ExternalFileImport.startPass(running))
        ExternalFileImport.endPass(restored)
        assertEquals(listOf(document), ExternalFileImport.startPass(running))
        ExternalFileImport.holdPass(restored) // held by another: no change
        ExternalFileImport.endPass(restored)
        assertTrue(ExternalFileImport.passRunning.value)
        ExternalFileImport.endPass(running)
        assertFalse(ExternalFileImport.passRunning.value)
        assertEquals(null, ExternalFileImport.startPass(running)) // empty queue: no pass
        assertFalse(ExternalFileImport.passRunning.value)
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
