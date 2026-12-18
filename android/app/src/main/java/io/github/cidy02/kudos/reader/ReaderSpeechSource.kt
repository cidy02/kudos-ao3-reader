package io.github.cidy02.kudos.reader

import org.readium.r2.shared.publication.Locator

/**
 * One stretch Read Aloud speaks, and where it is in the book: iOS `TTSSpeechUnit`
 * (`text`, `locator`). The locator is Readium's `Content.Element.locator` for the paragraph,
 * narrowed to the stretch when the paragraph was split; null when the text has no place in
 * the book (the title fallback). [startsParagraph] is false for the second and later
 * stretches of one paragraph, which iOS reports as `onStretch` rather than `onAdvance`.
 */
data class ReaderSpeechUnit(
    val text: String,
    val locator: Locator? = null,
    val startsParagraph: Boolean = true
)

/** A paragraph is extracted only when playback is ready for it. Null means the work ended. */
fun interface ReaderSpeechSource {
    suspend fun next(): ReaderSpeechUnit?
}

/** Preserve the player's title/contents fallback only when the publication has no prose. */
internal fun ReaderSpeechSource.withFallback(paragraphs: List<String>): ReaderSpeechSource {
    var hadProse = false
    var fallback: Iterator<String>? = null
    return ReaderSpeechSource {
        val unit = if (fallback == null) next() else null
        if (unit != null) {
            hadProse = true
            unit
        } else if (hadProse) null else {
            val iterator = fallback ?: paragraphs.iterator().also { fallback = it }
            if (iterator.hasNext()) ReaderSpeechUnit(iterator.next()) else null
        }
    }
}
