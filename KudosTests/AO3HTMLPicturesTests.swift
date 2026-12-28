import Foundation
import Synchronization
import Testing
@testable import Kudos

/// Pictures of saved HTML copies (DESIGN.md, "Pictures"): which are asked for, by whom,
/// where they go, and what a page shows without them. No test asks a site for anything.
struct AO3HTMLPicturesTests {
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
    private static let site = "https://pictures.example.com"

    private func raw(_ body: String) -> Data {
        Data("""
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en"><head><title>A</title></head><body>
        <div id="preface"><h2 class="toc-heading">Preface</h2><p>P</p></div>
        <div id="chapters" class="userstuff"><h2 class="toc-heading">One</h2><div class="userstuff">\(body)</div></div>
        <div id="afterword"><h2 class="toc-heading">Afterword</h2><p>B</p></div></body></html>
        """.utf8)
    }

    /// A copy saved in a folder of its own.
    private func saved(_ body: String, savesPictures: Bool = true, at old: URL? = nil) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = old ?? folder.appendingPathComponent("\(UUID().uuidString).html")
        _ = try AO3HTMLDownloadCommit.commit(
            rawHTMLData: raw(body), destinationURL: url, updatedAt: 1, savesPictures: savesPictures
        )
        return url
    }

    private func page(_ url: URL) throws -> String {
        let book = try AO3HTMLBook(contentsOf: url)
        return try String(decoding: book.html(at: #require(book.pageIndex(ofChapter: 1))), as: UTF8.self)
    }

    private func name(_ address: String) throws -> String {
        try AO3HTMLPictures.name(for: #require(AO3HTMLPictures.address(for: address)))
    }

    // MARK: What may be asked for

    @Test(arguments: [
        ("https://a.example.com/x.png", "https://a.example.com/x.png"),
        ("http://a.example.com/x.png?w=1#top", "https://a.example.com/x.png?w=1"),
        ("http://a.example.com:80/x.png", "https://a.example.com/x.png"),
        ("//a.example.com/x.png", "https://a.example.com/x.png"),
        ("/images/skin.png", "https://archiveofourown.org/images/skin.png"),
        (" https://a.example.com/x.png ", "https://a.example.com/x.png"),
        ("https://b\u{FC}cher.example.com/x.png", "https://xn--bcher-kva.example.com/x.png")
    ])
    func aPictureOnAPublicSiteIsAskedForOverHTTPS(source: String, address: String) {
        #expect(AO3HTMLPictures.address(for: source)?.absoluteString == address)
    }

    @Test(arguments: [
        "", "x.png", "data:image/png;base64,AAAA", "ftp://a.example.com/x.png", "file:///etc/hosts",
        "javascript:alert(1)", "https://localhost/x.png", "https://router/x.png", "https://printer.local/x.png",
        "https://192.168.1.1/x.png", "https://127.1/x.png", "https://0x7f.0.0.1/x.png", "https://[::1]/x.png",
        "https://user:pass@a.example.com/x.png", "https://a.example.com:8443/x.png", "https://a.example.com./x.png",
        "https://archiveofourown.org/works/1", "https://archiveofourown.org/users/logout", "/works/1",
        "https://ao3.org/works/1", "https://www.ao3.org/images/1.png",
        "https://nosuch.archiveofourown.org/images/1.png",
        "https://archiveofourown.com/images/1.png", "https://www.archiveofourown.net/works/1",
        "/images/../works/1", "/images/%2e%2e/works/1", "/images/..%2Fworks/1",
        // Full-width letters and digits spelled with percent signs: 192.168.1.1, printer.local, AO3.
        "https://%EF%BC%91%EF%BC%99%EF%BC%92.168.1.%EF%BC%91/x.png", "https://printer.%EF%BD%8Cocal/x.png",
        "https://%EF%BD%81rchiveofourown.org/works/1", "https://\u{FF11}92.168.1.\u{FF11}/x.png"
    ])
    func nothingElseIsAskedFor(source: String) {
        #expect(AO3HTMLPictures.address(for: source) == nil)
    }

    @Test func aRedirectIsHeldToTheSameRuleAndCounted() throws {
        let hops = AO3HTMLPictureHopGuard()
        func follow(_ address: String) throws -> URL? {
            try hops.request(following: URLRequest(url: #require(URL(string: address))))?.url
        }
        #expect(try follow("https://192.168.1.1/x.png") == nil)
        #expect(try follow("https://archiveofourown.org/works/1") == nil)
        #expect(try follow("https://archiveofourown.org/images/skin.png") == nil)
        #expect(try follow("https://%EF%BC%91%EF%BC%99%EF%BC%92.168.1.%EF%BC%91/x.png") == nil)
        #expect(hops.hops == 0)
        #expect(try follow("http://b.example.com/x.png")?.absoluteString == "https://b.example.com/x.png")
        #expect(try follow("https://b.example.com/2.png") != nil)
        #expect(try follow("https://b.example.com/3.png") != nil)
        #expect(try follow("https://b.example.com/4.png") == nil)
        #expect(hops.hops == 3)
    }

    // MARK: The saved file

    @Test func theCopyNamesOnlyItsOwnFiles() throws {
        let url = try saved("""
        <p>Look:</p><p><img src="\(Self.site)/1.png" alt="A &quot;lamp&quot;" width="40" onerror="x()" style="a" /></p>
        <p><img src="\(Self.site)/1.png" /> <img src="https://10.0.0.1/2.png" alt="Router" /></p>
        """)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let file = try String(contentsOf: url, encoding: .utf8)
        let first = try name("\(Self.site)/1.png")
        #expect(file.contains(#"<img alt="A &quot;lamp&quot;" src="\#(first)" width="40" />"#))
        #expect(file.contains(#"<img alt="" src="\#(first)" />"#))
        #expect(file.contains(#"<span class="kudos-missing-image">Router</span>"#))
        #expect(!file.contains("example.com") && !file.contains("10.0.0.1") && !file.contains("onerror"))
        #expect(AO3HTMLPictures.wanted(besideCopy: url).map(\.url.absoluteString) == ["\(Self.site)/1.png"])
        // The same file opens again, and one with a picture from elsewhere doesn't.
        #expect(throws: Never.self) { try AO3HTMLBook(contentsOf: url) }
        for other in ["https://a.example.com/x.png", "../\(first)", "\(first)?x", "kudos-html-chapter-1.html"] {
            let changed = Data(file.replacingOccurrences(of: "src=\"\(first)\"", with: "src=\"\(other)\"").utf8)
            #expect(throws: AO3HTMLBook.LoadError.unreadable) { try AO3HTMLBook(data: changed) }
        }
    }

    @Test func withTheSettingOffNothingIsWantedAndSavedPicturesStay() throws {
        let body = """
        <p>T</p><p><img src="\(Self.site)/1.png" alt="One" /><img src="\(Self.site)/2.png" alt="Two" /></p>
        """
        let url = try saved(body, savesPictures: false)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("<img"))
        #expect(!FileManager.default.fileExists(atPath: AO3HTMLPictures.folder(besideCopy: url).path))

        _ = try saved(body, at: url)
        try AO3HTMLPictures.save(Self.png, as: name("\(Self.site)/1.png"), besideCopy: url)
        _ = try saved(body, savesPictures: false, at: url)
        #expect(try page(url).contains("<img alt=\"One\""))
        #expect(try page(url).contains(">Two</span>"))
        #expect(AO3HTMLPictures.wanted(besideCopy: url).isEmpty)
    }

    @Test func anUpdateKeepsThePicturesItStillShows() throws {
        let url = try saved("<p>T <img src=\"\(Self.site)/1.png\" /><img src=\"\(Self.site)/2.png\" /></p>")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let names = try (1 ... 3).map { try name("\(Self.site)/\($0).png") }
        try AO3HTMLPictures.save(Self.png, as: names[0], besideCopy: url)
        try AO3HTMLPictures.save(Self.png, as: names[1], besideCopy: url)
        _ = try saved("<p>T <img src=\"\(Self.site)/2.png\" /><img src=\"\(Self.site)/3.png\" /></p>", at: url)
        #expect(AO3HTMLPictures.savedNames(besideCopy: url) == [names[1]])
        #expect(AO3HTMLPictures.wanted(besideCopy: url).map(\.name) == [names[2]])
        _ = try saved("<p>No pictures now.</p>", at: url)
        #expect(!FileManager.default.fileExists(atPath: AO3HTMLPictures.folder(besideCopy: url).path))
    }

    /// Privacy & Data counts a read copy's pictures with the copy, not as a download.
    @Test func storageCountsAFolderOfPictures() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("work.html")
        let pictures = AO3HTMLPictures.folder(besideCopy: copy)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        try Data(count: 1_000).write(to: copy)
        try Data(count: 40_000).write(to: pictures.appendingPathComponent("1.png"))
        let measured = await LocalDataFootprintScanner.measure(readingCopies: [copy, pictures])
        #expect(measured.readingCopyBytes >= 41_000)
    }

    @Test func aChapterCanBeOnlyAPicture() throws {
        let url = try saved("<p><img src=\"\(Self.site)/1.png\" /></p>")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // Said by the stylesheet: Read Aloud would speak it and Find would count it.
        #expect(try page(url).contains("<p><span class=\"kudos-missing-image\"></span></p>"))
        #expect(AO3HTMLBook.stylesheet.contains("kudos-missing-image:empty::before"))
        let chapter = try #require(AO3HTMLDownloadParser.chapters(in: Data(contentsOf: url)).first)
        #expect(chapter.isReadable && chapter.missingImageAltTexts.isEmpty)
    }

    /// The limit is on what is asked for. A picture that is here may be nowhere else by now.
    @Test func newPicturesDontPushOutSavedOnes() {
        let limit = AO3HTMLPictures.maxPerWork
        let old = (0 ..< limit).map { "\(Self.site)/old-\($0).png" }
        let saved = Set(old.compactMap { AO3HTMLPictures.address(for: $0).map(AO3HTMLPictures.name) })
        var pictures = AO3HTMLPictures.Collector(asks: true, saved: saved)
        #expect(pictures.name(forSource: "\(Self.site)/new.png") == nil)
        #expect(old.allSatisfy { pictures.name(forSource: $0) != nil })

        var fewer = AO3HTMLPictures.Collector(asks: true, saved: Set(saved.prefix(limit - 1)))
        #expect(fewer.name(forSource: "\(Self.site)/new.png") != nil)
        #expect(fewer.name(forSource: "\(Self.site)/newer.png") == nil)
    }

    @Test func aPictureDoesNotChangeTheChaptersTextOrDescriptions() throws {
        let body = """
        <p>Text <img src="\(Self.site)/1.png" alt="One&#10;line" /> <img src="data:x" alt="Two" /></p>
        """
        var asks = AO3HTMLPictures.Collector(asks: true)
        let with = try AO3HTMLDownloadParser.chapters(in: AO3HTMLDownloadSanitizer.sanitize(raw(body), pictures: &asks))
        let without = try AO3HTMLDownloadParser.chapters(in: AO3HTMLDownloadSanitizer.sanitize(raw(body)))
        #expect(with.map(\.indexEntry) == without.map(\.indexEntry))
        #expect(with.map(\.missingImageAltTexts) == [["One line", "Two"]])
        #expect(without.map(\.missingImageAltTexts) == [["One line", "Two"]])
    }

    @Test func aPageShowsAPictureOnceItsFileIsThere() throws {
        let url = try saved("<p>T <img src=\"\(Self.site)/1.png\" alt=\"One &lt;3\" /> end</p>")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let book = try AO3HTMLBook(contentsOf: url)
        let index = try #require(book.pageIndex(ofChapter: 1))
        let name = try name("\(Self.site)/1.png")
        #expect(book.pictureNames(at: index) == [name])
        #expect(String(decoding: book.html(at: index), as: UTF8.self)
            .contains("<p>T <span class=\"kudos-missing-image\">One &lt;3</span> end</p>"))
        try AO3HTMLPictures.save(Self.png, as: name, besideCopy: url)
        #expect(String(decoding: book.html(at: index), as: UTF8.self)
            .contains("<p>T <img alt=\"One &lt;3\" src=\"\(name)\" /> end</p>"))
        #expect(book.picture(named: "../\(name)") == nil)
        #expect(book.picture(named: "wanted.json") == nil)
    }

    @Test func theKindComesFromTheBytes() {
        #expect(AO3HTMLPictures.mediaType(of: Self.png) == "image/png")
        #expect(AO3HTMLPictures.mediaType(of: Data([0xFF, 0xD8, 0xFF, 0xE0])) == "image/jpeg")
        #expect(AO3HTMLPictures.mediaType(of: Data("GIF89a".utf8)) == "image/gif")
        #expect(AO3HTMLPictures.mediaType(of: Data("RIFF1234WEBPVP8 ".utf8)) == "image/webp")
        #expect(AO3HTMLPictures.mediaType(of: Data([0, 0, 0, 28] + Array("ftypavif".utf8))) == "image/avif")
        for text in ["<svg xmlns=\"x\"/>", "<!DOCTYPE html>", "%PDF-1.7", "", "GIF"] {
            #expect(AO3HTMLPictures.mediaType(of: Data(text.utf8)) == nil)
        }
    }
}

