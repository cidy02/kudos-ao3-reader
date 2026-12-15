package io.github.cidy02.kudos.reader.speech.kokoro

import io.github.cidy02.kudos.reader.speech.KokoroPronunciationStore
import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * KOKORO-JOIN: the engine's [KokoroPhonemizer] built from KOKORO-G2P's frontend over an installed
 * pack's Misaki files. Every lexicon here is invented; the model is a fake.
 */
class KokoroV1FrontendTest {
    private val pack: File = Files.createTempDirectory("kokoro-v1-join").toFile()

    @After fun cleanUp() {
        pack.deleteRecursively()
    }

    /** Each symbol the tests speak, with made-up ids. */
    private val vocabIds = linkedMapOf(
        " " to 16, "," to 3, "!" to 5, "." to 4,
        "h" to 50, "ə" to 83, "l" to 54, "ˈ" to 156, "O" to 31, "w" to 65, "ɜ" to 87, "ɹ" to 123,
        "d" to 46, "k" to 53, "u" to 63, "z" to 68, "I" to 27, "s" to 61
    )

    private fun writePack(
        gold: String? = """{"hello": "həlˈO", "world": {"DEFAULT": "wˈɜɹld", "NOUN": "wˈɜɹld"}, "zzz": "ʃʃ"}""",
        silver: String? = """{"hello": "sˈIlvəɹ", "kudos": "kˈudOz"}""",
        g2p: List<String> = emptyList(),
        tag: String = KokoroV1Pack.TAG
    ): KokoroV1Pack.Manifest {
        File(pack, "vocab.json").writeText(
            vocabIds.entries.joinToString(",", "{", "}") { (symbol, id) -> "\"$symbol\": $id" }
        )
        File(pack, "lexicon").mkdirs()
        gold?.let { File(pack, "lexicon/us_gold.json").writeText(it) }
        silver?.let { File(pack, "lexicon/us_silver.json").writeText(it) }
        return KokoroV1Pack.Manifest(
            format = KokoroV1Pack.Manifest.FORMAT,
            tag = tag,
            model = "kokoro-v1.0.int8.onnx",
            vocab = "vocab.json",
            voices = listOf("af_heart"),
            lexicons = listOf("lexicon/us_gold.json", "lexicon/us_silver.json"),
            g2p = g2p,
            files = emptyMap()
        )
    }

    /** A cache that loads at once, on the test's thread. */
    private fun inline() = KokoroV1LexiconCache { it.run() }

    private fun frontend(
        manifest: KokoroV1Pack.Manifest = writePack(),
        cache: KokoroV1LexiconCache = inline(),
        openG2P: (File, List<String>) -> MiniBartG2P? = { _, _ -> fail("no G2P expected"); null }
    ) = KokoroV1Frontend.create(pack, manifest, cache, openG2P)

    private class RecordingModel : KokoroInference {
        val calls = mutableListOf<LongArray>()
        override fun run(paddedTokens: LongArray, style: FloatArray, speed: Float): FloatArray {
            calls += paddedTokens
            return FloatArray(4) { paddedTokens.size + it.toFloat() }
        }
    }

    // region Text to PCM

    @Test fun textBecomesPhonemesThenIdsThenPcm() {
        val frontend = frontend()!!
        frontend.awaitReady()
        val vocab = KokoroVocab.parse(File(pack, "vocab.json").readText())
        val model = RecordingModel()
        val synthesizer = KokoroV1Synthesizer(vocab, frontend, model)
        val voice = KokoroVoiceStyle(FloatArray(20 * 4) { (it / 4).toFloat() }, columns = 4)

        val piece = synthesizer.pieces("Hello, world!").single()
        // Gold over silver; a POS entry reads its DEFAULT; kept punctuation is glued to its word.
        assertEquals("həlˈO, wˈɜɹld!", piece.phonemes)

        val pcm = synthesizer.synthesize(piece, voice, 1f)
        val ids = piece.phonemes.codePoints().toArray().map { vocabIds.getValue(String(Character.toChars(it))).toLong() }
        assertArrayEquals((listOf(0L) + ids + 0L).toLongArray(), model.calls.single())
        val padded = ids.size + 2
        assertArrayEquals(FloatArray(4) { padded + it.toFloat() }, pcm, 0f)
    }

