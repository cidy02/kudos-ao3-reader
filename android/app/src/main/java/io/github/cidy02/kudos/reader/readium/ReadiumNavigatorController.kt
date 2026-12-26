package io.github.cidy02.kudos.reader.readium

import android.graphics.Color
import io.github.cidy02.kudos.core.model.ReadingAnnotation
import io.github.cidy02.kudos.reader.ReaderTurnAutoHide
import io.github.cidy02.kudos.reader.ReadingAnnotationColor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.readium.r2.navigator.Decoration
import org.readium.r2.navigator.Selection
import org.readium.r2.navigator.epub.EpubNavigatorFragment
import org.readium.r2.shared.ExperimentalReadiumApi
import org.readium.r2.shared.publication.Link
import org.readium.r2.shared.publication.Locator

/**
 * Thin handle so Compose chrome can drive the Fragment-based navigator without
 * re-creating it. Attached/detached by [ReadiumNavigatorHost].
 */
@OptIn(ExperimentalReadiumApi::class)
class ReadiumNavigatorController {
    @Volatile
    private var navigator: EpubNavigatorFragment? = null
    private var pendingScrub: Locator? = null
    private var scrubInFlight = false

    val currentLocator: Locator? get() = navigator?.currentLocator?.value

    /**
     * READ-18 fix round 1: the locator a reopen of the same book starts from, set just before the
     * new publication is shown and taken once by the new navigator (see [ReaderReopenLocator]).
     */
    @Volatile
    var reopenLocator: Locator? = null

    internal fun takeReopenLocator(): Locator? = reopenLocator.also { reopenLocator = null }

    /** The live locator with the text of the first element on screen, for a reopen. Main thread. */
    suspend fun textBearingLocator(): Locator? {
        val nav = navigator ?: return null
        val current = nav.currentLocator.value
        val element = runCatching { nav.firstVisibleElementLocator() }.getOrNull()
        return ReaderReopenLocator.merge(current, element)
    }

    /** READ-18: the book reads right to left, so its forward swipe goes right (iOS `rightToLeftBook`). */
    val isRightToLeft: Boolean
        get() = navigator?.settings?.value?.readingProgression == org.readium.r2.navigator.preferences.ReadingProgression.RTL

    /**
     * READ-10 (iOS `ReadiumBook.jump`): every programmatic move below runs as a jump, so nothing it
     * causes is taken for the reader's own page turn and hides the chrome.
     */
    var turnAutoHide: ReaderTurnAutoHide = ReaderTurnAutoHide()

    internal fun attach(fragment: EpubNavigatorFragment?) {
        navigator = fragment
        pendingScrub = null
    }

    /** Readium's own resource-local scroll function; at most one evaluation in flight. */
    suspend fun scrubTo(target: Locator) {
        pendingScrub = target
        if (scrubInFlight) return
        scrubInFlight = true
        try {
            while (true) {
                val next = pendingScrub ?: break
                pendingScrub = null
                val nav = navigator ?: break
                if (!nav.currentLocator.value.href.isEquivalent(next.href)) continue
                val progression = next.locations.progression ?: continue
                turnAutoHide.jumpSuspending { nav.evaluateJavascript("readium.scrollToPosition($progression);") }
            }
        } finally {
            scrubInFlight = false
        }
    }

    fun go(locator: Locator, animated: Boolean = true): Boolean =
        turnAutoHide.jump { navigator?.go(locator, animated) == true }

    fun go(link: Link, animated: Boolean = true): Boolean =
        turnAutoHide.jump { navigator?.go(link, animated) == true }

    /** iOS `ReadiumBook.goForward`: an explicit turn of the reader's, reported once if Readium moves. */
    fun goForward(animated: Boolean = true): Boolean =
        turnAutoHide.userTurn { navigator?.goForward(animated) == true }

    /** iOS `ReadiumBook.goBackward`. */
    fun goBackward(animated: Boolean = true): Boolean =
        turnAutoHide.userTurn { navigator?.goBackward(animated) == true }

    suspend fun currentSelection(): Selection? {
        val nav = navigator ?: return null
        return nav.currentSelection()
    }

