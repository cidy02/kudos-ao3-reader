#if os(iOS)
import Foundation

/// Forward edge tap or key at an end. `openBook` installs one closure per open.
/// That closure keeps the view from then, so it must not read `allowsEndCard`
/// (that property's `remote` is a plain value). It reads `book.endCardAllowed`,
/// which the view copies from `allowsEndCard` whenever that changes.
@MainActor
enum ReaderEndCardKey {
    enum Result {
        /// The page turns.
        case passed
        /// The card opened, or the key was taken and did not move.
        case consumed
        /// The chapter card was already up and the key moved to the next spine item.
        case advanced
    }

    static func install(
        on book: ReadiumBook,
        chapterCards: @escaping @MainActor () -> Bool,
        chromeBlocks: @escaping @MainActor () -> Bool,
        editingSlider: @escaping @MainActor () -> Bool,
        onAdvance: @escaping @MainActor () -> Void
    ) {
        book.consumeForwardPageTurn = { [weak book] in
            guard let book else { return false }
            switch claim(
                book: book,
                chapterCards: chapterCards(),
                chromeBlocks: chromeBlocks(),
                editingSlider: editingSlider()
            ) {
            case .passed: return false
            case .consumed: return true
            case .advanced:
                onAdvance()
                return true
            }
        }
    }

    /// Reads `endCardAllowed` now. Capturing it in `install` leaves a key at
    /// The End on the privacy state from `openBook`.
    static func claim(
        book: ReadiumBook,
        chapterCards: Bool,
        chromeBlocks: Bool,
        editingSlider: Bool
    ) -> Result {
        let allowed = book.endCardAllowed
        guard ReaderEndState.consumesForwardTurn(
            boundary: book.endCard.boundary,
            presented: book.endCard.presented,
            chapterCards: chapterCards,
            allowsCard: allowed,
            hasPresentedFirstPage: book.hasPresentedFirstPage,
            chromeBlocks: chromeBlocks,
            editingSlider: editingSlider,
            requireUnpresented: false
        ) else { return .passed }
        guard allowed, !book.isLocatorIngestionBlocked, !editingSlider,
              book.endCard.boundary != nil else { return .consumed }
        if let index = book.endCard.handle(.forward, chapterCards: chapterCards) {
            book.go(toSpineIndex: index)
            return .advanced
        }
        return .consumed
    }
}
#endif
