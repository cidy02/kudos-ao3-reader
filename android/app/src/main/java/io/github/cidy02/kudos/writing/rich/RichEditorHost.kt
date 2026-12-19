package io.github.cidy02.kudos.writing.rich

import android.annotation.SuppressLint
import android.content.Context
import android.content.MutableContextWrapper
import android.graphics.Bitmap
import android.net.Uri
import android.util.Log
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebViewAssetLoader
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import java.io.ByteArrayInputStream
import java.util.concurrent.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull

/** What [RichEditorPrewarmPool] needs from a host, so pre-warm reuse is tested without a WebView (iOS protocol). */
interface RichEditorPrewarmableHost {
    val hasStartedLoading: Boolean
    fun startLoadingIfNeeded()
    fun applyNativeBackgroundColor(color: Int)
    fun teardown()
}

/**
 * Owns the Rich Text WebView: the asset origin, the navigation gate, the JSON-only bridge and focus
 * (docs/WRITING_EDITOR_ARCHITECTURE.md §7.2, §7.7, §7.8, §10.2, §11). The Android half of iOS
 * `Features/Writing/RichEditorHost.swift`.
 *
 * - The page comes only from [RichEditorAssets.ENTRY_URL] through [WebViewAssetLoader]. Every other request answers an
 *   empty 404, and every navigation (a tapped link, a redirect, a new window) is refused (N12, §11).
 * - Calls are `postWebMessage` `{id, name, args}`; replies and events arrive on the `kudosNative` listener, which is
 *   allowed only for the asset origin and only in the main frame.
 * - `onRenderProcessGone` returns true (the app survives) and is reported to the session (§7.8). The dead WebView is
 *   destroyed and a fresh one built on demand ([resetAfterTermination]).
 *
 * The WebView lives in [container], a stable parent that Compose shows through `AndroidView`, so a rebuilt WebView
 * never needs a new composition (§10.2: never recreated on recomposition). Main-thread confined.
 */
