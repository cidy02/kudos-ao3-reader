package io.github.cidy02.kudos.works.htmldownload

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/**
 * The parts of Foundation's `URLComponents(string:)` and `URL` that iOS's download guard and sanitiser read: scheme,
 * whether there is userinfo, host, port, the percent-encoded path and query, and the decoded path and query items.
 *
 * Strict RFC 3986 generic syntax. A string with a character RFC 3986 does not allow (a space, a non-ASCII letter, a
 * `"`, a bad `%` escape, a `[` outside a host) does not parse, as `URLComponents(string:)` returns nil for it. Where a
 * newer Foundation would percent-encode such a character instead, Android refuses it: the sanitiser then drops that
 * href (its text stays), and the guard refuses that URL. That is the stricter side in both places
 * (docs/android/parity-reviews/HTML-1.md, "Decisions").
 */
internal data class AO3DownloadURL(
    val scheme: String?,
    val hasUserInfo: Boolean,
    /** Percent-decoded, as `URLComponents.host`. Null when there is no authority. */
    val host: String?,
    val port: Int?,
    /** As `url.path(percentEncoded: true)`. */
    val encodedPath: String,
    /** As `URLComponents.percentEncodedQuery`. Null when there is no `?`. */
    val encodedQuery: String?
) {
    /** `URLComponents.path`: percent-decoded, or the encoded path when its escapes are not UTF-8. */
    val path: String get() = percentDecoded(encodedPath) ?: encodedPath

    /**
     * `URLComponents.queryItems`: `&`-separated, split at the first `=`, each half percent-decoded (`+` stays `+`).
     * An item without `=` has a null value.
     */
    val queryItems: List<Pair<String, String?>>?
        get() {
            val query = encodedQuery ?: return null
            if (query.isEmpty()) return emptyList()
            return query.split('&').map { item ->
                val equals = item.indexOf('=')
                if (equals < 0) {
                    (percentDecoded(item) ?: item) to null
                } else {
                    val name = item.substring(0, equals)
                    val value = item.substring(equals + 1)
                    (percentDecoded(name) ?: name) to (percentDecoded(value) ?: value)
                }
            }
        }

    companion object {
        private const val UNRESERVED_PUNCTUATION = "-._~"
        private const val SUB_DELIMS = "!$&'()*+,;="

        fun parse(string: String): AO3DownloadURL? {
            if (!string.all(::isAllowedCharacter) || !hasValidEscapes(string)) return null

            var rest = string
            var fragment: String? = null
            val hash = rest.indexOf('#')
            if (hash >= 0) {
                fragment = rest.substring(hash + 1)
                rest = rest.substring(0, hash)
            }
            var query: String? = null
            val question = rest.indexOf('?')
            if (question >= 0) {
                query = rest.substring(question + 1)
                rest = rest.substring(0, question)
            }
            if (fragment != null && !fragment.all { isPChar(it) || it == '/' || it == '?' }) return null
            if (query != null && !query.all { isPChar(it) || it == '/' || it == '?' }) return null

            var scheme: String? = null
            val colon = rest.indexOf(':')
            val firstDelimiter = rest.indexOfFirst { it == '/' }
            if (colon > 0 && (firstDelimiter < 0 || colon < firstDelimiter)) {
                val candidate = rest.substring(0, colon)
                if (candidate[0].isAsciiLetter() &&
                    candidate.all { it.isAsciiLetter() || it.isAsciiDigit() || it == '+' || it == '-' || it == '.' }
                ) {
                    scheme = candidate
                    rest = rest.substring(colon + 1)
                }
            }

            var hasUserInfo = false
            var host: String? = null
            var port: Int? = null
            val path: String
            if (rest.startsWith("//")) {
                val authorityEnd = rest.indexOf('/', 2).let { if (it < 0) rest.length else it }
                var authority = rest.substring(2, authorityEnd)
                path = rest.substring(authorityEnd)
                val at = authority.lastIndexOf('@')
                if (at >= 0) {
                    val userInfo = authority.substring(0, at)
                    if (!userInfo.all { isUnreservedOrSubDelim(it) || it == ':' || it == '%' }) return null
                    hasUserInfo = true
                    authority = authority.substring(at + 1)
                }
                val hostPart: String
                if (authority.startsWith("[")) {
                    val close = authority.indexOf(']')
                    if (close < 0) return null
                    hostPart = authority.substring(0, close + 1)
                    val literal = authority.substring(1, close)
                    if (literal.isEmpty() || !literal.all { it.isAsciiHexDigit() || it == ':' || it == '.' }) return null
                    val after = authority.substring(close + 1)
                    if (after.isNotEmpty()) {
                        if (!after.startsWith(":")) return null
                        port = parsePort(after.substring(1)) ?: if (after.length == 1) null else return null
                    }
                } else {
                    val portColon = authority.lastIndexOf(':')
                    if (portColon >= 0) {
                        hostPart = authority.substring(0, portColon)
                        val digits = authority.substring(portColon + 1)
                        if (digits.isNotEmpty()) port = parsePort(digits) ?: return null
                    } else {
                        hostPart = authority
                    }
                    if (!hostPart.all { isUnreservedOrSubDelim(it) || it == '%' }) return null
                }
                host = percentDecoded(hostPart) ?: return null
            } else {
                path = rest
                // A relative reference's first segment cannot hold a colon (RFC 3986 path-noscheme).
                if (scheme == null && path.substringBefore('/').contains(':')) return null
            }
            if (!path.all { isPChar(it) || it == '/' }) return null
            return AO3DownloadURL(scheme, hasUserInfo, host, port, path, query)
        }

        /**
         * Foundation's `removingPercentEncoding`: every `%` must start a two-digit hex escape, and the decoded bytes
         * must be UTF-8. Otherwise null.
         */
        fun percentDecoded(value: String): String? {
            if ('%' !in value) return value
            val bytes = ByteArrayOutputStream(value.length)
            var index = 0
            while (index < value.length) {
                val char = value[index]
                if (char == '%') {
                    if (index + 2 >= value.length) return null
                    if (!value[index + 1].isAsciiHexDigit() || !value[index + 2].isAsciiHexDigit()) return null
                    val high = Character.digit(value[index + 1], 16)
                    val low = Character.digit(value[index + 2], 16)
                    bytes.write(high * 16 + low)
                    index += 3
                } else {
                    val encoded = char.toString().encodeToByteArray()
                    bytes.write(encoded, 0, encoded.size)
                    index += 1
                }
            }
            return strictUtf8(bytes.toByteArray())
        }

        fun strictUtf8(bytes: ByteArray): String? = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes))
                .toString()
        } catch (_: CharacterCodingException) {
            null
        }

        private fun parsePort(digits: String): Int? {
            if (digits.isEmpty() || !digits.all(Char::isAsciiDigit)) return null
            return digits.toIntOrNull()
        }

        private fun hasValidEscapes(value: String): Boolean {
            var index = value.indexOf('%')
            while (index >= 0) {
                if (index + 2 >= value.length ||
                    !value[index + 1].isAsciiHexDigit() || !value[index + 2].isAsciiHexDigit()
                ) return false
                index = value.indexOf('%', index + 3)
            }
            return true
        }

        private fun isAllowedCharacter(char: Char): Boolean =
            char.isAsciiLetter() || char.isAsciiDigit() || char in UNRESERVED_PUNCTUATION || char in SUB_DELIMS ||
                char in ":/?#[]@%"

        private fun isUnreservedOrSubDelim(char: Char): Boolean =
            char.isAsciiLetter() || char.isAsciiDigit() || char in UNRESERVED_PUNCTUATION || char in SUB_DELIMS

        private fun isPChar(char: Char): Boolean = isUnreservedOrSubDelim(char) || char == ':' || char == '@' || char == '%'

    }
}

private fun Char.isAsciiLetter(): Boolean = this in 'a'..'z' || this in 'A'..'Z'
private fun Char.isAsciiDigit(): Boolean = this in '0'..'9'
private fun Char.isAsciiHexDigit(): Boolean = isAsciiDigit() || this in 'a'..'f' || this in 'A'..'F'
