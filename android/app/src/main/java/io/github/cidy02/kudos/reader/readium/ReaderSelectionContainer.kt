package io.github.cidy02.kudos.reader.readium

import android.content.Context
import android.graphics.Rect
import android.view.ActionMode
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import android.webkit.WebView
import android.widget.FrameLayout
import io.github.cidy02.kudos.R
import io.github.cidy02.kudos.reader.ReaderEndState

/** Keeps WebView's own selection callback, including Copy and text-processing actions. */
internal class ReaderSelectionContainer(
    context: Context,
    private val onHighlight: (() -> Unit) -> Unit,
    private val onAddNote: (() -> Unit) -> Unit,
    private val onFixPronunciation: (() -> Unit) -> Unit = { complete -> complete() }
) : FrameLayout(context) {
    override fun startActionModeForChild(
        originalView: View,
        callback: ActionMode.Callback,
        type: Int
    ): ActionMode? {
        val wrapped = wrapReaderSelectionActionMode(
            callback, type, originalView is WebView, onHighlight, onAddNote, onFixPronunciation,
            onSelectionMenu = { shown -> noteSelectionMenu(shown) }
        )
        return try {
            super.startActionModeForChild(originalView, wrapped, type)
        } catch (error: RuntimeException) {
            if (wrapped === callback) throw error
            super.startActionModeForChild(originalView, callback, type)
        }
    }

    // The untyped overload is TYPE_PRIMARY, so it must pass through unchanged.
    override fun startActionModeForChild(originalView: View, callback: ActionMode.Callback): ActionMode? =
        super.startActionModeForChild(originalView, callback)

    /**
     * READ-18 (iOS `ReadiumNavigatorContainer.endPan`): set only at a boundary where one more
     * forward swipe opens the end card. The swipe is then taken before Readium starts its own page
     * turn or scroll, so the swipe *onto* the last page is never touched. Null leaves every touch
     * to the navigator.
     */
    var endSwipe: (() -> Unit)? = null
        set(value) {
            field = value
            if (value == null) endSwipeReset()
        }
    var endSwipeRightToLeft: Boolean = false
    var endSwipeScrolling: Boolean = false

    /**
     * READ-18 fix round 1 (review P3-4, iOS declines `endPan` while text is selected): the page's
     * selection menu is up, so text is selected. A swipe that starts then is the page's.
     */
    internal val selectionActive: Boolean get() = selectionMenus > 0
    private var selectionMenus = 0

    /** Counted, as Chromium may open the next selection menu before it closes the last. */
    internal fun noteSelectionMenu(shown: Boolean) {
        selectionMenus = if (shown) selectionMenus + 1 else (selectionMenus - 1).coerceAtLeast(0)
    }

    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop
    private var downX = 0f
    private var downY = 0f
    private var downTime = 0L
    private var endSwipeTracking = false
    private var endSwipeTaken = false
    private var velocity: VelocityTracker? = null

    private fun endSwipeReset() {
        endSwipeTracking = false
        endSwipeTaken = false
        velocity?.recycle()
        velocity = null
    }

    private fun dp(px: Float): Float = px / resources.displayMetrics.density

    /**
     * Read here rather than in `onInterceptTouchEvent`: a web view or pager may ask its parents not
     * to intercept as soon as a finger is down, and this must still see the swipe. Once taken, the
     * navigator gets a cancel and nothing more of that touch.
     */
    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        if (endSwipeTaken) {
            velocity?.addMovement(event)
            when (event.actionMasked) {
                MotionEvent.ACTION_UP -> {
                    val tracker = velocity
                    tracker?.computeCurrentVelocity(1000)
                    // iOS projects the release 80 ms on, so a quick flick counts as the swipe.
                    val dx = dp(event.x - downX + (tracker?.xVelocity ?: 0f) * 0.08f)
                    val dy = dp(event.y - downY + (tracker?.yVelocity ?: 0f) * 0.08f)
                    val swipe = endSwipe
                    endSwipeReset()
                    if (swipe != null && ReaderEndState.isForward(dx, dy, endSwipeRightToLeft, endSwipeScrolling)) swipe()
                }
                MotionEvent.ACTION_CANCEL -> endSwipeReset()
            }
            return true
        }
        if (endSwipe != null) when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                endSwipeReset()
                if (!selectionActive) {
                    downX = event.x
                    downY = event.y
                    downTime = event.eventTime
                    endSwipeTracking = true
                    velocity = VelocityTracker.obtain().also { it.addMovement(event) }
                }
            }
            MotionEvent.ACTION_POINTER_DOWN -> endSwipeTracking = false
            MotionEvent.ACTION_MOVE -> if (endSwipeTracking) {
                velocity?.addMovement(event)
                val dx = event.x - downX
                val dy = event.y - downY
                // A long press first is a text selection being dragged: leave it to the page.
                val held = event.eventTime - downTime >= ViewConfiguration.getLongPressTimeout()
                val moved = kotlin.math.hypot(dx, dy) > touchSlop
                if (held) {
                    endSwipeTracking = false
                } else if (moved && ReaderEndState.isForward(dp(dx), dp(dy), endSwipeRightToLeft, endSwipeScrolling, threshold = 0f)) {
                    endSwipeTaken = true
                    val cancel = MotionEvent.obtain(event).apply { action = MotionEvent.ACTION_CANCEL }
                    super.dispatchTouchEvent(cancel)
                    cancel.recycle()
                    return true
                } else if (moved) {
                    // Any other direction (a swipe back, a scroll up the page) stays the navigator's.
                    endSwipeTracking = false
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> endSwipeReset()
        }
        return super.dispatchTouchEvent(event)
    }
}

