package io.github.cidy02.kudos.network.ao3.writing.recovery

import java.nio.file.Path
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.withContext

/** One writer per field session. iOS semantics: discard late old calls, retry newest received text. */
class WritingRecoveryWriter(
    private val store: WritingTextRecovery,
    private val url: Path,
    private val original: String,
) {
    private var originalDigest: String? = null
    private var lastWrittenSequence = 0
    private var newest: Pair<String, Int>? = null

    // Like iOS, failed writes retry only on a subsequent call; the caller surfaces the error.
    suspend fun write(text: String, sequence: Int): Boolean = withContext(writingRecoveryIO) {
        if (sequence > (newest?.second ?: 0)) newest = text to sequence
        val pending = newest ?: return@withContext false
        if (pending.second <= lastWrittenSequence) return@withContext false
        val digest = originalDigest ?: WritingTextRecovery.digest(original).also { originalDigest = it }
        store.saveDigest(pending.first, digest, url)
        lastWrittenSequence = pending.second
        true
    }

    /**
     * §7.11: the text a failed switch check would have left, and the candidate it would have produced, saved as two
     * recovery copies beside this session's file. iOS `WritingRecoveryWriter.writeSwitchCheckMismatch`.
     */
    suspend fun writeSwitchCheckMismatch(leavingText: String, candidateText: String): Pair<Path, Path> =
        withContext(writingRecoveryIO) {
            val digest = originalDigest ?: WritingTextRecovery.digest(original).also { originalDigest = it }
            val keyPrefix = url.fileName.toString().substringBefore('.').ifEmpty { "mismatch" }
            fun mismatchURL(kind: String): Path = url.resolveSibling(
                "$keyPrefix.mismatch-${UUID.randomUUID().toString().uppercase(Locale.ROOT)}-$kind.json"
            )
            val leavingURL = mismatchURL("leaving")
            val candidateURL = mismatchURL("candidate")
            store.saveDigest(leavingText, digest, leavingURL)
            store.saveDigest(candidateText, digest, candidateURL)
            leavingURL to candidateURL
        }
}
