package io.github.cidy02.kudos.writing.rich

import io.github.cidy02.kudos.writing.WritingMarkup
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Mirrors iOS `KudosTests/RichEditorBridgeAndHostTests.swift` (`RichEditorBridgeTests`) for the Android transport. */
class RichEditorBridgeTests {
    private val hostileText = "</script><script>alert('x')</script>\"'`\\u2028${'$'}{1}\n\u0000"
    private val theme = RichEditorTheme("#FFFFFF", "#1E1E1E", "#821019", "#0B66C2",
        RichEditorTheme.DEFAULT_FONT_FAMILY, 15.5, 1.62)

    private fun message(call: RichEditorBridgeCall, id: Long = 1): JsonObject =
        Json.parseToJsonElement(call.webMessage(id)).jsonObject

    // iOS: bridgeCallsNeverSpliceTextIntoScriptSourceAndUseJSONArgumentsOnly. Android posts JSON messages and never
    // evaluates script, so the test is that every call is one `{id, name, args}` object that carries text verbatim.
    @Test fun everyCallIsOneJsonMessageThatCarriesTextVerbatim() {
        val calls = listOf(
            RichEditorBridgeCall.Configure(RichEditorConfigureArgs(DraftFieldVariant.Content, theme, "en_US")),
            RichEditorBridgeCall.Load(RichEditorLoadArgs(hostileText, 7)),
            RichEditorBridgeCall.Activate(RichEditorActivateArgs(caret = null, focus = true)),
            RichEditorBridgeCall.Freeze,
            RichEditorBridgeCall.Snapshot(RichEditorSnapshotArgs(caret = true)),
            RichEditorBridgeCall.Command(RichEditorCommandArgs("setLink", JsonObject(mapOf("url" to JsonPrimitive(hostileText))))),
            RichEditorBridgeCall.Lint(RichEditorLintArgs(hostileText)),
            RichEditorBridgeCall.SetTheme(theme),
            RichEditorBridgeCall.Dispose,
            RichEditorBridgeCall.VerifySwitch(RichEditorSwitchCheckArgs(RichEditorSwitchCheckDirection.SourceToRich, hostileText)),
        )
        calls.forEachIndexed { index, call ->
            val json = message(call, index + 1L)
            assertEquals(setOf("id", "name", "args"), json.keys)
            assertEquals(index + 1L, json.getValue("id").jsonPrimitive.longOrNull)
            assertEquals(call.name, json.getValue("name").jsonPrimitive.content)
            assertTrue(json["args"] is JsonObject)
        }
        val load = message(RichEditorBridgeCall.Load(RichEditorLoadArgs(hostileText, 7))).getValue("args").jsonObject
        assertEquals(hostileText, load.getValue("html").jsonPrimitive.content)
        assertEquals(7, load.getValue("revision").jsonPrimitive.intOrNull)

        // `activate` with no caret serializes an explicit JSON null (§7.2).
        val activate = message(RichEditorBridgeCall.Activate(RichEditorActivateArgs(null, true))).getValue("args").jsonObject
        assertEquals(JsonNull, activate["caret"])
        assertEquals(true, activate.getValue("focus").jsonPrimitive.booleanOrNull)
        // A snapshot without a selection sends none.
        val snapshot = message(RichEditorBridgeCall.Snapshot(RichEditorSnapshotArgs(caret = false))).getValue("args").jsonObject
        assertEquals(setOf("caret"), snapshot.keys)
    }

    // iOS: callTimeoutsMatchArchitectureSpec
    @Test fun callTimeoutsMatchArchitectureSpec() {
        assertEquals(5_000L, RichEditorBridgeCall.Configure(RichEditorConfigureArgs(DraftFieldVariant.Content, theme, "en")).timeoutMillis)
        assertEquals(5_000L, RichEditorBridgeCall.Load(RichEditorLoadArgs("", 0)).timeoutMillis)
        assertEquals(5_000L, RichEditorBridgeCall.Lint(RichEditorLintArgs("")).timeoutMillis)
        assertEquals(2_000L, RichEditorBridgeCall.Snapshot(RichEditorSnapshotArgs(false)).timeoutMillis)
        assertEquals(2_000L, RichEditorBridgeCall.VerifySwitch(RichEditorSwitchCheckArgs(RichEditorSwitchCheckDirection.RichToSource, "")).timeoutMillis)
        assertEquals(1_000L, RichEditorBridgeCall.Activate(RichEditorActivateArgs(null, true)).timeoutMillis)
        assertEquals(1_000L, RichEditorBridgeCall.Freeze.timeoutMillis)
        assertEquals(1_000L, RichEditorBridgeCall.Command(RichEditorCommandArgs("undo")).timeoutMillis)
        assertEquals(1_000L, RichEditorBridgeCall.SetTheme(theme).timeoutMillis)
        assertEquals(1_000L, RichEditorBridgeCall.Dispose.timeoutMillis)
    }

