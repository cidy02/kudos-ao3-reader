package io.github.cidy02.kudos.works.htmldownload

import java.text.BreakIterator

/**
 * The few Swift string semantics the HTML download port depends on, so the Kotlin port keeps iOS's edge cases instead
 * of the JVM's: `trimmingCharacters(in: .whitespacesAndNewlines)` and `Character.isWhitespace` use Unicode White_Space
 * (which includes U+00A0 and U+0085 and excludes U+001C–U+001F, unlike `java.lang.Character.isWhitespace`), and
 * `String.count` counts grapheme clusters, not UTF-16 units.
 */
internal object SwiftText {
    /** Unicode White_Space, which is `CharacterSet.whitespacesAndNewlines` (Z*, U+0009–U+000D, U+0085). */
    fun isWhiteSpace(scalar: Int): Boolean = when (scalar) {
        in 0x09..0x0D, 0x20, 0x85, 0xA0, 0x1680, in 0x2000..0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 -> true
        else -> false
    }

    fun trimWhitespaceAndNewlines(value: String): String {
        var start = 0
        while (start < value.length) {
            val scalar = value.codePointAt(start)
            if (!isWhiteSpace(scalar)) break
            start += Character.charCount(scalar)
        }
        var end = value.length
        while (end > start) {
            val scalar = value.codePointBefore(end)
            if (!isWhiteSpace(scalar)) break
            end -= Character.charCount(scalar)
        }
        return value.substring(start, end)
    }

    /** `split(whereSeparator: \.isWhitespace)`: separators are dropped, and empty pieces are omitted. */
    fun splitOnWhitespace(value: String): List<String> {
        val pieces = ArrayList<String>()
        val current = StringBuilder()
        var index = 0
        while (index < value.length) {
            val scalar = value.codePointAt(index)
            index += Character.charCount(scalar)
            if (isWhiteSpace(scalar)) {
                if (current.isNotEmpty()) pieces.add(current.toString())
                current.setLength(0)
            } else {
                current.appendCodePoint(scalar)
            }
        }
        if (current.isNotEmpty()) pieces.add(current.toString())
        return pieces
    }

    /** Swift `String.count`: extended grapheme clusters. */
    fun characterCount(value: String): Int {
        if (value.isEmpty()) return 0
        val iterator = BreakIterator.getCharacterInstance()
        iterator.setText(value)
        var count = 0
        while (iterator.next() != BreakIterator.DONE) count += 1
        return count
    }
}
