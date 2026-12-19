package io.github.cidy02.kudos.writing.rich

import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put

/*
 * The native half of the Rich Text bridge (docs/WRITING_EDITOR_ARCHITECTURE.md §7.2, bridgeVersion 1), ported from
 * iOS `Features/Writing/RichEditorBridge.swift` and `RichEditorBridge+NativeFeel.swift`. Payloads are JSON values
 * only: text never becomes script source. On Android a call is the web message `{id, name, args}` and the page
 * answers `{id, ok, result | error}` through the `kudosNative` listener (`editor-core/src/bridge/transport.ts`).
 */

/** Per-field schema variant and AO3 character limit (§6.6). iOS `DraftFieldVariant`. */
enum class DraftFieldVariant(val wire: String, val maxCharacters: Int) {
    Content("content", 510_000),
    Notes("notes", 5_000),
    Summary("summary", 1_250);

    companion object {
        /** iOS `from(field:)`: chapter text and summary by name, every other field (notes, end notes) as notes. */
        fun from(field: String): DraftFieldVariant = when (field.lowercase()) {
            "content" -> Content
            "summary" -> Summary
            else -> Notes
        }
    }
}

/** Theme variables sent in `configure` and `setTheme` (§7.2). iOS `RichEditorTheme`. */
data class RichEditorTheme(
    val background: String,
    val text: String,
    val accent: String,
    val link: String,
    val fontFamily: String,
    val fontSizePx: Double,
    val lineHeight: Double,
) {
    fun toJson(): JsonObject = buildJsonObject {
        put("background", background)
        put("text", text)
        put("accent", accent)
        put("link", link)
        put("fontFamily", fontFamily)
        put("fontSizePx", fontSizePx)
        put("lineHeight", lineHeight)
    }

    companion object {
        /**
         * iOS's stack is `'New York', ui-serif, Georgia, serif`. Android has no New York; the WebView maps the generic
         * `serif` to the system serif (Noto Serif), the face the HTML field draws with (`Typeface.create("serif")`).
         */
        const val DEFAULT_FONT_FAMILY = "ui-serif, Georgia, serif"
        const val DEFAULT_LINE_HEIGHT = 1.62
    }
}

/** N5 appearance (`setAppearance`). iOS `RichEditorAppearance`. */
data class RichEditorAppearance(
    val fontFamily: String,
    val fontSizePx: Double,
    val lineHeight: Double,
    /** The page accepts letters only (`theme.ts`); Android has no content-size categories, so this names the platform. */
    val contentSizeCategory: String,
    val isAccessibilityCategory: Boolean,
    val colorScheme: String,
    val increaseContrast: Boolean,
    val boldText: Boolean,
) {
    fun toJson(): JsonObject = buildJsonObject {
        put("fontFamily", fontFamily)
        put("fontSizePx", fontSizePx)
        put("lineHeight", lineHeight)
        put("contentSizeCategory", contentSizeCategory)
        put("isAccessibilityCategory", isAccessibilityCategory)
        put("colorScheme", colorScheme)
        put("increaseContrast", increaseContrast)
        put("boldText", boldText)
    }
}

