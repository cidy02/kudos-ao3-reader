package io.github.cidy02.kudos.network.ao3.writing

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Test

/** Exact names and vectors from iOS KudosTests/AO3WordCounterTests.swift. */
class AO3WordCounterTests {
    @Test fun englishDropsApostrophesAndHyphensInsideWords() {
        assertEquals(5, AO3WordCounter.count("<p>It's a well-known don’t ‘quote’</p>"))
        assertEquals(2, AO3WordCounter.count("left - right"))
    }
    @Test fun aDoubleHyphenIsADashBetweenTwoWords() {
        assertEquals(2, AO3WordCounter.count("Stop--now"))
        assertEquals(2, AO3WordCounter.count("wait---no"))
    }
    @Test fun eachHanKanaOrThaiCharacterIsOneWord() {
        assertEquals(3, AO3WordCounter.count("日本語"))
        assertEquals(4, AO3WordCounter.count("ひらがな"))
        assertEquals(4, AO3WordCounter.count("カタカナ"))
        assertEquals(6, AO3WordCounter.count("สวัสดี"))
        assertEquals(2, AO3WordCounter.count("한국어 문장"))
    }
    @Test fun mixedScriptsCountEachWayInOneText() {
        assertEquals(4, AO3WordCounter.count("Hello 世界 world"))
        assertEquals(4, AO3WordCounter.count("東京でcoffee"))
    }
    @Test fun onlyTextNodesCount() {
        val html = """<p class="lead" title="three hidden words">One <em>two</em></p>""" +
            "<!-- a comment of five words --><p>three</p>"
        assertEquals(3, AO3WordCounter.count(html))
        assertEquals(2, AO3WordCounter.count("caf&eacute; &amp; tea"))
        assertEquals(2, AO3WordCounter.count("<b>foo</b>bar"))
    }
    /**
     * Ruby's `[[:word:]]`, as otwarchive's WordCounter answers it (Ruby 3.4.13): Alphabetic, marks, decimal digits,
     * `_` and the joiners ZWNJ/ZWJ. A joiner between Han characters is a word of its own, since it is not in a counted
     * script. iOS `AO3WordCounterTests.wordCharactersAreRubysWordClass`.
     */
    @Test fun wordCharactersAreRubysWordClass() {
        assertEquals(3, AO3WordCounter.count("Ⓐ Ⅷ ０"))
        assertEquals(0, AO3WordCounter.count("² ①"))
        assertEquals(1, AO3WordCounter.count("a\u200Cb"))
        assertEquals(3, AO3WordCounter.count("日\u200C本"))
    }

    /** Persian writes ZWNJ inside words: "نمی‌دانم" (I don't know) is one word on AO3 (iOS AO3WordCounter.swift). */
    @Test fun persianZeroWidthNonJoinerStaysInsideTheWord() {
        assertEquals(1, AO3WordCounter.count("نمی\u200Cدانم"))
        assertEquals(2, AO3WordCounter.count("<p>نمی\u200Cدانم چرا</p>"))
    }

    /** iOS `AO3WordCounter.measure`: the total plus how many tokens came from Han/Hiragana/Katakana/Thai. */
    @Test fun measureCountsScriptCharactersAlongsideTheTotal() {
        assertEquals(AO3WordCounter.Breakdown(total = 0, scriptCharacters = 0), AO3WordCounter.measure(""))
        assertEquals(AO3WordCounter.Breakdown(total = 4, scriptCharacters = 3), AO3WordCounter.measure("東京でcoffee"))
        assertEquals(AO3WordCounter.Breakdown(total = 3, scriptCharacters = 2), AO3WordCounter.measure("日\u200C本"))
        assertEquals(
            AO3WordCounter.Breakdown(total = 5, scriptCharacters = 3),
            AO3WordCounter.measure("<p>Stop--now</p><!-- 語 --><p><b>日本</b>語</p>"),
        )
        assertEquals(AO3WordCounter.Breakdown(total = 2, scriptCharacters = 0), AO3WordCounter.measure("well-known words"))
        assertEquals(AO3WordCounter.count("<p>Hello 世界 world</p>"), AO3WordCounter.measure("<p>Hello 世界 world</p>").total)
    }
    @Test fun digitsAndUnderscoresAreWordCharacters() {
        assertEquals(3, AO3WordCounter.count("in 2024, snake_case"))
        assertEquals(2, AO3WordCounter.count("3.5"))
    }
    @Test fun emptyAndMarkupOnlyAreZero() {
        assertEquals(0, AO3WordCounter.count(""))
        assertEquals(0, AO3WordCounter.count("<p></p><hr><br>"))
        assertEquals(0, AO3WordCounter.count("  \n\t "))
    }
    @Test fun theEditorCountIsAO3s() {
        assertEquals(5, WritingWordCount.count("<p>Stop--now 日本語</p>"))
    }

    @Test fun supplementaryScriptsAndInheritedMarksUseCodePoints() {
        assertEquals(2, AO3WordCounter.count("𠀀𠀁"))
        assertEquals(1, AO3WordCounter.count("e\u0301"))
        assertEquals(1, AO3WordCounter.count("a\u200Db"))
    }
}

/** Names and vectors from WritingCheckpointTests.swift. */
class WritingWordCountTests {
    @Test fun countsTheWordsBetweenTheTags() {
        assertEquals(4, WritingWordCount.count("<p>Hello <strong>brave</strong> world</p>\n<p>Again</p>"))
        assertEquals(0, WritingWordCount.count(""))
    }
    @Test fun countsOffTheMainActor() = runBlocking {
        val count = withContext(Dispatchers.Default) { WritingWordCount.count("<p>one two three</p>") }
        assertEquals(3, count)
    }
}