    // iOS: replyDecoderUnwrapsValuesAndStructuredJavaScriptErrors
    @Test fun replyDecoderUnwrapsValuesAndStructuredJavaScriptErrors() {
        val ok = parseRichEditorReply(Json.parseToJsonElement("""{"id":3,"ok":true,"result":{"caretFound":true}}""").jsonObject)!!
        assertEquals(RichEditorActivateResult(caretFound = true),
            decodeRichEditorResult(RichEditorActivateResult.serializer(), ok, "activate"))
        val error = parseRichEditorReply(Json.parseToJsonElement(
            """{"id":4,"ok":false,"error":{"code":"parse-failed","message":"Unexpected token"}}""").jsonObject)!!
        try {
            decodeRichEditorResult(RichEditorLoadResult.serializer(), error, "load")
            fail("expected a JavaScript error")
        } catch (thrown: RichEditorBridgeError) {
            assertEquals(RichEditorBridgeError.JavaScript("load", "parse-failed", "Unexpected token"), thrown)
        }
        // An event is not a reply.
        assertNull(parseRichEditorReply(Json.parseToJsonElement("""{"type":"edited","revision":1}""").jsonObject))
    }

    // iOS: eventDecoderHandlesEverySpecEventAndRejectsMalformedPayloads
    @Test fun eventDecoderHandlesEverySpecEventAndRejectsMalformedPayloads() {
        assertEquals(RichEditorEvent.Ready("1.2.0", 1),
            RichEditorEvent.decode("""{"type":"ready","bundleVersion":"1.2.0","schemaVersion":1}"""))
        assertEquals(RichEditorEvent.Edited(42), RichEditorEvent.decode("""{"type":"edited","revision":42}"""))
        assertEquals(
            RichEditorEvent.ToolbarState(RichEditorToolbarState(marks = listOf("strong", "em"), block = "blockquote",
                align = "center", dir = null, canUndo = true, canRedo = false)),
            RichEditorEvent.decode("""{"type":"toolbarState","marks":["strong","em"],"block":"blockquote","align":"center","dir":null,"canUndo":true,"canRedo":false}"""),
        )
        val journal = RichEditorEvent.decode(
            """{"type":"journal","schemaVersion":1,"fromRevision":1,"toRevision":2,"steps":[{"stepType":"replace"}]}"""
        ) as RichEditorEvent.Journal
        assertEquals(1, journal.payload.fromRevision)
        assertEquals(2, journal.payload.toRevision)
        assertEquals(1, journal.payload.steps.size)
        assertEquals(RichEditorEvent.Error("composition-timeout", "Timed out"),
            RichEditorEvent.decode("""{"type":"error","code":"composition-timeout","message":"Timed out"}"""))
        // The older `{type, payload}` shape decodes too.
        assertEquals(RichEditorEvent.Edited(5), RichEditorEvent.decode("""{"type":"edited","payload":{"revision":5}}"""))
        for (bad in listOf("""{"type":"unknown"}""", "not json", """{"type":"edited","revision":"x"}""")) {
            try {
                RichEditorEvent.decode(bad)
                fail("decoded $bad")
            } catch (expected: RichEditorBridgeError.InvalidEvent) {
                // expected
            }
        }
    }

    // iOS: lossReportConfirmationAndNonBlockingSummaries
    @Test fun lossReportConfirmationAndNonBlockingSummaries() {
        assertFalse(RichEditorLossReport.Empty.hasDropped)
        assertFalse(RichEditorLossReport.Empty.hasNonBlockingChanges)
        val nonBlocking = RichEditorLossReport(unwrapped = mapOf("span" to 2), normalized = 3, preserved = 1)
        assertFalse(nonBlocking.hasDropped)
        assertTrue(nonBlocking.hasNonBlockingChanges)
        assertTrue(nonBlocking.nonBlockingChangesSummary.contains("<span> ×2"))
        assertTrue(nonBlocking.nonBlockingChangesSummary.contains("Normalized: 3"))
        assertTrue(nonBlocking.nonBlockingChangesSummary.contains("Preserved verbatim"))
        val blocking = RichEditorLossReport(
            dropped = RichEditorLossReport.Dropped(elements = mapOf("font" to 3), attributes = mapOf("style" to 42)))
        assertTrue(blocking.hasDropped)
        assertEquals("AO3 would remove these when you save: <font> ×3, style ×42", blocking.droppedConfirmationMessage)
    }