/** What `load` or `lint` removed, unwrapped, normalized or preserved (§6.9). iOS `RichEditorLossReport`. */
@Serializable
data class RichEditorLossReport(
    val dropped: Dropped = Dropped(),
    val unwrapped: Map<String, Int> = emptyMap(),
    val normalized: Int = 0,
    val preserved: Int = 0,
) {
    @Serializable
    data class Dropped(val elements: Map<String, Int> = emptyMap(), val attributes: Map<String, Int> = emptyMap()) {
        val isEmpty: Boolean get() = elements.values.none { it > 0 } && attributes.values.none { it > 0 }
    }

    /** Non-empty `dropped` MUST be confirmed by the writer before switching (§6.9). */
    val hasDropped: Boolean get() = !dropped.isEmpty

    /** Non-blocking changes shown in the "What changed" disclosure (§6.9). */
    val hasNonBlockingChanges: Boolean get() = unwrapped.values.any { it > 0 } || normalized > 0 || preserved > 0

    /** iOS `droppedConfirmationMessage`, §6.9's wording. Keys sort by UTF-16 code unit, as Swift's `sorted()` does. */
    val droppedConfirmationMessage: String get() {
        val items = mutableListOf<String>()
        for (tag in dropped.elements.keys.sorted()) {
            val count = dropped.elements.getValue(tag)
            if (count > 0) items += "<$tag> ×$count"
        }
        for (attribute in dropped.attributes.keys.sorted()) {
            val count = dropped.attributes.getValue(attribute)
            if (count > 0) items += "$attribute ×$count"
        }
        if (items.isEmpty()) return "AO3 would remove unsupported formatting when you save."
        return "AO3 would remove these when you save: ${items.joinToString(", ")}"
    }

    /** iOS `nonBlockingChangesSummary`. */
    val nonBlockingChangesSummary: String get() {
        val parts = mutableListOf<String>()
        val unwrappedItems = unwrapped.keys.sorted().mapNotNull { tag ->
            unwrapped.getValue(tag).takeIf { it > 0 }?.let { "<$tag> ×$it" }
        }
        if (unwrappedItems.isNotEmpty()) parts += "Unwrapped (text kept): ${unwrappedItems.joinToString(", ")}"
        if (normalized > 0) parts += "Normalized: $normalized"
        if (preserved > 0) parts += "Preserved verbatim (edit in HTML mode): $preserved"
        return parts.joinToString("\n")
    }

    companion object {
        val Empty = RichEditorLossReport()
    }
}

// region §7.2 call payloads and results

data class RichEditorConfigureArgs(
    val variant: DraftFieldVariant,
    val theme: RichEditorTheme,
    val locale: String,
    val bridgeVersion: Int = RichEditorAssets.BRIDGE_VERSION,
    val schemaVersion: Int = RichEditorAssets.SCHEMA_VERSION,
)

@Serializable data class RichEditorConfigureResult(val bridgeVersion: Int, val schemaVersion: Int, val bundleVersion: String)

data class RichEditorLoadArgs(val html: String, val revision: Int)

@Serializable data class RichEditorLoadTiming(val parseMs: Double, val buildMs: Double, val renderMs: Double) {
    companion object { val Zero = RichEditorLoadTiming(0.0, 0.0, 0.0) }
}

@Serializable data class RichEditorLoadResult(
    val revision: Int,
    val loss: RichEditorLossReport,
    val timing: RichEditorLoadTiming = RichEditorLoadTiming.Zero,
)

/** `caret: null` is sent as an explicit JSON null (§7.2): a resume, not a hand-off in. */
data class RichEditorActivateArgs(val caret: Int?, val focus: Boolean)

@Serializable data class RichEditorActivateResult(val caretFound: Boolean)

@Serializable data class RichEditorFreezeResult(val revision: Int)

data class RichEditorSnapshotArgs(val caret: Boolean, val selection: Boolean? = null)

/** A UTF-16 range in the HTML a call returned or the HTML-mode text (`from` inclusive, `to` exclusive). */
@Serializable data class RichEditorTextRange(val from: Int, val to: Int)

@Serializable data class RichEditorSnapshotResult(
    val revision: Int,
    val html: String,
    val caretOffset: Int? = null,
    val words: Int,
    val selection: RichEditorTextRange? = null,
)

data class RichEditorCommandArgs(val name: String, val attrs: JsonObject = JsonObject(emptyMap()))

@Serializable data class RichEditorCommandResult(val applied: Boolean)

data class RichEditorLintArgs(val html: String)

@Serializable data class RichEditorLintResult(val loss: RichEditorLossReport)

/** Direction of a §7.11 switch check. */
enum class RichEditorSwitchCheckDirection(val wire: String) { SourceToRich("sourceToRich"), RichToSource("richToSource") }

data class RichEditorSwitchCheckArgs(val direction: RichEditorSwitchCheckDirection, val html: String)

/** §7.11 result. On a mismatch `candidateHtml` carries the round-tripped text, so both can go to recovery. */
@Serializable data class RichEditorSwitchCheckResult(val ok: Boolean, val candidateHtml: String, val reason: String? = null)

data class RichEditorMirrorArgs(val enabled: Boolean)

@Serializable class RichEditorEmptyResult

// endregion

// region §7.2 events (page -> native)

