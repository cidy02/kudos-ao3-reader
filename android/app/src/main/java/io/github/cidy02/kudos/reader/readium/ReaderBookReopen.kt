package io.github.cidy02.kudos.reader.readium

import org.readium.r2.shared.publication.Locator

/**
 * READ-18 fix round 1: where the same book opens again when the end-note hide changes, and what
 * becomes of the publication it replaces.
 */
internal object ReaderReopenLocator {
    /**
     * The locator a reopen hands the new navigator. Readium 3.3.0's `currentLocator` has no text
     * (it takes `text` from the position list, which has none), so on its own it is placed by
     * progression, a fraction of the rendered chapter, and hiding or showing a trailing note
     * changes how many pages that fraction is of. With the text and CSS selector of the first
     * element on screen (`firstVisibleElementLocator()`), Readium's `loadLocator` finds that text
     * first and keeps the progression only as its fallback. That element can begin on the page
     * before, so the reader may land up to one page back, never ahead of what they read.
     */
    fun merge(current: Locator?, firstVisible: Locator?): Locator? {
        current ?: return null
        val element = firstVisible ?: return current
        if (element.text.highlight.isNullOrBlank()) return current
        if (!element.href.removeFragment().isEquivalent(current.href.removeFragment())) return current
        return current.copy(
            text = element.text,
            locations = current.locations.copy(
                otherLocations = current.locations.otherLocations + element.locations.otherLocations
            )
        )
    }
}

/**
 * READ-18 fix round 1 (review P3-3): closes each publication a reopen replaces, once nothing still
 * reads it. Read Aloud keeps playing across a reopen from the publication it started on, so a
 * replaced publication waits while speech holds one; every one left is closed when the reader
 * goes away.
 */
internal class ReplacedPublications<T : Any>(private val close: (T) -> Unit) {
    private var current: T? = null
    private val waiting = mutableListOf<T>()

    /** [next] is on screen now (its navigator has replaced the old one's). */
    fun shown(next: T, speechHoldsAPublication: Boolean) {
        val old = current
        current = next
        if (old == null || old === next) return
        if (speechHoldsAPublication) waiting += old else closeQuietly(old)
    }

    /** Speech let go: nothing reads a replaced publication any more. */
    fun speechReleased() {
        waiting.forEach { closeQuietly(it) }
        waiting.clear()
    }

    /** The reader left: everything is closed. */
    fun closeAll() {
        speechReleased()
        current?.let { closeQuietly(it) }
        current = null
    }

    private fun closeQuietly(publication: T) {
        runCatching { close(publication) }
    }
}
