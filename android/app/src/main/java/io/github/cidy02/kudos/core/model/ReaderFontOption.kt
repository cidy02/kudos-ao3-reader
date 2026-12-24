package io.github.cidy02.kudos.core.model

/**
 * One row of the reader font picker. Built-in rows are the font families Android really has
 * (READ-14); imported fonts use [CustomFont.selectionId] (`custom:<fileName>`).
 *
 * [id] is what a tap on the row stores when the stored font is not one of [coversIds]. A row
 * covers every iOS built-in id that Android renders with the same face, so a font chosen on an
 * iPhone (say `palatino`) shows its Android row as chosen, and a tap on that row keeps the
 * stored id as iOS wrote it (see [idToStore]).
 */
data class ReaderFontOption(
    val id: String,
    val name: String,
    val isCustom: Boolean = false,
    val coversIds: Set<String> = setOf(id)
) {
    fun isChosen(storedId: String): Boolean = storedId in coversIds

    /** The id a tap stores: the stored one when this row already covers it, else [id]. */
    fun idToStore(storedId: String): String = if (isChosen(storedId)) storedId else id
}

object ReaderFontCatalog {
    /**
     * iOS `ReaderFontOption.builtIns` ids and names, in iOS order. These are the stored
     * `readerFontID` values that backup and sync carry (`BackupValidator` keeps exactly this
     * set); Android never rewrites one of them unless the reader picks another row.
     */
    val appleBuiltIns: List<ReaderFontOption> = listOf(
        ReaderFontOption(id = "system", name = "System"),
        ReaderFontOption(id = "nyserif", name = "New York"),
        ReaderFontOption(id = "georgia", name = "Georgia"),
        ReaderFontOption(id = "palatino", name = "Palatino"),
        ReaderFontOption(id = "times", name = "Times New Roman"),
        ReaderFontOption(id = "helvetica", name = "Helvetica Neue"),
        ReaderFontOption(id = "avenir", name = "Avenir"),
        ReaderFontOption(id = "menlo", name = "Menlo")
    )

    /** Same set as backup-normalized built-in readerFontID values. */
    val builtInIds: Set<String> = appleBuiltIns.map { it.id }.toSet()

    /**
     * The CSS generic family Android renders for each iOS built-in id. Apple's named fonts are
     * not on Android, so each reads as the generic family it belongs to. "System" is iOS's
     * system UI font (`-apple-system, system-ui, sans-serif`), which on Android is the system
     * sans-serif.
     */
    val androidFamilyById: Map<String, String> = mapOf(
        "system" to "sans-serif",
        "nyserif" to "serif", "georgia" to "serif", "palatino" to "serif", "times" to "serif",
        "helvetica" to "sans-serif", "avenir" to "sans-serif",
        "menlo" to "monospace"
    )

    /**
     * The picker's built-in rows, named for what Android shows. A row picked while the stored
     * font is in another family stores the first iOS id of its own family, in iOS order.
     */
    val builtIns: List<ReaderFontOption> = listOf(
        ReaderFontOption(id = "system", name = "System"),
        ReaderFontOption(
            id = "nyserif", name = "Serif",
            coversIds = setOf("nyserif", "georgia", "palatino", "times")
        ),
        ReaderFontOption(id = "helvetica", name = "Sans Serif", coversIds = setOf("helvetica", "avenir")),
        ReaderFontOption(id = "menlo", name = "Monospace")
    )

    /** Android-only footnote under the font list: which Apple fonts read as which row. */
    const val ANDROID_FONTS_FOOTNOTE: String =
        "Android doesn't have Apple's fonts, so New York, Georgia, Palatino and Times New Roman " +
            "show as Serif, Helvetica Neue and Avenir as Sans Serif, and Menlo as Monospace."

    fun options(customFonts: List<CustomFont>): List<ReaderFontOption> {
        val imported = customFonts.map { font ->
            ReaderFontOption(
                id = font.selectionId,
                name = font.name.ifBlank { font.fileName },
                isCustom = true
            )
        }
        return builtIns + imported
    }

    /**
     * iOS `ReaderFontOption.current(id:customFonts:).name`, with Android's row names; an id no
     * longer present reads as System.
     */
    fun name(id: String, customFonts: List<CustomFont>): String =
        options(customFonts).firstOrNull { it.isChosen(id) }?.name ?: builtIns.first().name
}