@SuppressLint("SetJavaScriptEnabled")
class RichEditorHost(
    context: Context,
    backgroundColor: Int,
    /** Supplies the N5 appearance pushed after `configure`; null sends none. */
    var appearanceProvider: (() -> RichEditorAppearance?)? = null,
) : RichEditorBridgeTransport, RichEditorPrewarmableHost {
    override var onEvent: ((RichEditorEvent) -> Unit)? = null
    override var onProcessTerminated: (() -> Unit)? = null

    private val contextWrapper = MutableContextWrapper(context)
    private val assetLoader: WebViewAssetLoader = RichEditorAssets.createAssetLoader(context)
    private var backgroundColor = backgroundColor

    /** The stable parent of the current WebView; mount this, never [webView]. */
    val container: FrameLayout = FrameLayout(contextWrapper)

    var webView: WebView = buildWebView()
        private set

    /** Incremented each time the WebView is rebuilt after its renderer died. */
    var webViewGeneration: Int = 0
        private set

    /** Whether this WebView can speak the bridge (WebView 1.x features); without them Rich Text is unavailable. */
    val supportsBridge: Boolean = runCatching {
        WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER) &&
            WebViewFeature.isFeatureSupported(WebViewFeature.POST_WEB_MESSAGE)
    }.getOrDefault(false)

    private val router = RichEditorCallRouter(::postToPage)
    private var hasStartedLoad = false
    private var isPageReady = false
    private var isConfigured = false
    private var readyWaiter: CompletableDeferred<Unit>? = null
    private var lastSentAppearance: RichEditorAppearance? = null
    private var isTornDown = false

    override val hasStartedLoading: Boolean get() = hasStartedLoad

    init {
        container.setBackgroundColor(backgroundColor)
        container.addView(webView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        installBridge(webView)
    }

    /** Points the WebView's context at the screen showing it (a pre-warmed host is built on the app context). */
    fun attachContext(context: Context) {
        if (contextWrapper.baseContext !== context) contextWrapper.baseContext = context
    }

    override fun applyNativeBackgroundColor(color: Int) {
        backgroundColor = color
        container.setBackgroundColor(color)
        webView.setBackgroundColor(color)
    }

    /** Loads the bundled page if it has not been requested yet. Without bridge support nothing loads. */
    override fun startLoadingIfNeeded() {
        if (hasStartedLoad || isTornDown || !supportsBridge) return
        hasStartedLoad = true
        webView.loadUrl(RichEditorAssets.ENTRY_URL)
    }

    // region RichEditorBridgeTransport

    override suspend fun configure(args: RichEditorConfigureArgs): RichEditorConfigureResult {
        val call = RichEditorBridgeCall.Configure(args)
        ensurePageReady(call.timeoutMillis)
        val result = router.perform(call, RichEditorConfigureResult.serializer())
        isConfigured = true
        appearanceProvider?.invoke()?.let { pushAppearanceIfNeeded(it) }
        return result
    }

    override suspend fun load(args: RichEditorLoadArgs): RichEditorLoadResult =
        perform(RichEditorBridgeCall.Load(args), RichEditorLoadResult.serializer())

    override suspend fun activate(args: RichEditorActivateArgs): RichEditorActivateResult =
        perform(RichEditorBridgeCall.Activate(args), RichEditorActivateResult.serializer())

    override suspend fun freeze(): RichEditorFreezeResult =
        perform(RichEditorBridgeCall.Freeze, RichEditorFreezeResult.serializer())

    override suspend fun snapshot(args: RichEditorSnapshotArgs): RichEditorSnapshotResult =
        perform(RichEditorBridgeCall.Snapshot(args), RichEditorSnapshotResult.serializer())

    override suspend fun command(args: RichEditorCommandArgs): RichEditorCommandResult =
        perform(RichEditorBridgeCall.Command(args), RichEditorCommandResult.serializer())

    override suspend fun lint(args: RichEditorLintArgs): RichEditorLintResult =
        perform(RichEditorBridgeCall.Lint(args), RichEditorLintResult.serializer())

    override suspend fun setTheme(theme: RichEditorTheme) {
        perform(RichEditorBridgeCall.SetTheme(theme), RichEditorEmptyResult.serializer())
    }

    override suspend fun setAppearance(appearance: RichEditorAppearance) {
        perform(RichEditorBridgeCall.SetAppearance(appearance), RichEditorEmptyResult.serializer())
    }

    override suspend fun setMirror(args: RichEditorMirrorArgs) {
        perform(RichEditorBridgeCall.SetMirror(args), RichEditorEmptyResult.serializer())
    }

    override suspend fun dispose() {
        perform(RichEditorBridgeCall.Dispose, RichEditorEmptyResult.serializer())
    }

    override suspend fun verifySwitch(args: RichEditorSwitchCheckArgs): RichEditorSwitchCheckResult =
        perform(RichEditorBridgeCall.VerifySwitch(args), RichEditorSwitchCheckResult.serializer())

    /** §7.7 (Android): focus the WebView, then ask for the keyboard; the page's `activate` focuses the canvas. */
    override fun focusWebView() {
        val view = webView
        view.requestFocus()
        val input = view.context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
        input?.showSoftInput(view, 0)
    }

    /** §7.8: a fresh WebView after the renderer died, used once the session's 60 s cooldown ends. */
    override fun resetAfterTermination() {
        failAllInFlight(RichEditorBridgeError.ProcessTerminated)
        val old = webView
        detach(old)
        hasStartedLoad = false
        isPageReady = false
        isConfigured = false
        lastSentAppearance = null
        if (isTornDown) return
        val replacement = buildWebView()
        webView = replacement
        container.addView(replacement, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        installBridge(replacement)
        webViewGeneration += 1
    }

    // endregion

    /** Breaks callbacks and destroys the WebView when the editor closes (or the pool drops a warm host). */
    override fun teardown() {
        onEvent = null
        onProcessTerminated = null
        failAllInFlight(CancellationException("The Rich Text editor closed."))
        isTornDown = true
        detach(webView)
        hasStartedLoad = false
        isPageReady = false
        isConfigured = false
        (container.parent as? ViewGroup)?.removeView(container)
    }

    /** Hands one page message to the router; events go on to the session (and the caret to native scrolling, N4). */
    internal fun handlePageMessage(message: String) {
        val event = router.receive(message) ?: return
        if (event is RichEditorEvent.Ready) markPageReady()
        onEvent?.invoke(event)
    }

    /** The renderer behind [view] died (§7.8). Returns true so the app is not killed with it. */
    internal fun handleRenderProcessGone(view: WebView): Boolean {
        if (view !== webView) return true
        Log.i(TAG, "Rich Text WebView renderer gone")
        isPageReady = false
        hasStartedLoad = false
        isConfigured = false
        failAllInFlight(RichEditorBridgeError.ProcessTerminated)
        val handler = onProcessTerminated
        // A dead WebView can't be reused. With no session attached (a warm host), rebuild now.
        if (handler != null) handler() else resetAfterTermination()
        return true
    }

    private suspend fun <T> perform(call: RichEditorBridgeCall, serializer: kotlinx.serialization.KSerializer<T>): T {
        if (!supportsBridge || isTornDown) throw RichEditorBridgeError.BridgeUnavailable
        return router.perform(call, serializer)
    }

    private suspend fun ensurePageReady(timeoutMillis: Long) {
        if (!supportsBridge || isTornDown) throw RichEditorBridgeError.BridgeUnavailable
        if (isPageReady) return
        startLoadingIfNeeded()
        val waiter = readyWaiter ?: CompletableDeferred<Unit>().also { readyWaiter = it }
        withTimeoutOrNull(timeoutMillis) { waiter.await() }
            ?: throw RichEditorBridgeError.Timeout("ready", timeoutMillis)
    }

    private fun markPageReady() {
        isPageReady = true
        readyWaiter?.complete(Unit)
        readyWaiter = null
    }

    private fun failAllInFlight(error: Throwable) {
        router.failAll(error)
        readyWaiter?.completeExceptionally(error)
        readyWaiter = null
    }

    private suspend fun pushAppearanceIfNeeded(appearance: RichEditorAppearance) {
        if (!isConfigured || appearance == lastSentAppearance) return
        lastSentAppearance = appearance
        try {
            setAppearance(appearance)
        } catch (error: RichEditorBridgeError) {
            Log.i(TAG, "setAppearance failed: ${error.message}")
        }
    }

    /** Re-sends the appearance when the platform's font scale or dark theme changes (N5, N13). */
    suspend fun updateAppearance(appearance: RichEditorAppearance) = pushAppearanceIfNeeded(appearance)

    @SuppressLint("RequiresFeature") // Only reached through perform(), which checks supportsBridge (both features).
    private fun postToPage(json: String) {
        if (isTornDown) throw RichEditorBridgeError.BridgeUnavailable
        WebViewCompat.postWebMessage(webView, WebMessageCompat(json), Uri.parse(RichEditorAssets.ORIGIN))
    }

    private fun buildWebView(): WebView = WebView(contextWrapper).apply {
        configureForEditor(this, backgroundColor)
        webViewClient = EditorClient()
        // No new windows, no JS dialogs and no file chooser: the default WebChromeClient answers false/cancels.
        webChromeClient = WebChromeClient()
    }

    @SuppressLint("RequiresFeature") // Gated on supportsBridge (both features) on the first line.
    private fun installBridge(view: WebView) {
        if (!supportsBridge) return
        runCatching {
            WebViewCompat.addWebMessageListener(view, NATIVE_OBJECT, setOf(RichEditorAssets.ORIGIN)) { _, message, origin, isMainFrame, _ ->
                if (!isMainFrame || origin.toString().trimEnd('/') != RichEditorAssets.ORIGIN) return@addWebMessageListener
                val data = message.data ?: return@addWebMessageListener
                handlePageMessage(data)
            }
        }.onFailure { Log.w(TAG, "The Rich Text bridge could not be installed", it) }
    }

    private fun detach(view: WebView) {
        runCatching {
            view.stopLoading()
            container.removeView(view)
            view.webChromeClient = null
            view.destroy()
        }
    }

    private inner class EditorClient : WebViewClient() {
        /** Every navigation is refused: links never navigate inside the editor (§11, N12). */
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean = true

        @Deprecated("Deprecated in Java")
        override fun shouldOverrideUrlLoading(view: WebView, url: String): Boolean = true

        /** Only the asset origin is served; anything else gets an empty 404 and never reaches the network. */
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse =
            interceptEditorRequest(assetLoader, request.url)

        override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) = Unit

        override fun onPageFinished(view: WebView, url: String?) {
            // iOS also treats didFinish as ready; the page's own `ready` event normally comes first.
            if (view === webView && url == RichEditorAssets.ENTRY_URL && !isPageReady) markPageReady()
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (view !== webView || !request.isForMainFrame) return
            hasStartedLoad = false
            failAllInFlight(RichEditorBridgeError.NotReady(error.description?.toString() ?: "The page did not load."))
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean =
            handleRenderProcessGone(view)
    }

    companion object {
        private const val TAG = "KudosRichEditor"

        /** The page's listener object name (`editor-core/src/bridge/transport.ts`). */
        const val NATIVE_OBJECT = "kudosNative"

        /** §10.2 settings: JavaScript on; file, content, zoom and windows off; no algorithmic darkening. */
        @SuppressLint("SetJavaScriptEnabled")
        internal fun configureForEditor(view: WebView, backgroundColor: Int) {
            view.setBackgroundColor(backgroundColor)
            view.isFocusable = true
            view.isFocusableInTouchMode = true
            view.isHorizontalScrollBarEnabled = false
            view.settings.apply {
                javaScriptEnabled = true
                javaScriptCanOpenWindowsAutomatically = false
                setSupportMultipleWindows(false)
                allowFileAccess = false
                allowContentAccess = false
                domStorageEnabled = false
                setGeolocationEnabled(false)
                setSupportZoom(false)
                builtInZoomControls = false
                displayZoomControls = false
                // N5: the page sizes text from the appearance it is sent; no WebView text zoom on top.
                textZoom = 100
                cacheMode = WebSettings.LOAD_NO_CACHE
                mediaPlaybackRequiresUserGesture = true
                runCatching { safeBrowsingEnabled = false }
            }
            runCatching {
                if (WebViewFeature.isFeatureSupported(WebViewFeature.ALGORITHMIC_DARKENING)) {
                    WebSettingsCompat.setAlgorithmicDarkeningAllowed(view.settings, false)
                }
            }
            runCatching { CookieManager.getInstance().setAcceptThirdPartyCookies(view, false) }
        }

        /** The request gate: the loader's answer for the editor's path, or an empty 404 for everything else. */
        internal fun interceptEditorRequest(loader: WebViewAssetLoader, url: Uri): WebResourceResponse =
            loader.shouldInterceptRequest(url) ?: WebResourceResponse(
                "text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)),
            )
    }
}
