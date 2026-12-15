package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * ARPABET (CMUdict phones with stress digits) to Misaki's American phoneme shorthand.
 *
 * Android only. iOS's G2P model emits Misaki phonemes directly; the permissive model Android uses
 * for out-of-vocabulary words (`cisco-ai/mini-bart-g2p`, Apache-2.0) emits ARPABET such as
 * `HH AH0 L OW1`, so its output is mapped here before it reaches Kokoro.
 *
 * The table follows Misaki's own phoneme notes (`EN_PHONES.md`, Apache-2.0) and its espeak
 * mapping (`ɚ` becomes `əɹ`, `tʃ`/`dʒ` become `ʧ`/`ʤ`, diphthongs become `A I O W Y`):
 * - stress goes immediately before the vowel, as Misaki writes it (`wˈɑnt`, never `ˈwɑnt`);
 *   `1` is `ˈ`, `2` is `ˌ`, `0` or no digit is unmarked;
 * - `AH` is `ʌ` when stressed and `ə` when not; `ER` is `ɜɹ` when stressed and `əɹ` when not;
 * - a few non-CMUdict ARPABET phones that G2P models sometimes emit are accepted (`AX`, `AXR`,
 *   `IX`, `UX`, `DX`, `EL`, `EM`, `EN`, `NX`, `WH`).
 *
 * Not modelled: American flapping of intervocalic `t` (Misaki's lexicon writes `bˈʌɾəɹ`, this
 * map gives `bˈʌtəɹ`) and Misaki's reduced `ᵻ` in unstressed suffixes. Both are listening
 * questions for out-of-vocabulary words only; see the KOKORO-G2P review note.
 */
object ArpabetToMisaki {
    /**
     * Converts whitespace-separated ARPABET phones. Returns `null` when the input is empty or
     * holds a phone this table does not know, so the caller treats the word as unresolved rather
     * than speaking part of it.
     */
    fun convert(arpabet: String): String? {
        val phones = arpabet.trim().split(Regex("[\\s]+")).filter { it.isNotEmpty() }
        if (phones.isEmpty()) return null
        val out = StringBuilder()
        for (phone in phones) {
            out.append(phone(phone) ?: return null)
        }
        return out.toString().ifEmpty { null }
    }

    /**
     * The same, one phone per element: [MiniBartG2P]'s tokenizer output. (KOKORO-ENGINE had its own
     * `ArpabetToMisaki` taking a list; KOKORO-JOIN kept this one and added this overload.)
     */
    fun convert(phones: List<String>): String? = convert(phones.joinToString(" "))

    /** One phone, upper- or lower-case, with an optional stress digit. */
    fun phone(phone: String): String? {
        val upper = phone.uppercase()
        val digit = upper.lastOrNull()?.takeIf { it in '0'..'2' }
        val base = if (digit != null) upper.dropLast(1) else upper
        // A stress digit on a consonant (`EL0` from some models) carries nothing: ignore it.
        consonants[base]?.let { return it }
        val stressed = digit == '1' || digit == '2'
        val vowel = when (base) {
            "AH" -> if (stressed) "ʌ" else "ə"
            "ER" -> if (stressed) "ɜɹ" else "əɹ"
            else -> vowels[base] ?: return null
        }
        val mark = when (digit) {
            '1' -> "ˈ"
            '2' -> "ˌ"
            else -> ""
        }
        return mark + vowel
    }

    private val vowels = mapOf(
        "AA" to "ɑ", "AE" to "æ", "AO" to "ɔ", "AW" to "W", "AY" to "I", "EH" to "ɛ", "EY" to "A",
        "IH" to "ɪ", "IY" to "i", "OW" to "O", "OY" to "Y", "UH" to "ʊ", "UW" to "u",
        "AX" to "ə", "AXR" to "əɹ", "IX" to "ᵻ", "UX" to "u"
    )

    private val consonants = mapOf(
        "B" to "b", "CH" to "ʧ", "D" to "d", "DH" to "ð", "F" to "f", "G" to "ɡ", "HH" to "h",
        "JH" to "ʤ", "K" to "k", "L" to "l", "M" to "m", "N" to "n", "NG" to "ŋ", "P" to "p",
        "R" to "ɹ", "S" to "s", "SH" to "ʃ", "T" to "t", "TH" to "θ", "V" to "v", "W" to "w",
        "Y" to "j", "Z" to "z", "ZH" to "ʒ",
        "DX" to "ɾ", "EL" to "ᵊl", "EM" to "ᵊm", "EN" to "ᵊn", "NX" to "n", "WH" to "w"
    )
}
