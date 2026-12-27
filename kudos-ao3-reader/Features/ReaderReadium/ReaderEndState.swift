import Foundation

/// The navigator owns where the page ends. Only an explicit action opens a card there.
struct ReaderEndState: Equatable {
    /// Nonisolated so backup's allowlist can name this key. `KudosBackupSettings` is
    /// nonisolated and cannot read a MainActor static.
    nonisolated static let preferenceKey = "readerCardAtChapterEnds"
    static let defaultEnabled = true

    enum Boundary: Equatable {
        case chapter(ReaderChapterEndFacts.ChapterEnd)
        case publication

        static func resolve(
            atPublicationEnd: Bool, endingSpineIndex: Int?, sections: [ReaderSection]
        ) -> Self? {
            if atPublicationEnd { return .publication }
            return ReaderChapterEndFacts.chapterEnd(
                endingSpineIndex: endingSpineIndex, sections: sections
            ).map(Self.chapter)
        }

        func kind(isComplete: Bool, copyBehind: Bool) -> Kind {
            switch self {
            case let .chapter(end): .chapter(end)
            case .publication: isComplete ? .complete : .caughtUp(copyBehind: copyBehind)
            }
        }
    }

    enum Kind: Equatable {
        case chapter(ReaderChapterEndFacts.ChapterEnd)
        case complete
        case caughtUp(copyBehind: Bool)

        var heading: String {
            switch self {
            case let .chapter(end): ReaderChapterEndFacts.heading(chapter: end.storyChapter)
            case .complete: ReaderEndOfWorkFacts.heading(isComplete: true)
            case let .caughtUp(behind): ReaderEndOfWorkFacts.heading(isComplete: false, copyBehind: behind)
            }
        }

        enum Target: Equatable {
            case nextChapter(Int)
            case queue
            case subscribe
        }

        func target(hasQueue: Bool, canSubscribe: Bool, subscribed: Bool) -> Target? {
            switch self {
            case let .chapter(end): return .nextChapter(end.nextSpineIndex)
            case .caughtUp where canSubscribe && !subscribed: return .subscribe
            default: return hasQueue ? .queue : nil
            }
        }
    }

    private(set) var boundary: Boundary?
    private(set) var presented: Boundary?

    mutating func arrive(at end: Boundary?, scrubbing: Bool = false) {
        boundary = end
        // Live slider jumps must not tear down the control under the reader's finger.
        if !scrubbing { settle() }
    }

    /// Opens a card away from its page: the author's note in it was asked for.
    mutating func present(_ end: Boundary) {
        presented = end
    }

    mutating func settle() {
        if presented != boundary { dismiss() }
    }

    mutating func dismiss() {
        presented = nil
    }

    /// Page turns follow the publication's direction. A further upward drag at
    /// the bottom is also forward in scrolling mode.
    static func isForward(
        _ offset: CGSize, rightToLeft: Bool, scrolling: Bool, threshold: CGFloat = 32
    ) -> Bool {
        let forward = rightToLeft ? offset.width : -offset.width
        if forward > max(threshold, abs(offset.height)) { return true }
        return scrolling && -offset.height > max(threshold, abs(offset.width))
    }

    enum Input { case tab, forward }

    /// Returns a spine index only when the gesture should leave this chapter.
    mutating func handle(_ input: Input, chapterCards: Bool) -> Int? {
        guard let boundary else {
            // Opened from a link, on a page that isn't an end: a turn puts it away.
            dismiss()
            return nil
        }
        if input == .forward, case let .chapter(end) = boundary, presented != nil || !chapterCards {
            dismiss()
            return end.nextSpineIndex
        }
        presented = boundary
        return nil
    }

    /// The end tab, the card and its actions. Same gate as the rest of the reader:
    /// a blank rating conceals an AO3 work and leaves a local file with no AO3 id uncovered.
    static func allowsCard(
        work: SavedWork, remote: AO3WorkSummary?, gate: PrivacyGate, hideMature: Bool
    ) -> Bool {
        WorkPresentationPrivacy.allows(
            .work(CanonicalWork(local: work, remote: remote)),
            gate: gate,
            enabled: hideMature
        )
    }

    /// Up next may name a queued work only when that same gate would.
    static func allowsQueuedWork(_ next: SavedWork, gate: PrivacyGate, hideMature: Bool) -> Bool {
        !gate.isConcealed(next, enabled: hideMature)
    }

    /// A forward swipe, edge tap or key opens the card instead of turning, when a
    /// card applies. The chapter card is the setting: off, the turn goes to the
    /// next spine item (Slide, Curl, and an `.other` item between chapters).
    /// The End and caught-up still take the turn. `requireUnpresented` is the
    /// swipe, which only claims the gesture that opens the card; a key or edge
    /// tap also continues a card that is already up, including one the tab opened
    /// while chapter cards are off.
    static func consumesForwardTurn(
        boundary: Boundary?,
        presented: Boundary?,
        chapterCards: Bool,
        allowsCard: Bool,
        hasPresentedFirstPage: Bool,
        chromeBlocks: Bool,
        editingSlider: Bool,
        requireUnpresented: Bool
    ) -> Bool {
        guard hasPresentedFirstPage, let boundary = boundary ?? presented, allowsCard,
              !chromeBlocks, !editingSlider else { return false }
        if presented != nil { return !requireUnpresented }
        if boundary == .publication { return true }
        return chapterCards
    }

    /// Privacy relock. The card's title, note and counts must not stay presented.
    mutating func applyAllowsCard(_ allowsCard: Bool) {
        if !allowsCard { dismiss() }
    }
}
