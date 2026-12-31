import Foundation

/// Where the chapters of a saved copy are in the one that replaces it, by their text. A name
/// or a number says less: chapters without names look alike, two can share one, and an
/// author's note is swapped for the next chapter under the same number.
nonisolated struct AO3HTMLChapterMoves: Sendable {
    typealias Entry = AO3HTMLDownloadParser.ChapterIndexEntry

    /// Titles, folded: chapter N is at N - 1.
    private let oldTitles: [String]
    private let newTitles: ReaderChapterTitles
    /// For each old chapter whose text the new copy has too, its number there.
    private let kept: [Int?]

    init(from old: [Entry], to new: [Entry]) {
        oldTitles = old.map { ReaderChapterTitles.folded($0.title) }
        newTitles = ReaderChapterTitles(new.map(\.title))
        // A text that is there twice ("Placeholder.") says nothing about which one is meant.
        func numbers(_ entries: [Entry]) -> [String: Int] {
            Dictionary(entries.enumerated().map { ($1.contentHash, $0 + 1) }) { _, _ in 0 }
        }
        let before = numbers(old), after = numbers(new)
        kept = old.map { entry in
            guard before[entry.contentHash] != 0, let number = after[entry.contentHash], number > 0 else { return nil }
            return number
        }
    }

    /// The old copy's chapter `number` is the one a stored place means: its title says so too.
    func knows(_ number: Int, titled title: String) -> Bool {
        guard oldTitles.indices.contains(number - 1) else { return false }
        return title.isEmpty || oldTitles[number - 1] == ReaderChapterTitles.folded(title)
    }

    /// Where `fraction` of the way through old chapter `number` is now.
    func place(inChapter number: Int, fraction: Double) -> (chapter: Int, fraction: Double)? {
        guard kept.indices.contains(number - 1), !newTitles.titles.isEmpty else { return nil }
        if let now = kept[number - 1] { return (now, fraction) }
        // Its text changed. A name of its own finds it.
        let title = oldTitles[number - 1]
        let isGone = newTitles.lacksName(in: title)
        if !isGone, let now = newTitles.numberByName(title) { return (now, fraction) }
        // Otherwise it is between the chapters around it that didn't change.
        let before = kept[..<(number - 1)].lastIndex { $0 != nil }
        let after = kept[number...].firstIndex { $0 != nil }
        let start = (old: before.map { $0 + 1 } ?? 0, new: before.flatMap { kept[$0] } ?? 0)
        let end = (
            old: after.map { $0 + 1 } ?? kept.count + 1,
            new: after.flatMap { kept[$0] } ?? newTitles.titles.count + 1
        )
        guard start.new < end.new else { return nil }
        let had = end.old - start.old - 1, has = end.new - start.new - 1
        guard has > 0 else {
            // Taken out: the start of what follows it, or the end of what is left.
            return after == nil ? (start.new, 1) : (end.new, 0)
        }
        guard has < had else {
            // As many as before: this one was edited and given another name, and the place holds.
            // Not when it had been read to its end, or when there are more: then it may be new.
            let mayBeNew = isGone && (has > had || fraction >= AO3HTMLLibraryStore.Progress.chapterEnd)
            return (start.new + number - start.old, mayBeNew ? 0 : fraction)
        }
        // Several made into fewer: about as far through the ones there are now.
        let through = (Double(number - start.old - 1) + min(max(fraction, 0), 1)) / Double(had) * Double(has)
        let step = min(Int(through), has - 1)
        return (start.new + 1 + step, min(through - Double(step), 1))
    }

    /// How many chapters are read in the new copy, for a reader who had read `count` of the old
    /// one to their ends. A last one that was swapped for another ("Author's note") isn't read.
    func chaptersRead(_ count: Int) -> Int? {
        var last = min(count, kept.count)
        guard last > 0 else { return nil }
        if kept[last - 1] == nil, newTitles.lacksName(in: oldTitles[last - 1]) { last -= 1 }
        return last == 0 ? 0 : place(inChapter: last, fraction: 1)?.chapter
    }
}
