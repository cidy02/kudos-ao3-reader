import Foundation
import OSLog

/// Reports a single view of an AO3 work to AO3's hit-count endpoint (T-663, H4).
///
/// Ground truth: `otwcode/otwarchive` at `212662125ae5d7e67b2c3e32f8c592848b54c740`:
/// - `config/routes.rb` (lines 427, 712):
///   `resource :hit_count, controller: :hit_count, only: [:create]` nested under
///   `resources :works` (`POST /works/:work_id/hit_count.json`), and
///   `get 'token_dispenser' => 'home#token_dispenser'` (`GET /token_dispenser.json`).
/// - `app/controllers/home_controller.rb` (`token_dispenser`, lines 40–44):
///   returns JSON `{ "token": form_authenticity_token }`, minting/binding the
///   CSRF token to `session[:_csrf_token]` in the signed `_otwarchive_session`
///   cookie (`config/initializers/session_store.rb`).
/// - `app/controllers/hit_count_controller.rb` (`HitCountController < ApplicationController`):
///   skips `set_current_user`, `logout_if_not_user_credentials`, and
///   `ensure_user_credentials` / `ensure_admin_credentials` (no DB queries, no
///   login required); accepts JSON only (non-JSON redirects to `/404`); returns
///   `403` when `ENV["REQUEST_FROM_BOT"]` is set; otherwise calls
///   `RedisHitCounter.add(params[:work_id].to_i, request.remote_ip)` and `head :ok`.
/// - `app/controllers/application_controller.rb` + `config/application.rb`:
///   `protect_from_forgery with: :exception, prepend: true` under Rails 8.1
///   (`forgery_protection_origin_check = true`); invalid CSRF returns `422` JSON
///   via `display_auth_error`.
/// - `app/views/hit_count/_include.html.erb`, `app/views/works/show.html.erb`,
///   `app/views/chapters/show.html.erb`:
///   omits the script when `RedisHitCounter.prevent_hits?(@work) || current_user&.is_author_of?(@work)`;
///   otherwise waits for `loadedCSRF` and non-prerendering, then calls
///   `$j.post(work_hit_count_path(@work, format: :json))` with an empty body.
/// - `public/javascripts/application.js` (`updateCachedTokens`, lines 626–641)
///   and `public/javascripts/rails.js` (`CSRFProtection`, lines 59–73, 373):
///   logged-out pages fetch `/token_dispenser.json`, update `meta[name=csrf-token]`,
///   and trigger `loadedCSRF`; `$.ajaxPrefilter` attaches `X-CSRF-Token`.
/// - `app/models/redis_hit_counter.rb`, `app/jobs/hit_count_update_job.rb`,
///   `config/config.yml` (`HIT_COUNT_ROLLOVER_HOUR: 3`):
///   deduplicates `(work_id, remote_ip)` per 24-hour block rolling over at 03:00 UTC;
///   `HitCountUpdateJob` drops unrevealed, admin-hidden, unposted, or missing works.
///
/// Backend-only until the UI lane wires the reader call site and the
/// Settings › Privacy switch (default ON, owner 2026-12-06).
@MainActor
final class AO3HitReporter {
    static let shared = AO3HitReporter()

    /// Settings › Privacy toggle key (default ON, owner 2026-12-06).
    nonisolated static let enabledKey = "reportsAO3Hits"

    nonisolated static let tokenDispenserURL = URL(
        string: "https://archiveofourown.org/token_dispenser.json"
    )!
    nonisolated static let originHeader = "https://archiveofourown.org"

    nonisolated static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    nonisolated static func hitCountURL(workID: Int) -> URL? {
        guard workID > 0 else { return nil }
        return URL(string: "https://archiveofourown.org/works/\(workID)/hit_count.json")
    }

    nonisolated static func workRefererURL(workID: Int) -> URL? {
        guard workID > 0 else { return nil }
        return URL(string: "https://archiveofourown.org/works/\(workID)")
    }

    nonisolated struct SessionKey: Hashable, Sendable {
        let workID: Int
        let authScope: String
    }

    private nonisolated struct TokenPayload: Decodable {
        let token: String
    }

    private let client: AO3Client
    private let defaults: UserDefaults
    private var reported: Set<SessionKey> = []

    init(
        client: AO3Client = .shared,
        defaults: UserDefaults = .standard
    ) {
        self.client = client
        self.defaults = defaults
    }

