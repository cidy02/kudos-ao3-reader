package io.github.cidy02.kudos.reader.speech

import org.readium.r2.shared.publication.Locator

/** iOS ReaderSpeechSkip: chapter means a spine resource, including front/back matter. */
internal object ReaderSpeechSkip {
    /** Where a chapter skip counts from: a 0-based spine index and the 1-based page within it. */
    data class Origin(val spineIndex: Int, val page: Int)

    /**
     * iOS `ReaderSpeechSkip.origin`, one rule for ⏭ and ⏮. While the voice plays
     * ([followsSpeech]) it counts from the speech position: the page follows the voice only
     * once the new chapter is heard, so right after a skip the visible chapter is stale and
     * counting from it skipped the same chapter again. Paused or stopped, it counts from the
     * page the reader is looking at, so ⏭ after browsing ahead never jumps backwards. When the
     * speech chapter is used and differs from the visible one, the page is taken as 1.
     */
    fun origin(followsSpeech: Boolean, speechSpineIndex: Int?, visibleSpineIndex: Int?, visiblePage: Int): Origin? {
        if (visibleSpineIndex == null) return speechSpineIndex?.let { Origin(it, 1) }
        if (followsSpeech && speechSpineIndex != null && speechSpineIndex != visibleSpineIndex) {
            return Origin(speechSpineIndex, 1)
        }
        return Origin(visibleSpineIndex, visiblePage.coerceAtLeast(1))
    }

    fun target(positions: List<List<Locator>>, origin: Origin, forward: Boolean): Locator? =
        target(positions, origin.spineIndex, origin.page, forward)

    fun target(positions: List<List<Locator>>, spineIndex: Int, page: Int, forward: Boolean): Locator? {
        if (spineIndex !in positions.indices) return null
        val target = if (forward) {
            spineIndex + 1
        } else if (page.coerceAtLeast(1) > 2) {
            spineIndex
        } else if (spineIndex > 0) {
            spineIndex - 1
        } else if (page > 1) {
            spineIndex
        } else return null
        return positions.getOrNull(target)?.firstOrNull()
    }
}
