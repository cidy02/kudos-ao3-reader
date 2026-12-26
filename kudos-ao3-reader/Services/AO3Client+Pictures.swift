import Foundation

/// Pictures in saved HTML copies (`AO3HTMLPictureSaver`). Nearly all are on other sites.
/// Each request still waits for the app's one pacer, and a redirect, which follows at once,
/// is counted in its budget, so saving pictures never adds to what the app may send.
extension AO3Client {
    /// One GET, not repeated here. `url` must come from `AO3HTMLPictures.address`; a redirect
    /// is held to the same rule. AO3's own images go the same way, except that a "slow down"
    /// or a maintenance page from AO3 holds everything, as it does for a page.
    func picture(at url: URL) async throws -> AO3HTMLPictureSaver.Answer {
        guard AO3HTMLPictures.address(for: url.absoluteString) == url else { return .refused }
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
            let reply = try await Self.readPicture(from: url, hops: hops)
            if AO3RequestDefaults.isTrustedURL(url), hops.hops == 0, reply.status != 200,
               let response = HTTPURLResponse(
                   url: url, statusCode: reply.status, httpVersion: nil,
                   headerFields: reply.retryAfter.map { ["Retry-After": $0] }
               ) {
                do {
                    try checkStatus(response) { nil }
                } catch AO3Error.maintenance, AO3Error.rateLimited {
                    return .notNow
                } catch {}
            }
            return reply.answer
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            return Self.pictureAnswer(failure: error.code)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A server that breaks the protocol comes back as a POSIX error, not a URLError.
            return .noAnswer
        }
    }

    private struct PictureReply: Sendable {
        let answer: AO3HTMLPictureSaver.Answer
        let status: Int
        var retryAfter: String?
    }

    /// Reads no more than it must: it stops at a failed answer, at the first bytes of
    /// anything that isn't a picture, and at the size limit. Off this actor, so pages
    /// don't wait while a large picture arrives.
    @concurrent
    private nonisolated static func readPicture(
        from url: URL, hops: AO3HTMLPictureHopGuard
    ) async throws -> PictureReply {
        let (bytes, response) = try await pictureSession.bytes(from: url, delegate: hops)
        guard let http = response as? HTTPURLResponse else { return PictureReply(answer: .refused, status: 0) }
        let limit = AO3HTMLPictures.maxBytes
        guard http.statusCode == 200, http.expectedContentLength <= limit else {
            bytes.task.cancel()
            return PictureReply(
                answer: pictureAnswer(status: http.statusCode), status: http.statusCode,
                retryAfter: http.value(forHTTPHeaderField: "Retry-After")
            )
        }
        var data = Data()
        data.reserveCapacity(max(0, Int(http.expectedContentLength)))
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit || data.count == 12 && AO3HTMLPictures.mediaType(of: data) == nil {
                bytes.task.cancel()
                return PictureReply(answer: .refused, status: 200)
            }
        }
        return PictureReply(answer: .picture(data), status: 200)
    }

    nonisolated static func pictureAnswer(status: Int) -> AO3HTMLPictureSaver.Answer {
        switch status {
        case 408, 425, 429, 500 ... 599: .noAnswer
        default: .refused
        }
    }

    nonisolated static func pictureAnswer(failure code: URLError.Code) -> AO3HTMLPictureSaver.Answer {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive: .notNow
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

/// Follows a picture's redirects only to addresses the app would ask for itself, never to
/// AO3, and only a few. A refused one ends the request with the redirect's own answer.
nonisolated final class AO3HTMLPictureHopGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let maxHops = 3

    private let lock = NSLock()
    private var followed = 0

    var hops: Int { lock.withLock { followed } }

    /// The request to make for a redirect, or nil to stop there.
    func request(following proposed: URLRequest) -> URLRequest? {
        guard let target = proposed.url.flatMap({ AO3HTMLPictures.address(for: $0.absoluteString) }),
              !AO3RequestDefaults.isTrustedURL(target) else { return nil }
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
