package io.github.cidy02.kudos.reader

import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.readium.r2.shared.publication.Publication

/**
 * The chapter's end note (iOS `ReaderChapterEndFacts.endNote(fromChapterXHTML:)`), read from the
 * EPUB's own spine item off the main thread and cached per spine item for this publication.
 * Null while loading, for an oversized item, and when the chapter has no end note.
 */
@Composable
fun rememberChapterEndNote(publication: Publication, spineIndex: Int): String? {
    val cache = remember(publication) { mutableStateMapOf<Int, ReaderEndNoteLoad>() }
    val note = produceState(initialValue = cache[spineIndex]?.text, publication, spineIndex) {
        // The state outlives a key change: never show the previous chapter's note here.
        value = cache[spineIndex]?.text
        if (cache.containsKey(spineIndex)) return@produceState
        val loaded = withContext(Dispatchers.IO) { loadEndNote(publication, spineIndex) }
        cache[spineIndex] = ReaderEndNoteLoad(loaded)
        value = loaded
    }
    return note.value
}

/** A finished lookup, so a chapter with no note is not read again. */
data class ReaderEndNoteLoad(val text: String?)

private suspend fun loadEndNote(publication: Publication, spineIndex: Int): String? {
    val link = publication.readingOrder.getOrNull(spineIndex) ?: return null
    val resource = publication.get(link) ?: return null
    return try {
        val bytes = resource.read().getOrNull() ?: return null
        if (bytes.size > ReaderChapterEndFacts.MAX_NOTE_SOURCE_BYTES) return null
        ReaderChapterEndFacts.endNote(bytes.decodeToString())
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        null
    } finally {
        resource.close()
    }
}
