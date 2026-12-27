import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Sizes a generated cover's title so it breaks only between words.
///
/// SwiftUI's `Text` breaks a word letter by letter when the word alone is wider than the
/// line (owner, Kudos Next screenshot 2026-12-15: "Accompanyi / ng" on a Home cover), and
/// `minimumScaleFactor` never steps in, because the wrapped text still fits its three
/// lines. So the cover measures its widest word at the title's font and, when that word
/// would not fit the text column, lowers the font size until it does. The title still
/// wraps between words and still stops at three lines.
///
/// Cover words are drawn at fixed sizes derived from the cover's width (they do not
/// follow Dynamic Type), so the fit depends only on the title, its style and the width.
enum GeneratedCoverTitleFit {
    /// Share of the text column the widest word may use, so a rounding difference
    /// between this measurement and SwiftUI's layout never tips it onto two lines.
    static let safety: CGFloat = 0.95
    /// The smallest share of the designed size a title shrinks to. A single word longer
    /// than this allows (a keyboard-mash title) still breaks rather than vanishing.
    static let minimumScale: CGFloat = 0.55

    /// The font size for `title` in a column `columnWidth` points wide. `tracking` is the
    /// extra space SwiftUI adds after each character (style 2), which does not scale.
    static func fontSize(
        title: String,
        designedSize: CGFloat,
        style: Int,
        columnWidth: CGFloat,
        tracking: CGFloat = 0,
        boldText: Bool = false
    ) -> CGFloat {
        guard designedSize > 0, columnWidth > 0 else { return designedSize }
        let key = "\(style)|\(designedSize)|\(columnWidth)|\(tracking)|\(boldText)|\(title)" as NSString
        if let cached = cache.object(forKey: key) { return CGFloat(cached.doubleValue) }

        let text = style == 2 ? title.uppercased() : title
        let room = columnWidth * safety
        var size = designedSize
        for word in breakableWords(in: text) {
            // Width per point, measured at the designed size and not rounded (rounding
            // a tiny measurement up would shrink covers that already fit), then solve
            // size * unit + tracking * characters <= room.
            let unit = rawWidth(of: word, size: designedSize, style: style, bold: boldText) / designedSize
            guard unit > 0 else { continue }
            let trackingWidth = tracking * CGFloat(word.count)
            var fits = (room - trackingWidth) / unit
            // The system fonts change their cut with point size (a smaller size is a
            // little wider per point), so check the solved size itself and step down
            // again while the word still overflows.
            var step = 0
            while fits < size, step < 3 {
                let candidate = max(fits, designedSize * minimumScale)
                let drawn = rawWidth(of: word, size: candidate, style: style, bold: boldText)
                guard drawn > 0, drawn + trackingWidth > room else { break }
                fits = candidate * (room - trackingWidth) / drawn
                step += 1
            }
            size = min(size, fits)
        }
        let result = max(size, designedSize * minimumScale)
        cache.setObject(NSNumber(value: Double(result)), forKey: key)
        return result
    }

