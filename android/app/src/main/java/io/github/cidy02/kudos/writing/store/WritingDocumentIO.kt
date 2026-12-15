package io.github.cidy02.kudos.writing.store

import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.util.UUID
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * On-disk layout of `Writing/` (iOS Services/WritingDocumentIO.swift `WritingDocumentPaths`).
 * Folder and file names are iOS's, with ids spelled as Swift's upper-case `uuidString`. A
 * leftover `*.tmp` is an interrupted write and is never read as the document it was saving.
 */
object WritingDocumentPaths {
    const val DIRECTORY_NAME = "Writing"
    const val RECENTLY_DELETED_DIRECTORY_NAME = "Recently Deleted"
    const val TEMPORARY_SUFFIX = ".tmp"
    const val DEVICE_ID_FILE_NAME = "device-id"
    const val BETAS_FILE_NAME = "betas.json"

    fun workDirectory(root: Path, id: UUID): Path = root.resolve(id.uuidString)

    fun deletedWorkDirectory(root: Path, id: UUID): Path = recentlyDeleted(root).resolve(id.uuidString)

    fun deletedChapterDirectory(root: Path, id: UUID): Path =
        recentlyDeleted(root).resolve("chapters").resolve(id.uuidString)

    fun recentlyDeleted(root: Path): Path = root.resolve(RECENTLY_DELETED_DIRECTORY_NAME)

    fun workFile(directory: Path): Path = directory.resolve("work.json")

    fun storyNotes(directory: Path): Path = directory.resolve("storyNotes.json")

    fun annotations(directory: Path): Path = directory.resolve("annotations.json")

    fun deletionMarker(directory: Path): Path = directory.resolve("deletion.json")

    fun chapters(directory: Path): Path = directory.resolve("chapters")

    fun chapterDirectory(workDirectory: Path, id: UUID): Path = chapters(workDirectory).resolve(id.uuidString)

    fun chapterFile(directory: Path): Path = directory.resolve("chapter.json")

    fun bodyFile(directory: Path): Path = directory.resolve("body.html")

    fun betas(chapterDirectory: Path): Path = chapterDirectory.resolve(BETAS_FILE_NAME)

    fun versions(chapterDirectory: Path): Path = chapterDirectory.resolve("versions")

    fun versionFile(chapterDirectory: Path, id: UUID, pathExtension: String): Path =
        versions(chapterDirectory).resolve("${id.uuidString}.$pathExtension")

    fun deviceID(root: Path): Path = root.resolve(DEVICE_ID_FILE_NAME)

    fun temporaryFile(path: Path): Path = path.resolveSibling(path.fileName.toString() + TEMPORARY_SUFFIX)

    /**
     * Swift's `UUID(uuidString:)`: exactly 8-4-4-4-12 hex digits, either case. `UUID.fromString`
     * alone would also take short groups such as "1-2-3-4-5", which iOS rejects.
     */
    fun parseUUID(text: String): UUID? {
        if (!UUID_PATTERN.matches(text)) return null
        return runCatching { UUID.fromString(text) }.getOrNull()
    }

    private val UUID_PATTERN =
        Regex("^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")
}

/**
 * JSON and text writes for the writing folder (iOS `WritingDocumentIO`).
 *
 * Reading accepts any JSON both platforms write: unknown keys are ignored and a missing optional
 * key reads as null, as Swift's synthesized `Decodable` does; a missing required key or a bad
 * value is [WritingDocumentError.Corrupt]. Dates are fractional-second ISO-8601 and a
 * whole-second value still decodes.
 *
 * Writing follows Swift's `JSONEncoder` with `[.prettyPrinted, .sortedKeys]`: two-space indent,
 * `"key" : value`, keys in order, `/` escaped, upper-case ids, millisecond UTC dates ending in Z,
 * and null optionals left out. Every write fills `<name>.tmp`, syncs it, then renames it over the
 * real file, so a crash leaves the previous file and a stray `.tmp` that nothing reads.
 */
object WritingDocumentIO {
    internal val json = Json {
        ignoreUnknownKeys = true
        explicitNulls = false
        encodeDefaults = true
    }

    fun write(bytes: ByteArray, path: Path) {
        Files.createDirectories(path.parent)
        val temporary = WritingDocumentPaths.temporaryFile(path)
        try {
            FileOutputStream(temporary.toFile()).use { output ->
                output.write(bytes)
                output.fd.sync()
            }
            // No non-atomic fallback: a failed rename must leave the previous complete file.
            Files.move(temporary, path, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } catch (error: Throwable) {
            runCatching { Files.deleteIfExists(temporary) }
            throw error
        }
    }

    fun <T> writeJSON(serializer: KSerializer<T>, value: T, path: Path) {
        write(encode(serializer, value).toByteArray(Charsets.UTF_8), path)
    }

    fun <T> readJSON(serializer: KSerializer<T>, path: Path): T {
        val bytes = Files.readAllBytes(path)
        return try {
            decode(serializer, decodeUTF8(bytes, path))
        } catch (error: IllegalArgumentException) {
            // SerializationException and NumberFormatException are both IllegalArgumentException.
            throw WritingDocumentError.Corrupt(path.fileName.toString())
        }
    }

    fun writeText(text: String, path: Path) {
        write(text.toByteArray(Charsets.UTF_8), path)
    }

    fun readText(path: Path): String = decodeUTF8(Files.readAllBytes(path), path)

    fun <T> encode(serializer: KSerializer<T>, value: T): String =
        SwiftJSONWriter.write(json.encodeToJsonElement(serializer, value))

    fun <T> decode(serializer: KSerializer<T>, text: String): T = json.decodeFromString(serializer, text)

    /** Swift's `String(data:encoding: .utf8)`: malformed UTF-8 is a corrupt file, not U+FFFD. */
    private fun decodeUTF8(bytes: ByteArray, path: Path): String = try {
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes))
            .toString()
    } catch (error: CharacterCodingException) {
        throw WritingDocumentError.Corrupt(path.fileName.toString())
    }

    internal fun isDirectory(path: Path): Boolean = Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)
}

