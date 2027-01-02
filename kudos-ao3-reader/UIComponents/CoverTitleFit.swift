import SwiftUI

/// How dark a card makes a cover so it can print on it.
nonisolated struct CoverScrim: Equatable, Sendable {
    var drawn: Double
    var art: Double
}

/// A cover's title shrinks until its longest word fits a line, so no word is
/// broken in two. It never goes below 11 pt (or below the drawn size, on a
/// thumbnail that already draws smaller).
nonisolated enum CoverTitleFit {
    static let floor: CGFloat = 11

    static func fit(_ title: String, style: Int, designSize: CGFloat, width: CGFloat)
        -> (size: CGFloat, wordsFit: Bool) {
        // The cover pads its words by a tenth of its width on each side.
        let available = width * 0.8
        let words = (style == 2 ? title.uppercased() : title)
            .split { $0.isWhitespace || $0 == "-" || $0 == "–" || $0 == "—" }
            .map(String.init)
        let tracking = style == 2 ? width / 112 * 0.6 : 0
        func longest(at size: CGFloat) -> CGFloat {
            words.map { measure($0, style: style, size: size) + tracking * CGFloat($0.count) }.max() ?? 0
        }
        let floor = min(Self.floor, designSize)
        var size = designSize
        let widest = longest(at: size)
        if widest > available, widest > 0 {
            size = max(floor, (size * available / widest * 2).rounded(.down) / 2)
        }
        // Glyph widths do not scale exactly with size; step down until it fits.
        while size > floor, longest(at: size) > available {
            size = max(floor, size - 0.5)
        }
        return (size, longest(at: size) <= available)
    }

    private static func measure(_ word: String, style: Int, size: CGFloat) -> CGFloat {
        #if canImport(UIKit)
        var font = UIFont.systemFont(ofSize: size, weight: style == 2 ? .bold : .semibold)
        if style != 2, let serif = font.fontDescriptor.withDesign(.serif) {
            let italic = style == 1 ? serif.withSymbolicTraits(.traitItalic) : nil
            font = UIFont(descriptor: italic ?? serif, size: size)
        }
        #else
        var font = NSFont.systemFont(ofSize: size, weight: style == 2 ? .bold : .semibold)
        if style != 2, let serif = font.fontDescriptor.withDesign(.serif) {
            let descriptor = style == 1 ? serif.withSymbolicTraits(.italic) : serif
            font = NSFont(descriptor: descriptor, size: size) ?? font
        }
        #endif
        return (word as NSString).size(withAttributes: [.font: font]).width
    }
}