    /// The pieces a line can break between: words split at white space, and after a
    /// hyphen, dash or slash, which Core Text also breaks after. Scripts written
    /// without spaces (Chinese, Japanese, Korean, Thai and their neighbours) break
    /// between characters, so each of their characters is a piece of its own;
    /// treating a whole title as one word would shrink it for nothing.
    static func breakableWords(in text: String) -> [String] {
        var pieces: [String] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            var current = ""
            for character in word {
                if breaksAround(character) {
                    if !current.isEmpty { pieces.append(current) }
                    pieces.append(String(character))
                    current = ""
                    continue
                }
                current.append(character)
                if "-\u{2010}\u{2013}\u{2014}/".contains(character) {
                    pieces.append(current)
                    current = ""
                }
            }
            if !current.isEmpty { pieces.append(current) }
        }
        return pieces
    }

    /// Characters of scripts that line-break between characters rather than at spaces.
    /// Every scalar is checked: a cluster whose first scalar is not the letter still
    /// breaks when a later one is.
    private static func breaksAround(_ character: Character) -> Bool {
        character.unicodeScalars.contains { breaksAround($0.value) }
    }

    private static func breaksAround(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0x0E00...0x0EFF, // Thai, Lao
             0x1000...0x109F, // Myanmar
             0x1100...0x11FF, // Hangul jamo
             0x1780...0x17FF, // Khmer
             0x3130...0x318F, // Hangul compatibility jamo
             0x2E80...0x2FFF, // CJK radicals
             0x3000...0x303F, // CJK punctuation
             0x3040...0x30FF, // Hiragana, Katakana
             0x3100...0x31FF, // Bopomofo, Katakana extensions
             0x3400...0x4DBF, // CJK extension A
             0x4E00...0x9FFF, // CJK unified ideographs
             0xA960...0xA97F, // Hangul jamo extended-A
             0xAC00...0xD7AF, // Hangul syllables
             0xD7B0...0xD7FF, // Hangul jamo extended-B
             0xF900...0xFAFF, // CJK compatibility ideographs
             0xFF00...0xFFEF, // Full-width forms
             0x20000...0x3FFFF: // CJK extensions B and later
            return true
        default:
            return false
        }
    }

    /// The width of `word` in the cover's title font for `style` at `size` points:
    /// 2 is bold sans, 1 semibold serif italic, anything else semibold serif.
    static func width(of word: String, size: CGFloat, style: Int, bold: Bool = false) -> CGFloat {
        ceil(rawWidth(of: word, size: size, style: style, bold: bold))
    }

    private static func rawWidth(of word: String, size: CGFloat, style: Int, bold: Bool) -> CGFloat {
        let font = titleFont(size: size, style: style, bold: bold)
        return (word as NSString).size(withAttributes: [.font: font]).width
    }

    private static let cache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 512
        return cache
    }()

    #if canImport(UIKit)
    /// `bold` is the view's Bold Text setting (`legibilityWeight == .bold`): SwiftUI
    /// then draws the system font a step heavier, so the measurement does too.
    private static func titleFont(size: CGFloat, style: Int, bold: Bool) -> UIFont {
        let weight: UIFont.Weight = style == 2 ? (bold ? .heavy : .bold) : (bold ? .bold : .semibold)
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard style != 2 else { return base }
        var descriptor = base.fontDescriptor
        if let serif = descriptor.withDesign(.serif) { descriptor = serif }
        if style == 1 {
            // `withSymbolicTraits` can drop the semibold weight (weight isn't a symbolic
            // trait), which would measure a narrower font than SwiftUI draws. Set the
            // italic trait and the weight together instead.
            var traits = descriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any] ?? [:]
            traits[.symbolic] = descriptor.symbolicTraits.union(.traitItalic).rawValue
            traits[.weight] = weight.rawValue
            descriptor = descriptor.addingAttributes([.traits: traits])
        }
        return UIFont(descriptor: descriptor, size: size)
    }
    #elseif canImport(AppKit)
    private static func titleFont(size: CGFloat, style: Int, bold: Bool) -> NSFont {
        let weight: NSFont.Weight = style == 2 ? (bold ? .heavy : .bold) : (bold ? .bold : .semibold)
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard style != 2 else { return base }
        var descriptor = base.fontDescriptor
        if let serif = descriptor.withDesign(.serif) { descriptor = serif }
        guard style == 1 else { return NSFont(descriptor: descriptor, size: size) ?? base }
        // `withSymbolicTraits` drops the semibold weight, the same way UIFont's does,
        // so the measurement is narrower than the italic SwiftUI draws and a long
        // word still splits. Set the italic trait and the weight together.
        var traits = descriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any] ?? [:]
        traits[.symbolic] = descriptor.symbolicTraits.union(.italic).rawValue
        traits[.weight] = weight.rawValue
        let italic = descriptor.addingAttributes([.traits: traits])
        return NSFont(descriptor: italic, size: size) ?? base
    }
    #endif
}
