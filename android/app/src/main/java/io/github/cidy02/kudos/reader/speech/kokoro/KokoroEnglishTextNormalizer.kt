package io.github.cidy02.kudos.reader.speech.kokoro

/**
 * Spells strict standalone numbers before the phonemizer splits words.
 *
 * A port of FluidAudio's `EnglishTextNormalizer.normalize` (upstream #711, #776), the
 * conservative pass iOS runs when its NeMo text normaliser leaves the text unchanged. The
 * spelling itself ports the parts of FluidAudio's `SayAsInterpreter` it uses, with the cardinal
 * reading written out here to match Foundation's `.spellOut` formatter (ICU's English
 * `%spellout-numbering`): no "and", hyphenated tens joined by spaces, words up to quadrillions.
 * No number library is used.
 *
 * Handled: cardinals (`26`), valid ordinals (`13th`), leading-zero digit strings (`007`),
 * decimals (`3.14`), 12-hour times with a meridiem (`1:49 PM`), decades (`1770s`, `'90s`) and
 * bare years 1000 to 2099. Left alone: version strings, grouped numbers (`1,234`), digits glued
 * to letters, colon numbers without a meridiem, invalid times and 24-hour times.
 *
 * Not ported: iOS's first pass, the NeMo FST normaliser (text-processing-rs). See the KOKORO-G2P
 * review note for what that changes.
 */
object KokoroEnglishTextNormalizer {
    /** Rewrites strict standalone numeric forms, most specific rule first. */
    fun normalize(text: String): String {
        var result = text
        result = apply(meridiemTime, result, ::spellMeridiemTime)
        result = apply(decade, result, ::spellDecade)
        result = apply(decimal, result, ::spellDecimal)
        result = apply(ordinal, result, ::spellOrdinal)
        result = apply(leadingZero, result, ::spellLeadingZero)
        result = apply(year, result, ::spellYear)
        result = apply(cardinal, result, ::spellCardinal)
        return result
    }

    // A standalone number is not glued to a letter, a digit, or a `. , :` that would make it part
    // of a word, version, grouped number or clock value. A trailing sentence period is allowed.
    private const val LEAD = """(?<![A-Za-z0-9.,:])"""
    private const val TRAIL = """(?![A-Za-z0-9])(?![.,:][0-9])"""

    // ICU's `\s` (Foundation's regex engine): tab, newline, form feed, carriage return, `\p{Z}`.
    // Written out so the JVM and Android agree.
    private const val SPACE = """[\t\n\f\r\p{Z}]"""

    private val meridiemTime =
        Regex(LEAD + """(1[0-2]|[1-9]):([0-5][0-9])$SPACE*([AaPp])(?:\.[Mm]\.?|[Mm])""" + """(?![A-Za-z])""")
    private val decade = Regex(LEAD + """'?([0-9]{4}|[0-9]{2})s""" + """(?![A-Za-z0-9])""")
    private val decimal = Regex(LEAD + """([0-9]+)\.([0-9]+)""" + TRAIL)
    private val ordinal = Regex(LEAD + """([0-9]+)(st|nd|rd|th)""" + """(?![A-Za-z])""")
    private val leadingZero = Regex(LEAD + """(0[0-9]+)""" + TRAIL)
    private val year = Regex(LEAD + """([0-9]{4})""" + TRAIL)
    private val cardinal = Regex(LEAD + """([0-9]+)""" + TRAIL)

    private fun spellMeridiemTime(groups: List<String>): String? {
        val spoken = spaced(KokoroNumberReader.clockTime(groups[1].toLong(), groups[2].toLong()) ?: return null)
        val meridiem = if (groups[3].lowercase() == "p") "p m" else "a m"
        return "$spoken $meridiem"
    }

