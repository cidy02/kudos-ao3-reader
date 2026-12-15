package io.github.cidy02.kudos.network.ao3.writing

import org.jsoup.Jsoup
import org.jsoup.nodes.Comment
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode

/**
 * AO3's own word count, so the number a writer sees in the editor is the number AO3 prints once the chapter is
 * posted. A port of iOS `Models/AO3WordCounter.swift` (otwarchive's `lib/word_counter.rb` at 452391b6):
 * 1. text nodes only (tags, attributes and comments are not words);
 * 2. `--` becomes `—`;
 * 3. `'`, `’`, `‘` and `-` are removed, so "don't" and "well-known" are one word;
 * 4. each Han, Hiragana, Katakana or Thai character is one word;
 * 5. each other run of word characters is one word. Ruby's Unicode `[[:word:]]` is Alphabetic + marks + decimal
 *    digits + connector punctuation + Join_Control, so ZWNJ and ZWJ join a word: "a‌b" is one word and
 *    Persian "نمی‌دانم" is one word on AO3, while a joiner between two Han characters is a word of its own.
 *
 * Counted per text node, as AO3 does: `<b>foo</b>bar` is two words there too. Goldens from otwarchive's own
 * WordCounter: `editor-core/test/golden/words.golden.json` (AO3WordCounterGoldenTests runs them here too).
 * O(n) in the HTML; callers with a whole chapter run it off the main thread.
 */
object AO3WordCounter {
    /** iOS `AO3WordCounter.Breakdown`: the total and how many of its tokens came from no-space scripts. */
    data class Breakdown(val total: Int, val scriptCharacters: Int)

    fun count(html: String): Int = measure(html).total

    /**
     * Single-pass word/character count alongside how many tokens came from no-space scripts
     * (`CHARACTER_COUNT_SCRIPTS`), so unit detection does not have to re-walk the DOM.
     */
    fun measure(html: String): Breakdown {
        if (html.isEmpty()) return Breakdown(0, 0)
        val body = runCatching { Jsoup.parseBodyFragment(html).body() }.getOrNull()
            ?: return measureText(html)
        val pending = ArrayDeque<Node>()
        pending.addLast(body)
        var total = 0
        var scriptCharacters = 0
        while (pending.isNotEmpty()) {
            when (val node = pending.removeLast()) {
                is TextNode -> {
                    val measured = measureText(node.wholeText)
                    total += measured.total
                    scriptCharacters += measured.scriptCharacters
                }
                is Comment -> Unit
                else -> pending.addAll(node.childNodes())
            }
        }
        return Breakdown(total, scriptCharacters)
    }

    /** Steps 2–5 over one text node's text. */
    fun countText(text: String): Int = measureText(text).total

    /**
     * AO3's `[scripts]|((?!scripts)[[:word:]])+` over code points: a script character is a word on its own and
     * ends any run; each other run of word characters is one word.
     */
    fun measureText(text: String): Breakdown {
        val normalized = text.replace("--", "—").replace(removed, "")
        var total = 0
        var scriptCharacters = 0
        var inRun = false
        var offset = 0
        while (offset < normalized.length) {
            val point = normalized.codePointAt(offset)
            offset += Character.charCount(point)
            if (Character.UnicodeScript.of(point) in characterScripts) {
                total += 1
                scriptCharacters += 1
                inRun = false
            } else if (isWordCharacter(point)) {
                if (!inRun) total += 1
                inRun = true
            } else {
                inRun = false
            }
        }
        return Breakdown(total, scriptCharacters)
    }

    private val removed = Regex("['’‘-]")

    /** `CHARACTER_COUNT_SCRIPTS`: one word per character. */
    private val characterScripts = setOf(Character.UnicodeScript.HAN, Character.UnicodeScript.HIRAGANA,
        Character.UnicodeScript.KATAKANA, Character.UnicodeScript.THAI)

    // Ruby's word class (and the iOS ICU expression): Alphabetic + M + Nd + Pc + Join_Control.
    private fun isWordCharacter(point: Int): Boolean = Character.isAlphabetic(point) ||
        Character.getType(point) in wordCategories || point == ZWNJ || point == ZWJ

    private val wordCategories = setOf(Character.NON_SPACING_MARK.toInt(),
        Character.COMBINING_SPACING_MARK.toInt(), Character.ENCLOSING_MARK.toInt(),
        Character.DECIMAL_DIGIT_NUMBER.toInt(), Character.CONNECTOR_PUNCTUATION.toInt())

    /** Unicode's Join_Control property is exactly these two code points (a stable, closed property). */
    private const val ZWNJ = 0x200C
    private const val ZWJ = 0x200D
}

object WritingWordCount {
    fun count(html: String): Int = AO3WordCounter.count(html)
}
