package io.github.cidy02.kudos.writing.rich

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The bridge contract (docs/WRITING_EDITOR_ARCHITECTURE.md §7.2), checked against the fixtures the page itself produced:
 * `editor-core/test/bridge-fixtures/bridge.json`, written by `editor-core/test-web/bridge-fixtures.ts` from a scripted
 * session through the real page code. Read in place, the one file iOS's `RichEditorBridgeFixtureTests` and
 * editor-core's own tests read, so the three can't drift apart.
 *
 * Android has no bridge types yet (WRITE-4 builds the host and bridge, WRITE-5 the Format panel commands), so this
 * pins the wire facts those packages build on: the versions, the call and event vocabulary, and every command's page
 * name and attributes, written here from iOS's `RichEditorCommandMapping.swift` and the raw values of iOS's
 * `FormatMark`, `FormatBlock`, `FormatAlignment`, `FormatDirection` and `SceneBreakStyle`. When WRITE-4 lands its
 * Kotlin mapping, `everyCommandIdMapsToThePageCommandIOSSends` should build its expectations from that mapping instead,
 * as iOS's `everyFormatCommandMapsToThePageCommandInTheFixtures` does.
 */
class RichEditorBridgeFixtureTests {
    private val fixtures: JsonObject by lazy {
        Json.parseToJsonElement(EditorCoreRepository.bridgeFixtures.readText(Charsets.UTF_8)).jsonObject
    }

    private fun list(key: String): List<JsonObject> = fixtures.getValue(key).jsonArray.map { it.jsonObject }

