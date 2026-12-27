#if KUDOS_SPEED && os(iOS)
import Foundation

/// Answers every web request inside the speed build from invented pages, and fails the rest. Nothing
/// leaves the device: AO3 is never contacted (owner rule), whatever screen a run opens.
nonisolated final class SpeedNetwork: URLProtocol {
    static func install(into configuration: URLSessionConfiguration) {
        configuration.protocolClasses = [SpeedNetwork.self] + (configuration.protocolClasses ?? [])
    }

    static func installGlobally() { URLProtocol.registerClass(SpeedNetwork.self) }

    override static func canInit(with request: URLRequest) -> Bool {
        let scheme = request.url?.scheme?.lowercased()
        return scheme == "http" || scheme == "https"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let html = SpeedPages.html(for: url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        guard let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/html; charset=utf-8"]
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(html.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Invented listing pages in the shape Kudos parses.
nonisolated enum SpeedPages {
    static let categories = [
        "Anime & Manga", "Books & Literature", "Cartoons & Comics & Graphic Novels", "Movies", "TV Shows",
        "Video Games"
    ]

    static func html(for url: URL) -> String? {
        let path = url.path
        if path == "/media" || path == "/media/" { return mediaIndex() }
        if path.hasPrefix("/media/"), path.hasSuffix("/fandoms") {
            let name = String(path.dropFirst("/media/".count).dropLast("/fandoms".count))
                .replacingOccurrences(of: "*a*", with: "&")
            return fandomIndex(name)
        }
        if path == "/works/search" || path == "/works" || (path.hasPrefix("/tags/") && path.hasSuffix("/works")) {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return worksIndex(page: items.first { $0.name == "page" }.flatMap { Int($0.value ?? "") } ?? 1)
        }
        return nil
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
    }

    private static func tagPath(_ text: String) -> String {
        let munged = text.replacingOccurrences(of: "&", with: "*a*")
        return "/tags/\(munged.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "x")/works"
    }

    private static func mediaIndex() -> String {
        let rows = categories.enumerated().map { index, name in
            let munged = name.replacingOccurrences(of: "&", with: "*a*")
            let path = munged.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? munged
            let top = (0..<3).map { offset in
                let fandom = SpeedWords.fandom(index * 40 + offset)
                return "<li><a class=\"tag\" href=\"\(tagPath(fandom))\">\(escaped(fandom))</a></li>"
            }.joined()
            return """
            <li class="medium listbox group"><h3 class="heading"><a href="/media/\(path)/fandoms">\(escaped(name))\
            </a></h3><ol class="index group">\(top)</ol></li>
            """
        }.joined(separator: "\n")
        return "<html><body><div id=\"main\" class=\"media-index\"><ul class=\"media fandom index group\">"
            + rows + "</ul></div></body></html>"
    }

    /// 2,000 fandoms to a category. AO3's big categories list many more (about 5,000 to 14,500).
    static let fandomsPerCategory = 2_000

    private static func fandomIndex(_ category: String) -> String {
        let offset = (categories.firstIndex(of: category) ?? 0) * fandomsPerCategory
        // One short list, so that opening it can be timed in every run.
        let length = category == "Movies" ? 300 : fandomsPerCategory
        let names = (0..<length).map { SpeedWords.fandom(offset + $0) }.sorted()
        let rows = names.enumerated().map { index, name in
            "<li><a class=\"tag\" href=\"\(tagPath(name))\">\(escaped(name))</a> (\((index * 7_919) % 90_000 + 1))</li>"
        }.joined(separator: "\n")
        return """
        <html><body><div id="main"><h2 class="heading">\(escaped(category)) Fandoms</h2>
        <ol class="alphabet fandom index group"><li class="letter listbox group" id="letter-A">
        <h3 class="heading">A</h3><ol class="fandom index group">\(rows)</ol></li></ol></div></body></html>
        """
    }

    /// Twenty works to a page, as AO3 sends. Every fourth one is in the library.
    private static func worksIndex(page: Int) -> String {
        let rows = (0..<20).map { row -> String in
            let ordinal = (page - 1) * 20 + row
            let inLibrary = row.isMultiple(of: 4)
            let id = inLibrary
                ? SpeedLibrary.ao3ID(for: ordinal * 13 % SpeedLibrary.smallestLibrary)
                : SpeedLibrary.ao3ID(for: 5_000_000 + ordinal)
            var random = SpeedRandom(seed: UInt64(700_000 + ordinal))
            let author = SpeedWords.author(random.below(3_500))
            let fandom = SpeedWords.fandom(random.below(60))
            let tags = (0..<(6 + random.below(10))).map { _ in SpeedWords.trope(random.below(400)) }
                .map { "<li class=\"freeforms\"><a class=\"tag\" href=\"\(tagPath($0))\">\($0)</a></li>" }.joined()
            let pair = "\(SpeedWords.person(random.below(500)))/\(SpeedWords.person(random.below(500)))"
            return """
            <li id="work_\(id)" class="work blurb group"><div class="header module"><h4 class="heading">
            <a href="/works/\(id)">\(SpeedWords.title(&random))</a> by
            <a rel="author" href="/users/\(author)/pseuds/\(author)">\(author)</a></h4>
            <h5 class="fandoms heading"><a class="tag" href="\(tagPath(fandom))">\(escaped(fandom))</a></h5>
            <ul class="required-tags"><li><span class="rating"><span class="text">Teen And Up Audiences</span></span>
            </li><li><span class="warnings"><span class="text">No Archive Warnings Apply</span></span></li>
            <li><span class="category"><span class="text">Gen</span></span></li>
            <li><span class="iswip"><span class="text">Complete Work</span></span></li></ul>
            <p class="datetime">09 Jul 2026</p></div><ul class="tags commas"><li class="warnings">
            <a class="tag" href="/tags/x/works">No Archive Warnings Apply</a></li><li class="relationships">
            <a class="tag" href="\(tagPath(pair))">\(pair)</a></li>\(tags)</ul>
            <blockquote class="userstuff summary"><p>\(SpeedWords.summary(&random, sentences: 3))</p></blockquote>
            <dl class="stats"><dd class="language">English</dd><dd class="words">\(1_000 + random.below(90_000))</dd>
            <dd class="chapters">\(1 + random.below(20))/20</dd><dd class="kudos">\(random.below(4_000))</dd>
            <dd class="hits">\(random.below(60_000))</dd></dl></li>
            """
        }.joined(separator: "\n")
        return """
        <html><body><div id="main" class="works-index dashboard region">
        <h2 class="heading">\((page - 1) * 20 + 1) - \(page * 20) of 12,480 Works</h2>
        <ol class="work index group">\(rows)</ol><ol class="pagination actions"><li><a href="?page=1">1</a></li>
        <li><a href="?page=2">2</a></li><li><a href="?page=624">624</a></li></ol></div></body></html>
        """
    }
}
#endif
