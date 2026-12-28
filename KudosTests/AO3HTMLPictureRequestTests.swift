import Foundation
import Synchronization
import Testing
@testable import Kudos

/// The requests that fetch a saved copy's pictures (`AO3Client.picture`). Nothing here
/// reaches a site: a stand-in answers every request.
@Suite(.serialized)
struct AO3HTMLPictureRequestTests {
    private final class Stub: URLProtocol, @unchecked Sendable {
        struct Reply: Sendable {
            var status = 200
            var headers: [String: String] = [:]
            var body = Data()
        }

        private struct State: Sendable {
            var reply = Reply()
            var seen: [URLRequest] = []
        }

        private final class Box: Sendable {
            let value = Mutex(State())
        }

        private static let box = Box()

        static func answer(_ reply: Reply) { box.value.withLock { $0 = State(reply: reply) } }
        static var seen: [URLRequest] { box.value.withLock { $0.seen } }

        override class func canInit(with _: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let request = request
            let reply = Self.box.value.withLock { state in
                state.seen.append(request)
                return state.reply
            }
            guard let url = request.url, let response = HTTPURLResponse(
                url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers
            ) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + [UInt8](repeating: 7, count: 40))

    /// The app's own settings for these requests, answered by the stand-in.
    private func session() -> URLSession {
        let configuration = AO3Client.pictureSession.configuration
        configuration.protocolClasses = [Stub.self]
        return URLSession(configuration: configuration)
    }

    private func client() -> AO3Client {
        AO3Client(session: session(), paceSleep: { _ in })
    }

    @Test func aPictureWaitsForTheAppsPacer() async throws {
        Stub.answer(.init(body: Self.png))
        let slept = Counter()
        let client = AO3Client(
            session: session(), nextAllowedRequestAt: Date().addingTimeInterval(30),
            paceSleep: { wait in slept.add(wait) }
        )
        let url = try #require(URL(string: "https://pictures.example.com/one.png"))
        #expect(try await client.picture(at: url, session: session()) == .picture(Self.png))
        // It waited its turn, and was sent once.
        #expect(slept.total > 20)
        #expect(Stub.seen.count == 1)
    }

    /// Other sites get nothing of the reader's: no cookies, sign-ins, cache or page.
    @Test func aPictureRequestCarriesNothingOfTheReaders() async throws {
        Stub.answer(.init(headers: ["Set-Cookie": "track=1; Path=/"], body: Self.png))
        let settings = AO3Client.pictureSession.configuration
        #expect(settings.httpCookieStorage == nil)
        #expect(!settings.httpShouldSetCookies)
        #expect(settings.httpCookieAcceptPolicy == .never)
        #expect(settings.urlCredentialStorage == nil)
        #expect(settings.urlCache == nil)

        let session = session()
        let url = try #require(URL(string: "https://pictures.example.com/one.png"))
        _ = try await client().picture(at: url, session: session)
        _ = try await client().picture(at: url, session: session)
        #expect(Stub.seen.count == 2)
        for request in Stub.seen {
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.value(forHTTPHeaderField: "Referer") == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
    }

    /// AO3's own "slow down" holds the whole app. Another site's is that site's business.
    @Test func onlyAO3sSlowDownHoldsTheApp() async throws {
        Stub.answer(.init(status: 429, headers: ["Retry-After": "60"]))
        let other = client()
        let elsewhere = try #require(URL(string: "https://pictures.example.com/one.png"))
        #expect(try await other.picture(at: elsewhere, session: session()) == .noAnswer)
        #expect(await !other.isHeldForAnyReason)

        let held = client()
        let own = try #require(URL(string: "https://archiveofourown.org/images/skins/iconsets/default/warning-no.png"))
        #expect(try await held.picture(at: own, session: session()) == .notNow)
        #expect(await held.isHeldForAnyReason)
    }

    @Test func onlyPicturesAreKept() async throws {
        let url = try #require(URL(string: "https://pictures.example.com/one.png"))
        Stub.answer(.init(headers: ["Content-Type": "image/png"], body: Data("<html>Not a picture</html>".utf8)))
        #expect(try await client().picture(at: url, session: session()) == .refused)
        Stub.answer(.init(status: 404))
        #expect(try await client().picture(at: url, session: session()) == .refused)
        Stub.answer(.init(status: 503))
        #expect(try await client().picture(at: url, session: session()) == .noAnswer)
        // Said to be larger than any picture is allowed to be: refused before it is read.
        Stub.answer(.init(
            headers: ["Content-Length": "\(AO3HTMLPictures.maxBytes + 1)"], body: Self.png
        ))
        #expect(try await client().picture(at: url, session: session()) == .refused)
    }

    /// An address the app would not ask for itself is never sent.
    @Test(arguments: [
        "http://pictures.example.com/one.png", "https://127.0.0.1/one.png", "https://archiveofourown.org/works/1"
    ])
    func otherAddressesAreNeverAsked(_ address: String) async throws {
        Stub.answer(.init(body: Self.png))
        let url = try #require(URL(string: address))
        #expect(try await client().picture(at: url, session: session()) == .refused)
        #expect(Stub.seen.isEmpty)
    }

    private final class Counter: Sendable {
        private let value = Mutex(0.0)
        var total: Double { value.withLock { $0 } }
        func add(_ wait: Double) { value.withLock { $0 += wait } }
    }
}
