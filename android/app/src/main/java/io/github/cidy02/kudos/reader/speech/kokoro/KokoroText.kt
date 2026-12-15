package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * Swift `Character` semantics for the Kokoro frontend port.
 *
 * iOS's frontend (`KokoroAneEnglishPhonemizer`, FluidAudio) works on Swift `Character`s: one
 * user-perceived character, so `e` + combining acute is one character and counts once. Kotlin
 * strings are UTF-16, so a plain port would split that pair, count it twice, and read the accent
 * as punctuation. Every count, `dropLast` and suffix test in the port goes through these helpers
 * instead.
 *
 * The cluster rule is the part of extended grapheme clustering that matters for prose: a base code
 * point plus any combining marks, variation selectors, emoji modifiers and zero-width-joiner
 * continuations, and CR LF as one. It is deterministic on the JVM and on Android alike, which
 * `java.text.BreakIterator` is not (its rules differ by JDK and Android version).
 */
internal object KokoroText {
    /** Splits [text] into user-perceived characters. */
    fun clusters(text: String): List<String> {
        if (text.isEmpty()) return emptyList()
        val out = ArrayList<String>(text.length)
        val current = StringBuilder()
        var previous = -1
        var index = 0
        while (index < text.length) {
            val point = text.codePointAt(index)
            val joins = current.isNotEmpty() && (
                extends(point) || previous == ZERO_WIDTH_JOINER || (previous == '\r'.code && point == '\n'.code)
                )
            if (!joins && current.isNotEmpty()) {
                out += current.toString()
                current.setLength(0)
            }
            current.appendCodePoint(point)
            previous = point
            index += Character.charCount(point)
        }
        if (current.isNotEmpty()) out += current.toString()
        return out
    }

    fun count(text: String): Int = clusters(text).size

    fun dropLast(text: String, n: Int): String {
        val parts = clusters(text)
        return parts.subList(0, (parts.size - n).coerceAtLeast(0)).joinToString("")
    }

    fun last(text: String): String? = clusters(text).lastOrNull()

    /** Swift `hasSuffix`: whole characters, so `e` + accent does not end in `e`. */
    fun endsWith(text: String, suffix: String): Boolean {
        val parts = clusters(text)
        val tail = clusters(suffix)
        if (tail.size > parts.size) return false
        return parts.subList(parts.size - tail.size, parts.size) == tail
    }

    /** Swift `Character.isLetter`: the first scalar's Unicode Alphabetic property. */
    fun isLetter(cluster: String): Boolean = cluster.isNotEmpty() && Character.isAlphabetic(cluster.codePointAt(0))

    /** Swift `Character.isNumber`: the first scalar has a numeric type. */
    fun isNumber(cluster: String): Boolean {
        if (cluster.isEmpty()) return false
        return when (Character.getType(cluster.codePointAt(0)).toByte()) {
            Character.DECIMAL_DIGIT_NUMBER, Character.LETTER_NUMBER, Character.OTHER_NUMBER -> true
            else -> false
        }
    }

    /** Swift `Character.isWhitespace`: the first scalar's Unicode White_Space property. */
    fun isWhitespace(cluster: String): Boolean = cluster.isNotEmpty() && isWhitespace(cluster.codePointAt(0))

    fun isWhitespace(point: Int): Boolean = when (point) {
        in 0x09..0x0D, 0x20, 0x85, 0xA0, 0x1680, in 0x2000..0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 -> true
        else -> false
    }

    /** Swift `trimmingCharacters(in: .whitespacesAndNewlines)`. */
    fun trimWhitespace(text: String): String {
        var start = 0
        var end = text.length
        while (start < end) {
            val point = text.codePointAt(start)
            if (!isWhitespace(point)) break
            start += Character.charCount(point)
        }
        while (end > start) {
            val point = text.codePointBefore(end)
            if (!isWhitespace(point)) break
            end -= Character.charCount(point)
        }
        return text.substring(start, end)
    }

    /** Swift `lowercased()`: full Unicode lower-casing, never the device locale's rules. */
    fun lower(text: String): String = text.lowercase()

    private fun extends(point: Int): Boolean = when (Character.getType(point).toByte()) {
        Character.NON_SPACING_MARK, Character.ENCLOSING_MARK, Character.COMBINING_SPACING_MARK -> true
        else -> point == ZERO_WIDTH_JOINER || point in 0xFE00..0xFE0F || point in 0xE0100..0xE01EF ||
            point in 0x1F3FB..0x1F3FF
    }

    private const val ZERO_WIDTH_JOINER = 0x200D
}
