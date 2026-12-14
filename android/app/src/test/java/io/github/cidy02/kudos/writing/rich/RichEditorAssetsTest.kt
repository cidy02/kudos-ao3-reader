package io.github.cidy02.kudos.writing.rich

import androidx.webkit.WebViewAssetLoader
import java.io.File
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The editor bundle Android packages (WRITE-3): present, complete, and speaking the bridge and schema versions the
 * native side expects. Reads the committed bundle in place (`kudos-ao3-reader/Resources/EditorCore/`), the source the
 * `copyEditorCoreBundle` Gradle task copies; `RichEditorAssetLoaderTest` checks what the APK itself serves.
 *
 * Mirrors iOS `RichEditorBridgeAndHostTests.bundledEditorPageResolvesAndEnforcesSecurityPolicy`,
 * `navigationPolicyBlocksEverythingButTheBundleOrigin` (the path rules) and
 * `schemeHandlerServesAllowedBundleAssetsAndBlocksTraversalAndDisallowedTypes` (the served types).
 */
class RichEditorAssetsTest {
    private val js: String by lazy { EditorCoreRepository.bundleFile("editor.js").readText() }

    @Test fun theBundleHoldsExactlyTheFilesBundleTsWrites() {
        val files = EditorCoreRepository.bundleDirectory.listFiles().orEmpty().map(File::getName).sorted()
        assertEquals(RichEditorAssets.BUNDLE_FILES.sorted(), files)
        for (name in RichEditorAssets.BUNDLE_FILES) {
            assertTrue("$name is empty", EditorCoreRepository.bundleFile(name).length() > 0)
        }
        assertTrue(EditorCoreRepository.sourceNotice.readText().startsWith("editor-core: third-party notices"))
    }

    @Test fun thePageSpeaksTheBridgeAndSchemaVersionsTheNativeSideExpects() {
        // The configure reply and the ready event both carry the two constants (editor-core protocol.ts); the
        // minifier renames them, so find the names in the reply and then their values.
        val reply = Regex("""\{bridgeVersion:([A-Za-z_$][\w$]*),schemaVersion:([A-Za-z_$][\w$]*),bundleVersion:""")
            .find(js) ?: error("configure reply not found in editor.js")
        val (bridgeName, schemaName) = reply.destructured
        assertEquals(RichEditorAssets.BRIDGE_VERSION, constant(bridgeName))
        assertEquals(RichEditorAssets.SCHEMA_VERSION, constant(schemaName))
        assertTrue(js.contains("schemaVersion:$schemaName,bridgeVersion:$bridgeName"))
        // The global the host calls into is frozen with the same bridge version.
        assertTrue(js.contains("\"KudosEditor\",{value:Object.freeze({bridgeVersion:$bridgeName,"))
    }