    // iOS: featureFlagIsOffByDefaultAndOnlyEnablesChapterContentField
    @Test fun featureFlagOnlyEnablesTheChapterContentField() {
        assertEquals("experimentalRichTextEditorEnabled", RichEditorFeatureFlag.STORAGE_KEY)
        assertFalse(RichEditorFeatureFlag.showsRichTextSwitch("content", enabled = false))
        assertTrue(RichEditorFeatureFlag.showsRichTextSwitch("content", enabled = true))
        for (field in listOf("summary", "notes", "endnotes")) {
            assertFalse(RichEditorFeatureFlag.showsRichTextSwitch(field, enabled = true))
        }
        assertEquals(DraftFieldVariant.Content, DraftFieldVariant.from("content"))
    }
}

/** The call router: replies by id, the whole-call timeout, events, and failing every waiting call. */
@OptIn(ExperimentalCoroutinesApi::class)
class RichEditorCallRouterTests {
    @Test fun aReplyCompletesItsCallByIdAndEventsPassThrough() = runTest {
        val posted = mutableListOf<String>()
        val router = RichEditorCallRouter { posted += it }
        val call = async { router.perform(RichEditorBridgeCall.Freeze, RichEditorFreezeResult.serializer()) }
        runCurrent()
        val id = Json.parseToJsonElement(posted.single()).jsonObject.getValue("id").jsonPrimitive.longOrNull!!
        assertEquals(1, router.inFlight)
        assertNull(router.receive("""{"id":${id + 99},"ok":true,"result":{"revision":1}}"""))
        assertEquals(RichEditorEvent.Edited(3), router.receive("""{"type":"edited","revision":3}"""))
        assertNull(router.receive("""{"id":$id,"ok":true,"result":{"revision":8}}"""))
        assertEquals(RichEditorFreezeResult(8), call.await())
        assertEquals(0, router.inFlight)
        // Malformed input is dropped, not thrown.
        assertNull(router.receive("not json"))
        assertNull(router.receive("""{"type":"nope"}"""))
    }

    @Test fun aCallThePageNeverAnswersTimesOutAtItsLimit() = runTest {
        val router = RichEditorCallRouter { }
        val call = async {
            runCatching { router.perform(RichEditorBridgeCall.Snapshot(RichEditorSnapshotArgs(true)), RichEditorSnapshotResult.serializer()) }
        }
        advanceTimeBy(1_999); runCurrent()
        assertFalse(call.isCompleted)
        advanceTimeBy(1); runCurrent()
        assertEquals(RichEditorBridgeError.Timeout("snapshot", 2_000), call.await().exceptionOrNull())
        assertEquals(0, router.inFlight)
    }

    @Test fun failAllEndsEveryWaitingCallWithTheError() = runTest {
        val router = RichEditorCallRouter { }
        val call = async { runCatching { router.perform(RichEditorBridgeCall.Freeze, RichEditorFreezeResult.serializer()) } }
        runCurrent()
        router.failAll(RichEditorBridgeError.ProcessTerminated)
        assertEquals(RichEditorBridgeError.ProcessTerminated, call.await().exceptionOrNull())
    }

    @Test fun aRefusedPostFailsTheCall() = runTest {
        val router = RichEditorCallRouter { throw RichEditorBridgeError.BridgeUnavailable }
        val result = runCatching { router.perform(RichEditorBridgeCall.Dispose, RichEditorEmptyResult.serializer()) }
        assertEquals(RichEditorBridgeError.BridgeUnavailable, result.exceptionOrNull())
        assertEquals(0, router.inFlight)
    }
}

/** The page's own recorded session (`editor-core/test/bridge-fixtures/bridge.json`) decodes with the Kotlin types. */
class RichEditorBridgeFixtureDecodingTests {
    private val fixtures: JsonObject by lazy {
        Json.parseToJsonElement(EditorCoreRepository.bridgeFixtures.readText(Charsets.UTF_8)).jsonObject
    }

    private fun list(key: String) = fixtures.getValue(key).jsonArray.map { it.jsonObject }

