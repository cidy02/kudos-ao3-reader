import Foundation

/// Pure helpers for the chapter position slider: map a 0…1 thumb position to a
/// 1-based page, and format the live scrub label. Shared by the position card
/// preview and the seek-on-release navigation so they can't drift.
nonisolated enum ReaderChapterScrub {
    /// 1-based page for a continuous slider value within a chapter of `pageCount` pages.
    static func page(sliderValue: Double, pageCount: Int) -> Int {
        guard pageCount > 1 else { return max(1, pageCount) }
        let index = Int((sliderValue.clamped01 * Double(pageCount - 1)).rounded())
        return min(pageCount, max(1, index + 1))
    }

    /// "Page 3 of 12" for the live scrub preview.
    static func pageLabel(sliderValue: Double, pageCount: Int) -> String {
        let page = page(sliderValue: sliderValue, pageCount: pageCount)
        return "Page \(page) of \(max(1, pageCount))"
    }

    /// Zero-based index into `currentChapterPositions` (same rounding as page).
    static func positionIndex(sliderValue: Double, pageCount: Int) -> Int {
        guard pageCount > 1 else { return 0 }
        return min(pageCount - 1, max(0, page(sliderValue: sliderValue, pageCount: pageCount) - 1))
    }

    /// Snap `value` to `origin` as soon as the rounded page matches the origin
    /// page — same boundary as the page label / selection haptic, so the thumb
    /// locks to the `|` the moment “Page N” returns to the start page.
    static func snapped(
        value: Double,
        toOrigin origin: Double?,
        pageCount: Int
    ) -> Double {
        let value = value.clamped01
        guard let origin, pageCount > 1 else { return value }
        let pinned = origin.clamped01
        if page(sliderValue: value, pageCount: pageCount)
            == page(sliderValue: pinned, pageCount: pageCount) {
            return pinned
        }
        return value
    }

    // MARK: Snap points

    /// How near the chapter's start or end (as a share of the track) the thumb is drawn to it:
    /// never past the first or last page's own half-step, so in a long chapter the pages beside
    /// an end can still be stopped on.
    static func endMagnet(pageCount: Int) -> Double {
        min(0.025, 0.5 / Double(max(1, pageCount - 1)))
    }

    /// The places the thumb settles on. The bar spans the current chapter only, so the
    /// chapter's own start and end are the only chapter boundaries on it.
    enum Detent: Equatable {
        case origin, chapterStart, chapterEnd
    }

    /// Where a dragged thumb lands: the scrub's starting page first (that is how a drag is
    /// cancelled), then the chapter's start and end, and otherwise exactly where it is.
    /// An end that stands within reach of the starting point only draws its own page, so the
    /// pages beside it can still be reached from there.
    static func settled(value: Double, origin: Double?, pageCount: Int) -> Double {
        let value = value.clamped01
        guard pageCount > 1 else { return value }
        let page = page(sliderValue: value, pageCount: pageCount)
        let start = origin?.clamped01
        let magnet = endMagnet(pageCount: pageCount)
        if let start, page == self.page(sliderValue: start, pageCount: pageCount) { return start }
        if page == 1 || (value < magnet && (start ?? 1) > magnet) { return 0 }
        if page == pageCount || (value > 1 - magnet && (start ?? 0) < 1 - magnet) { return 1 }
        return value
    }

    /// The snap point a settled thumb stands on, if any.
    static func detent(at value: Double, origin: Double?, pageCount: Int) -> Detent? {
        guard pageCount > 1 else { return nil }
        if let origin, page(sliderValue: value, pageCount: pageCount) == page(sliderValue: origin, pageCount: pageCount) {
            return .origin
        }
        if value <= 0 { return .chapterStart }
        return value >= 1 ? .chapterEnd : nil
    }

    /// What the haptics watch during a drag; nil when nothing is being dragged.
    struct Stop: Equatable {
        let page: Int
        let detent: Detent?
    }

    enum Tick: Equatable {
        case snap, page
    }

    /// One tick per change: the firmer one on arriving at a snap point, the light one on any
    /// other page. Nothing as the drag begins or ends.
    static func tick(from old: Stop?, to new: Stop?) -> Tick? {
        guard let old, let new else { return nil }
        if let detent = new.detent, detent != old.detent { return .snap }
        return old.page == new.page ? nil : .page
    }

    /// One VoiceOver step: a tenth of the chapter, and always at least one page. It goes by page,
    /// past the snapping, so no snap point can hold it.
    static func adjusted(value: Double, forward: Bool, pageCount: Int) -> Double {
        guard pageCount > 1 else { return value.clamped01 }
        let step = max(1, Int((Double(pageCount) / 10).rounded()))
        let target = page(sliderValue: value, pageCount: pageCount) + (forward ? step : -step)
        return Double(min(pageCount, max(1, target)) - 1) / Double(pageCount - 1)
    }

    /// Whether the scrub preview page differs from the page under the origin `|`.
    static func isDeviatedFromOrigin(
        sliderValue: Double,
        origin: Double?,
        pageCount: Int
    ) -> Bool {
        guard let origin, pageCount > 0 else { return false }
        return page(sliderValue: sliderValue, pageCount: pageCount)
            != page(sliderValue: origin, pageCount: pageCount)
    }
}

private nonisolated extension Double {
    var clamped01: Double { min(1, max(0, self)) }
}