    private fun JsonObject.string(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content

    @Test fun theFixturesSpeakTheBridgeAndSchemaVersionsTheNativeSideExpects() {
        assertEquals(RichEditorAssets.BRIDGE_VERSION, fixtures.getValue("bridgeVersion").jsonPrimitive.intOrNull)
        val configure = list("calls").first { it.string("name") == "configure" }
        val args = configure.getValue("args").jsonObject
        val result = configure.getValue("result").jsonObject
        for (side in listOf(args, result)) {
            assertEquals(RichEditorAssets.BRIDGE_VERSION, side.getValue("bridgeVersion").jsonPrimitive.intOrNull)
            assertEquals(RichEditorAssets.SCHEMA_VERSION, side.getValue("schemaVersion").jsonPrimitive.intOrNull)
        }
        assertTrue(result.string("bundleVersion")!!.isNotEmpty())
    }

    /** iOS `everyCallResultThePageReturnedDecodes`: the reply envelope's two shapes. */
    @Test fun everyCallIsANamedRequestWithAResultOrAnError() {
        val calls = list("calls")
        assertTrue(calls.size >= 20)
        for (call in calls) {
            val name = call.string("name")
            assertNotNull("a call without a name: $call", name)
            assertTrue("$name args", call["args"] is JsonObject)
            val hasResult = "result" in call
            val error = call["error"]
            assertTrue("$name has exactly one of result and error", hasResult != (error != null))
            if (error != null) {
                val envelope = error.jsonObject
                assertFalse("$name error code", envelope.string("code").isNullOrEmpty())
                assertTrue("$name error message", envelope.string("message") != null)
            }
        }
        // Every call iOS's test requires the page to have answered (`everyCallTheNativeSideMakesEncodesAsThePageExpects`).
        val answered = calls.filter { "error" !in it }.mapNotNull { it.string("name") }.toSet()
        for (name in listOf(
            "configure", "setAppearance", "load", "activate", "snapshot", "verifySwitch", "setMirror", "freeze", "dispose",
        )) {
            assertTrue("the page never answered $name", name in answered)
        }
        // The session also shows the page refusing a call it does not know, as an error, not a dropped reply.
        assertTrue(calls.any { it.string("name") == "nope" && "error" in it })
    }

    /** iOS `everyEventThePageSentDecodes`: every event is one `RichEditorEvent` knows, and the toolbar's values too. */
    @Test fun everyEventIsOneTheNativeSideKnows() {
        val events = list("events")
        assertTrue(events.isNotEmpty())
        var sawToolbar = false
        for (event in events) {
            val type = event.string("type")
            assertTrue("unknown event $type", type in EVENT_TYPES)
            if (type == "toolbarState") {
                sawToolbar = true
                event.getValue("marks").jsonArray.forEach { assertTrue("$it", it.jsonPrimitive.content in MARKS) }
                assertTrue(event.string("block") in BLOCKS)
                assertTrue(event.string("align") in ALIGNMENTS)
                assertTrue(event.string("dir") in DIRECTIONS)
                assertNotNull(event.getValue("canUndo").jsonPrimitive.booleanOrNull)
                assertNotNull(event.getValue("canRedo").jsonPrimitive.booleanOrNull)
            }
        }
        assertTrue(sawToolbar)
        // The mirror's last splice and the session's last snapshot exist for WRITE-4's mirror test (iOS checks that
        // the splices rebuild the snapshot's HTML exactly).
        assertTrue(events.any { it.string("type") == "mirrorBlocks" })
        val snapshot = list("calls").last { it.string("name") == "snapshot" }.getValue("result").jsonObject
        assertTrue(snapshot.string("html")!!.isNotEmpty())
    }

    /** iOS `everyFormatCommandMapsToThePageCommandInTheFixtures`, with iOS's mapping written out. */
    @Test fun everyCommandIdMapsToThePageCommandIOSSends() {
        val fixtureCommands = list("commands")
        val ids = fixtureCommands.map { it.string("id")!! }
        assertEquals("command ids are unique", ids.size, ids.toSet().size)
        val actual = fixtureCommands.associate { entry ->
            entry.string("id")!! to (entry.string("name")!! to (entry["attrs"] as? JsonObject ?: JsonObject(emptyMap())))
        }
        val expected = iosCommandMapping()
        assertEquals("every fixture command has a native source, and back", expected.keys, actual.keys)
        for ((id, command) in expected) {
            assertEquals(id, command, actual.getValue(id))
        }
    }

    private companion object {
        /** iOS `RichEditorEvent` cases (`RichEditorBridge.swift`). */
        val EVENT_TYPES = setOf(
            "ready", "edited", "toolbarState", "mirrorBlocks", "caretRect", "paste", "journal", "error", "tkTyped",
            "annotationTapped", "wordAtCaret",
        )
        val MARKS = listOf("bold", "italic", "underline", "strikethrough", "superscript", "subscript", "smaller", "code")
        val BLOCKS = listOf("body", "heading", "subheading", "centred", "quote", "bulletedList", "numberedList", "foldOut")
        val ALIGNMENTS = listOf("left", "centre", "right", "justify")
        val DIRECTIONS = listOf("leftToRight", "rightToLeft")
        val SCENE_BREAKS = listOf("asterism", "asterisks", "line")

        fun attrs(vararg pairs: Pair<String, Any>): JsonObject = JsonObject(
            pairs.associate { (key, value) ->
                key to when (value) {
                    is String -> JsonPrimitive(value)
                    is Int -> JsonPrimitive(value)
                    is Boolean -> JsonPrimitive(value)
                    else -> error("unsupported $value")
                }
            }
        )

        /** The ids iOS's test builds and the page command each sends (`RichEditorCommandMapping.swift`). */
        fun iosCommandMapping(): Map<String, Pair<String, JsonObject>> = buildMap {
            MARKS.forEach { put("toggleMark.$it", "toggleMark" to attrs("mark" to it)) }
            BLOCKS.forEach { put("setBlock.$it", "setBlock" to attrs("block" to it)) }
            ALIGNMENTS.forEach { put("setAlignment.$it", "setAlignment" to attrs("alignment" to it)) }
            DIRECTIONS.forEach { put("setDirection.$it", "setDirection" to attrs("direction" to it)) }
            SCENE_BREAKS.forEach { put("insertSceneBreak.$it", "insertSceneBreak" to attrs("style" to it)) }
            put("setLink", "setLink" to attrs("url" to "https://example.com/"))
            put("unlink", "unlink" to attrs())
            put(
                "insertImage",
                "insertImage" to attrs(
                    "address" to "https://example.com/a.png", "description" to "A cat", "width" to 200, "height" to 100,
                )
            )
            put("insertImage.noSize", "insertImage" to attrs("address" to "https://example.com/a.png", "description" to ""))
            put("insertFootnote", "insertFootnote" to attrs())
            put("undo", "undo" to attrs())
            put("redo", "redo" to attrs())
            put("clearFormatting", "clearFormatting" to attrs())
            put("host.moveCaret.left", "moveCaret" to attrs("by" to -1))
            put("host.moveCaret.right", "moveCaret" to attrs("by" to 1))
            put("host.insertEmDash", "insertText" to attrs("text" to "—"))
            put("host.insertQuotationMarks", "insertQuotes" to attrs("open" to "“", "close" to "”"))
            put("tag.lineBreak", "insertLineBreak" to attrs())
            put("session.completeWord", "completeWord" to attrs("text" to "Marta"))
            put("session.moveWord", "moveWord" to attrs("by" to -2, "extend" to true))
            put("session.insertPhrase", "insertPhrase" to attrs("text" to "as if listening"))
            put("session.newParagraph", "newParagraph" to attrs())
            put("session.replaceText", "replaceText" to attrs("from" to 3, "to" to 8, "text" to "three times"))
        }
    }
}