    private val serializers: Map<String, KSerializer<*>> = mapOf(
        "configure" to RichEditorConfigureResult.serializer(),
        "load" to RichEditorLoadResult.serializer(),
        "activate" to RichEditorActivateResult.serializer(),
        "freeze" to RichEditorFreezeResult.serializer(),
        "snapshot" to RichEditorSnapshotResult.serializer(),
        "command" to RichEditorCommandResult.serializer(),
        "lint" to RichEditorLintResult.serializer(),
        "verifySwitch" to RichEditorSwitchCheckResult.serializer(),
        "setTheme" to RichEditorEmptyResult.serializer(),
        "setAppearance" to RichEditorEmptyResult.serializer(),
        "setMirror" to RichEditorEmptyResult.serializer(),
        "dispose" to RichEditorEmptyResult.serializer(),
    )

    /** iOS `everyCallResultThePageReturnedDecodes`. */
    @Test fun everyCallResultThePageReturnedDecodes() {
        var decoded = 0
        list("calls").forEachIndexed { index, call ->
            val name = call.getValue("name").jsonPrimitive.content
            val serializer = serializers[name] ?: return@forEachIndexed
            val reply = buildMap<String, JsonElement> {
                put("id", JsonPrimitive(index))
                put("ok", JsonPrimitive("error" !in call))
                call["result"]?.let { put("result", it) }
                call["error"]?.let { put("error", it) }
            }
            val parsed = parseRichEditorReply(JsonObject(reply))!!
            if (parsed.ok) {
                decodeRichEditorResult(serializer, parsed, name)
                decoded += 1
            } else {
                try {
                    decodeRichEditorResult(serializer, parsed, name)
                    fail("$name error decoded")
                } catch (expected: RichEditorBridgeError.JavaScript) {
                    assertTrue(expected.code.isNotEmpty())
                }
            }
        }
        assertTrue(decoded >= 15)
    }

    /** iOS `everyEventThePageSentDecodes`. */
    @Test fun everyEventThePageSentDecodes() {
        val events = list("events")
        assertTrue(events.isNotEmpty())
        for (event in events) RichEditorEvent.decode(event)
    }

    /** The calls Kotlin sends match the page's own argument shapes for the same calls. */
    @Test fun theNativeCallsMatchThePageArgumentShapes() {
        val byName = list("calls").filter { "error" !in it }.groupBy { it.getValue("name").jsonPrimitive.content }
        fun keys(name: String) = byName.getValue(name).map { it.getValue("args").jsonObject.keys }.toSet()
        assertTrue(RichEditorBridgeCall.Configure(RichEditorConfigureArgs(DraftFieldVariant.Content, theme(), "en_GB"))
            .argsJson().keys in keys("configure"))
        assertTrue(RichEditorBridgeCall.Load(RichEditorLoadArgs("x", 1)).argsJson().keys in keys("load"))
        assertTrue(RichEditorBridgeCall.Activate(RichEditorActivateArgs(1, true)).argsJson().keys in keys("activate"))
        assertTrue(RichEditorBridgeCall.Snapshot(RichEditorSnapshotArgs(true)).argsJson().keys in keys("snapshot"))
        assertTrue(RichEditorBridgeCall.VerifySwitch(RichEditorSwitchCheckArgs(RichEditorSwitchCheckDirection.RichToSource, "x"))
            .argsJson().keys in keys("verifySwitch"))
        assertTrue(RichEditorBridgeCall.SetTheme(theme()).argsJson().keys in keys("setTheme"))
        val appearance = RichEditorAppearance("serif", 17.0, 1.62, "android", false, "light", false, false)
        assertTrue(RichEditorBridgeCall.SetAppearance(appearance).argsJson().keys in keys("setAppearance"))
        assertEquals(setOf("name", "attrs"), RichEditorBridgeCall.Command(RichEditorCommandArgs("undo")).argsJson().keys)
    }

    /** iOS `everyFormatCommandMapsToThePageCommandInTheFixtures`, for the toolbar tags Android sends in Rich Text. */
    @Test fun everyToolbarTagCommandIsOneThePageKnows() {
        val known = list("commands").map { it.getValue("name").jsonPrimitive.content to it["attrs"] }
        for (tag in WritingMarkup.tags) {
            val command = WritingMarkup.richCommand(tag.element) ?: continue
            if (command.name == "insertLineBreak") continue // iOS sends it from `AO3MarkupTag.richCommand` too.
            assertTrue("${tag.element} → ${command.name} ${command.attrs}",
                known.any { (name, attrs) -> name == command.name && (attrs ?: JsonObject(emptyMap())) == command.attrs })
        }
        assertTrue(known.any { it.first == "setLink" })
        assertNull(WritingMarkup.richCommand("a"))
    }

    private fun theme() = RichEditorTheme("#000000", "#FFFFFF", "#FF0000", "#0000FF", "serif", 17.0, 1.62)
}
