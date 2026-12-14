package io.github.cidy02.kudos.network.ao3.writing

import java.io.File
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Kotlin counter against goldens from otwarchive's own WordCounter (`lib/word_counter.rb` at 452391b6, run by
 * `editor-core/test/golden/generate/words.rb`). Mirrors iOS `KudosTests/AO3WordCounterGoldenTests.swift`, reading
 * the same files from their one shared place in the repository (`editor-core/test/golden/`), not a copy, so iOS,
 * editor-core's JS counter and Android are checked against one source and can't drift apart.
 */
class AO3WordCounterGoldenTests {
    /**
     * What AO3 shows: it sanitizes a field before saving it and counts the stored text. Every corpus case's cleaned
     * content (`sanitize.golden.json`) must count the same here. iOS `storedContentCountsAsAO3ShowsIt`.
     */
    @Test fun storedContentCountsAsAO3ShowsIt() {
        val stored = load("words.golden.json").getValue("stored").jsonObject
        val cleaned = load("sanitize.golden.json").getValue("cases").jsonArray
        var checked = 0
        val wrong = mutableListOf<String>()
        for (item in cleaned) {
            val case = item.jsonObject
            val id = case.getValue("id").jsonPrimitive.content
            val html = (case["content"] as? JsonObject)?.get("html")?.let { stringOrNull(it) } ?: continue
            val expected = stored[id]?.let { wordsOrNull(it) } ?: continue
            val counted = AO3WordCounter.count(html)
            checked += 1
            if (counted != expected) wrong += "$id: AO3 $expected, Kotlin $counted"
        }
        assertTrue("checked only $checked", checked > 1900)
        assertTrue("${wrong.size} differ:\n${wrong.joinToString("\n")}", wrong.isEmpty())
    }

    @Test fun handWrittenCasesCountAsAO3CountsThem() {
        val words = load("words.golden.json").getValue("words").jsonObject
        val cases = load("words-cases.json").getValue("cases").jsonArray
        val wrong = mutableListOf<String>()
        for (item in cases) {
            val case = item.jsonObject
            val id = case.getValue("id").jsonPrimitive.content
            val expected = words[id]?.let { wordsOrNull(it) }
            if (expected == null) {
                wrong += "$id has no golden: run editor-core/test/golden/generate/words.rb"
                continue
            }
            val counted = AO3WordCounter.count(case.getValue("input").jsonPrimitive.content)
            if (counted != expected && id !in rawOnlyDifferences) wrong += "$id: AO3 $expected, Kotlin $counted"
        }
        assertTrue("only ${cases.size} cases", cases.size > 90)
        assertTrue("${wrong.size} differ:\n${wrong.joinToString("\n")}", wrong.isEmpty())
    }

    /** The joiner cases the old Android counter got wrong are in the shared file, so the goldens guard them. */
    @Test fun theGoldensCoverTheJoiners() {
        val words = load("words.golden.json").getValue("words").jsonObject
        val cases = load("words-cases.json").getValue("cases").jsonArray.associate {
            val case = it.jsonObject
            case.getValue("id").jsonPrimitive.content to case.getValue("input").jsonPrimitive.content
        }
        for (id in listOf("w-swift-zwnj", "w-swift-zwnj-han", "w-zwj", "w-emoji")) {
            val input = cases[id]
            val expected = words[id]?.let { wordsOrNull(it) }
            assertTrue("$id missing from the shared goldens", input != null && expected != null)
            assertEquals(id, expected, AO3WordCounter.count(input!!))
        }
    }

    private companion object {
        /**
         * Raw text, before AO3's cleaning: jsoup's body-fragment tree (like SwiftSoup's on iOS) is not Gumbo's for
         * elements AO3's cleaner removes before it counts (head elements, raw-text and template contents, CDATA), so
         * these differ on raw input and agree once cleaned. The same set iOS skips.
         */
        val rawOnlyDifferences = setOf(
            "w-script-in-body", "w-style-in-body", "w-title-first", "w-noscript", "w-template", "w-textarea", "w-cdata",
            "w-doctype-html-body",
        )

        /** The shared goldens, found by walking up from the Gradle module to the repository root. */
        val goldenDirectory: File by lazy {
            var candidate: File? = File(System.getProperty("user.dir")).absoluteFile
            while (candidate != null) {
                val golden = File(candidate, "editor-core/test/golden")
                if (File(golden, "words.golden.json").isFile) return@lazy golden
                candidate = candidate.parentFile
            }
            error("editor-core/test/golden/words.golden.json not found above ${System.getProperty("user.dir")}")
        }

        fun load(name: String): JsonObject =
            Json.parseToJsonElement(File(goldenDirectory, name).readText(Charsets.UTF_8)).jsonObject

        fun stringOrNull(element: JsonElement): String? = (element as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull

        /** A count, or null where Ruby raised (Nokogiri's tree-depth limit: AO3 can't save those either). */
        fun wordsOrNull(element: JsonElement): Int? = (element as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull
    }
}
