package io.github.cidy02.kudos.reader.speech.kokoro

import io.github.cidy02.kudos.reader.speech.KokoroPronunciationStore
import io.github.cidy02.kudos.reader.speech.PronunciationCorrections
import java.security.MessageDigest

/**
 * Pronunciation corrections as the phonemizer's custom lexicon (READ-8).
 *
 * iOS: `CoreMLKokoroTTSService` calls `KokoroPronunciationStore.resolved()` once per playback and
 * hands the merged map to `KokoroAneManager.setEnglishCustomLexicon`; the phonemizer consults it
 * before anything else, exact spelling first. Values go in verbatim (the user's IPA), keys keep
 * their case (`Anna` and `anna` are different corrections). The revision token keys iOS's phoneme
 * cache, so an edited value is never served from a stale cache.
 *
 * Merge order is iOS `lexicon(fandom:workID:)`: work beats fandom beats global. Note that iOS
 * playback passes **neither** (global only), while Android's current sherpa path passes the
 * reader's fandom and work (`KokoroTTSController.setPronunciationScope`). [resolve] takes both as
 * optional so the engine adapter chooses; pass `null`s for iOS behaviour. See the KOKORO-G2P note.
 */
object KokoroCustomLexicon {
    class Resolved(val lexicon: Map<String, String>, val revision: String)

    fun resolve(corrections: PronunciationCorrections, fandom: String? = null, workID: String? = null): Resolved {
        val merged = corrections.lexicon(fandom, workID)
        return Resolved(merged, revision(merged))
    }

    /** Reads the store; an unreadable file reads as no corrections, as iOS playback's `load()` does. */
    fun resolve(store: KokoroPronunciationStore, fandom: String? = null, workID: String? = null): Resolved {
        val corrections = runCatching { store.load().corrections() }.getOrElse { PronunciationCorrections() }
        return resolve(corrections, fandom, workID)
    }

    /**
     * iOS `KokoroPronunciationStore.resolved`: SHA-256 over keys **and** values, sorted by key,
     * key and value joined by U+001F and entries by U+001E, as lower-case hex. Keys are sorted by
     * code point; Swift sorts by Unicode scalar too, so plain-text keys give iOS's token.
     */
    fun revision(lexicon: Map<String, String>): String {
        val joined = lexicon.entries
            .sortedWith { a, b -> compareCodePoints(a.key, b.key) }
            .joinToString("\u001E") { "${it.key}\u001F${it.value}" }
        val digest = MessageDigest.getInstance("SHA-256").digest(joined.toByteArray(Charsets.UTF_8))
        val hex = "0123456789abcdef"
        return buildString(digest.size * 2) {
            for (byte in digest) {
                append(hex[(byte.toInt() shr 4) and 0xF])
                append(hex[byte.toInt() and 0xF])
            }
        }
    }

    private fun compareCodePoints(a: String, b: String): Int {
        var i = 0
        var j = 0
        while (i < a.length && j < b.length) {
            val x = a.codePointAt(i)
            val y = b.codePointAt(j)
            if (x != y) return x.compareTo(y)
            i += Character.charCount(x)
            j += Character.charCount(y)
        }
        return (a.length - i).compareTo(b.length - j)
    }
}
