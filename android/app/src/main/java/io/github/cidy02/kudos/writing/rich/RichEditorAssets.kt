package io.github.cidy02.kudos.writing.rich

import android.content.Context
import android.content.res.AssetManager
import android.webkit.WebResourceResponse
import androidx.annotation.WorkerThread
import androidx.webkit.WebViewAssetLoader
import java.io.ByteArrayInputStream
import java.io.InputStream

/**
 * Where the Rich Text editor page lives on Android, and how it is served: the Android half of iOS
 * `RichEditorBundleLocation` and `RichEditorURLSchemeHandler` (`Features/Writing/RichEditorWebView.swift`).
 *
 * The page is `editor-core`'s bundle (`npm run bundle`), the same committed bytes iOS ships from
 * `kudos-ao3-reader/Resources/EditorCore/`. The `copyEditorCoreBundle` Gradle task packages them as
 * `assets/editor/` with `editor-core/NOTICE` beside them. iOS serves the page at `kudos-editor://editor/`; Android
 * serves it at [ENTRY_URL] through [WebViewAssetLoader], which answers that reserved https origin from the APK
 * without touching the network. The WebView host itself (navigation gate, bridge, focus) is WRITE-4's.
 */
object RichEditorAssets {
    /** iOS `RichEditorBridgeProtocol.bridgeVersion`; editor-core `src/bridge/protocol.ts` `BRIDGE_VERSION`. */
    const val BRIDGE_VERSION: Int = 1

    /** iOS `RichEditorBridgeProtocol.schemaVersion`; editor-core `SCHEMA_VERSION`. */
    const val SCHEMA_VERSION: Int = 1

    /** The assets folder the bundle is packaged into (iOS `bundleDirectory`, "EditorCore"). */
    const val ASSET_DIRECTORY: String = "editor"

    /** iOS `RichEditorBundleLocation.entryFile`. */
    const val ENTRY_FILE: String = "editor.html"

    /** The page's licence notices, written by `editor-core/scripts/bundle.ts` (shown from About). */
    const val THIRD_PARTY_NOTICES_FILE: String = "THIRD-PARTY-NOTICES.txt"

    /** `editor-core/NOTICE`: the otwarchive derivation note (shown from About). */
    const val SOURCE_NOTICE_FILE: String = "NOTICE"

    /** The files `bundle.ts` writes (its `FILES`), all of which the Gradle task requires. */
    val BUNDLE_FILES: List<String> = listOf(ENTRY_FILE, "editor.css", "editor.js", THIRD_PARTY_NOTICES_FILE)

    /** [WebViewAssetLoader.DEFAULT_DOMAIN]: reserved for apps, never resolved on the network. */
    const val DOMAIN: String = "appassets.androidplatform.net"

    /** The path [WebViewAssetLoader] hands to [RichEditorPathHandler]. */
    const val PATH_PREFIX: String = "/$ASSET_DIRECTORY/"

    /** The page's origin, the only one the host may load (WRITE-4's navigation gate). */
    const val ORIGIN: String = "https://$DOMAIN"

    /** iOS `RichEditorBundleLocation.entryURL` (`kudos-editor://editor/editor.html`). */
    const val ENTRY_URL: String = "$ORIGIN$PATH_PREFIX$ENTRY_FILE"

    /**
     * iOS `RichEditorBundleLocation.contentSecurityPolicy`, the normative §11 policy (remote images off, no inline
     * scripts). Sent as a header on every response, as iOS does; `editor.html` carries the same policy in a meta tag.
     */
    const val CONTENT_SECURITY_POLICY: String =
        "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:"

    /**
     * iOS `RichEditorURLSchemeHandler.allowedMIMETypes`, split into a MIME type and the text encoding
     * [WebResourceResponse] takes separately (null for binary types). Anything else in the folder, the notices among
     * them, is not served.
     */
    val SERVED_TYPES: Map<String, Pair<String, String?>> = mapOf(
        "html" to ("text/html" to "utf-8"),
        "js" to ("application/javascript" to "utf-8"),
        "mjs" to ("application/javascript" to "utf-8"),
        "css" to ("text/css" to "utf-8"),
        "svg" to ("image/svg+xml" to null),
        "woff2" to ("font/woff2" to null),
        "png" to ("image/png" to null),
    )

