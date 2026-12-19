package io.github.cidy02.kudos.writing.rich

/**
 * The Rich Text beta flag (iOS `RichEditorFeatureFlag` in `Features/Writing/RichEditorWebView.swift`). The value is
 * device-local and off by default; it is stored by
 * [io.github.cidy02.kudos.data.preferences.SettingsRepository.experimentalRichTextEditorEnabled].
 */
object RichEditorFeatureFlag {
    const val STORAGE_KEY = "experimentalRichTextEditorEnabled"

    /** The Rich Text / HTML switch appears only when the flag is on and the field is the chapter text (`content`). */
    fun showsRichTextSwitch(field: String, enabled: Boolean): Boolean = enabled && field == "content"
}
