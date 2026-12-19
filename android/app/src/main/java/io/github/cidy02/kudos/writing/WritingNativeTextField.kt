package io.github.cidy02.kudos.writing

import android.content.Context
import android.graphics.Typeface
import android.os.Build
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import java.text.Normalizer

/**
 * A native, plain-text HTML buffer. Inserting tags never parses or normalizes
 * existing markup; the platform text system owns selection, IME and undo.
 *
 * An edit callback only increments revision and notifies the scheduler. Android's
 * own Editable/undo/layout work is separate and must pass B1/B6 on a device.
 * Keep all widget-specific operations here so the gate can replace this one file.
 */
class WritingNativeTextField(context: Context, initialText: String) : DraftSourceBridge {
    private val density = context.resources.displayMetrics.density
    val view = EditText(context).apply {
        background = null
        gravity = Gravity.TOP or Gravity.START
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
        typeface = Typeface.create("serif", Typeface.NORMAL)
        setText(initialText)
        setSelection(0)
        contentDescription = "HTML text"
        isVerticalScrollBarEnabled = true
        // Recovery owns persistence. Do not serialize a second chapter into saved view state.
        isSaveEnabled = false
        setPadding(dp(12), dp(16), dp(12), dp(16))
        setLineSpacing(0f, 1.35f)
    }
    var onEdited: (() -> Unit)? = null
    override var onEdit: (() -> Unit)?
        get() = onEdited
        set(value) { onEdited = value }

    /**
     * While true the field rejects every edit but keeps focus and the keyboard (§7.3 step 1). The session's own
     * replacements ([replaceForModeHandoff]) pass, as iOS's programmatic `textView.text =` does.
     */
    override var isFrozen = false
    private var applyingHandoff = false
    private var revision = 0L
    private var checkpointedRevision = 0L
    private var checkpointedText = initialText
    private var appearance: Pair<Int, Float>? = null

    init {
        // A filter, not isEnabled: disabling the view would drop focus and the keyboard mid hand-off.
        view.filters = arrayOf(InputFilter { _, _, _, dest, dstart, dend ->
            if (isFrozen && !applyingHandoff) dest.subSequence(dstart, dend) else null
        })
        view.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: Editable?) { revision++; onEdited?.invoke() }
        })
    }

    private fun dp(value: Int): Int = (value * density).toInt()

    fun setAppearance(color: Int, fontSizePx: Float) {
        if (appearance == (color to fontSizePx)) return
        appearance = color to fontSizePx
        view.setTextColor(color)
        view.highlightColor = (color and 0x00ffffff) or (0x33 shl 24)
        if (Build.VERSION.SDK_INT >= 29) {
            view.textCursorDrawable?.mutate()?.setTint(color)
            view.textSelectHandle?.mutate()?.setTint(color)
            view.textSelectHandleLeft?.mutate()?.setTint(color)
            view.textSelectHandleRight?.mutate()?.setTint(color)
        }
        view.setTextSize(TypedValue.COMPLEX_UNIT_PX, fontSizePx)
    }

    fun takeText(): String = view.text.toString()

    // region DraftSourceBridge

    override val text: String get() = takeText()

    /** UTF-16 offset of the selection start, as iOS `selectedRange.location` (§7.5). */
    override val caretOffsetUTF16: Int get() = minOf(view.selectionStart, view.selectionEnd).coerceAtLeast(0)

    /** The platform undo stack is private on Android; the toolbar keeps Undo and Redo enabled, as before. */
    override val canUndo: Boolean get() = !isFrozen
    override val canRedo: Boolean get() = !isFrozen

    override fun setCaretOffsetUTF16(offset: Int) {
        val clamped = offset.coerceIn(0, view.text.length)
        view.setSelection(clamped)
        view.post { view.bringPointIntoView(view.selectionEnd) }
    }

    /**
     * A Rich Text → HTML hand-off after rich edits (§7.4 step 4): `EditText.setText` replaces the buffer and clears
     * the platform undo history (U2), which is exactly what the undoable [setText] below must never do. Not a user
     * edit: the session ignores the edit callback while it is handing off.
     */
    override fun replaceForModeHandoff(value: String, caretOffset: Int?) {
        applyingHandoff = true
        try {
            view.setText(value)
        } finally {
            applyingHandoff = false
        }
        checkpointedText = value
        checkpointedRevision = revision
        caretOffset?.let(::setCaretOffsetUTF16)
    }

    override fun restore(value: String) {
        if (isFrozen) return
        setText(value)
    }

    override fun focus() {
        // A hand-off back from Rich Text focuses before the screen redraws the field as shown and enabled.
        if (!view.isEnabled) showEditing(true)
        view.requestFocus()
        (view.context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager)
            ?.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT)
    }

    // endregion

    fun takeCheckpoint(): String? {
        if (revision == checkpointedRevision) return null
        checkpointedRevision = revision
        val value = takeText()
        if (Normalizer.normalize(value, Normalizer.Form.NFC) ==
            Normalizer.normalize(checkpointedText, Normalizer.Form.NFC)) return null
        checkpointedText = value
        return value
    }

    /** Explicit commands only. Idle/background/memory snapshots never finish composing text. */
    override fun commitComposition() {
        view.onCreateInputConnection(EditorInfo())?.finishComposingText()
    }

    fun insert(tag: String, link: String = "") {
        if (isFrozen) return
        commitComposition()
        val start = minOf(view.selectionStart, view.selectionEnd).coerceAtLeast(0)
        val end = maxOf(view.selectionStart, view.selectionEnd).coerceAtLeast(start)
        val insertion = WritingMarkup.insertion(tag, view.text, start, end, link) ?: return
        // Outside a batch: Editor's UndoInputFilter makes this one separate undoable change.
        view.text.replace(start, end, insertion.text)
        view.setSelection(start + insertion.contentOffset, start + insertion.contentOffset + insertion.contentLength)
        view.requestFocus()
        view.post { view.bringPointIntoView(view.selectionEnd) }
    }

    /** Set text is an undoable replacement, including Restore. Never call EditText.setText here. */
    fun setText(value: String) {
        commitComposition()
        view.text.replace(0, view.text.length, value)
        view.setSelection(value.length)
        view.post { view.bringPointIntoView(view.selectionEnd) }
    }

    override fun undo() { if (isFrozen) return; commitComposition(); view.onTextContextMenuItem(android.R.id.undo) }
    override fun redo() { if (isFrozen) return; commitComposition(); view.onTextContextMenuItem(android.R.id.redo) }
    fun pastePlainText() { commitComposition(); view.onTextContextMenuItem(android.R.id.pasteAsPlainText) }

    fun endEditing() {
        (view.context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager)
            .hideSoftInputFromWindow(view.windowToken, 0)
        view.clearFocus()
    }

    fun showEditing(editing: Boolean) {
        view.alpha = if (editing) 1f else 0f
        view.isEnabled = editing
        view.importantForAccessibility = if (editing) View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
            else View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }
}
