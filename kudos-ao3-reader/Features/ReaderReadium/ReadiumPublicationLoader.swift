#if os(iOS)
import Foundation
import ReadiumShared
import ReadiumStreamer

/// Opens a local EPUB file into a Readium `Publication`.
///
/// This is the Readium replacement for the custom parsing stack in
/// `EPUB.swift` (`MiniZip` + `OPFParser` + `NCXParser` + `NavTOCParser`). Where
/// the old code hand-rolled ZIP extraction and OPF/NCX/nav parsing, Readium's
/// `EPUBParser` produces a fully-formed `Publication` (metadata, reading order,
/// table of contents, resources) from the file.
///
/// Readium's navigator/shared modules link UIKit, so this loader is iOS-only;
/// the original `EPUB.swift` is kept untouched for macOS (and as a fallback)
/// until a later phase.
enum ReadiumPublicationLoader {
    enum LoadError: LocalizedError {
        case notAFileURL

        var errorDescription: String? {
            switch self {
            case .notAFileURL: "The selected item isn't a readable local file."
            }
        }
    }

    /// Opens the EPUB at `fileURL` and returns a parsed `Publication`.
    ///
    /// Pipeline (all Readium):
    /// - `AssetRetriever` reads the file's bytes and sniffs its format.
    /// - `PublicationOpener` runs the `EPUBParser` to build the `Publication`.
    ///
    /// `EPUBParser` is used directly (rather than `DefaultPublicationParser`) so
    /// the loader stays EPUB-only and pulls in no PDF/audio dependencies.
    ///
    /// `hideTrailingEndNotes` is the chapter-end card. The navigator then hides the
    /// trailing end-note block on a non-final story chapter, because the card shows
    /// that same note. The block stays in the XHTML (search and Read Aloud still
    /// read it). Position counts stay on the archive entry length:
    /// `TransformingResource.properties()` returns the original resource. The last
    /// chapter, preface and afterword are not wrapped — they have no chapter card,
    /// so their notes stay on the page. With the flag off the bytes are the file's.
    static func openEPUB(at fileURL: URL, hideTrailingEndNotes: Bool = false) async throws -> Publication {
        // Readium uses its own strongly-typed URL family; bridge the Foundation URL.
        guard let absoluteURL = fileURL.fileURL else { throw LoadError.notAFileURL }

        // An HTTP client is required even for local files because some
        // publications reference remote resources.
        let httpClient = DefaultHTTPClient()
        let assetRetriever = AssetRetriever(httpClient: httpClient)
        let opener = PublicationOpener(parser: EPUBParser())

        let asset = try await assetRetriever.retrieve(url: absoluteURL).get()
        // allowUserInteraction:false — we only open unprotected AO3 EPUBs, so
        // there's never a credentials prompt to surface.
        guard hideTrailingEndNotes else {
            return try await opener.open(asset: asset, allowUserInteraction: false).get()
        }
        return try await opener.open(
            asset: asset,
            allowUserInteraction: false,
            onCreatePublication: { manifest, container, _ in
                guard manifest.metadata.layout != .fixed else { return }
                let readingOrder = manifest.readingOrder
                let toc = manifest.tableOfContents.isEmpty ? readingOrder : manifest.tableOfContents
                let keys = await MainActor.run {
                    Self.chapterEndResourceKeys(toc: toc, readingOrder: readingOrder)
                }
                guard !keys.isEmpty else { return }
                container = Self.hidingTrailingEndNotes(in: container, onPages: keys, of: .epub)
            }
        ).get()
    }

    /// `container` with the trailing end note hidden on the pages in `keys`. EPUBs and
    /// HTML copies (`ReadiumHTMLPublication`) both serve their chapters through it.
    nonisolated static func hidingTrailingEndNotes(
        in container: Container, onPages keys: Set<String>, of copy: ReaderCopy
    ) -> Container {
        TransformingContainer(container: container) { href, resource in
            guard keys.contains(Self.normalizedResourceKey(href)) else { return resource }
            return resource.mapAsString { html in
                ReaderChapterEndFacts.servedChapterXHTML(html, hideTrailingEndNote: true, copy: copy)
            }
        }
    }

    /// Href keys of non-final story chapters. Only those get a chapter-end card, so only
    /// those hide the trailing note the card repeats.
    static func chapterEndResourceKeys(
        toc: [ReadiumShared.Link], readingOrder: [ReadiumShared.Link]
    ) -> Set<String> {
        let sections = ReadiumBook.buildSections(toc: toc, readingOrder: readingOrder)
        var keys: Set<String> = []
        for index in readingOrder.indices {
            guard ReaderChapterEndFacts.chapterEnd(endingSpineIndex: index, sections: sections) != nil
            else { continue }
            if let mediaType = readingOrder[index].mediaType, !mediaType.isHTML { continue }
            keys.insert(normalizedResourceKey(readingOrder[index].url()))
        }
        return keys
    }

    /// Whether the chapter-end card takes this chapter's trailing note off the page.
    static func hidesTrailingEndNote(at href: AnyURL, in publication: Publication) -> Bool {
        let manifest = publication.manifest
        let toc = manifest.tableOfContents.isEmpty ? manifest.readingOrder : manifest.tableOfContents
        return manifest.metadata.layout != .fixed
            && chapterEndResourceKeys(toc: toc, readingOrder: manifest.readingOrder)
            .contains(normalizedResourceKey(href))
    }

    nonisolated private static func normalizedResourceKey(_ url: AnyURL) -> String {
        var string = url.removingQuery().removingFragment().normalized.string
        while string.hasPrefix("/") { string.removeFirst() }
        return string
    }

    /// Preview just this chapter's note. The page hide rule leaves the note text in
    /// the chapter, so this is the block the card shows and the page no longer paints.
    static func endNote(in publication: Publication, spineIndex: Int) async -> String? {
        guard publication.readingOrder.indices.contains(spineIndex),
              let resource = publication.get(publication.readingOrder[spineIndex]) else { return nil }
        let copy = ReaderCopy(pageHref: publication.readingOrder[spineIndex].href)
        let limit = UInt64(ReaderChapterEndFacts.maxNoteSourceBytes)
        guard let source = try? await resource.read(range: 0 ..< limit + 1).asString().get(),
              !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) {
            ReaderChapterEndFacts.endNote(fromChapterXHTML: source, copy: copy)
        }.value
    }
}
#endif
