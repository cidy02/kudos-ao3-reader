import Foundation

/// Between the reader's places and the ones kept for HTML copies. A place names its
/// chapter by number, so it still means the same chapter after a re-download adds more;
/// the reader's own locator rides along for the exact line and the chapter's title.
nonisolated extension AO3HTMLLibraryStore.Progress {
    /// The place at `progression` (0…1) through the page called `href`, or nil when the
    /// open book has no such page.
    init?(
        href: String, progression: Double, locator: String,
        sections: [ReaderSection], replacing previous: Self?, at date: Date
    ) {
        let key = ReaderSectionBuilder.hrefKey(href)
        guard let index = sections.firstIndex(where: { ReaderSectionBuilder.hrefKey($0.href) == key }) else {
            return nil
        }
        let number = sections[index].storyChapterIndex
        self.init(
            chapter: index,
            fraction: min(max(progression, 0), 1),
            readAt: date,
            chapterNumber: number,
            // Update can replace the file under an open reader. The book on screen then
            // counts too few chapters, and `install` already counted the new ones.
            chapterCount: max(previous?.chapterCount ?? 0, sections.count { $0.kind == .chapter }),
            chaptersBefore: number == nil ? sections[..<index].count { $0.kind == .chapter } : nil,
            locator: locator
        )
    }

    /// A place in a chapter that the reader hasn't been to, from what else is known.
    init(inChapter number: Int, title: String, fraction: Double, chapterCount: Int) {
        self.init(
            // A page index only as a hint: the reader finds the place by its chapter.
            chapter: number, fraction: fraction, chapterNumber: number, chapterCount: chapterCount,
            locator: AO3HTMLBook.locator(
                href: AO3HTMLBook.href(ofChapter: number), title: title, progression: fraction
            )
        )
    }

    /// The end of what was the last chapter, in a copy with more: the reader opens the first
    /// new one, and the shelves still count this many as read.
    init(afterChapter number: Int, of chapterCount: Int, readAt: Date? = nil) {
        self.init(
            chapter: number, fraction: 0, readAt: readAt, chapterCount: chapterCount, chaptersBefore: number
        )
    }

    /// A chapter's last page starts a little short of its end. High, because seeing a last
    /// page twice costs less than never seeing the last few of a long chapter.
    static let chapterEnd = 0.98

    /// There is a place inside the work to go back to, not only a date it was last read.
    /// The top of the preface is one: it counts the chapters before it (none).
    var isPlace: Bool {
        chapter > 0 || fraction > 0 || chapterNumber != nil || chaptersBefore != nil
    }

    /// The same place in a copy whose chapters are `titles`, where a chapter may have gone
    /// in or been taken out since. For a chapter that is gone, the start of the one that
    /// follows it now, or the end of what is left.
    func moved(toChapters titles: [String]) -> Self {
        var place = self
        if place.chapterCount != nil { place.chapterCount = titles.count }
        place.chaptersBefore = chaptersBefore.map { min($0, titles.count) }
        guard let number = chapterNumber, !titles.isEmpty else { return place }
        let title = locator.flatMap { WorkReadingPosition.title(from: $0) } ?? ""
        let chapters = ReaderChapterTitles(titles)
        let now = chapters.number(for: title, was: number)
        if now == number {
            if number == chapterCount, titles.count > number, fraction >= Self.chapterEnd {
                return Self(afterChapter: number, of: titles.count, readAt: readAt)
            }
            guard titles.count < chapterCount ?? 0, chapters.lacksName(in: title) else { return place }
            place.fraction = 0
            place.locator = Self(
                inChapter: number, title: titles[number - 1], fraction: 0, chapterCount: titles.count
            ).locator
            (place.part, place.partCount, place.partFraction) = (nil, nil, nil)
            return place
        }
        let chapter = now ?? titles.count
        let moved = Self(
            inChapter: chapter, title: titles[chapter - 1], fraction: now == nil ? 1 : fraction,
            chapterCount: titles.count
        )
        place.chapter = max(self.chapter + chapter - number, 0)
        place.chapterNumber = chapter
        place.fraction = moved.fraction
        place.locator = moved.locator
        (place.part, place.partCount, place.partFraction) = (nil, nil, nil)
        return place
    }
}

nonisolated extension AO3HTMLBook {
    /// The locator the reader opens a saved place at, empty for the start of the book
    /// (which is where an EPUB that was never opened starts too).
    func openingLocator(for place: AO3HTMLLibraryStore.Progress?) -> String {
        guard let place = place?.moved(toChapters: chapterTitles), place.isPlace else { return "" }
        let (page, progression) = opening(for: place)
        // The exact line, while its page is still the page the place is on.
        if let locator = place.locator, ReaderCopy(locatorString: locator) == .html,
           Self.href(inLocator: locator).map({ pageIndex(ofHref: $0) == page }) == true {
            return locator
        }
        return Self.locator(href: pages[page].href, title: pages[page].title, progression: progression)
    }

    private func opening(for place: AO3HTMLLibraryStore.Progress) -> (page: Int, progression: Double) {
        let lastChapter = pageIndex(ofChapter: chapterCount) ?? pages.count - 1
        if let number = place.chapterNumber {
            return pageIndex(ofChapter: number).map { ($0, place.fraction) } ?? (lastChapter, 1)
        }
        if let before = place.chaptersBefore {
            guard before > 0 else { return (0, place.fraction) }
            // Read to the end, and there is more now: the first new chapter.
            if before < chapterCount { return (pageIndex(ofChapter: before + 1) ?? lastChapter, 0) }
            guard let afterword = pages.lastIndex(where: { $0.kind == .afterword }) else { return (lastChapter, 1) }
            return (afterword, place.fraction)
        }
        // A place from an early test build, with no chapter numbers.
        return pages.indices.contains(place.chapter) ? (place.chapter, place.fraction) : (0, 0)
    }

    static func locator(href: String, title: String, progression: Double) -> String {
        let object: [String: Any] = [
            "href": href, "type": "text/html", "title": title,
            "locations": ["progression": min(max(progression, 0), 1)]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func href(inLocator locator: String) -> String? {
        let object = try? JSONSerialization.jsonObject(with: Data(locator.utf8)) as? [String: Any]
        return object?["href"] as? String
    }
}
