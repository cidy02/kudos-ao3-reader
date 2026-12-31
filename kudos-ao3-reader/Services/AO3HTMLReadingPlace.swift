import Foundation

/// Between the reader's places and the ones kept for HTML copies. A place names its
/// chapter by number, so it still means the same chapter after a re-download adds more;
/// the reader's own locator rides along for the exact line and the chapter's title.
nonisolated extension AO3HTMLLibraryStore.Progress {
    /// The place at `progression` (0…1) through the page called `href`, or nil when the
    /// open book has no such page.
    init?(
        href: String, progression: Double, locator: String,
        sections: [ReaderSection], replacing previous: Self?, copyHolds held: Int? = nil, at date: Date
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
            // counts too few chapters, or too many, and `install` already counted the new ones.
            chapterCount: held ?? max(previous?.chapterCount ?? 0, sections.count { $0.kind == .chapter }),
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
    init(afterChapter number: Int, of chapterCount: Int, replacing previous: Self? = nil) {
        self.init(
            chapter: number, fraction: 0, readAt: previous?.readAt, chapterCount: chapterCount,
            chaptersBefore: number, seededFrom: previous?.seededFrom,
            seededChapterCount: previous?.seededChapterCount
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
    /// follows it now, or the end of what is left. `moves`, where the copy it was in is still
    /// at hand, knows more than the titles do.
    func moved(toChapters titles: [String], by moves: AO3HTMLChapterMoves? = nil) -> Self {
        var place = self
        if place.chapterCount != nil { place.chapterCount = titles.count }
        if let before = chaptersBefore {
            place.chaptersBefore = min(moves?.chaptersRead(before) ?? before, titles.count)
        }
        guard let number = chapterNumber, !titles.isEmpty else { return place }
        let title = locator.flatMap { WorkReadingPosition.title(from: $0) } ?? ""
        let (chapter, fraction) = whereabouts(number, title: title, in: titles, by: moves)
        // Read to its end, and there is more now.
        if number == chapterCount, self.fraction >= Self.chapterEnd, fraction >= Self.chapterEnd,
           titles.count > chapter {
            return Self(afterChapter: chapter, of: titles.count, replacing: self)
        }
        guard chapter != number || fraction != self.fraction else {
            // Its title as it is now, so that the next Update finds it by that.
            if !title.isEmpty, title != titles[chapter - 1] {
                place.locator = locator.map { AO3HTMLBook.locator($0, retitled: titles[chapter - 1]) }
            }
            return place
        }
        place.chapter = max(self.chapter + chapter - number, 0)
        place.chapterNumber = chapter
        place.fraction = fraction
        place.locator = Self(
            inChapter: chapter, title: titles[chapter - 1], fraction: fraction, chapterCount: titles.count
        ).locator
        (place.part, place.partCount, place.partFraction) = (nil, nil, nil)
        return place
    }

    private func whereabouts(
        _ number: Int, title: String, in titles: [String], by moves: AO3HTMLChapterMoves?
    ) -> (chapter: Int, fraction: Double) {
        if let moves, moves.knows(number, titled: title),
           let place = moves.place(inChapter: number, fraction: fraction), titles.indices.contains(place.chapter - 1) {
            return place
        }
        let chapters = ReaderChapterTitles(titles)
        guard let now = chapters.number(for: title, was: number) else { return (titles.count, 1) }
        // Another chapter has its number now, and there are fewer: this one was taken out.
        let isGone = now == number && titles.count < chapterCount ?? 0 && chapters.lacksName(in: title)
        return (now, isGone ? 0 : fraction)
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

    /// The same locator under the name its chapter has now.
    static func locator(_ locator: String, retitled title: String) -> String {
        guard var object = try? JSONSerialization.jsonObject(with: Data(locator.utf8)) as? [String: Any]
        else { return locator }
        object["title"] = title
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return locator }
        return String(decoding: data, as: UTF8.self)
    }

    private static func href(inLocator locator: String) -> String? {
        let object = try? JSONSerialization.jsonObject(with: Data(locator.utf8)) as? [String: Any]
        return object?["href"] as? String
    }
}
