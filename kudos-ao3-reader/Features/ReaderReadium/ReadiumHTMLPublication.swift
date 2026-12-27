#if os(iOS)
import Foundation
import ReadiumShared
import ReadiumStreamer

/// A saved HTML copy as a Readium `Publication`, so it opens in the same reader an EPUB
/// does (`docs/html-library/DESIGN.md`, "Reader"). It is built in memory from the
/// sanitised file each time the reader opens: nothing is converted, unpacked or stored.
///
/// The services are the ones Readium's `EPUBParser` gives a reflowable EPUB, so Find,
/// Read Aloud and positions work the same on both.
enum ReadiumHTMLPublication {
    /// `language` is the work's own (`WorkLanguageCode`). AO3 marks every download "en".
    static func make(
        _ book: AO3HTMLBook, title: String, language: String?, hideTrailingEndNotes: Bool = false
    ) -> Publication {
        let links = book.pages.map { Link(href: $0.href, mediaType: .html, title: $0.title) }
        let manifest = Manifest(
            metadata: Metadata(
                conformsTo: [.epub],
                title: title,
                languages: language.map { [$0] } ?? [],
                layout: .reflowable
            ),
            readingOrder: links,
            tableOfContents: links
        )
        var container: Container = HTMLPageContainer(book: book, language: language)
        if hideTrailingEndNotes {
            let keys = ReadiumPublicationLoader.chapterEndResourceKeys(toc: links, readingOrder: links)
            if !keys.isEmpty {
                container = ReadiumPublicationLoader.hidingTrailingEndNotes(in: container, onPages: keys, of: .html)
            }
        }
        return Publication(
            manifest: manifest,
            container: container,
            servicesBuilder: .init(
                content: DefaultContentService.makeFactory(
                    resourceContentIteratorFactories: [HTMLResourceContentIterator.Factory()]
                ),
                positions: EPUBPositionsService.makeFactory(),
                search: ContentSearchService.makeFactory()
            )
        )
    }
}

/// The book's pages and its saved pictures by name. There is nothing else in it to ask for.
private nonisolated final class HTMLPageContainer: Container {
    var sourceURL: AbsoluteURL? { nil }
    let entries: Set<AnyURL>
    private let book: AO3HTMLBook
    private let pages: [String: HTMLPageResource]

    init(book: AO3HTMLBook, language: String?) {
        self.book = book
        entries = Set(book.pages.compactMap { AnyURL(string: $0.href) })
        pages = Dictionary(
            uniqueKeysWithValues: book.pages.indices.map {
                (book.pages[$0].href, HTMLPageResource(book: book, index: $0, language: language))
            }
        )
    }

    subscript(url: any URLConvertible) -> Resource? {
        let name = ReaderSectionBuilder.hrefKey(url.anyURL.removingQuery().removingFragment().string)
        return pages[name] ?? book.picture(named: name).map { HTMLPictureResource(file: $0) }
    }
}

/// A saved picture. Its kind comes from its bytes; the file's name says nothing.
private nonisolated final class HTMLPictureResource: Resource {
    var sourceURL: AbsoluteURL? { nil }
    private let file: URL

    init(file: URL) { self.file = file }

    private func bytes() throws -> Data { try Data(contentsOf: file, options: .mappedIfSafe) }

    func estimatedLength() async -> ReadResult<UInt64?> {
        .success((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap(\.self).map(UInt64.init))
    }

    func properties() async -> ReadResult<ResourceProperties> {
        let type = (try? bytes()).flatMap { AO3HTMLPictures.mediaType(of: $0) }.flatMap { MediaType($0) }
        return .success(ResourceProperties { $0.mediaType = type })
    }

    func stream(range: Range<UInt64>?, consume: @escaping (Data) -> Void) async -> ReadResult<Void> {
        do {
            let data = try bytes()
            if let range = range?.clamped(to: 0 ..< UInt64(data.count)) {
                consume(data.subdata(in: Int(range.lowerBound) ..< Int(range.upperBound)))
            } else {
                consume(data)
            }
            return .success(())
        } catch {
            return .failure(.access(.fileSystem(.io(error))))
        }
    }
}

private nonisolated final class HTMLPageResource: Resource {
    var sourceURL: AbsoluteURL? { nil }
    private let book: AO3HTMLBook
    private let index: Int
    private let language: String?

    init(book: AO3HTMLBook, index: Int, language: String?) {
        self.book = book
        self.index = index
        self.language = language
    }

    func estimatedLength() async -> ReadResult<UInt64?> { .success(nil) }

    /// Readium counts an EPUB chapter's positions by its compressed length in the
    /// archive. A page is compressed only to be measured, so page counts and time left
    /// come out as they do for the same work's EPUB.
    func properties() async -> ReadResult<ResourceProperties> {
        let text = book.text(at: index)
        let length = (try? (text as NSData).compressed(using: .zlib))?.length ?? text.count
        return .success(ResourceProperties {
            $0.mediaType = .html
            $0.archive = ArchiveProperties(entryLength: UInt64(length), isEntryCompressed: true)
        })
    }

    func stream(range: Range<UInt64>?, consume: @escaping (Data) -> Void) async -> ReadResult<Void> {
        let page = book.html(at: index, language: language)
        if let range = range?.clamped(to: 0 ..< UInt64(page.count)) {
            consume(page.subdata(in: Int(range.lowerBound) ..< Int(range.upperBound)))
        } else {
            consume(page)
        }
        return .success(())
    }
}
#endif
