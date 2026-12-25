import Foundation

/// Pictures in saved HTML copies (`AO3HTMLPictureSaver`). Nearly all are on other sites.
/// Each request still waits for the app's one pacer and counts in its budget, redirects
/// included, so saving pictures never adds to what the app may send.
extension AO3Client {
    /// One GET, not repeated here. `url` must come from `AO3HTMLPictures.address`; a redirect
    /// is held to the same rule.
    func picture(at url: URL) async throws -> AO3HTMLPictureSaver.Answer {
        guard AO3HTMLPictures.address(for: url.absoluteString) == url else { return .refused }
        if AO3RequestDefaults.isTrustedURL(url) { return try await pictureOnAO3(at: url) }
        do {
            try await pace()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .notNow
        }
        let hops = AO3HTMLPictureHopGuard()
        defer { for _ in 0 ..< hops.hops { countFollowedRedirect() } }
        do {
            return try await Self.readPicture(from: url, hops: hops)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            return Self.pictureAnswer(failure: error.code)
        }
    }

    /// Reads no more than it must: it stops at a failed answer, at the first bytes of
    /// anything that isn't a picture, and at the size limit. Off this actor, so pages
    /// don't wait while a large picture arrives.
    @concurrent
    private nonisolated static func readPicture(
        from url: URL, hops: AO3HTMLPictureHopGuard
    ) async throws -> AO3HTMLPictureSaver.Answer {
        let (bytes, response) = try await pictureSession.bytes(from: url, delegate: hops)
        guard let http = response as? HTTPURLResponse else { return .refused }
        let limit = AO3HTMLPictures.maxBytes
        guard http.statusCode == 200, http.expectedContentLength <= limit else {
            bytes.task.cancel()
            return pictureAnswer(status: http.statusCode)
        }
        var data = Data()
        data.reserveCapacity(max(0, Int(http.expectedContentLength)))
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit || data.count == 12 && AO3HTMLPictures.mediaType(of: data) == nil {
                bytes.task.cancel()
                return .refused
            }
        }
        return .picture(data)
    }

    /// One of AO3's own images goes through the app's usual AO3 request, so a "slow down"
    /// from AO3 holds everything, as it does for a page.
    private func pictureOnAO3(at url: URL) async throws -> AO3HTMLPictureSaver.Answer {
        do {
            return try await .picture(imageData(at: url))
        } catch let error as AO3Error {
            switch error {
            case .maintenance, .rateLimited: return .notNow
            case .server, .network: return .noAnswer
            default: return .refused
            }
        }
    }

    nonisolated static func pictureAnswer(status: Int) -> AO3HTMLPictureSaver.Answer {
        switch status {
        case 408, 425, 429, 500 ... 599: .noAnswer
        default: .refused
        }
    }

    nonisolated static func pictureAnswer(failure code: URLError.Code) -> AO3HTMLPictureSaver.Answer {
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
             .callIsActive: .notNow
        case .appTransportSecurityRequiresSecureConnection, .unsupportedURL, .badURL, .httpTooManyRedirects,
             .redirectToNonExistentLocation, .userAuthenticationRequired: .refused
        default: .noAnswer
        }
    }

    /// Nothing of the reader's goes along: no cookies, no saved sign-ins, no cache, and no
    /// page the request came from.
    private nonisolated static let pictureSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.httpAdditionalHeaders = [
            "User-Agent": AO3RequestDefaults.userAgent,
            "Accept": "image/avif,image/webp,image/png,image/jpeg,image/gif,image/heic"
        ]
        return URLSession(configuration: configuration)
    }()
}

/// Follows a picture's redirects only to addresses the app would ask for itself, and only
/// a few. A refused one ends the request with the redirect's own answer.
nonisolated final class AO3HTMLPictureHopGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let maxHops = 3

    private let lock = NSLock()
    private var followed = 0

    var hops: Int { lock.withLock { followed } }

    /// The request to make for a redirect, or nil to stop there.
    func request(following proposed: URLRequest) -> URLRequest? {
        guard let target = proposed.url.flatMap({ AO3HTMLPictures.address(for: $0.absoluteString) }) else { return nil }
        return lock.withLock {
            guard followed < Self.maxHops else { return nil }
            followed += 1
            var request = proposed
            request.url = target
            return request
        }
    }

    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request(following: newRequest))
    }
}
