package io.github.cidy02.kudos.app

import java.net.URI
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/**
 * AO3's public GET routes, read from a link's address alone. Port of iOS `AO3Link`
 * (`App/AO3Link.swift`), which follows otwcode/otwarchive `config/routes.rb`
 * (works, series, collections, tags, users/pseuds).
 *
 * Only `http`/`https` on `ao3.org`, `archiveofourown.org` or one of its subdomains,
 * with no port, is AO3. Everything else is [Kind.NotAO3], so a lookalike host such as
 * `archiveofourown.org.evil.example` never reaches a native AO3 screen.
 *
 * The page is named by the path only: a query or fragment never changes the kind.
 * Each path segment is percent-decoded once, after the path is split, so an encoded
 * slash (`A%2FB`) stays inside its segment and a literal `%2520` reads as `%20`.
 */
class AO3Link(url: String) {
    sealed interface Kind {
        data class Work(val id: Long, val chapterId: Long?) : Kind
        data class Series(val id: Long) : Kind
        data class User(val username: String, val pseud: String?) : Kind
        data class Tag(val name: String) : Kind
        data object Search : Kind
        data class Collection(val name: String) : Kind
        data object OtherAO3 : Kind
        data object NotAO3 : Kind
    }

    val kind: Kind = classify(url)

    companion object {
        private val AO3_HOSTS = setOf("ao3.org", "archiveofourown.org")
        private const val AO3_SUFFIX = ".archiveofourown.org"
        private val RESERVED_USERS = setOf("login", "logout", "new", "password")

        /** AO3 writes `/` `&` `.` `?` `#` in a tag's address as `*s*` `*a*` `*d*` `*q*` `*h*`. */
        fun unmungeTag(slug: String): String = slug
            .replace("*s*", "/")
            .replace("*a*", "&")
            .replace("*d*", ".")
            .replace("*q*", "?")
            .replace("*h*", "#")

        /**
         * The link as a [URI], or null when it can't be read as one. Characters a URI may not
         * hold (a space, `|`, non-ASCII) are percent-encoded first, as Foundation's
         * `URL(string:)` does, so a link written loosely in a page still parses.
         */
        internal fun parse(url: String): URI? {
            val text = url.trim()
            if (text.isEmpty()) return null
            return runCatching { URI(encodeIllegal(text)) }.getOrNull()
        }

        /** True when [uri] is http(s) on an AO3 host with no explicit port (iOS `AO3Link.init` guard). */
        internal fun isAO3Origin(uri: URI): Boolean {
            val scheme = uri.scheme?.lowercase() ?: return false
            if (scheme != "http" && scheme != "https") return false
            if (uri.port != -1) return false
            val host = uri.host?.lowercase() ?: return false
            return host in AO3_HOSTS || host.endsWith(AO3_SUFFIX)
        }

        /** The path's non-empty segments, each percent-decoded once (kept raw if that fails). */
        internal fun pathSegments(uri: URI): List<String> =
            uri.rawPath.orEmpty().split('/').filter { it.isNotEmpty() }.map(::percentDecode)

        private fun classify(url: String): Kind {
            val uri = parse(url) ?: return Kind.NotAO3
            if (!isAO3Origin(uri)) return Kind.NotAO3
            val parts = pathSegments(uri)
            return when {
                parts.size == 2 && parts[0] == "works" && parts[1] == "search" -> Kind.Search
                parts.size == 2 && parts[0] == "works" ->
                    positiveId(parts[1])?.let { Kind.Work(it, null) } ?: Kind.OtherAO3
                parts.size == 4 && parts[0] == "collections" && parts[2] == "works" ->
                    positiveId(parts[3])?.let { Kind.Work(it, null) } ?: Kind.OtherAO3
                parts.size == 4 && parts[0] == "works" && parts[2] == "chapters" -> {
                    val workId = positiveId(parts[1])
                    val chapterId = positiveId(parts[3])
                    if (workId != null && chapterId != null) Kind.Work(workId, chapterId) else Kind.OtherAO3
                }
                parts.size == 2 && parts[0] == "series" ->
                    positiveId(parts[1])?.let { Kind.Series(it) } ?: Kind.OtherAO3
                parts.size == 2 && parts[0] == "users" ->
                    if (parts[1] in RESERVED_USERS) Kind.OtherAO3 else Kind.User(parts[1], null)
                parts.size == 4 && parts[0] == "users" && parts[2] == "pseuds" -> Kind.User(parts[1], parts[3])
                parts.size == 2 && parts[0] == "tags" -> Kind.Tag(unmungeTag(parts[1]))
                parts.size == 3 && parts[0] == "tags" && parts[2] == "works" -> Kind.Tag(unmungeTag(parts[1]))
                parts.size == 2 && parts[0] == "collections" -> Kind.Collection(parts[1])
                else -> Kind.OtherAO3
            }
        }

        /** ASCII digits only ("+123" and "1e3" are not ids), positive, and fits a Long. */
        private fun positiveId(value: String): Long? {
            if (value.isEmpty() || !value.all { it in '0'..'9' }) return null
            return value.toLongOrNull()?.takeIf { it > 0 }
        }

        /**
         * Strict percent-decoding (Foundation's `removingPercentEncoding`): a malformed escape
         * or bytes that aren't UTF-8 leave the segment as written. A `+` stays a `+`.
         */
        private fun percentDecode(segment: String): String {
            if ('%' !in segment) return segment
            val bytes = java.io.ByteArrayOutputStream()
            var index = 0
            while (index < segment.length) {
                val char = segment[index]
                if (char == '%') {
                    if (index + 2 >= segment.length) return segment
                    val high = Character.digit(segment[index + 1], 16)
                    val low = Character.digit(segment[index + 2], 16)
                    if (high < 0 || low < 0) return segment
                    bytes.write(high * 16 + low)
                    index += 3
                } else {
                    val encoded = char.toString().toByteArray(Charsets.UTF_8)
                    bytes.write(encoded, 0, encoded.size)
                    index += 1
                }
            }
            return try {
                Charsets.UTF_8.newDecoder()
                    .onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(bytes.toByteArray()))
                    .toString()
            } catch (_: CharacterCodingException) {
                segment
            }
        }

        private const val URI_LEGAL =
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#@!$&'()*+,;=%"

        /** Percent-encodes, as UTF-8, every character a [URI] would refuse. */
        private fun encodeIllegal(text: String): String {
            if (text.all { it in URI_LEGAL }) return text
            val out = StringBuilder(text.length + 16)
            var index = 0
            while (index < text.length) {
                val codePoint = text.codePointAt(index)
                val chars = Character.charCount(codePoint)
                if (chars == 1 && text[index] in URI_LEGAL) {
                    out.append(text[index])
                } else {
                    String(Character.toChars(codePoint)).toByteArray(Charsets.UTF_8).forEach { byte ->
                        out.append('%').append("%02X".format(byte.toInt() and 0xFF))
                    }
                }
                index += chars
            }
            return out.toString()
        }
    }
}
