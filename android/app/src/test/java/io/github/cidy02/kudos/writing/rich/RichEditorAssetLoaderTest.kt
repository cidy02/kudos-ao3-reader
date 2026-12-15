package io.github.cidy02.kudos.writing.rich

import android.content.Context
import android.net.Uri
import android.webkit.WebResourceResponse
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.account.AboutBoardCopy
import io.github.cidy02.kudos.account.AboutDocument
import io.github.cidy02.kudos.account.loadAboutDocument
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * What the app itself carries: the `copyEditorCoreBundle` Gradle task put the committed bundle into the merged assets,
 * and the loader serves it at the editor's origin with iOS's headers, refusing everything else.
 *
 * Mirrors iOS `RichEditorBridgeAndHostTests.bundledEditorPageResolvesAndEnforcesSecurityPolicy` and
 * `schemeHandlerServesAllowedBundleAssetsAndBlocksTraversalAndDisallowedTypes`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class RichEditorAssetLoaderTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val loader = RichEditorAssets.createAssetLoader(context)

    private fun request(url: String): WebResourceResponse? = loader.shouldInterceptRequest(Uri.parse(url))

    @Test fun theApkCarriesTheCommittedBundleByteForByte() {
        for (name in RichEditorAssets.BUNDLE_FILES) {
            val packaged = context.assets.open("editor/$name").use { it.readBytes() }
            assertArrayEquals(name, EditorCoreRepository.bundleFile(name).readBytes(), packaged)
        }
        val notice = context.assets.open("editor/${RichEditorAssets.SOURCE_NOTICE_FILE}").use { it.readBytes() }
        assertArrayEquals(EditorCoreRepository.sourceNotice.readBytes(), notice)
    }

    @Test fun theEntryPageIsServedWithTheSecurityPolicy() {
        val response = request(RichEditorAssets.ENTRY_URL)
        assertNotNull(response)
        response!!
        assertEquals(200, response.statusCode)
        assertEquals("text/html", response.mimeType)
        assertEquals("utf-8", response.encoding)
        assertEquals(RichEditorAssets.CONTENT_SECURITY_POLICY, response.responseHeaders["Content-Security-Policy"])
        assertEquals("no-store", response.responseHeaders["Cache-Control"])
        val html = response.data.use { it.readBytes() }
        assertArrayEquals(EditorCoreRepository.bundleFile(RichEditorAssets.ENTRY_FILE).readBytes(), html)

        val script = request("${RichEditorAssets.ORIGIN}/editor/editor.js")!!
        assertEquals(200, script.statusCode)
        assertEquals("application/javascript", script.mimeType)
        assertEquals("text/css", request("${RichEditorAssets.ORIGIN}/editor/editor.css")!!.mimeType)
    }

    @Test fun noticesTraversalAndMissingFilesAnswerNotFoundNotTheNetwork() {
        for (path in listOf("editor/THIRD-PARTY-NOTICES.txt", "editor/NOTICE", "editor/.hidden.js", "editor/missing.js")) {
            val response = request("${RichEditorAssets.ORIGIN}/$path")
            assertNotNull(path, response)
            assertEquals(path, 404, response!!.statusCode)
        }
        // A path that climbs out is refused by the handler, or not matched by the loader at all; never served.
        for (path in listOf("editor/../AndroidManifest.xml", "editor/%2e%2e/secret.html", "editor/sub/../../x.html")) {
            val response = request("${RichEditorAssets.ORIGIN}/$path")
            assertTrue(path, response == null || response.statusCode == 404)
        }
    }

    @Test fun otherOriginsAndPlainHttpAreNotTheLoaders() {
        assertNull(request("http://appassets.androidplatform.net/editor/editor.html"))
        assertNull(request("https://example.com/editor/editor.html"))
        assertNull(request("${RichEditorAssets.ORIGIN}/assets/editor/editor.html"))
    }

    /** About › Legal Notices › Rich Text Editor Notices: editor-core/NOTICE, then the bundle's notices. */
    @Test fun aboutShowsBothEditorNotices() {
        val text = loadAboutDocument(context, AboutDocument.EditorNotices)
        assertTrue(text != AboutBoardCopy.MISSING_DOCUMENT)
        assertTrue(text.startsWith("editor-core: third-party notices"))
        assertTrue(text.contains("otwarchive (Organization for Transformative Works), GPL-2.0-or-later"))
        assertTrue(text.contains("prosemirror-view"))
        assertTrue(text.contains("entities 9.0.0 (BSD-2-Clause)"))
        assertEquals(AboutBoardCopy.EDITOR_NOTICES_TITLE, AboutDocument.EditorNotices.title)
    }
}
