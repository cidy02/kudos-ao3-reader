// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
//
// Counts words the way AO3 reports them after posting, per docs/cleanroom/specs/word-counter-spec.md.
// Process record: docs/cleanroom/wordcounter-process-record.md.

import Foundation
import SwiftSoup

nonisolated enum AO3WordCounter {
    nonisolated struct Breakdown: Equatable, Sendable {
        let total: Int
        let scriptCharacters: Int
    }

    /// Words in an HTML fragment: `measure(html).total`.
    static func count(_ html: String) -> Int {
        measure(html).total
    }

    /// Words in an HTML fragment. Only text nodes count, each on its own; tags, attributes,
    /// comments and `script`/`style` data do not. If SwiftSoup can't parse the input, the raw
    /// string is counted as plain text.
    static func measure(_ html: String) -> Breakdown {
        if html.isEmpty { return Breakdown(total: 0, scriptCharacters: 0) }
        let document: Document
        do {
            document = try SwiftSoup.parseBodyFragment(html)
        } catch {
            return measureText(html)
        }
        var tally = Tally()
        // Iterative walk, so a deeply nested chapter can't overflow the stack. Order doesn't
        // matter: node counts are simply added.
        var stack: [Node] = [document.body() ?? document]
        while let node = stack.popLast() {
            if let text = node as? TextNode {
                tally.add(text.getWholeText())
                continue
            }
            // DataNode (script/style contents) and Comment are not text and have no children.
            for index in 0..<node.childNodeSize() {
                stack.append(node.childNode(index))
            }
        }
        return tally.breakdown
    }

    /// Words in plain text: `measureText(text).total`.
    static func countText(_ text: String) -> Int {
        measureText(text).total
    }

    /// Words in plain text.
    ///
    /// - `--` is a dash and separates words; any other `-` is dropped, as are `'`, `’` and `‘`,
    ///   so "don't" and "well-known" are one word each.
    /// - Each Han, Hiragana, Katakana or Thai character is a word on its own.
    /// - Each maximal run of other word characters (Alphabetic, marks, decimal digits,
    ///   connector punctuation, ZWNJ/ZWJ) is one word.
    /// - Everything else separates words.
    static func measureText(_ text: String) -> Breakdown {
        var tally = Tally()
        tally.add(text)
        return tally.breakdown
    }

    // MARK: - Scanning

    /// Running totals across one or more text nodes. Each `add` starts fresh, so a word never
    /// continues from one text node into the next.
    nonisolated private struct Tally {
        var total = 0
        var scriptCharacters = 0

        var breakdown: Breakdown { Breakdown(total: total, scriptCharacters: scriptCharacters) }

        mutating func add(_ text: String) {
            var inWord = false
            // An unpaired "-" was just seen. A second one makes "--", a dash (a separator).
            // Anything else means the first was a lone hyphen, which is simply dropped.
            var pendingHyphen = false

            for scalar in text.unicodeScalars {
                if scalar == "-" {
                    if pendingHyphen {
                        pendingHyphen = false
                        inWord = false
                    } else {
                        pendingHyphen = true
                    }
                    continue
                }
                pendingHyphen = false

                switch scalar {
                case "'", "\u{2019}", "\u{2018}":
                    continue  // dropped: joins its neighbours
                default:
                    break
                }

                if AO3WordCounter.isCountedScript(scalar) {
                    total += 1
                    scriptCharacters += 1
                    inWord = false
                } else if AO3WordCounter.isWordCharacter(scalar) {
                    if !inWord {
                        total += 1
                        inWord = true
                    }
                } else {
                    inWord = false
                }
            }
        }
    }

    // MARK: - Character classes

    /// Alphabetic, any mark (Mn, Mc, Me), decimal digit, connector punctuation, or a joiner.
    private static func isWordCharacter(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        if value < 0x80 {
            // ASCII fast path: letters, digits and "_".
            return (value >= 0x61 && value <= 0x7A) || (value >= 0x41 && value <= 0x5A)
                || (value >= 0x30 && value <= 0x39) || value == 0x5F
        }
        let properties = scalar.properties
        if properties.isAlphabetic || properties.isJoinControl { return true }
        switch properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .connectorPunctuation:
            return true
        default:
            return false
        }
    }

    /// Script is Han, Hiragana, Katakana or Thai.
    private static func isCountedScript(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        if value < 0x0E01 { return false }
        var low = 0
        var high = countedScriptRanges.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = countedScriptRanges[mid]
            if value < range.lowerBound {
                high = mid - 1
            } else if value > range.upperBound {
                low = mid + 1
            } else {
                return true
            }
        }
        return false
    }

    /// Code points whose Unicode Script property (Unicode 15.0.0) is Han, Hiragana, Katakana or
    /// Thai, sorted. Generated by docs/cleanroom/wordcounter-tools/script_ranges.rb, which asks
    /// Ruby's regex engine for `\p{Han}`, `\p{Hiragana}`, `\p{Katakana}` and `\p{Thai}`.
    /// Characters with Script=Common or Inherited (such as "ー", "、" and U+3099) are not here.
    private static let countedScriptRanges: [ClosedRange<UInt32>] = [
        0xE01...0xE3A, 0xE40...0xE5B, 0x2E80...0x2E99, 0x2E9B...0x2EF3,
        0x2F00...0x2FD5, 0x3005...0x3005, 0x3007...0x3007, 0x3021...0x3029,
        0x3038...0x303B, 0x3041...0x3096, 0x309D...0x309F, 0x30A1...0x30FA,
        0x30FD...0x30FF, 0x31F0...0x31FF, 0x32D0...0x32FE, 0x3300...0x3357,
        0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFA6D, 0xFA70...0xFAD9,
        0xFF66...0xFF6F, 0xFF71...0xFF9D, 0x16FE2...0x16FE3, 0x16FF0...0x16FF1,
        0x1AFF0...0x1AFF3, 0x1AFF5...0x1AFFB, 0x1AFFD...0x1AFFE, 0x1B000...0x1B122,
        0x1B132...0x1B132, 0x1B150...0x1B152, 0x1B155...0x1B155, 0x1B164...0x1B167,
        0x1F200...0x1F200, 0x20000...0x2A6DF, 0x2A700...0x2B739, 0x2B740...0x2B81D,
        0x2B820...0x2CEA1, 0x2CEB0...0x2EBE0, 0x2F800...0x2FA1D, 0x30000...0x3134A,
        0x31350...0x323AF,
    ]
}
