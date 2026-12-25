import Foundation

/// Between the reader's places and the ones kept for HTML copies. A place names its
/// chapter by number, so it still means the same chapter after a re-download adds more;
/// the reader's own locator rides along for the exact line.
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

    /// There is a place inside the work to go back to, not only a date it was last read.
    /// The top of the preface is one: it counts the chapters before it (none).
    var isPlace: Bool {
        chapter > 0 || fraction > 0 || chapterNumber != nil || chaptersBefore != nil
    }
}

nonisolated extension AO3HTMLBook {
    /// The locator the reader opens a saved place at, empty for the start of the book
    /// (which is where an EPUB that was never opened starts too).
    func openingLocator(for place: AO3HTMLLibraryStore.Progress?) -> String {
        guard let place, place.isPlace else { return "" }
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
            // A chapter's own name follows it when a new chapter goes in before it.
            if let page = page(named: place.locator, numbered: number) { return (page, place.fraction) }
            // Chapters taken down since: the end of what is left.
            guard let page = pageIndex(ofChapter: number) else { return (lastChapter, 1) }
            return (page, place.fraction)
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

    /// The one page with the name the place's chapter had, when its number isn't that
    /// chapter's any more.
    private func page(named locator: String?, numbered number: Int) -> Int? {
        guard let title = locator.flatMap(WorkReadingPosition.title(from:)),
              let name = ReaderMarkPlacer.chapterName(title),
              pageIndex(ofChapter: number).map({ ReaderMarkPlacer.chapterName(pages[$0].title) != name }) ?? true
        else { return nil }
        let named = pages.indices.filter { ReaderMarkPlacer.chapterName(pages[$0].title) == name }
        return named.count == 1 ? named[0] : nil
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