/// `AO3HTMLPictureSaver`: one at a time, once each, and no further than it must go.
struct AO3HTMLPictureSaverTests {
    /// Waiting ends when the work is done; this only keeps a failure from hanging the suite.
    private static let longEnough: Duration = .seconds(120)
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])

    /// The sites: what each picture answers, and what was asked.
    private final class Sites: Sendable {
        private struct State {
            var answers: [String: AO3HTMLPictureSaver.Answer] = [:]
            var meanwhile: [String: @Sendable () -> Void] = [:]
            var asked: [String] = []
        }

        private let state = Mutex(State())
        var asked: [String] { state.withLock { $0.asked } }
        func set(_ path: String, _ answer: AO3HTMLPictureSaver.Answer) { state.withLock { $0.answers[path] = answer } }
        /// What else happens while this picture is on its way.
        func onAsking(_ path: String, _ action: @escaping @Sendable () -> Void) {
            state.withLock { $0.meanwhile[path] = action }
        }

        func ask(_ url: URL) -> AO3HTMLPictureSaver.Answer {
            let key = (url.host ?? "") + url.path
            let (answer, meanwhile) = state.withLock {
                $0.asked.append(key)
                return ($0.answers[key] ?? .picture(AO3HTMLPictureSaverTests.png), $0.meanwhile[key])
            }
            meanwhile?()
            return answer
        }
    }

    private struct Setup: @unchecked Sendable {
        let folder: URL
        let defaults: UserDefaults
        let sites = Sites()
        let isOn = Switch()

        func copy(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).html") }

        let isInLibrary = Switch()

        func saver(rest: TimeInterval = 0) -> AO3HTMLPictureSaver {
            let (folder, sites, isOn, isInLibrary) = (folder, sites, isOn, isInLibrary)
            return AO3HTMLPictureSaver(
                pause: .zero, rest: rest, defaults: defaults, isOn: { isOn.value },
                copy: { folder.appendingPathComponent("\($0.uuidString).html") },
                isInLibrary: { _ in isInLibrary.value }, fetch: { sites.ask($0) }
            )
        }

        func want(_ addresses: [String], for id: UUID) throws {
            try AO3HTMLPictures.prepare(addresses.map {
                let url = try #require(URL(string: "https://\($0)"))
                return .init(name: AO3HTMLPictures.name(for: url), url: url)
            }, besideCopy: copy(id))
        }

        func saved(_ id: UUID) -> Int { AO3HTMLPictures.savedNames(besideCopy: copy(id)).count }
        func left(_ id: UUID) -> [Int] { AO3HTMLPictures.wanted(besideCopy: copy(id)).map(\.tries) }
        var unfinished: [String] { defaults.stringArray(forKey: "htmlPictures.unfinished") ?? [] }
    }

    private final class Switch: Sendable {
        private let on = Mutex(true)
        var value: Bool {
            get { on.withLock { $0 } }
            set { on.withLock { $0 = newValue } }
        }
    }

    private func setup() throws -> Setup {
        let name = "AO3HTMLPictureSaverTests.\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try Setup(folder: folder, defaults: #require(UserDefaults(suiteName: name)))
    }

    @Test func eachPictureIsAskedForOnceInOrder() async throws {
        let test = try setup(), id = UUID(), saver = test.saver()
        try test.want(["a.example.com/1", "b.example.com/2", "a.example.com/3"], for: id)
        await saver.save(forWorkID: id)
        #expect(test.unfinished == [id.uuidString])
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        #expect(test.sites.asked == ["a.example.com/1", "b.example.com/2", "a.example.com/3"])
        #expect(test.saved(id) == 3 && test.left(id).isEmpty && test.unfinished.isEmpty)
        await saver.resume()
        await saver.save(forWorkID: id)
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        #expect(test.sites.asked.count == 3)
    }

    @Test func whatIsRefusedOrNoPictureIsNotAskedForAgain() async throws {
        let test = try setup(), id = UUID(), saver = test.saver()
        test.sites.set("a.example.com/gone", .refused)
        test.sites.set("a.example.com/page", .picture(Data("<!DOCTYPE html><p>Sign in</p>".utf8)))
        test.sites.set("a.example.com/big", .picture(Self.png + Data(count: AO3HTMLPictures.maxBytes)))
        try test.want(["a.example.com/gone", "a.example.com/page", "a.example.com/big", "a.example.com/1"], for: id)
        await saver.save(forWorkID: id)
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        #expect(test.sites.asked.count == 4)
        #expect(test.saved(id) == 1 && test.left(id).isEmpty && test.unfinished.isEmpty)
    }

    @Test func aSiteThatDoesNotAnswerIsLeftAloneUntilNextTimeAndGivenUpAfterThree() async throws {
        let test = try setup(), id = UUID(), saver = test.saver()
        test.sites.set("down.example.com/1", .noAnswer)
        try test.want(["down.example.com/1", "down.example.com/2", "a.example.com/3"], for: id)
        await saver.save(forWorkID: id)
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        #expect(test.sites.asked == ["down.example.com/1", "a.example.com/3"])
        #expect(test.left(id) == [0, 1] && test.unfinished == [id.uuidString])
        // The next time the other one is asked for first, and it comes.
        await saver.resume()
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        #expect(test.sites.asked.suffix(2) == ["down.example.com/2", "down.example.com/1"])
        #expect(test.saved(id) == 2 && test.left(id) == [2])
        await saver.resume()
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        #expect(test.left(id).isEmpty && test.unfinished.isEmpty)
    }

    @Test func aSiteThatIsGoneIsGivenUpWhole() async throws {
        let test = try setup(), id = UUID(), saver = test.saver()
        let pictures = (1 ... 30).map { "gone.example.com/\($0)" }
        for picture in pictures { test.sites.set(picture, .noAnswer) }
        try test.want(pictures, for: id)
        await saver.save(forWorkID: id)
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        for _ in 0 ..< 10 {
            await saver.resume()
            await saver.wait(forWorkID: id, atMost: Self.longEnough)
        }
        #expect(test.sites.asked.count == AO3HTMLPictureSaver.maxSilences)
        #expect(test.left(id).isEmpty && test.unfinished.isEmpty)
    }

    @Test func aListThatCannotBeWrittenEndsTheRun() async throws {
        let test = try setup(), id = UUID(), saver = test.saver()
        try test.want(["a.example.com/1", "a.example.com/2"], for: id)
        test.sites.set("a.example.com/1", .refused)
        let list = AO3HTMLPictures.folder(besideCopy: test.copy(id)).appendingPathComponent("wanted.json")
        let saved = try Data(contentsOf: list)
        test.sites.onAsking("a.example.com/1") {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o500], ofItemAtPath: list.deletingLastPathComponent().path
            )
        }
        await saver.save(forWorkID: id)
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: list.deletingLastPathComponent().path
        )
        // Root writes anywhere, so this says something only where permissions hold.
        if (try? Data(contentsOf: list)) == saved { #expect(test.sites.asked == ["a.example.com/1"]) }
    }

    @Test func aWorkPastItsShareIsAskedForNoMore() async throws {
        let test = try setup(), id = UUID(), saver = test.saver()
        try test.want((1 ... 4).map { "a.example.com/\($0)" }, for: id)
        let folder = AO3HTMLPictures.folder(besideCopy: test.copy(id))
        let earlier = folder.appendingPathComponent("\(AO3HTMLPictures.namePrefix)\(String(repeating: "0", count: 32))")
        try Data(count: AO3HTMLPictures.maxBytesPerWork).write(to: earlier)
        defer { try? FileManager.default.removeItem(at: test.folder) }
        await saver.save(forWorkID: id)
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        #expect(test.sites.asked == ["a.example.com/1"])
        #expect(test.saved(id) == 1 && test.left(id).isEmpty && test.unfinished.isEmpty)
    }

    @Test func aPictureThatAnUpdateDroppedIsNotKept() async throws {
        let test = try setup(), id = UUID(), saver = test.saver()
        try test.want(["a.example.com/1", "a.example.com/2"], for: id)
        test.sites.onAsking("a.example.com/1") { try? test.want(["a.example.com/2", "a.example.com/3"], for: id) }
        await saver.save(forWorkID: id)
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        #expect(test.sites.asked == ["a.example.com/1", "a.example.com/2", "a.example.com/3"])
        #expect(test.saved(id) == 2 && test.unfinished.isEmpty)
    }

    @Test func comingBackWhileARunIsEndingStartsAnother() async throws {
        let test = try setup(), id = UUID(), folder = test.folder, sites = test.sites
        let mayFail = AsyncStream<Void>.makeStream()
        try test.want(["a.example.com/1"], for: id)
        let saver = AO3HTMLPictureSaver(
            pause: .zero, defaults: test.defaults, isOn: { true },
            copy: { folder.appendingPathComponent("\($0.uuidString).html") },
            isInLibrary: { _ in true },
            fetch: { url in
                let answer = sites.ask(url)
                guard sites.asked.count == 1 else { return answer }
                for await _ in mayFail.stream { break }
                return .notNow
            }
        )
        await saver.save(forWorkID: id)
        while sites.asked.isEmpty { await Task.yield() }
        await saver.resume()
        mayFail.continuation.yield()
        while !test.unfinished.isEmpty, sites.asked.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(sites.asked.count == 2 && test.saved(id) == 1)
    }

    @Test func withNobodyToAskItStopsAndCountsNoTry() async throws {
        let test = try setup(), id = UUID(), saver = test.saver()
        test.sites.set("a.example.com/1", .notNow)
        try test.want(["a.example.com/1", "b.example.com/2"], for: id)
        await saver.save(forWorkID: id)
        await saver.wait(forWorkID: id, atMost: Self.longEnough)
        #expect(test.sites.asked == ["a.example.com/1"])
        #expect(test.left(id) == [0, 0] && test.unfinished == [id.uuidString])
    }

    @Test func anotherLaunchGoesOnUnlessTheSettingIsOffOrTheWorkIsGone() async throws {
        let test = try setup(), id = UUID(), gone = UUID()
        test.isOn.value = false
        try test.want(["a.example.com/1"], for: id)
        try test.want(["a.example.com/2"], for: gone)
        let first = test.saver()
        await first.save(forWorkID: id)
        await first.save(forWorkID: gone)
        await first.wait(forWorkID: id, atMost: Self.longEnough)
        #expect(test.sites.asked.isEmpty && test.unfinished.count == 2)
        AO3HTMLPictures.remove(besideCopy: test.copy(gone))
        test.isOn.value = true
        let next = test.saver()
        await next.resume()
        await next.wait(forWorkID: id, atMost: Self.longEnough)
        await next.wait(forWorkID: gone, atMost: Self.longEnough)
        #expect(test.sites.asked == ["a.example.com/1"])
        #expect(test.saved(id) == 1 && test.unfinished.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: AO3HTMLPictures.folder(besideCopy: test.copy(gone)).path))
    }

    /// A bad connection looks like silent sites. Coming back to the app over and over in it
    /// must not use up their tries.
    @Test(.timeLimit(.minutes(2))) func aSiteThatDidNotAnswerRestsBeforeItIsAskedAgain() async throws {
        let test = try setup(), id = UUID()
        let addresses = ["a.example.com/1", "a.example.com/2", "b.example.com/1"]
        addresses.forEach { test.sites.set($0, .noAnswer) }
        try test.want(addresses, for: id)
        let saver = test.saver(rest: 600)
        await saver.save(forWorkID: id)
        for _ in 0 ..< 6 {
            await saver.wait(forWorkID: id, atMost: .seconds(30))
            await saver.resume()
        }
        await saver.wait(forWorkID: id, atMost: .seconds(30))
        #expect(test.sites.asked.count == 2)
        #expect(test.left(id).count == 3)
        #expect(test.unfinished == [id.uuidString])
    }

    /// The app can be closed between the text and the pictures' list.
    @Test func picturesAreWrittenDownBeforeTheCopyIsInPlace() throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).html")
        defer { AO3HTMLPictures.remove(besideCopy: copy) }
        func picture(_ number: Int) throws -> AO3HTMLPictures.Picture {
            let url = try #require(URL(string: "https://a.example.com/\(number).png"))
            return .init(name: AO3HTMLPictures.name(for: url), url: url)
        }
        let forget = try AO3HTMLPictures.announce([picture(1)], besideCopy: copy)
        #expect(try AO3HTMLPictures.wanted(besideCopy: copy) == [picture(1)])
        forget()
        #expect(!FileManager.default.fileExists(atPath: AO3HTMLPictures.folder(besideCopy: copy).path))

        try AO3HTMLPictures.prepare([picture(1)], besideCopy: copy)
        let forgetSecond = try AO3HTMLPictures.announce([picture(1), picture(2)], besideCopy: copy)
        #expect(try AO3HTMLPictures.wanted(besideCopy: copy) == [picture(1), picture(2)])
        forgetSecond()
        #expect(try AO3HTMLPictures.wanted(besideCopy: copy) == [picture(1)])
    }

    /// A deleted work's pictures are on other people's sites: none is asked for until the
    /// work comes back, and then the rest are.
    @Test func aDeletedWorksPicturesWaitForRestore() async throws {
        let test = try setup(), id = UUID(), other = UUID(), saver = test.saver()
        try test.want(["a.example.com/1", "a.example.com/2"], for: id)
        test.sites.onAsking("a.example.com/1") { test.isInLibrary.value = false }
        await saver.save(forWorkID: id)
        await saver.wait(forWorkID: id, atMost: .seconds(20))
        #expect(test.sites.asked == ["a.example.com/1"])
        #expect(test.unfinished == [id.uuidString])

        // The app comes back to the front, and still nobody is asked.
        await saver.resume()
        await saver.wait(forWorkID: id, atMost: .seconds(20))
        #expect(test.sites.asked.count == 1)

        test.isInLibrary.value = true
        try test.want(["b.example.com/1"], for: other)
        await saver.save(forWorkID: other)
        await saver.resume()
        await saver.wait(forWorkID: id, atMost: .seconds(20))
        while !test.unfinished.isEmpty, test.sites.asked.count < 5 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(Set(test.sites.asked) == ["a.example.com/1", "a.example.com/2", "b.example.com/1"])
    }

    @Test(.timeLimit(.minutes(1))) func waitingEndsAtItsLimit() async throws {
        let test = try setup(), id = UUID(), folder = test.folder
        try test.want(["a.example.com/1"], for: id)
        let saver = AO3HTMLPictureSaver(
            pause: .zero, defaults: test.defaults, isOn: { true },
            copy: { folder.appendingPathComponent("\($0.uuidString).html") },
            isInLibrary: { _ in true },
            fetch: { _ in
                try await Task.sleep(for: .seconds(600))
                return .refused
            }
        )
        await saver.save(forWorkID: id)
        await saver.wait(forWorkID: id, atMost: .milliseconds(50))
        #expect(test.left(id) == [0] && test.unfinished == [id.uuidString])
    }
}
