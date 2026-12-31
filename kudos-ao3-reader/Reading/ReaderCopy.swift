import Foundation

/// Which saved copy of a work the reader has open. Both open in the same reader; what
/// differs is the file, and where the reading place is kept.
///
/// An EPUB's place lives on the work and syncs. An HTML copy's place stays on this
/// device (`AO3HTMLLibraryStore`): sync picks whose EPUB place wins by the work's
/// progress dates, so an HTML place written there would replace another device's place
/// with one its EPUB doesn't have.
nonisolated enum ReaderCopy: Equatable, Sendable {
    case epub
    case html

    /// Every page of an HTML copy has a name that starts with this, so a stored locator
    /// says by itself which copy it is a place in. The last path component carries it,
    /// because `ReaderSectionBuilder.hrefKey` compares nothing else.
    static let htmlPagePrefix = "kudos-html-"

    /// The copy a page belongs to.
    init(pageHref href: String) {
        self = ReaderSectionBuilder.hrefKey(href).hasPrefix(Self.htmlPagePrefix) ? .html : .epub
    }

    /// The copy a stored Readium locator is a place in. Plain JSON, so it needs no
    /// Readium and works on macOS. Anything unreadable is an EPUB place, which is what
    /// every locator stored before HTML copies was.
    init(locatorString: String) {
        guard locatorString.contains(Self.htmlPagePrefix),
              let object = try? JSONSerialization.jsonObject(with: Data(locatorString.utf8)) as? [String: Any],
              let href = object["href"] as? String
        else {
            self = .epub
            return
        }
        self.init(pageHref: href)
    }
}
