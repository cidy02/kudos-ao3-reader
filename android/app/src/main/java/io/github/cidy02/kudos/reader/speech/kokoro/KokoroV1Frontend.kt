package io.github.cidy02.kudos.reader.speech.kokoro

import java.io.File

/**
 * Where the English frontend joins the engine. KOKORO-G2P builds `KokoroEnglishPhonemizer`
 * (Misaki lexicon from the pack's `lexicon/`, then its `KokoroG2PFallback` for words outside it);
 * once both packages have landed, this returns it wrapped as a [KokoroPhonemizer], for example
 * `KokoroPhonemizer { text -> english.phonemize(text) }`, with the fallback backed by
 * [MiniBartG2P] when the pack carries `g2p/` files.
 *
 * Until then it returns null, and [KokoroV1TTSController] reports the engine unavailable, so
 * Automatic reads with the device's voice rather than with a frontend that does not exist.
 */
object KokoroV1Frontend {
    @Suppress("UNUSED_PARAMETER")
    fun create(packDirectory: File, manifest: KokoroV1Pack.Manifest): KokoroPhonemizer? = null
}
