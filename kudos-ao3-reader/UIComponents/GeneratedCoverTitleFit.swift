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
        tracking: CGFloat = 0
    ) -> CGFloat {
        guard designedSize > 0, columnWidth > 0 else { return designedSize }
        let key = "\(style)|\(designedSize)|\(columnWidth)|\(tracking)|\(title)" as NSString
        if let cached = cache.object(forKey: key) { return CGFloat(cached.doubleValue) }

        let text = style == 2 ? title.uppercased() : title
        let room = columnWidth * safety
        var size = designedSize
        for word in breakableWords(in: text) {
            // Width at 1 pt, then solve size * unit + tracking * characters <= room.
            let unit = width(of: word, size: 1, style: style)
            guard unit > 0 else { continue }
            let trackingWidth = tracking * CGFloat(word.count)
            let fits = (room - trackingWidth) / unit
            size = min(size, fits)
        }
        let result = max(size, designedSize * minimumScale)
        cache.setObject(NSNumber(value: Double(result)), forKey: key)
        return result
    }

    /// The pieces a line can break between: words split at white space, and after a
    /// hyphen, dash or slash, which Core Text also breaks after.
    static func breakableWords(in text: String) -> [String] {
        var pieces: [String] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            var current = ""
            for character in word {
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

    /// The width of `word` in the cover's title font for `style` at `size` points:
    /// 2 is bold sans, 1 semibold serif italic, anything else semibold serif.
    static func width(of word: String, size: CGFloat, style: Int) -> CGFloat {
        let font = titleFont(size: size, style: style)
        return ceil((word as NSString).size(withAttributes: [.font: font]).width)
    }

    private static let cache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 512
        return cache
    }()

    #if canImport(UIKit)
    private static func titleFont(size: CGFloat, style: Int) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: style == 2 ? .bold : .semibold)
        guard style != 2 else { return base }
        var descriptor = base.fontDescriptor
        if let serif = descriptor.withDesign(.serif) { descriptor = serif }
        if style == 1, let italic = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic)) {
            descriptor = italic
        }
        return UIFont(descriptor: descriptor, size: size)
    }
    #elseif canImport(AppKit)
    private static func titleFont(size: CGFloat, style: Int) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: style == 2 ? .bold : .semibold)
        guard style != 2 else { return base }
        var descriptor = base.fontDescriptor
        if let serif = descriptor.withDesign(.serif) { descriptor = serif }
        if style == 1 { descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.italic)) }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
    #endif
}
