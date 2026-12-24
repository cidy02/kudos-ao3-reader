package io.github.cidy02.kudos.works

import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.PatternMatcher
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import kotlinx.coroutines.launch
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

    private fun window(started: Boolean): Any = Any().also {
        ExternalFileImport.join(it)
        ExternalFileImport.setStarted(it, started)
    }

    private fun openFile(uri: Uri) =
        ExternalFileImport.offer(context, Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/epub+zip"))

    // Fix round 1, review P3-3, kept in fix round 2: a window runs one pass at a time, and a file
    // on screen in a started window is not taken again by another.
    @Test fun aWindowRunsOnePassAtATimeAndAFileOnScreenIsNotTakenTwice() {
        val first = window(started = true)
        val second = window(started = true) // split screen: both on screen
        val other = Uri.parse("content://com.example.documents/document/5678")
        ExternalFileImport.offer(listOf(document))
        assertEquals(listOf(document), ExternalFileImport.take(first))
        assertTrue(ExternalFileImport.pending.value.isEmpty())

        // The same file opened again while the first window shows it is imported once.
        openFile(document)
        assertTrue(ExternalFileImport.pending.value.isEmpty())
        // The first window takes nothing more until its pass is over.
        ExternalFileImport.offer(listOf(other))
        assertEquals(null, ExternalFileImport.take(first))
        ExternalFileImport.release(second) // holds nothing: changes nothing
        assertEquals(null, ExternalFileImport.take(first))
        // Another free window may take the other file.
        assertEquals(listOf(other), ExternalFileImport.take(second))
        // Once the first pass is over, the same file may be opened again on purpose.
        ExternalFileImport.release(first)
        openFile(document)
        assertEquals(listOf(document), ExternalFileImport.take(first))
        // A window that is not started takes nothing.
        val hidden = window(started = false)
        ExternalFileImport.release(first)
        ExternalFileImport.release(second)
        ExternalFileImport.offer(listOf(other))
        assertEquals(null, ExternalFileImport.take(hidden))
        assertEquals(listOf(other), ExternalFileImport.pending.value)
        // Nor does a window the process does not know (a test of the guard only).
        assertEquals(null, ExternalFileImport.take(Any()))
    }

    // Fix round 2, review N2 scenarios 1 and 2: a confirmation or result sheet left open in a window
    // in another task blocks neither Settings > Import, Library > Import Files nor another app's file.
    @Test fun aPassLeftOpenInAHiddenWindowBlocksNoOtherWindow() {
        val gmail = window(started = true)
        ExternalFileImport.offer(listOf(document))
        assertEquals(listOf(document), ExternalFileImport.take(gmail))
        ExternalFileImport.setStarted(gmail, false) // Home pressed with the sheet still open

        val launcher = window(started = true)
        val picked = Uri.parse("content://com.android.externalstorage.documents/document/primary%3ABooks%2Fa.epub")
        ExternalFileImport.offer(listOf(picked), launcher)
        assertEquals(listOf(picked), ExternalFileImport.take(launcher))
        ExternalFileImport.release(launcher)

        val shared = Uri.parse("content://com.example.documents/document/5678")
        openFile(shared)
        assertEquals(listOf(shared), ExternalFileImport.take(launcher))
        ExternalFileImport.release(launcher)
        // The hidden window, back on screen, still holds only its own pass.
        ExternalFileImport.setStarted(gmail, true)
        assertEquals(null, ExternalFileImport.take(gmail))
    }

    // Fix round 2, review N2 scenario 3: the same file opened again while a hidden window still
    // holds it is kept and shown where the person is, never dropped.
    @Test fun aFileReopenedWhileAHiddenWindowHoldsItIsKept() {
        val gmail = window(started = true)
        openFile(document)
        assertEquals(listOf(document), ExternalFileImport.take(gmail))
        ExternalFileImport.setStarted(gmail, false)

        openFile(document) // from Files, while the Gmail task's window still shows it
        assertEquals(listOf(document), ExternalFileImport.pending.value)
        openFile(document) // and again before it is taken: still once
        assertEquals(listOf(document), ExternalFileImport.pending.value)
        val files = window(started = true)
        assertEquals(listOf(document), ExternalFileImport.take(files))

        // If the holding window comes back on screen before the file is taken, it is shown there
        // and the other window drops its copy (one confirmation, one import).
        ExternalFileImport.release(files)
        ExternalFileImport.setStarted(files, false)
        openFile(document)
        ExternalFileImport.setStarted(gmail, true)
        ExternalFileImport.setStarted(files, true)
        assertEquals(null, ExternalFileImport.take(files))
        assertTrue(ExternalFileImport.pending.value.isEmpty())
    }

    @Test fun aPickIsShownInTheWindowItWasPickedIn() {
        val left = window(started = true)
        val right = window(started = true)
        val picked = Uri.parse("content://com.example.documents/document/1")
        ExternalFileImport.offer(listOf(picked), left)
        assertEquals(null, ExternalFileImport.take(right))
        assertEquals(listOf(picked), ExternalFileImport.take(left))
        ExternalFileImport.release(left)

        // A file another app offered and the person then picked moves to the picking window.
        openFile(picked)
        ExternalFileImport.offer(listOf(picked), right)
        assertEquals(null, ExternalFileImport.take(left))
        assertEquals(listOf(picked), ExternalFileImport.take(right))
        ExternalFileImport.release(right)

        // A pick whose window went away (recreated or closed) goes to any window.
        ExternalFileImport.offer(listOf(picked), left)
        ExternalFileImport.leave(left)
        assertEquals(listOf(picked), ExternalFileImport.take(right))
    }

    @Test fun windowsThatStartStopOrLetGoSignalAChange() {
        val first = window(started = false)
        val before = ExternalFileImport.changes.value
        ExternalFileImport.setStarted(first, true)
        val started = ExternalFileImport.changes.value
        assertTrue(started > before)
        ExternalFileImport.setStarted(first, true) // no change: no signal
        assertEquals(started, ExternalFileImport.changes.value)
        ExternalFileImport.offer(listOf(document))
        ExternalFileImport.take(first)
        ExternalFileImport.release(first)
        val released = ExternalFileImport.changes.value
        assertTrue(released > started)
        ExternalFileImport.release(first) // nothing held: no signal
        assertEquals(released, ExternalFileImport.changes.value)
        ExternalFileImport.leave(first)
        assertTrue(ExternalFileImport.changes.value > released)
    }

    // Fix round 2: the guarantee that replaces the process-wide pass. Two windows' imports into the
    // library never overlap, so a file can't be imported twice at once (round 3, review N6: only
    // the import itself holds it; LocalImportOutcomeTest.aStalledReadBlocksNoOtherWindowsImport).
    @Test fun noTwoWindowsImportAtOnce() = kotlinx.coroutines.runBlocking {
        val events = java.util.Collections.synchronizedList(mutableListOf<String>())
        val firstInside = kotlinx.coroutines.CompletableDeferred<Unit>()
        val letFirstFinish = kotlinx.coroutines.CompletableDeferred<Unit>()
        val first = launch(kotlinx.coroutines.Dispatchers.Default) {
            ExternalFileImport.exclusive {
                events += "first in"; firstInside.complete(Unit); letFirstFinish.await(); events += "first out"
            }
        }
        firstInside.await()
        val second = launch(kotlinx.coroutines.Dispatchers.Default) {
            ExternalFileImport.exclusive { events += "second in"; events += "second out" }
        }
        kotlinx.coroutines.delay(100)
        assertEquals(listOf("first in"), events.toList())
        letFirstFinish.complete(Unit)
        first.join(); second.join()
        assertEquals(listOf("first in", "first out", "second in", "second out"), events.toList())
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
