package io.github.cidy02.kudos.reader.speech.kokoro

import java.io.File
import java.io.IOException
import java.util.concurrent.ExecutionException
import java.util.concurrent.Future
import java.util.concurrent.FutureTask

/**
 * Where the English frontend joins the engine (KOKORO-JOIN): KOKORO-G2P's
 * [KokoroEnglishPhonemizer] over the installed pack's Misaki lexicons, as a [KokoroPhonemizer].
 *
 * iOS: FluidAudio `KokoroAneManager.ensureEnglishPhonemizer` (vocab → allowed tokens and
 * punctuation, lexicon cache → the two maps) and `phonemes(for:)`.
 *
 * - The lexicon is Misaki's `us_gold.json` over `us_silver.json` from the pack's `lexicon/`,
 *   filtered to the model's vocabulary ([KokoroLexicon.filteredTo]). It is read on a background
 *   thread, once per installed pack ([KokoroV1LexiconCache]), never on the caller's thread:
 *   [create] runs where the engine is opened, which can be the main thread.
 * - The out-of-vocabulary fallback is [MiniBartG2P] only when the pack lists `g2p/` files
 *   ([KokoroV1G2P]); otherwise there is none, and an unknown word is skipped (see
 *   docs/android/parity-reviews/KOKORO-JOIN.md).
 * - No `us_gold.json` in the pack: null, and the engine reports itself unavailable.
 */
object KokoroV1Frontend {
    const val GOLD_LEXICON = "us_gold.json"
    const val SILVER_LEXICON = "us_silver.json"

    fun create(packDirectory: File, manifest: KokoroV1Pack.Manifest): KokoroPhonemizer? =
        create(packDirectory, manifest, KokoroV1LexiconCache.shared, KokoroV1G2P::openMiniBart)

    internal fun create(
        packDirectory: File,
        manifest: KokoroV1Pack.Manifest,
        cache: KokoroV1LexiconCache,
        openG2P: (File, List<String>) -> MiniBartG2P?
    ): KokoroV1EnglishFrontend? {
        fun lexicon(name: String): String? = manifest.lexicons.firstOrNull { it.substringAfterLast('/') == name }
        val goldPath = lexicon(GOLD_LEXICON) ?: return null
        val gold = File(packDirectory, goldPath).takeIf { it.isFile } ?: return null
        val silverPath = lexicon(SILVER_LEXICON)?.takeIf { File(packDirectory, it).isFile }
        val silver = silverPath?.let { File(packDirectory, it) }
        // The vocabulary is a few KB; the lexicon (about 180k entries a map) is what waits.
        val symbols = KokoroVocab.parse(File(packDirectory, manifest.vocab).readText()).symbols
        val key = KokoroV1LexiconCache.Key(
            directory = packDirectory.absolutePath,
            tag = manifest.tag,
            files = listOfNotNull(goldPath, silverPath).map { "$it:${manifest.files[it]?.sha256.orEmpty()}" }
        )
        val lexicon = cache.load(key) { KokoroLexicon.fromMisaki(gold, silver).filteredTo(symbols) }
        return KokoroV1EnglishFrontend(
            lexicon = lexicon,
            fallback = KokoroV1G2P.fallback(packDirectory, manifest, openG2P),
            allowedPunctuation = KokoroEnglishPhonemizer.punctuationFromVocab(symbols)
        )
    }
}

/** The pack's lexicon could not be read, so this engine cannot speak until the pack is reinstalled. */
class KokoroV1FrontendException(message: String, cause: Throwable?) : IOException(message, cause)

/**
 * [KokoroEnglishPhonemizer] as the engine's [KokoroPhonemizer].
 *
 * - [phonemize] waits for [lexicon] on first use, which the engine does on its synthesis thread
 *   after [awaitReady]; [KokoroV1FrontendException] when it failed to load.
 * - Blank or unpronounceable text ([KokoroG2PException]) is "nothing to say": an empty string,
 *   so the piece is skipped and the reading goes on. iOS filters such stretches out before G2P
 *   (`TTSSpeechUnit.kokoroUtterances`); Android's [io.github.cidy02.kudos.reader.speech.TextChunker]
 *   does not, and a lone `* * *` must not end Read Aloud.
 * - [useCorrections] swaps the custom lexicon; a phonemizer is rebuilt only when the corrections'
 *   revision changes, as iOS keys its phoneme cache on that revision.
 *
 * Thread-safe as long as [fallback] is.
 */
