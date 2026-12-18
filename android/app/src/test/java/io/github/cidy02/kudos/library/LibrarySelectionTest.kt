package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.core.model.SavedWork
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LibrarySelectionTest {
    @Test
    fun toggleAddsWhenMissing() {
        val next = LibrarySelection.toggle(emptySet(), "w1")
        assertEquals(setOf("w1"), next)
        assertTrue(LibrarySelection.isSelected(next, "w1"))
    }

    @Test
    fun toggleRemovesWhenPresent() {
        val next = LibrarySelection.toggle(setOf("w1", "w2"), "w1")
        assertEquals(setOf("w2"), next)
        assertFalse(LibrarySelection.isSelected(next, "w1"))
    }

    @Test
    fun selectOnlyReplacesSet() {
        assertEquals(setOf("w9"), LibrarySelection.selectOnly("w9"))
    }

    /** iOS `selectedWorks`: a bulk action reaches only rows still on screen (audits A5-5, A5-6). */
    @Test
    fun aRowAFilterHidesLeavesTheSelection() {
        val selected = setOf("complete", "wip")
        assertEquals(setOf("wip"), LibrarySelection.visible(selected, setOf("wip", "other")))
        assertTrue(LibrarySelection.visible(selected, emptySet()).isEmpty())
        // Nothing hidden: the same set, so nothing is rewritten.
        assertTrue(LibrarySelection.visible(selected, setOf("complete", "wip", "other")) === selected)
    }

    @Test
    fun clearEmptiesSelection() {
        assertTrue(LibrarySelection.clear().isEmpty())
    }

    /** iOS `T609ConcealedBulkTests.selectionKeepsOnlyUncoveredWorks`: covered works are drawn, never selected. */
    @Test
    fun selectionKeepsOnlyUncoveredWorks() {
        val general = SavedWork(id = "general", title = "General", author = "A")
        val obscured = SavedWork(id = "obscured", title = "Explicit", author = "A")
        val hidden = SavedWork(id = "hidden", title = "Mature", author = "A")
        val items = listOf(
            LibraryDisplayItem(LibraryWorkListItem(general)),
            LibraryDisplayItem(LibraryWorkListItem(obscured), LibraryPrivacyVisibility.Obscured),
            LibraryDisplayItem(LibraryWorkListItem(hidden), LibraryPrivacyVisibility.Hidden)
        )
        assertEquals(setOf("general"), LibrarySelection.selectableIds(items))
        assertEquals(3, LibrarySelection.selectableIds(items.map { it.copy(privacyVisibility = LibraryPrivacyVisibility.Visible) }).size)
    }

    /** iOS `libraryHeaderLink` / `WorkSelectionTitle.count` and the select-mode toolbar toggle. */
    @Test
    fun selectModeCopyMatchesIOS() {
        assertEquals("1 of 2 selected", LibrarySelection.countLine(1, 2))
        assertEquals("0 of 0 selected", LibrarySelection.countLine(0, 0))
        assertEquals("Show Detailed List", LibrarySelection.listToggleTitle(showsList = false))
        assertEquals("Show Carousels", LibrarySelection.listToggleTitle(showsList = true))
    }
}
