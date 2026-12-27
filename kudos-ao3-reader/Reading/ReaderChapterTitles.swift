import Foundation

/// Which chapter of the open book a stored chapter title means. A place or a mark can
/// come from the work's other copy, or from before a re-download put a chapter in or
/// took one out, so its chapter is found again by title and number.
nonisolated struct ReaderChapterTitles: Sendable {
    enum Meaning: Equatable {
        case preface
        case afterword
        /// "Chapter 3" or "Chapter 3: The Lamp", as AO3 heads every chapter of a work
        /// that has more than one.
        case numbered(Int, name: String?)
        /// A one-chapter work's only chapter goes by the work's own title.
        case onlyChapter
        case unknown
    }

    /// The story chapters' titles, in order: chapter N is at N - 1.
    let titles: [String]
    /// The work's own title, where a title from another copy may be it.
    private let workTitle: String

    init(_ titles: [String], workTitle: String = "") {
        self.titles = titles
        self.workTitle = Self.folded(workTitle)
    }

    /// The chapter's number here, or nil when it isn't here. `was` is its number when the
    /// title was stored, where that is known.
    func number(for title: String, was: Int? = nil) -> Int? {
        let stored = Self.folded(title)
        let same = titles.indices.filter { Self.folded(titles[$0]) == stored }
        if !stored.isEmpty, same.count == 1 { return same[0] + 1 }
        switch Self.meaning(of: title) {
        case let .numbered(number, name):
            // "Chapter 22" can be a one-chapter work's title. Its own number says so.
            let number = was ?? number
            guard let name, Self.name(in: titles.element(number - 1)) != name else { return existing(number) }
            // The chapter's own name follows it when another goes in before it.
            let named = titles.indices.filter { Self.name(in: titles[$0]) == name }.map { $0 + 1 }
            return named.min { (abs($0 - number), -$0) < (abs($1 - number), -$1) } ?? existing(number)
        case .onlyChapter:
            if was != nil || titles.count == 1 || stored == workTitle { return existing(1) }
            // An EPUB from elsewhere can list its chapters by name alone.
            let named = titles.indices.filter { Self.name(in: titles[$0]) == stored }
            return named.count == 1 ? named[0] + 1 : nil
        case .preface, .afterword, .unknown:
            return was.flatMap(existing)
        }
    }

    /// The one chapter here with the name in `title`; nil when it has none, or several do.
    func numberByName(_ title: String) -> Int? {
        guard let name = Self.name(in: title) else { return nil }
        let named = titles.indices.filter { Self.name(in: titles[$0]) == name }
        return named.count == 1 ? named[0] + 1 : nil
    }

    /// The title names a chapter, and no chapter here has that name.
    func lacksName(in title: String) -> Bool {
        guard let name = Self.name(in: title) else { return false }
        return !titles.contains { Self.name(in: $0) == name }
    }

    private func existing(_ number: Int) -> Int? {
        titles.indices.contains(number - 1) ? number : nil
    }

    static func meaning(of title: String) -> Meaning {
        let title = folded(title)
        switch title {
        case "": return .unknown
        // The summary is a page of its own in some EPUBs, and part of the preface here.
        case "preface", "summary": return .preface
        case "afterword": return .afterword
        default: break
        }
        // The reader's own name for an EPUB page that has none.
        if title.range(of: #"^section \d+$"#, options: .regularExpression) != nil { return .unknown }
        guard let heading = title.range(of: #"^chapter \d+(?:: |:|$)"#, options: .regularExpression),
              let number = Int(title[heading].filter(\.isNumber)) else { return .onlyChapter }
        let name = title[heading.upperBound...]
        return .numbered(number, name: name.isEmpty ? nil : String(name))
    }

    private static func name(in title: String?) -> String? {
        guard let title, case let .numbered(_, name) = meaning(of: title) else { return nil }
        return name
    }

    static func folded(_ title: String) -> String {
        title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

private nonisolated extension Array {
    func element(_ index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