    /// Reports one view of `workID` to AO3: `GET /token_dispenser.json`, then
    /// one single-shot `POST /works/<workID>/hit_count.json` through `submitWrite`'s
    /// rules (never retried, never coalesced, paced, maintenance-held, and
    /// session-generation fenced). At most one attempt per `(workID, authScope)`
    /// per app session; silent on failure.
    ///
    /// Returns `true` only when AO3 responds 2xx to the POST; `false` when
    /// skipped (setting off, invalid ID, own work, already reported) or failed.
    @discardableResult
    func reportHit(
        workID: Int,
        auth: AO3AuthService,
        authorIdentities: [AO3AuthorIdentity] = []
    ) async -> Bool {
        guard Self.isEnabled(defaults) else { return false }
        guard workID > 0 else { return false }
        guard !Self.isAuthorOfWork(username: auth.username, authorIdentities: authorIdentities) else {
            return false
        }

        let scope = AO3AuthorProfileFetcher.authenticationScope(for: auth)
        let key = SessionKey(workID: workID, authScope: scope)
        // Claim synchronously before the first `await` so overlapping calls for
        // the same work in one session cannot both pass the gate.
        guard reported.insert(key).inserted else { return false }

        let stamp = auth.writeSessionStamp
        let isCurrentSession: @MainActor @Sendable (String) -> Bool = { [weak auth] prepared in
            auth?.writeSessionStamp == prepared
        }

        do {
            let tokenRequest = try buildTokenRequest(auth: auth, stamp: stamp)
            let (token, cookieHeader) = try await client.fetchHitCountToken(
                tokenRequest,
                isCurrentWriteSession: isCurrentSession
            )
            guard auth.writeSessionStamp == stamp else { return false }

            let postRequest = try Self.buildHitCountRequest(
                workID: workID,
                csrfToken: token,
                cookieHeader: cookieHeader,
                stamp: stamp
            )
            let (status, _) = try await client.submitWrite(
                postRequest,
                isCurrentWriteSession: isCurrentSession
            )
            return (200 ... 299).contains(status)
        } catch {
            let reason = error.localizedDescription
            Log.network.debug(
                "Hit report skipped/failed for work \(workID, privacy: .private): \(reason, privacy: .private)"
            )
            return false
        }
    }

    // MARK: - Pure helpers (shared by production and tests)

    /// Mirrors `hit_count/_include.html.erb`'s `current_user&.is_author_of?(@work)`
    /// using verified AO3 registered account usernames only.
    nonisolated static func isAuthorOfWork(
        username: String?,
        authorIdentities: [AO3AuthorIdentity]
    ) -> Bool {
        guard let normalized = username?.trimmingCharacters(in: .whitespacesAndNewlines),
              !normalized.isEmpty
        else { return false }
        return authorIdentities.contains { identity in
            identity.kind == .registered
                && identity.username?.caseInsensitiveCompare(normalized) == .orderedSame
        }
    }

    nonisolated static func parseToken(from data: Data) -> String? {
        guard let payload = try? JSONDecoder().decode(TokenPayload.self, from: data) else {
            return nil
        }
        let trimmed = payload.token.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Carries any `_otwarchive_session` cookie minted or refreshed by
    /// `GET /token_dispenser.json` into the paired `POST /works/<id>/hit_count.json`
    /// without storing it in `AO3Client`'s ambient cookie jar.
    nonisolated static func cookieHeaderWithRefreshedSession(
        currentHeader: String?,
        responseHeaderFields: [AnyHashable: Any],
        url: URL?
    ) -> String? {
        if let currentHeader, !currentHeader.isEmpty {
            return AO3RedirectCookieRelay.mergedCookieHeader(
                currentHeader: currentHeader,
                responseHeaderFields: responseHeaderFields,
                url: url
            ) ?? currentHeader
        }
        guard let url,
              let stringHeaders = responseHeaderFields as? [String: String]
        else { return nil }
        let setCookies = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: url)
        guard let sessionCookie = setCookies.first(where: {
            $0.name == AO3RequestDefaults.sessionCookieName
        }) else { return nil }
        return "\(sessionCookie.name)=\(sessionCookie.value)"
    }

    func buildTokenRequest(auth: AO3AuthService, stamp: String) throws -> URLRequest {
        var request: URLRequest
        if auth.isLoggedIn {
            request = try auth.authenticatedRequest(for: Self.tokenDispenserURL, method: "GET")
        } else {
            request = URLRequest(url: Self.tokenDispenserURL)
            request.httpMethod = "GET"
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let challenge = client.challengeCookieHeader(for: Self.tokenDispenserURL) {
                request.setValue(challenge, forHTTPHeaderField: "Cookie")
            }
        }
        request.httpShouldHandleCookies = false
        request.setValue(
            AO3RequestDefaults.userAgent(feature: .hitCounts),
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        AO3Client.attachPreparedWriteSession(stamp, to: &request)
        return request
    }

    nonisolated static func buildHitCountRequest(
        workID: Int,
        csrfToken: String,
        cookieHeader: String?,
        stamp: String
    ) throws -> URLRequest {
        guard let url = hitCountURL(workID: workID),
              let referer = workRefererURL(workID: workID)
        else {
            throw AO3Error.network("Invalid AO3 work ID.")
        }
        try AO3Client.rejectIfUntrusted(url)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue(
            AO3RequestDefaults.userAgent(feature: .hitCounts),
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue(csrfToken, forHTTPHeaderField: "X-CSRF-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(originHeader, forHTTPHeaderField: "Origin")
        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        if let cookieHeader, !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        AO3Client.attachPreparedWriteSession(stamp, to: &request)
        return request
    }
}
