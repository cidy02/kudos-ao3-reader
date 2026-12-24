package io.github.cidy02.kudos.core.model

import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * READ-14: the picker names only faces Android has, and keeps iOS's stored ids. Mirrors iOS
 * `ReaderFontOption.builtIns` (Features/Reader/ReaderStyle.swift) for the ids and
 * `ReaderFontOption.current(id:customFonts:)` for the System fallback.
 */
class ReaderFontHonestNamesTest {
    private val appleNames = listOf("New York", "Georgia", "Palatino", "Times New Roman",
        "Helvetica Neue", "Avenir", "Menlo")

    @Test fun storedIdsAreExactlyTheOnesIosWritesInIosOrder() {
        assertEquals(listOf("system", "nyserif", "georgia", "palatino", "times", "helvetica", "avenir", "menlo"),
            ReaderFontCatalog.appleBuiltIns.map { it.id })
        assertEquals(ReaderFontCatalog.appleBuiltIns.map { it.id }.toSet(), ReaderFontCatalog.builtInIds)
        assertEquals(ReaderFontCatalog.builtInIds, ReaderFontCatalog.androidFamilyById.keys)
    }

    @Test fun rowsAreAndroidFamiliesAndNoneClaimsAnAppleFont() {
        val rows = ReaderFontCatalog.options(emptyList())
        assertEquals(listOf("System", "Serif", "Sans Serif", "Monospace"), rows.map { it.name })
        assertTrue(rows.none { it.name in appleNames })
        // Every row stores an id iOS knows, and each iOS id belongs to exactly one row.
        assertTrue(rows.all { it.id in ReaderFontCatalog.builtInIds && it.coversIds.all(ReaderFontCatalog.builtInIds::contains) })
        ReaderFontCatalog.builtInIds.forEach { id -> assertEquals(id, 1, rows.count { it.isChosen(id) }) }
        // Rows in one family render the same face; the catalog says which face each row is.
        rows.forEach { row ->
            assertEquals(row.name, 1, row.coversIds.map { ReaderFontCatalog.androidFamilyById.getValue(it) }.toSet().size)
        }
    }

    @Test fun anIdFromAnIphoneIsShownByItsFamilyAndATapOnThatRowKeepsIt() {
        val serif = ReaderFontCatalog.builtIns.single { it.name == "Serif" }
        val sans = ReaderFontCatalog.builtIns.single { it.name == "Sans Serif" }
        val mono = ReaderFontCatalog.builtIns.single { it.name == "Monospace" }
        val system = ReaderFontCatalog.builtIns.single { it.name == "System" }
        for (id in listOf("nyserif", "georgia", "palatino", "times")) {
            assertTrue(serif.isChosen(id))
            assertEquals(id, serif.idToStore(id))
            assertEquals("Serif", ReaderFontCatalog.name(id, emptyList()))
        }
        assertEquals("avenir", sans.idToStore("avenir"))
        assertEquals("Sans Serif", ReaderFontCatalog.name("avenir", emptyList()))
        assertEquals("Monospace", ReaderFontCatalog.name("menlo", emptyList()))
        // From another family, a row stores the first iOS id of its own family.
        assertEquals("nyserif", serif.idToStore("menlo"))
        assertEquals("helvetica", sans.idToStore("palatino"))
        assertEquals("menlo", mono.idToStore("system"))
        assertEquals("system", system.idToStore("avenir"))
        assertFalse(system.isChosen("helvetica"))
    }

    @Test fun importedFontsKeepTheirOwnNameAndId() {
        val font = CustomFont(name = "Literata", fileName = "abc.ttf", dateAdded = Instant.EPOCH)
        val options = ReaderFontCatalog.options(listOf(font))
        assertEquals(font.selectionId, options.last().id)
        assertTrue(options.last().isCustom)
        assertEquals(font.selectionId, options.last().idToStore("georgia"))
        assertEquals("Literata", ReaderFontCatalog.name(font.selectionId, listOf(font)))
        assertEquals(1, options.count { it.isChosen(font.selectionId) })
    }

    @Test fun theFootnoteNamesEveryAppleFontAndTheRowItReadsAs() {
        val note = ReaderFontCatalog.ANDROID_FONTS_FOOTNOTE
        appleNames.forEach { assertTrue(it, note.contains(it)) }
        listOf("Serif", "Sans Serif", "Monospace").forEach { assertTrue(it, note.contains(it)) }
    }
}