class KokoroV1EnglishFrontend(
    private val lexicon: Future<KokoroLexicon>,
    private val fallback: KokoroG2PFallback?,
    private val allowedPunctuation: Set<String>
) : KokoroPhonemizer {
    private class Built(val revision: String, val phonemizer: KokoroEnglishPhonemizer)

    @Volatile private var corrections: KokoroCustomLexicon.Resolved = NO_CORRECTIONS
    @Volatile private var built: Built? = null
    private val buildLock = Any()

    override fun useCorrections(corrections: KokoroCustomLexicon.Resolved) {
        this.corrections = corrections
    }

    override fun awaitReady() {
        loadedLexicon()
    }

    override fun phonemize(text: String): String = try {
        current().phonemize(text)
    } catch (_: KokoroG2PException) {
        ""
    }

    /** The phonemizer for the corrections set now. */
    internal fun current(): KokoroEnglishPhonemizer {
        val wanted = corrections
        built?.takeIf { it.revision == wanted.revision }?.let { return it.phonemizer }
        synchronized(buildLock) {
            built?.takeIf { it.revision == wanted.revision }?.let { return it.phonemizer }
            val base = built?.phonemizer
                ?: KokoroEnglishPhonemizer(loadedLexicon(), fallback, allowedPunctuation = allowedPunctuation)
            val next = base.withCustomLexicon(wanted.lexicon)
            built = Built(wanted.revision, next)
            return next
        }
    }

    private fun loadedLexicon(): KokoroLexicon = try {
        lexicon.get()
    } catch (e: ExecutionException) {
        throw KokoroV1FrontendException("The voice pack's lexicon could not be read.", e.cause ?: e)
    }

    private companion object {
        val NO_CORRECTIONS = KokoroCustomLexicon.Resolved(emptyMap(), KokoroCustomLexicon.revision(emptyMap()))
    }
}

/**
 * The Misaki lexicon, loaded once per installed pack and shared by every engine the process opens
 * (the reader's and Settings' sample each open one). iOS keeps the same kind of process-wide cache
 * (FluidAudio `LexiconAssetCache`).
 *
 * The key is the pack folder, its tag, and the lexicon files' SHA-256 from the verified manifest,
 * so a reinstall of another pack loads again and a reopen of the same one does not. Only the
 * latest pack is held. A load that failed is tried again on the next request.
 */
class KokoroV1LexiconCache(
    private val start: (Runnable) -> Unit = { task ->
        Thread(task, "KokoroV1Lexicon").apply { isDaemon = true }.start()
    }
) {
    data class Key(val directory: String, val tag: String, val files: List<String>)

    private var key: Key? = null
    private var task: FutureTask<KokoroLexicon>? = null

    @Synchronized
    fun load(key: Key, loader: () -> KokoroLexicon): Future<KokoroLexicon> {
        val held = task
        if (held != null && key == this.key && !held.failed()) return held
        val next = FutureTask(loader)
        this.key = key
        task = next
        start(next)
        return next
    }

    private fun FutureTask<*>.failed(): Boolean =
        isCancelled || (isDone && runCatching { get() }.isFailure)

    companion object {
        val shared = KokoroV1LexiconCache()
    }
}

/**
 * The out-of-vocabulary G2P for the v1 frontend: `cisco-ai/mini-bart-g2p` through [MiniBartG2P],
 * only when the pack carries it (`manifest.g2p`). With no `g2p/` files there is no fallback, and
 * [KokoroEnglishPhonemizer] skips a word no lexicon tier or recovery knows.
 */
object KokoroV1G2P {
    /**
     * TODO(owner, KOKORO-ENGINE note): mini-bart-g2p is on Hugging Face, which this project
     * cannot reach, so its ONNX export and tokenizer were never seen here. Once a person has
     * fetched the files and checked their licence, implement [MiniBartG2P.Step] on ONNX Runtime
     * and [MiniBartG2P.Tokenizer] from the tokenizer files, and build them here from [files]
     * (paths under the pack). Until then a pack that lists `g2p/` files gets no fallback.
     */
    @Suppress("UNUSED_PARAMETER")
    fun openMiniBart(packDirectory: File, files: List<String>): MiniBartG2P? = null

    /**
     * The fallback, or null when the pack has no `g2p/` files. The model is opened on the first
     * unknown word, on the synthesis thread, not when the engine opens; a model that will not
     * open answers null for every word, which skips it.
     */
    fun fallback(
        packDirectory: File,
        manifest: KokoroV1Pack.Manifest,
        open: (File, List<String>) -> MiniBartG2P? = ::openMiniBart
    ): KokoroG2PFallback? {
        if (manifest.g2p.isEmpty()) return null
        val model by lazy { runCatching { open(packDirectory, manifest.g2p) }.getOrNull() }
        return KokoroG2PFallback { word -> model?.phonemes(word) }
    }
}