    @Test fun silverAnswersWhatGoldLacks() {
        assertEquals("kˈudOz", frontend()!!.phonemize("Kudos"))
    }

    @Test fun aPackWithoutAGoldLexiconHasNoFrontend() {
        assertNull(frontend(writePack(gold = null)))
        assertNull(frontend(writePack().copy(lexicons = listOf("lexicon/us_silver.json"))))
    }

    @Test fun aPackWithoutSilverStillReads() {
        assertEquals("həlˈO", frontend(writePack(silver = null))!!.phonemize("hello"))
    }

    @Test fun blankOrUnpronounceableTextIsNothingToSay() {
        val frontend = frontend()!!
        assertEquals("", frontend.phonemize("   "))
        assertEquals("", frontend.phonemize("* * *"))
    }

    // endregion

    // region Out-of-vocabulary fallback

    /**
     * iOS `KokoroAneEnglishPhonemizerTests` "no G2P" cases: with no fallback an unknown word is
     * dropped and the rest is read. `zzz`'s only symbols are outside the vocabulary, so the
     * lexicon filter removed it (iOS `LexiconAssetCache` allowed tokens), and it is unknown too.
     */
    @Test fun withoutG2PFilesAnUnknownWordIsSkipped() {
        val frontend = frontend()!!
        assertEquals("həlˈO wˈɜɹld", frontend.phonemize("hello Zorblax world zzz"))
    }

    /** A fake mini-bart-g2p that answers `HH AY1` for any word. */
    private fun fakeMiniBart(): MiniBartG2P {
        val symbols = mapOf(3L to "HH", 4L to "AY1")
        val tokenizer = object : MiniBartG2P.Tokenizer {
            override val decoderStartId = 0L
            override val eosId = 2L
            override fun encode(word: String) = word.map { it.code.toLong() }.toLongArray()
            override fun decode(ids: LongArray) = ids.map { symbols.getValue(it) }
        }
        return MiniBartG2P(tokenizer, { _, decoder -> FloatArray(6).also { it[listOf(3, 4, 2)[decoder.size - 1]] = 1f } })
    }

    @Test fun aPackListingG2PFilesUsesMiniBartForUnknownWords() {
        val opened = mutableListOf<List<String>>()
        val frontend = frontend(writePack(g2p = listOf("g2p/model.onnx"))) { _, files ->
            opened += files
            fakeMiniBart()
        }!!
        // Opened on the first unknown word, not when the engine opened.
        assertTrue(opened.isEmpty())
        assertEquals("həlˈO hˈI", frontend.phonemize("hello Zorblax"))
        assertEquals("hˈI", frontend.phonemize("Quibble"))
        assertEquals(listOf(listOf("g2p/model.onnx")), opened)
    }

    @Test fun aG2PModelThatWillNotOpenSkipsTheWord() {
        val frontend = frontend(writePack(g2p = listOf("g2p/model.onnx"))) { _, _ -> throw IllegalStateException("bad") }!!
        assertEquals("həlˈO", frontend.phonemize("hello Zorblax"))
    }

    @Test fun theShippedBuildHasNoMiniBartRunnerYet() {
        // Until a person fetches and checks the model (KOKORO-JOIN note), a g2p/ pack reads as none.
        assertNull(KokoroV1G2P.openMiniBart(pack, listOf("g2p/model.onnx")))
        val fallback = KokoroV1G2P.fallback(pack, writePack(g2p = listOf("g2p/model.onnx")))
        assertNull(fallback!!.phonemes("zorblax"))
        assertNull(KokoroV1G2P.fallback(pack, writePack()))
    }

    // endregion

    // region Loading

    @Test fun theLexiconIsNotReadOnTheThreadThatOpensTheEngine() {
        val started = mutableListOf<Runnable>()
        val cache = KokoroV1LexiconCache { started += it }
        val frontend = frontend(cache = cache)
        assertNotNull(frontend)
        assertEquals(1, started.size) // Handed to the background thread, not yet run.
        started.single().run()
        frontend!!.awaitReady()
        assertEquals("həlˈO", frontend.phonemize("hello"))
    }