    /**
     * The bundle-relative path for a request path inside [PATH_PREFIX], or null for one that leaves the folder,
     * names a hidden file or holds a backslash or NUL. Mirrors the segment rules of iOS
     * `RichEditorNavigationPolicy.safeRelativePath`; [WebViewAssetLoader] hands over the decoded path, so an encoded
     * `%2e%2e` arrives here as `..` and is refused the same way. An empty path is the entry page, as on iOS.
     */
    fun safeRelativePath(path: String): String? {
        if (path.contains('\\') || path.contains('\u0000')) return null
        val trimmed = path.removePrefix("/")
        if (trimmed.isEmpty()) return ENTRY_FILE
        val segments = trimmed.split('/')
        if (segments.any { it.isEmpty() || it == "." || it == ".." || it.startsWith(".") }) return null
        return segments.joinToString("/")
    }

    /** The MIME type and encoding for a bundle-relative path, or null when the type is not served. */
    fun servedType(relativePath: String): Pair<String, String?>? =
        SERVED_TYPES[relativePath.substringAfterLast('/').substringAfterLast('.', "").lowercase()]

    /** A loader for the editor's origin, https only. Hand it every request in `shouldInterceptRequest`. */
    fun createAssetLoader(context: Context): WebViewAssetLoader {
        val assets = context.applicationContext.assets
        return WebViewAssetLoader.Builder()
            .setDomain(DOMAIN)
            .setHttpAllowed(false)
            .addPathHandler(PATH_PREFIX, RichEditorPathHandler { path -> assets.open("$ASSET_DIRECTORY/$path") })
            .build()
    }

    /**
     * The text About shows as Rich Text Editor Notices: `editor-core/NOTICE`, then the bundle's
     * `THIRD-PARTY-NOTICES.txt`, or null when either is missing from the APK (a packaging bug).
     */
    @WorkerThread
    fun readNotices(assets: AssetManager): String? {
        fun read(name: String): String? = runCatching {
            assets.open("$ASSET_DIRECTORY/$name").bufferedReader(Charsets.UTF_8).use { it.readText() }
        }.getOrNull()?.trim()?.takeIf { it.isNotEmpty() }
        val source = read(SOURCE_NOTICE_FILE) ?: return null
        val bundle = read(THIRD_PARTY_NOTICES_FILE) ?: return null
        return "$source\n\n${"=".repeat(78)}\n\n$bundle\n"
    }
}

/**
 * Serves bundled editor files (iOS `RichEditorURLSchemeHandler.resolve`): only safe paths of a served type, with the
 * CSP and `no-store` headers iOS sends. A refused or missing file answers 404 rather than null, so the request never
 * falls through to the network.
 */
internal class RichEditorPathHandler(private val open: (String) -> InputStream) : WebViewAssetLoader.PathHandler {
    @WorkerThread
    override fun handle(path: String): WebResourceResponse {
        val relative = RichEditorAssets.safeRelativePath(path) ?: return notFound()
        val (mimeType, encoding) = RichEditorAssets.servedType(relative) ?: return notFound()
        val stream = runCatching { open(relative) }.getOrNull() ?: return notFound()
        return WebResourceResponse(mimeType, encoding, 200, "OK", headers, stream)
    }

    private fun notFound(): WebResourceResponse =
        WebResourceResponse("text/plain", "utf-8", 404, "Not Found", headers, ByteArrayInputStream(ByteArray(0)))

    private companion object {
        val headers: Map<String, String> = mapOf(
            "Cache-Control" to "no-store",
            "Content-Security-Policy" to RichEditorAssets.CONTENT_SECURITY_POLICY,
        )
    }
}