    private fun spellDecade(groups: List<String>): String? {
        val digits = groups[1]
        // Only `…0` decades with a century to anchor them (`'00s` is left alone).
        val value = digits.toLongOrNull() ?: return null
        if (digits.last() != '0' || value == 0L) return null
        val base = spaced(
            (if (digits.length == 4) KokoroNumberReader.year(value) else KokoroNumberReader.cardinal(value)) ?: return null
        )
        if (base.isEmpty()) return null
        return pluralizeLastWord(base)
    }

    private fun spellYear(groups: List<String>): String? {
        val value = groups[1].toLongOrNull() ?: return null
        if (value !in 1000L..2099L) return null
        return spaced(KokoroNumberReader.year(value) ?: return null)
    }

    private fun spellDecimal(groups: List<String>): String? {
        val integerPart = cardinalWords(groups[1]) ?: return null
        return "$integerPart point ${KokoroNumberReader.digits(groups[2])}"
    }

    private fun spellOrdinal(groups: List<String>): String? {
        val value = groups[1].toLongOrNull() ?: return null
        if (expectedOrdinalSuffix(value) != groups[2].lowercase()) return null
        return spaced(KokoroNumberReader.ordinal(value) ?: return null)
    }

    private fun spellLeadingZero(groups: List<String>): String = KokoroNumberReader.digits(groups[1])

    private fun spellCardinal(groups: List<String>): String? = cardinalWords(groups[1])

    /** `null` when the digits overflow a 64-bit integer or have no words (iOS leaves them as digits). */
    private fun cardinalWords(digits: String): String? =
        digits.toLongOrNull()?.let(KokoroNumberReader::cardinal)?.let(::spaced)

    private fun expectedOrdinalSuffix(number: Long): String {
        if (number % 100 in 11L..13L) return "th"
        return when (number % 10) {
            1L -> "st"
            2L -> "nd"
            3L -> "rd"
            else -> "th"
        }
    }

    private fun spaced(text: String) = text.replace('-', ' ')

    /** `seventy` to `seventies`; anything else takes `s` (`hundreds`, `thousands`). */
    private fun pluralizeLastWord(text: String): String {
        val words = text.split(' ').filter { it.isNotEmpty() }.toMutableList()
        val last = words.lastOrNull() ?: return text
        words[words.size - 1] = if (last.endsWith("y")) last.dropLast(1) + "ies" else last + "s"
        return words.joinToString(" ")
    }

    /** Replaces each match with [transform]'s result; `null` leaves that match as written. */
    private fun apply(regex: Regex, text: String, transform: (List<String>) -> String?): String {
        val matches = regex.findAll(text).toList()
        if (matches.isEmpty()) return text
        val out = StringBuilder(text)
        for (match in matches.asReversed()) {
            val groups = match.groups.map { it?.value ?: "" }
            val replacement = transform(groups) ?: continue
            out.replace(match.range.first, match.range.last + 1, replacement)
        }
        return out.toString()
    }
}

/**
 * Number words for [KokoroEnglishTextNormalizer], written for this app (no number library).
 *
 * [cardinal] matches Foundation's `NumberFormatter` `.spellOut` in `en_US_POSIX`, which iOS uses:
 * hyphenated tens (`twenty-one`), no "and", and no words past the quadrillions (ICU switches to
 * digits there, so iOS leaves such numbers as written).
 */
