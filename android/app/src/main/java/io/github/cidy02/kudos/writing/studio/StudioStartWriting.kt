package io.github.cidy02.kudos.writing.studio

import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CancellationException

/**
 * iOS `StudioStartWritingAction` (`Studio-Start-Writing`): makes a manuscript and its first chapter on this device and
 * shows the Writing tab at once, signed in or not.
 */
object StudioStartWritingAction {
    private val lock = Any()
    private val inFlight = mutableMapOf<String, CompletableDeferred<StudioLocalDocumentTarget>>()

    /**
     * One create per store folder, so a double tap cannot write two first manuscripts: a second call while the first
     * runs gets the first one's document. [onCreated] runs once the manuscript is on disk (the tab rule's
     * `noteLocalDocumentCreated`).
     */
    suspend fun createFirstDocument(
        store: WritingDocumentStore,
        title: String = "",
        onCreated: () -> Unit = {},
    ): StudioLocalDocumentTarget {
        val key = store.root.toAbsolutePath().normalize().toString()
        val (deferred, owner) = synchronized(lock) {
            inFlight[key]?.let { it to false } ?: CompletableDeferred<StudioLocalDocumentTarget>().also {
                inFlight[key] = it
            }.let { it to true }
        }
        if (!owner) return deferred.await()
        try {
            val work = store.createWork(title)
            val chapter = store.addChapter(work.id, title = "")
            val target = StudioLocalDocumentTarget(workID = work.id, chapterID = chapter.id, title = work.title)
            synchronized(lock) { inFlight.remove(key) }
            deferred.complete(target)
            onCreated()
            return target
        } catch (error: Throwable) {
            synchronized(lock) { inFlight.remove(key) }
            deferred.completeExceptionally(
                if (error is CancellationException) CancellationException("Start Writing was cancelled") else error
            )
            throw error
        }
    }

    /** The alert's message when the store refuses (iOS `UserFacingError.message`). */
    fun errorMessage(error: Throwable): String =
        error.message?.takeIf { it.isNotBlank() } ?: "The document couldn't be created on this device."
}