/** iOS `RichEditorToolbarState`: 576c's raw values, plus the step titles for the edit menu (N6). */
@Serializable data class RichEditorToolbarState(
    val marks: List<String>,
    val block: String,
    val align: String? = null,
    val dir: String? = null,
    val canUndo: Boolean,
    val canRedo: Boolean,
    val undoTitle: String? = null,
    val redoTitle: String? = null,
    val inLink: Boolean = false,
    val linkURL: String? = null,
) {
    companion object {
        val Empty = RichEditorToolbarState(
            marks = emptyList(), block = "body", align = "left", dir = "leftToRight", canUndo = false, canRedo = false,
        )
    }
}

@Serializable data class RichEditorCaretRect(
    val x: Double, val y: Double, val width: Double, val height: Double, val block: Int? = null,
)

@Serializable data class RichEditorMirrorBlock(val html: String, val separatorAfter: String)

@Serializable data class RichEditorMirrorBlocksEvent(
    val revision: Int,
    val totalBlocks: Int,
    val activeBlockIndex: Int? = null,
    val reset: Boolean,
    val from: Int,
    val to: Int,
    val blocks: List<RichEditorMirrorBlock>,
)

@Serializable data class RichEditorPasteEvent(
    val loss: RichEditorLossReport,
    val words: Int,
    val kind: String,
    val source: String? = null,
    val kept: Map<String, Int>? = null,
    val converted: Map<String, Int>? = null,
    val styles: Map<String, Int>? = null,
    val examples: List<String>? = null,
)

@Serializable data class RichEditorJournalPayload(
    val schemaVersion: Int,
    val fromRevision: Int,
    val toRevision: Int,
    val steps: List<JsonElement>,
)

/** iOS `RichEditorEvent`. Informational: the session never waits on one. */
sealed class RichEditorEvent {
    data class Ready(val bundleVersion: String, val schemaVersion: Int) : RichEditorEvent()
    data class Edited(val revision: Int) : RichEditorEvent()
    data class ToolbarState(val state: RichEditorToolbarState) : RichEditorEvent()
    data class Journal(val payload: RichEditorJournalPayload) : RichEditorEvent()
    data class CaretRect(val rect: RichEditorCaretRect) : RichEditorEvent()
    data class MirrorBlocks(val event: RichEditorMirrorBlocksEvent) : RichEditorEvent()
    data class Paste(val event: RichEditorPasteEvent) : RichEditorEvent()
    data class AnnotationTapped(val id: String) : RichEditorEvent()
    data class TkTyped(val range: RichEditorTextRange) : RichEditorEvent()
    data class WordAtCaret(val prefix: String?) : RichEditorEvent()
    data class Error(val code: String, val message: String) : RichEditorEvent()