    @Test fun theBundleVersionIsThePackageVersionAndMatchesItsNotices() {
        val version = Json.parseToJsonElement(EditorCoreRepository.packageJson.readText())
            .jsonObject.getValue("version").jsonPrimitive.content
        val inJs = Regex("""bundleVersion:"([^"]+)"""").findAll(js).map { it.groupValues[1] }.toSet()
        assertEquals(1, inJs.size)
        val bundleVersion = inJs.single()
        assertTrue(bundleVersion, Regex("""${Regex.escape(version)}\+[0-9a-f]{12}""").matches(bundleVersion))
        val notices = EditorCoreRepository.bundleFile(RichEditorAssets.THIRD_PARTY_NOTICES_FILE).readText()
        assertTrue(notices.startsWith("editor.js $bundleVersion bundles editor-core"))
    }

    @Test fun thePageCarriesTheSecurityPolicyAndLoadsOnlyServedFiles() {
        val html = EditorCoreRepository.bundleFile(RichEditorAssets.ENTRY_FILE).readText()
        assertTrue(html.contains("content=\"${RichEditorAssets.CONTENT_SECURITY_POLICY}\""))
        assertTrue(html.contains("src=\"editor.js\""))
        assertTrue(html.contains("href=\"editor.css\""))
        val referenced = Regex("""(?:src|href)="([^"]+)"""").findAll(html).map { it.groupValues[1] }.toList()
        assertTrue(referenced.isNotEmpty())
        for (path in referenced) {
            assertEquals(path, path, RichEditorAssets.safeRelativePath(path))
            assertNotNull(path, RichEditorAssets.servedType(path))
            assertTrue("$path is not in the bundle", EditorCoreRepository.bundleFile(path).isFile)
        }
    }

    @Test fun theEntryUrlIsTheAssetLoadersReservedOrigin() {
        assertEquals(WebViewAssetLoader.DEFAULT_DOMAIN, RichEditorAssets.DOMAIN)
        assertEquals("https://appassets.androidplatform.net/editor/editor.html", RichEditorAssets.ENTRY_URL)
        assertEquals("/editor/", RichEditorAssets.PATH_PREFIX)
    }

    @Test fun pathsThatLeaveTheBundleOrNameHiddenFilesAreRefused() {
        assertEquals("editor.html", RichEditorAssets.safeRelativePath(""))
        assertEquals("editor.html", RichEditorAssets.safeRelativePath("/"))
        assertEquals("editor.js", RichEditorAssets.safeRelativePath("editor.js"))
        assertEquals("fonts/a.woff2", RichEditorAssets.safeRelativePath("fonts/a.woff2"))
        for (path in listOf(
            "../secret.html", "assets/../secret.html", "./editor.html", ".hidden.js", "a//b.js", "a/.git/x.js",
            "..\\secret.html", "editor.html\u0000.js", "fonts/", "..",
        )) {
            assertNull(path, RichEditorAssets.safeRelativePath(path))
        }
    }

    @Test fun onlyThePagesOwnFileTypesAreServed() {
        assertEquals("text/html" to "utf-8", RichEditorAssets.servedType("editor.html"))
        assertEquals("application/javascript" to "utf-8", RichEditorAssets.servedType("editor.js"))
        assertEquals("text/css" to "utf-8", RichEditorAssets.servedType("editor.css"))
        assertEquals("font/woff2" to null, RichEditorAssets.servedType("fonts/A.WOFF2"))
        for (path in listOf(RichEditorAssets.THIRD_PARTY_NOTICES_FILE, RichEditorAssets.SOURCE_NOTICE_FILE, "Info.plist", "x.json")) {
            assertNull(path, RichEditorAssets.servedType(path))
        }
    }

    /**
     * The notices file names every package the bundle carries, at the bundled version and licence, so About's
     * Open-Source Components row and `third_party_notices.txt` can't drift from what editor.js holds.
     */
    @Test fun theAppNoticesListEveryPackageTheBundleCarries() {
        val bundleNotices = EditorCoreRepository.bundleFile(RichEditorAssets.THIRD_PARTY_NOTICES_FILE).readText()
        val bundled = Regex("""^={78}\n(.+)\n={78}$""", RegexOption.MULTILINE).findAll(bundleNotices)
            .map { it.groupValues[1].trim() }.toList()
        assertTrue("found only $bundled", bundled.size >= 10)
        val appNotices = File("src/main/res/raw/third_party_notices.txt").readText()
        val listed = Regex("""^\s*Bundled: (.+)$""", RegexOption.MULTILINE).findAll(appNotices)
            .map { it.groupValues[1].trim() }.toList()
        assertEquals(bundled, listed)
    }

    private fun constant(name: String): Int {
        val match = Regex("""(?<![\w$.])${Regex.escape(name)}=(\d+)(?![\w$])""").findAll(js).map { it.groupValues[1] }.toSet()
        assertEquals("$name is defined once in editor.js: $match", 1, match.size)
        return match.single().toInt()
    }
}