/** The boolean lets unit tests exercise the filter without constructing a WebView. */
internal fun wrapReaderSelectionActionMode(
    original: ActionMode.Callback,
    type: Int,
    isNavigatorWebView: Boolean,
    onHighlight: (() -> Unit) -> Unit,
    onAddNote: (() -> Unit) -> Unit,
    onFixPronunciation: (() -> Unit) -> Unit = { complete -> complete() },
    onSelectionMenu: (Boolean) -> Unit = {}
): ActionMode.Callback {
    if (type != ActionMode.TYPE_FLOATING || !isNavigatorWebView) return original
    return ReaderSelectionActionModeCallback(original, onHighlight, onAddNote, onFixPronunciation, onSelectionMenu)
}

internal class ReaderSelectionActionModeCallback(
    private val original: ActionMode.Callback,
    // Completion runs after Readium's asynchronous selection read, before dismissal.
    private val onHighlight: (() -> Unit) -> Unit,
    private val onAddNote: (() -> Unit) -> Unit,
    private val onFixPronunciation: (() -> Unit) -> Unit = { complete -> complete() },
    /** READ-18 fix round 1: true while this selection menu is up, false once it is gone. */
    private val onSelectionMenu: (Boolean) -> Unit = {}
) : ActionMode.Callback2() {
    private var customActionsEnabled = true
    private var selectionActionPending = false
    private var destroyed = false

    override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean {
        val created = original.onCreateActionMode(mode, menu)
        if (created) {
            addActions(menu)
            onSelectionMenu(true)
        }
        return created
    }

    override fun onPrepareActionMode(mode: ActionMode, menu: Menu): Boolean {
        val changed = original.onPrepareActionMode(mode, menu)
        // Chromium can clear/rebuild its menu here, not only on creation.
        return addActions(menu) || changed
    }

    private fun addActions(menu: Menu): Boolean {
        if (!customActionsEnabled || destroyed) return false
        return try {
            // The rule is "the native menu holds something", not "it holds Copy": the WebView's
            // Copy has Chromium's id, not android.R.id.copy, and looking for that id meant
            // nothing was ever added on a device. A book's page has no field to put a caret
            // in, so a floating menu there is over selected text; and with nothing selected
            // either action does nothing.
            val hasNativeItem = (0 until menu.size()).any {
                val id = menu.getItem(it).itemId
                id != R.id.reader_selection_highlight && id != R.id.reader_selection_add_note &&
                    id != R.id.reader_selection_fix_pronunciation
            }
            if (!hasNativeItem) {
                val hadActions = menu.findItem(R.id.reader_selection_highlight) != null ||
                    menu.findItem(R.id.reader_selection_add_note) != null ||
                    menu.findItem(R.id.reader_selection_fix_pronunciation) != null
                removeActions(menu)
                return hadActions
            }
            var added = false
            if (menu.findItem(R.id.reader_selection_highlight) == null) {
                // CATEGORY_SYSTEM sorts last in Android's menu category ordering.
                menu.add(Menu.NONE, R.id.reader_selection_highlight,
                    Menu.CATEGORY_SYSTEM or 0xfffe, "Highlight")
                added = true
            }
            if (menu.findItem(R.id.reader_selection_add_note) == null) {
                menu.add(Menu.NONE, R.id.reader_selection_add_note,
                    Menu.CATEGORY_SYSTEM or 0xffff, "Add Note")
                added = true
            }
            if (menu.findItem(R.id.reader_selection_fix_pronunciation) == null) {
                menu.add(Menu.NONE, R.id.reader_selection_fix_pronunciation,
                    Menu.CATEGORY_SYSTEM or 0xffff, "Fix Pronunciation")
                added = true
            }
            added
        } catch (_: RuntimeException) {
            // An optional action must never break the original menu or Copy.
            customActionsEnabled = false
            removeActions(menu)
            false
        }
    }

    private fun removeActions(menu: Menu) {
        runCatching { menu.removeItem(R.id.reader_selection_highlight) }
        runCatching { menu.removeItem(R.id.reader_selection_add_note) }
        runCatching { menu.removeItem(R.id.reader_selection_fix_pronunciation) }
    }

    override fun onActionItemClicked(mode: ActionMode, item: MenuItem): Boolean {
        val action = when (item.itemId) {
            R.id.reader_selection_highlight -> onHighlight
            R.id.reader_selection_add_note -> onAddNote
            R.id.reader_selection_fix_pronunciation -> onFixPronunciation
            else -> return original.onActionItemClicked(mode, item)
        }
        if (!customActionsEnabled || destroyed) return original.onActionItemClicked(mode, item)
        if (selectionActionPending) return true
        return try {
            selectionActionPending = true
            var completed = false
            action {
                if (!completed) {
                    completed = true
                    if (!destroyed) mode.finish()
                }
            }
            true
        } catch (_: RuntimeException) {
            customActionsEnabled = false
            selectionActionPending = false
            removeActions(mode.menu)
            original.onActionItemClicked(mode, item)
        }
    }

    override fun onDestroyActionMode(mode: ActionMode) {
        destroyed = true
        onSelectionMenu(false)
        original.onDestroyActionMode(mode)
    }

    override fun onGetContentRect(mode: ActionMode, view: View, outRect: Rect) {
        val callback2 = original as? ActionMode.Callback2
        if (callback2 != null) {
            callback2.onGetContentRect(mode, view, outRect)
        } else {
            super.onGetContentRect(mode, view, outRect)
        }
    }
}