    companion object {
        /** Decodes `{type, ...}` (flat, rev 3) or `{type, payload: {...}}`, as iOS `RichEditorEvent.decode` does. */
        fun decode(message: String): RichEditorEvent {
            val element = runCatching { RichEditorBridgeJson.parseToJsonElement(message) }.getOrNull()
                ?: throw RichEditorBridgeError.InvalidEvent("Expected JSON object")
            return decode(element)
        }

        fun decode(element: JsonElement): RichEditorEvent {
            val dictionary = element as? JsonObject ?: throw RichEditorBridgeError.InvalidEvent("Expected JSON object")
            val type = (dictionary["type"] as? JsonPrimitive)?.takeIf { it.isString }?.content
                ?: throw RichEditorBridgeError.InvalidEvent("Missing event type")
            val payload = dictionary["payload"] as? JsonObject ?: dictionary
            fun <T> read(serializer: KSerializer<T>): T = try {
                RichEditorBridgeJson.decodeFromJsonElement(serializer, payload)
            } catch (error: kotlinx.serialization.SerializationException) {
                throw RichEditorBridgeError.InvalidEvent("Bad $type payload")
            } catch (error: IllegalArgumentException) {
                throw RichEditorBridgeError.InvalidEvent("Bad $type payload")
            }
            fun string(key: String): String? = (payload[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
            fun int(key: String): Int? = (payload[key] as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull
            fun <V> required(value: V?): V = value ?: throw RichEditorBridgeError.InvalidEvent("Bad $type payload")
            return when (type) {
                "ready" -> Ready(required(string("bundleVersion")), required(int("schemaVersion")))
                "edited" -> Edited(required(int("revision")))
                "toolbarState" -> ToolbarState(read(RichEditorToolbarState.serializer()))
                "journal" -> Journal(read(RichEditorJournalPayload.serializer()))
                "caretRect" -> CaretRect(read(RichEditorCaretRect.serializer()))
                "mirrorBlocks" -> MirrorBlocks(read(RichEditorMirrorBlocksEvent.serializer()))
                "paste" -> Paste(read(RichEditorPasteEvent.serializer()))
                "annotationTapped" -> AnnotationTapped(required(string("id")))
                "tkTyped" -> TkTyped(read(RichEditorTextRange.serializer()))
                "wordAtCaret" -> {
                    val prefix = payload["prefix"]
                    if (prefix != null && prefix !is JsonNull && !(prefix is JsonPrimitive && prefix.isString)) {
                        throw RichEditorBridgeError.InvalidEvent("Bad $type payload")
                    }
                    WordAtCaret((prefix as? JsonPrimitive)?.contentOrNull)
                }
                "error" -> Error(required(string("code")), required(string("message")))
                else -> throw RichEditorBridgeError.InvalidEvent("Unknown event type: $type")
            }
        }
    }
}

// endregion

/** iOS `RichEditorBridgeError`. Value equality, so tests compare thrown errors as the iOS tests do. */
sealed class RichEditorBridgeError(message: String) : Exception(message) {
    data class InvalidArguments(val call: String) : RichEditorBridgeError("Couldn't encode arguments for $call.")
    data class InvalidResponse(val call: String) : RichEditorBridgeError("Unexpected response from $call.")
    data class InvalidEvent(val detail: String) : RichEditorBridgeError("Invalid editor event: $detail.")
    data class JavaScript(val call: String, val code: String, val jsMessage: String) :
        RichEditorBridgeError("Editor $call failed ($code): $jsMessage")
    data class Timeout(val call: String, val millis: Long) : RichEditorBridgeError("Editor $call timed out.")
    data class NotReady(val reason: String) : RichEditorBridgeError("Rich Text isn't ready: $reason")
    object ProcessTerminated : RichEditorBridgeError("The Rich Text process ended unexpectedly.") {
        private fun readResolve(): Any = ProcessTerminated
    }
    object BridgeUnavailable : RichEditorBridgeError("Rich Text isn't available.") {
        private fun readResolve(): Any = BridgeUnavailable
    }
}

/** The lenient reader for page JSON: unknown keys are ignored, as Swift's `Decodable` ignores them. */
internal val RichEditorBridgeJson = Json { ignoreUnknownKeys = true }

/** iOS `RichEditorBridgeCall`: the typed calls, their wire names and their §7.2 timeouts. */
sealed class RichEditorBridgeCall(val name: String, val timeoutMillis: Long) {
    data class Configure(val args: RichEditorConfigureArgs) : RichEditorBridgeCall("configure", 5_000)
    data class Load(val args: RichEditorLoadArgs) : RichEditorBridgeCall("load", 5_000)
    data class Activate(val args: RichEditorActivateArgs) : RichEditorBridgeCall("activate", 1_000)
    object Freeze : RichEditorBridgeCall("freeze", 1_000)
    data class Snapshot(val args: RichEditorSnapshotArgs) : RichEditorBridgeCall("snapshot", 2_000)
    data class Command(val args: RichEditorCommandArgs) : RichEditorBridgeCall("command", 1_000)
    data class Lint(val args: RichEditorLintArgs) : RichEditorBridgeCall("lint", 5_000)
    data class SetTheme(val theme: RichEditorTheme) : RichEditorBridgeCall("setTheme", 1_000)
    data class SetAppearance(val appearance: RichEditorAppearance) : RichEditorBridgeCall("setAppearance", 1_000)
    data class SetMirror(val args: RichEditorMirrorArgs) : RichEditorBridgeCall("setMirror", 1_000)
    object Dispose : RichEditorBridgeCall("dispose", 1_000)
    data class VerifySwitch(val args: RichEditorSwitchCheckArgs) : RichEditorBridgeCall("verifySwitch", 2_000)

    /** The call's `args` object. Built field by field so `activate`'s null caret is explicit and nothing else is. */
    fun argsJson(): JsonObject = when (this) {
        is Configure -> buildJsonObject {
            put("bridgeVersion", args.bridgeVersion)
            put("schemaVersion", args.schemaVersion)
            put("variant", args.variant.wire)
            put("theme", args.theme.toJson())
            put("locale", args.locale)
        }
        is Load -> buildJsonObject { put("html", args.html); put("revision", args.revision) }
        is Activate -> buildJsonObject {
            put("caret", args.caret?.let(::JsonPrimitive) ?: JsonNull)
            put("focus", args.focus)
        }
        Freeze, Dispose -> JsonObject(emptyMap())
        is Snapshot -> buildJsonObject {
            put("caret", args.caret)
            args.selection?.let { put("selection", it) }
        }
        is Command -> buildJsonObject { put("name", args.name); put("attrs", args.attrs) }
        is Lint -> buildJsonObject { put("html", args.html) }
        is SetTheme -> theme.toJson()
        is SetAppearance -> appearance.toJson()
        is SetMirror -> buildJsonObject { put("enabled", args.enabled) }
        is VerifySwitch -> buildJsonObject { put("direction", args.direction.wire); put("html", args.html) }
    }

    /** The Android web message for this call: `{id, name, args}` as a JSON string (§7.2). */
    fun webMessage(id: Long): String = buildJsonObject {
        put("id", id)
        put("name", name)
        put("args", argsJson())
    }.toString()
}

/** A page reply to one call, by id. */
internal data class RichEditorReply(val id: Long, val ok: Boolean, val result: JsonElement?, val code: String?, val message: String?)

/** Tells a reply `{id, ok, ...}` from an event `{type, ...}`; null when the message is neither. */
internal fun parseRichEditorReply(element: JsonObject): RichEditorReply? {
    val id = (element["id"] as? JsonPrimitive)?.takeIf { !it.isString }?.longOrNull ?: return null
    val ok = (element["ok"] as? JsonPrimitive)?.booleanOrNull ?: return null
    val error = element["error"] as? JsonObject
    return RichEditorReply(
        id = id,
        ok = ok,
        result = element["result"],
        code = (error?.get("code") as? JsonPrimitive)?.contentOrNull,
        message = (error?.get("message") as? JsonPrimitive)?.contentOrNull,
    )
}

/** iOS `RichEditorBridgeEncoder.decodeResult`: the result, or the page's `{code, message}` as a [RichEditorBridgeError.JavaScript]. */
internal fun <T> decodeRichEditorResult(serializer: KSerializer<T>, reply: RichEditorReply, callName: String): T {
    if (!reply.ok) {
        throw RichEditorBridgeError.JavaScript(callName, reply.code ?: "js-error", reply.message ?: "Unknown error")
    }
    val value = reply.result?.takeIf { it !is JsonNull } ?: JsonObject(emptyMap())
    return try {
        RichEditorBridgeJson.decodeFromJsonElement(serializer, value)
    } catch (error: kotlinx.serialization.SerializationException) {
        throw RichEditorBridgeError.InvalidResponse(callName)
    } catch (error: IllegalArgumentException) {
        throw RichEditorBridgeError.InvalidResponse(callName)
    }
}

/**
 * iOS `RichEditorBridgeTransport`: implemented by [RichEditorHost] and by test fakes. Confined to the main thread;
 * every call suspends until the page answers, fails or times out.
 */
interface RichEditorBridgeTransport {
    var onEvent: ((RichEditorEvent) -> Unit)?
    var onProcessTerminated: (() -> Unit)?

    suspend fun configure(args: RichEditorConfigureArgs): RichEditorConfigureResult
    suspend fun load(args: RichEditorLoadArgs): RichEditorLoadResult
    suspend fun activate(args: RichEditorActivateArgs): RichEditorActivateResult
    suspend fun freeze(): RichEditorFreezeResult
    suspend fun snapshot(args: RichEditorSnapshotArgs): RichEditorSnapshotResult
    suspend fun command(args: RichEditorCommandArgs): RichEditorCommandResult
    suspend fun lint(args: RichEditorLintArgs): RichEditorLintResult
    suspend fun setTheme(theme: RichEditorTheme)
    suspend fun setAppearance(appearance: RichEditorAppearance)
    /** Default for transports without a mirror (test fakes): nothing to show. */
    suspend fun setMirror(args: RichEditorMirrorArgs) {}
    suspend fun dispose()
    suspend fun verifySwitch(args: RichEditorSwitchCheckArgs): RichEditorSwitchCheckResult
    fun focusWebView()
    fun resetAfterTermination()
}