    fun clearSelection() {
        navigator?.clearSelection()
    }

    /**
     * Applies highlight decorations for the given annotations (group "highlights").
     * Bookmarks are intentionally omitted — they live in the TOC list, not as
     * underlines in the page (matching the iOS split).
     */
    suspend fun applyHighlightDecorations(highlights: List<ReadingAnnotation>) {
        val nav = navigator ?: return
        val decorations = highlights.mapNotNull { annotation ->
            val locator = locatorFromJson(annotation.locatorString) ?: return@mapNotNull null
            val tint = colorForName(annotation.colorRaw)
            Decoration(
                id = annotation.id,
                locator = locator,
                style = if (annotation.colorRaw == "underline") {
                    Decoration.Style.Underline(tint = tint, isActive = false)
                } else {
                    Decoration.Style.Highlight(tint = tint, isActive = false)
                }
            )
        }
        withContext(Dispatchers.Main) {
            nav.applyDecorations(decorations, group = DECORATION_GROUP_HIGHLIGHTS)
        }
    }

    /**
     * iOS `ReadiumBook.goForSpeech`: Read Aloud's page-follow. Unanimated, one seek to the
     * spoken passage, never a page turn, so a passage already on the page does not move it.
     */
    fun goForSpeech(locator: Locator): Boolean = go(locator, animated = false)

    /**
     * iOS `ReadiumBook.applySpeechDecoration`: one transient mark on the stretch being heard,
     * in its own group so speech can never replace the reader's saved highlights. Null clears it.
     */
    suspend fun applySpeechDecoration(locator: Locator?) {
        val nav = navigator ?: return
        val decorations = locator?.let {
            listOf(Decoration(id = SPEECH_DECORATION_ID, locator = it, style = speechDecorationStyle()))
        }.orEmpty()
        withContext(Dispatchers.Main) {
            nav.applyDecorations(decorations, group = DECORATION_GROUP_SPEECH)
        }
    }

    companion object {
        const val DECORATION_GROUP_HIGHLIGHTS = "highlights"
        /** iOS `ReadiumBook.speechDecorationGroup`. */
        const val DECORATION_GROUP_SPEECH = "kudos-tts"
        private const val SPEECH_DECORATION_ID = "tts-current"

        /**
         * iOS draws `.highlight(tint: .systemYellow @ 0.55, isActive: true)`. Readium sets a
         * highlight's own opacity on both platforms, so the tint here is iOS's yellow,
         * #FFCC00, at that alpha.
         */
        internal fun speechDecorationStyle(): Decoration.Style =
            Decoration.Style.Highlight(tint = Color.argb(140, 255, 204, 0), isActive = true)

        /**
         * Parse a stored locator only when it is an Android-compatible envelope.
         * Foreign (e.g. iOS bare) locators return null so callers skip navigation —
         * matching iOS which discards annotations it cannot rebuild
         * (`Locator(persistenceString:)` → nil).
         */
        fun locatorFromJson(raw: String): Locator? {
            if (raw.isBlank()) return null
            // Do not fall back to parsing [raw] as a bare Readium locator: an
            // iOS-written bare locator shares the same schema and would navigate
            // into a foreign pagination position.
            val decoded = io.github.cidy02.kudos.reader.ReaderLocatorCodec
                .decodeCompatibleLocator(raw) ?: return null
            return runCatching {
                Locator.fromJSON(org.json.JSONObject(decoded))
            }.getOrNull()
        }

        fun colorForName(name: String): Int {
            ReadingAnnotationColor.customHex(name)?.let { return Color.parseColor(it) }
            return when (name) {
                "green" -> Color.parseColor("#81C784")
                "pink" -> Color.parseColor("#F48FB1")
                "purple" -> Color.parseColor("#CE93D8")
                "blue" -> Color.parseColor("#64B5F6")
                "orange" -> Color.parseColor("#FFB74D")
                "underline" -> Color.rgb(89, 140, 242)
                else -> Color.parseColor("#FFF59D") // yellow default
            }
        }
    }
}