/** Swift `JSONEncoder` pretty printing with sorted keys, so files read the same on both platforms. */
internal object SwiftJSONWriter {
    fun write(element: JsonElement): String = StringBuilder().also { write(it, element, 0) }.toString()

    private fun write(out: StringBuilder, element: JsonElement, depth: Int) {
        when (element) {
            is JsonObject -> {
                out.append("{\n")
                element.entries.sortedWith { left, right -> left.key.compareTo(right.key) }
                    .forEachIndexed { index, (key, value) ->
                        if (index > 0) out.append(",\n")
                        indent(out, depth + 1)
                        string(out, key)
                        out.append(" : ")
                        write(out, value, depth + 1)
                    }
                out.append('\n')
                indent(out, depth)
                out.append('}')
            }
            is JsonArray -> {
                out.append("[\n")
                element.forEachIndexed { index, value ->
                    if (index > 0) out.append(",\n")
                    indent(out, depth + 1)
                    write(out, value, depth + 1)
                }
                out.append('\n')
                indent(out, depth)
                out.append(']')
            }
            JsonNull -> out.append("null")
            is JsonPrimitive -> if (element.isString) string(out, element.content) else out.append(element.content)
        }
    }

    private fun indent(out: StringBuilder, depth: Int) {
        repeat(depth) { out.append("  ") }
    }

    private fun string(out: StringBuilder, value: String) {
        out.append('"')
        for (character in value) {
            when (character) {
                '"' -> out.append("\\\"")
                '\\' -> out.append("\\\\")
                '/' -> out.append("\\/")
                '\n' -> out.append("\\n")
                '\r' -> out.append("\\r")
                '\t' -> out.append("\\t")
                '\b' -> out.append("\\b")
                '\u000C' -> out.append("\\f")
                else -> if (character < ' ') {
                    out.append("\\u00")
                    out.append(HEX[character.code shr 4])
                    out.append(HEX[character.code and 0xF])
                } else {
                    out.append(character)
                }
            }
        }
        out.append('"')
    }

    private const val HEX = "0123456789abcdef"
}

/** Upper-case id strings, as Swift's `UUID` encodes; reads either case, never a short form. */
object WritingUUIDSerializer : KSerializer<UUID> {
    override val descriptor: SerialDescriptor =
        PrimitiveSerialDescriptor("io.github.cidy02.kudos.writing.store.UUID", PrimitiveKind.STRING)

    override fun serialize(encoder: Encoder, value: UUID) {
        encoder.encodeString(value.uuidString)
    }

    override fun deserialize(decoder: Decoder): UUID {
        val text = decoder.decodeString()
        return WritingDocumentPaths.parseUUID(text) ?: throw SerializationException("Expected a UUID.")
    }
}

/**
 * iOS's date strategy: written with `ISO8601DateFormatter` `[.withInternetDateTime,
 * .withFractionalSeconds]` (milliseconds, UTC, `Z`); read with or without the fraction.
 */
object WritingInstantSerializer : KSerializer<Instant> {
    override val descriptor: SerialDescriptor =
        PrimitiveSerialDescriptor("io.github.cidy02.kudos.writing.store.Instant", PrimitiveKind.STRING)

    private val writer: DateTimeFormatter =
        DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)

    fun format(instant: Instant): String = writer.format(instant)

    fun parse(text: String): Instant? = try {
        OffsetDateTime.parse(text, DateTimeFormatter.ISO_OFFSET_DATE_TIME).toInstant()
    } catch (error: DateTimeParseException) {
        null
    }

    override fun serialize(encoder: Encoder, value: Instant) {
        encoder.encodeString(format(value))
    }

    override fun deserialize(decoder: Decoder): Instant =
        parse(decoder.decodeString()) ?: throw SerializationException("Expected an ISO-8601 date.")
}

/** Text helpers with Foundation's meaning, where Kotlin's built-ins differ. */
object WritingText {
    /**
     * `trimmingCharacters(in: .whitespacesAndNewlines)`: Unicode separators (Zs, Zl, Zp), tab
     * through carriage return, and U+0085. Kotlin's `trim()` also strips U+001C to U+001F.
     */
    fun trimWhitespaceAndNewlines(text: String): String = text.trim(::isWhitespaceOrNewline)

    private fun isWhitespaceOrNewline(character: Char): Boolean = when (character) {
        in '\u0009'..'\u000D', '\u0085' -> true
        else -> when (Character.getType(character).toByte()) {
            Character.SPACE_SEPARATOR, Character.LINE_SEPARATOR, Character.PARAGRAPH_SEPARATOR -> true
            else -> false
        }
    }
}
