package io.github.cidy02.kudos.writing.rich

import android.util.Log
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.JsonObject

/**
 * Pairs each native → page call with its reply by id, and turns everything else the page posts into events
 * (§7.2, Android transport). Pure Kotlin, so the protocol is unit-tested without a WebView; [RichEditorHost] gives it
 * the `postWebMessage` sender and feeds it every `kudosNative` message.
 *
 * The timeout covers the whole call, as iOS's `RichEditorTimeoutRace` does: a page that never answers can't hang a
 * hand-off. Main-thread confined, like the host.
 */
internal class RichEditorCallRouter(private val post: (String) -> Unit) {
    private var nextId = 0L
    private val pending = LinkedHashMap<Long, CompletableDeferred<RichEditorReply>>()

    val inFlight: Int get() = pending.size

    suspend fun <T> perform(call: RichEditorBridgeCall, serializer: KSerializer<T>): T {
        val id = ++nextId
        val reply = CompletableDeferred<RichEditorReply>()
        pending[id] = reply
        try {
            val answered = withTimeoutOrNull(call.timeoutMillis) {
                post(call.webMessage(id))
                reply.await()
            } ?: throw RichEditorBridgeError.Timeout(call.name, call.timeoutMillis)
            return decodeRichEditorResult(serializer, answered, call.name)
        } finally {
            pending.remove(id)
        }
    }

    /**
     * Handles one message from the page: a reply completes its call and returns null; an event is returned. A message
     * that is neither, or a malformed event, is logged and dropped (iOS logs and ignores it too).
     */
    fun receive(message: String): RichEditorEvent? {
        val element = runCatching { RichEditorBridgeJson.parseToJsonElement(message) }.getOrNull() as? JsonObject
        if (element == null) {
            log("Ignored a bridge message that is not a JSON object")
            return null
        }
        parseRichEditorReply(element)?.let { reply ->
            pending[reply.id]?.complete(reply)
            return null
        }
        return try {
            RichEditorEvent.decode(element)
        } catch (error: RichEditorBridgeError) {
            log("Ignored malformed editor bridge event: ${error.message}")
            null
        }
    }

    /** Fails every call waiting for a reply (process death, teardown, a failed page load). */
    fun failAll(error: Throwable) {
        val waiting = pending.values.toList()
        pending.clear()
        waiting.forEach { it.completeExceptionally(error) }
    }

    private fun log(message: String) {
        runCatching { Log.i("KudosRichEditor", message) }
    }
}