internal object KokoroNumberReader {
    private val ones = listOf(
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"
    )
    private val tens = listOf("", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety")
    private val scales = listOf(
        1_000_000_000_000_000L to "quadrillion",
        1_000_000_000_000L to "trillion",
        1_000_000_000L to "billion",
        1_000_000L to "million",
        1_000L to "thousand"
    )
    private val ordinalWords = mapOf(
        1L to "first", 2L to "second", 3L to "third", 4L to "fourth", 5L to "fifth", 6L to "sixth",
        7L to "seventh", 8L to "eighth", 9L to "ninth", 10L to "tenth", 11L to "eleventh", 12L to "twelfth",
        13L to "thirteenth", 14L to "fourteenth", 15L to "fifteenth", 16L to "sixteenth",
        17L to "seventeenth", 18L to "eighteenth", 19L to "nineteenth"
    )

    /** `null` for negatives and for 10^18 and above. */
    fun cardinal(number: Long): String? {
        if (number < 0 || number >= 1_000_000_000_000_000_000L) return null
        return spell(number)
    }

    private fun spell(number: Long): String {
        if (number < 20) return ones[number.toInt()]
        if (number < 100) {
            val unit = number % 10
            return tens[(number / 10).toInt()] + if (unit == 0L) "" else "-" + ones[unit.toInt()]
        }
        if (number < 1000) {
            val rest = number % 100
            return ones[(number / 100).toInt()] + " hundred" + if (rest == 0L) "" else " " + spell(rest)
        }
        for ((scale, name) in scales) {
            if (number >= scale) {
                val rest = number % scale
                return spell(number / scale) + " " + name + if (rest == 0L) "" else " " + spell(rest)
            }
        }
        error("unreachable")
    }

    /**
     * `SayAsInterpreter.ordinalWord`: 1 to 19 from a table, otherwise the cardinal with its last
     * word made ordinal (`twenty-first`, `one hundredth`, `twentieth`).
     */
    fun ordinal(number: Long): String? {
        ordinalWords[number]?.let { return it }
        val spelled = cardinal(number) ?: return null
        return addOrdinalSuffix(spelled, number)
    }

    private fun addOrdinalSuffix(spelled: String, number: Long): String {
        val lastDigit = number % 10
        // iOS appends `th` to a final `twelve` (`one hundred twelveth`). That branch only runs on
        // iOS when its NeMo pass has declined the text, and NeMo says `twelfth`, so this says
        // `twelfth` too.
        if (spelled.endsWith("twelve")) return spelled.dropLast(6) + "twelfth"
        when (lastDigit) {
            1L -> if (spelled.endsWith("one")) return spelled.dropLast(3) + "first"
            2L -> if (spelled.endsWith("two")) return spelled.dropLast(3) + "second"
            3L -> if (spelled.endsWith("three")) return spelled.dropLast(5) + "third"
            5L -> if (spelled.endsWith("five")) return spelled.dropLast(4) + "fifth"
            8L -> if (spelled.endsWith("eight")) return spelled.dropLast(5) + "eighth"
            9L -> if (spelled.endsWith("nine")) return spelled.dropLast(4) + "ninth"
            0L -> if (spelled.endsWith("y")) return spelled.dropLast(1) + "ieth"
        }
        return spelled + "th"
    }

    /**
     * `SayAsInterpreter.interpretYear`: `nineteen eighty-five`, `nineteen oh five`,
     * `nineteen hundred`, `two thousand`, `two thousand five`; other values as cardinals.
     */
    fun year(year: Long): String? {
        if (year in 1000L..9999L) {
            val century = year / 100
            val remainder = year % 100
            val centuryWords = cardinal(century) ?: return null
            return when {
                remainder == 0L -> if (year == 2000L) "two thousand" else "$centuryWords hundred"
                year in 2000L..2009L -> "two thousand " + cardinal(remainder)
                remainder in 1L..9L -> "$centuryWords oh " + cardinal(remainder)
                else -> "$centuryWords " + cardinal(remainder)
            }
        }
        return cardinal(year)
    }

    /** `007` to `zero zero seven`; non-digits are skipped. */
    fun digits(text: String): String = text.filter { it in '0'..'9' }.map { ones[it - '0'] }.joinToString(" ")

    /** `SayAsInterpreter.interpretClockTime`: `nine o'clock`, `three oh five`, `one forty-nine`. */
    fun clockTime(hours: Long, minutes: Long): String? {
        val hourWords = cardinal(hours) ?: return null
        return when (minutes) {
            0L -> "$hourWords o'clock"
            in 1L..9L -> "$hourWords oh " + cardinal(minutes)
            else -> "$hourWords " + (cardinal(minutes) ?: return null)
        }
    }
}
