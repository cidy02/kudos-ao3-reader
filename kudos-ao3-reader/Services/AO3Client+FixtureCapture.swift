import Foundation

/// One page answered for the writers' fixture capture (T-686): the body exactly as
/// received and the parts of the response its provenance sidecar records.
nonisolated struct AO3FixtureCaptureResponse: Sendable, Equatable {
    let body: Data
    let statusCode: Int
    let finalURL: URL?
    let contentType: String?
    let retryAfter: String?
}

/// Why a capture request was refused before it was sent, or why a capture run stopped.
nonisolated enum AO3FixtureCaptureError: Error, Equatable, Sendable {
    /// Only GET is ever sent.
    case methodNotAllowed(String)
    /// Only `https://archiveofourown.org` (no other host, subdomain, port or credentials).
    case hostNotAllowed(String)
    /// A path that writes or needs an account (`AO3FixtureCapturePolicy.refusedSegments`).
    case pathNotAllowed(String)
    /// AO3 answered 429 or 503: the run stops and nothing is written for this URL.
    case throttled(status: Int, retryAfter: String?)
    /// A redirect ended somewhere other than AO3 itself; nothing is written.
    case redirectedOffAO3(String)
}

/// What the fixture capture may ask AO3 for, checked before any request (owner rule
/// 2026-12-12: live reads only, signed out, never a write; `docs/AO3_NETWORKING_POLICY.md`).
nonisolated enum AO3FixtureCapturePolicy {
    static let host = "archiveofourown.org"

    /// Path segments that write or need an account. A URL is refused when any of its
    /// segments (percent-decoded, lowercased, any `.format` suffix dropped) is one of these.
    /// Fails closed: a tag literally named one of these words cannot be captured.
    ///
    /// Sources: the owner's list (T-686 brief), and otwcode/otwarchive@212662125
    /// `config/routes.rb`: every member or collection action declared only as POST,
    /// PUT, PATCH or DELETE, the devise sign-in/sign-out/password/signup routes, the
    /// API namespace (POST only), the GET routes that change state or mint a session
    /// (`activate/:id` → `users#activate`, `token_dispenser`), and pages that only make
    /// sense signed in (inbox, preferences, drafts, `new`/`edit` forms).
    static let refusedSegments: Set<String> = [
        // Owner's list.
        "kudos", "comments", "bookmarks", "subscriptions", "readings", "login",
        // Account, session and admin areas.
        "logout", "signup", "password", "admin", "admins", "api", "activate",
        "token_dispenser", "inbox", "preferences", "invitations", "user_invite_requests",
        "delete_confirmation", "orphans", "new", "edit", "drafts",
        // `redirect/do_redirect` sends the reader off AO3.
        "redirect", "do_redirect",
        // POST/PUT/PATCH/DELETE-only member and collection actions in routes.rb.
        "hit_count", "mark_for_later", "mark_as_read", "post", "post_draft",
        "update_tags", "remove_user_creatorship", "import", "edit_multiple",
        "update_multiple", "delete_multiple", "confirm_delete_multiple",
        "destroy_multiple", "delete_all", "clear", "delete", "toggle_rejected",
        "add", "join", "generate", "cancel_generate", "regenerate_for_signup",
        "purge", "send_out", "set", "unset", "default", "default_all", "approve",
        "reject", "freeze", "unfreeze", "hide", "unhide", "review", "review_all",
        "update_positions", "wrangle", "mass_update", "url_update", "forward",
        "resend", "complete_claim", "do_batch_load", "bulk_update", "bulk_search",
        "update", "update_status", "update_next_of_kin", "destroy_user_creations",
        "invite_friend", "invite_from_queue", "grant_invites_to_users", "disable",
        "reauthenticate_create", "set_spam", "remove_pseud", "confirm_change_email",
        "changed_email", "changed_password", "changed_username", "end_first_login",
        "end_banner", "end_tos_prompt"
    ]

    /// Throws unless `method` is GET and `url` is a signed-out read of AO3 itself.
    static func check(method: String, url: URL) throws {
        guard method.uppercased() == "GET" else {
            throw AO3FixtureCaptureError.methodNotAllowed(method)
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard let components,
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == host,
              components.port == nil || components.port == 443,
              components.user == nil, components.password == nil
        else {
            throw AO3FixtureCaptureError.hostNotAllowed(url.absoluteString)
        }
        if let segment = refusedSegment(inPath: components.percentEncodedPath) {
            throw AO3FixtureCaptureError.pathNotAllowed(segment)
        }
        // Rails' method override and form tokens have no place in a read.
        let writeQueryNames: Set<String> = ["_method", "authenticity_token"]
        if let item = components.queryItems?.first(where: { writeQueryNames.contains($0.name.lowercased()) }) {
            throw AO3FixtureCaptureError.pathNotAllowed(item.name)
        }
    }

    static func refusedSegment(inPath percentEncodedPath: String) -> String? {
        for raw in percentEncodedPath.split(separator: "/") {
            let decoded = (String(raw).removingPercentEncoding ?? String(raw)).lowercased()
            let bare = decoded.split(separator: ".", maxSplits: 1).first.map(String.init) ?? decoded
            if refusedSegments.contains(decoded) || refusedSegments.contains(bare) {
                return decoded
            }
        }
        return nil
    }
}

extension AO3Client {
    /// One signed-out GET for the writers' fixture capture (T-686; `KudosTests/AO3LiveCaptureTests`,
    /// `Scripts/ao3-capture.sh`): the shared request slot, `pace()` (0.6 s gap and rolling budget),
    /// the maintenance hold, and the Kudos User-Agent tagged `feature=fixture-capture`.
    ///
    /// The same shape as `savedSeriesFirstPage`, not `getHTML`: a capture keeps the body as bytes
    /// (getHTML decodes text), records the status and headers, and stops on the first 429 or 503
    /// instead of retrying it. No cookies are sent or stored (`httpShouldHandleCookies = false`).
    /// A 404 is kept: what AO3 shows for a missing page is worth capturing too.
    func fixtureCapturePage(_ url: URL, method: String = "GET") async throws -> AO3FixtureCaptureResponse {
        try AO3FixtureCapturePolicy.check(method: method, url: url)
        try Self.rejectIfUntrusted(url)
        do {
            return try await AO3RequestCoordinator.shared.withSlot {
                try await pace()
                try Task.checkCancellation()
                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                request.httpShouldHandleCookies = false
                request.setValue(AO3RequestDefaults.userAgent(feature: .fixtureCapture),
                                 forHTTPHeaderField: "User-Agent")
                let (body, response) = try await session.data(for: request)
                defer { Self.purgeSessionCookie(from: session.configuration.httpCookieStorage, url: url) }
                guard let http = response as? HTTPURLResponse else {
                    throw AO3Error.network("No response from AO3.")
                }
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
                do {
                    try checkStatus(response) { body }
                } catch AO3Error.notFound {
                    // Kept: the sidecar's status says what it is.
                } catch AO3Error.rateLimited {
                    throw AO3FixtureCaptureError.throttled(status: 429, retryAfter: retryAfter)
                } catch AO3Error.server(status: 503) {
                    throw AO3FixtureCaptureError.throttled(status: 503, retryAfter: retryAfter)
                }
                if let finalURL = http.url, !AO3RequestDefaults.isTrustedURL(finalURL) {
                    throw AO3FixtureCaptureError.redirectedOffAO3(finalURL.absoluteString)
                }
                return AO3FixtureCaptureResponse(
                    body: body,
                    statusCode: http.statusCode,
                    finalURL: http.url,
                    contentType: http.value(forHTTPHeaderField: "Content-Type"),
                    retryAfter: retryAfter
                )
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }
}
