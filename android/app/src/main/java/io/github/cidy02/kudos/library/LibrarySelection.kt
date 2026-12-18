package io.github.cidy02.kudos.library

/**
 * Pure helpers for Library multi-select. Selection is an in-memory set of work ids
 * owned by [LibraryViewModel]; these keep toggle/enter/exit logic unit-testable.
 */
object LibrarySelection {
    fun toggle(selectedIds: Set<String>, workId: String): Set<String> {
        return if (workId in selectedIds) selectedIds - workId else selectedIds + workId
    }

    fun selectOnly(workId: String): Set<String> = setOf(workId)

    fun clear(): Set<String> = emptySet()

    fun isSelected(selectedIds: Set<String>, workId: String): Boolean = workId in selectedIds

    /**
     * The selection a bulk action may act on: only rows still on screen (iOS `selectedWorks`).
     * Returns [selectedIds] itself when nothing is hidden.
     */
    fun visible(selectedIds: Set<String>, shownIds: Set<String>): Set<String> =
        if (shownIds.containsAll(selectedIds)) selectedIds else selectedIds.intersect(shownIds)

    /**
     * The works Library's Select may act on: those Hide Mature does not cover (iOS
     * `LibraryWorkSwipePrivacy.actionableWorks`, whose `allowsSelection` guards every toggle).
     */
    fun selectableIds(items: List<LibraryDisplayItem>): Set<String> =
        items.filter { it.privacyVisibility == LibraryPrivacyVisibility.Visible }
            .mapTo(linkedSetOf()) { it.item.work.id }

    /** iOS `WorkSelectionTitle.count(selected:of:)`. */
    fun countLine(selected: Int, of: Int): String = "$selected of $of selected"

    /** iOS's select-mode toolbar toggle: what it offers next. */
    fun listToggleTitle(showsList: Boolean): String = if (showsList) "Show Carousels" else "Show Detailed List"
}