    @Test fun theLexiconLoadsOncePerInstalledPack() {
        val cache = inline()
        var loads = 0
        val key = KokoroV1LexiconCache.Key("/pack", "tag-1", listOf("lexicon/us_gold.json:aa"))
        val first = cache.load(key) { loads++; KokoroLexicon.EMPTY }
        assertSame(first, cache.load(key) { loads++; KokoroLexicon.EMPTY })
        assertEquals(1, loads)
        // A new pack (another tag or another file) loads again.
        cache.load(key.copy(tag = "tag-2")) { loads++; KokoroLexicon.EMPTY }
        assertEquals(2, loads)
    }

    @Test fun twoEnginesOnOnePackShareOneLoad() {
        val cache = inline()
        val manifest = writePack()
        frontend(manifest, cache)!!.awaitReady()
        // A second engine (Settings' sample beside the reader) finds the lexicon already loaded:
        // a gold file that no longer parses is never read again for the same pack.
        File(pack, "lexicon/us_gold.json").writeText("{not json")
        assertEquals("həlˈO", frontend(manifest, cache)!!.phonemize("hello"))
    }

    @Test fun aLexiconThatWillNotLoadMakesTheFrontendUnavailableAndIsTriedAgain() {
        val cache = inline()
        val manifest = writePack(gold = "{not json")
        val broken = frontend(manifest, cache)!!
        try {
            broken.awaitReady()
            fail("expected KokoroV1FrontendException")
        } catch (_: KokoroV1FrontendException) {
        }
        try {
            broken.phonemize("hello")
            fail("expected KokoroV1FrontendException")
        } catch (_: KokoroV1FrontendException) {
        }
        writePack()
        assertEquals("həlˈO", frontend(manifest, cache)!!.phonemize("hello"))
    }

    // endregion

    // region Pronunciation corrections (READ-8)

    private fun store(): KokoroPronunciationStore {
        val store = KokoroPronunciationStore(File(pack, "files").apply { mkdirs() })
        store.save(
            KokoroPronunciationStore.Document(
                global = mapOf("Hermione" to "hɜɹmˈIəni", "hello" to "hˈɛlO"),
                fandoms = mapOf("Harry Potter" to mapOf("Snape" to "snˈAp", "hello" to "hˈʌlO")),
                works = mapOf("123" to mapOf("Draco" to "dɹˈAkO", "hello" to "hˈIlO"))
            )
        )
        return store
    }

    /**
     * The settings file to the phonemizer, as the v1 engine does before each reading. Mirrors iOS
     * `KokoroPronunciationStoreTests.layersMergeWithWorkWinning`; Android speaks all three layers
     * (iOS playback speaks global only; KOKORO-JOIN decision).
     */
    @Test fun correctionsFromThePronunciationSettingsReachThePhonemizer() {
        val frontend = frontend()!!
        frontend.useCorrections(KokoroCustomLexicon.resolve(store(), "Harry Potter", "123"))
        assertEquals("hɜɹmˈIəni snˈAp dɹˈAkO hˈIlO", frontend.phonemize("Hermione Snape Draco hello"))
    }

    @Test fun anotherWorkOrFandomKeepsOnlyItsOwnCorrections() {
        val frontend = frontend()!!
        frontend.useCorrections(KokoroCustomLexicon.resolve(store(), "Harry Potter", "999"))
        assertEquals("hɜɹmˈIəni snˈAp hˈʌlO", frontend.phonemize("Hermione Snape Draco hello"))
        frontend.useCorrections(KokoroCustomLexicon.resolve(store(), null, null))
        assertEquals("hɜɹmˈIəni hˈɛlO", frontend.phonemize("Hermione Snape Draco hello"))
    }

    /** iOS `KokoroPronunciationStoreTests.revisionChangesWhenAValueChanges`: the next reading speaks the edit. */
    @Test fun anEditedCorrectionIsSpokenOnTheNextReading() {
        val frontend = frontend()!!
        val store = store()
        frontend.useCorrections(KokoroCustomLexicon.resolve(store))
        val before = frontend.current()
        assertSame(before, frontend.current()) // Same revision: not rebuilt.
        store.setOverride("Hermione", "hɜɹmˈInI")
        frontend.useCorrections(KokoroCustomLexicon.resolve(store))
        assertFalse(before === frontend.current())
        assertEquals("hɜɹmˈInI", frontend.phonemize("Hermione"))
        frontend.useCorrections(KokoroCustomLexicon.resolve(KokoroPronunciationStore(File(pack, "empty"))))
        assertEquals("", frontend.phonemize("Hermione")) // No correction and not in the lexicon.
    }

    // endregion
}
