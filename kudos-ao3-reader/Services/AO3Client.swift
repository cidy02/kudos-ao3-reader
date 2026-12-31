import Foundation
import OSLog
import SwiftSoup

// A small native AO3 client: it fetches AO3's normal HTML pages over the network
// and reads the data out of them with SwiftSoup. The page structure (which CSS
// classes hold the title, stats, etc.) and the search parameters are ported from
// the open-source ao3_api project (github.com/ArmindoFlores/ao3_api) and verified
// against live AO3 HTML. AO3 has no official API, so this is HTML scraping — kept
// polite and personal.

// Lint: the existing client keeps scraping/parsing behavior centralized.
// swiftlint:disable file_length
/// Work subscriptions, plus the unsubscribe form beside each work row.
///
/// `page` is the list `parseSubscriptionsPage` already returns. The paths
/// stay beside it: `AO3SearchPage` is also Marked for Later, History, and
/// collections, and an unsubscribe action is a fact about this row, not
/// about the work. Series and author subscriptions are not in either field.
nonisolated struct AO3SubscriptionsIndex: Sendable {
    var page: AO3SearchPage
    /// Work id → the form's `action`, such as `/users/me/subscriptions/1`.
    /// Absent when the row had no form.
    var unsubscribePaths: [Int: String]
}

/// Central AO3 network access: every request is paced (see `pace()`), retried with
/// backoff only when transient, coalesced when identical, and status-checked into
/// typed errors — one place owns the politeness rules.
actor AO3Client { // swiftlint:disable:this type_body_length
    static let shared = AO3Client(persistsRateLimitHold: true)
    private static let queueSourceCoordinator = AO3RequestCoordinator(limit: 1)
    static let followedTagCoordinator = AO3RequestCoordinator(limit: 1)

    private let base = "https://archiveofourown.org"
    let session: URLSession
    private let redirectCookieRelay = AO3RedirectCookieRelay()
    /// Replaces `Task.sleep` in tests so a generation change can land inside the
    /// pacing wait without waiting out the real interval. Production sleeps.
    let paceSleep: @Sendable (TimeInterval) async throws -> Void
    private let clock: @Sendable () -> Date

    init(
        session: URLSession? = nil,
        nextAllowedRequestAt: Date = .distantPast,
        paceSleep: (@Sendable (TimeInterval) async throws -> Void)? = nil,
        clock: (@Sendable () -> Date)? = nil,
        persistsRateLimitHold: Bool = false
    ) {
        self.persistsRateLimitHold = persistsRateLimitHold
        if persistsRateLimitHold {
            let stored = UserDefaults.standard.double(forKey: Self.rateLimitHoldKey)
            let left = stored.isFinite ? Date(timeIntervalSince1970: stored).timeIntervalSinceNow : -1
            if left > 0, left <= Self.maxRateLimitHold {
                self.rateLimitHoldUntil = Date().addingTimeInterval(left)
                self.rateLimitHoldUptimeEnd = ProcessInfo.processInfo.systemUptime + left
            } else if stored != 0 {
                // Over, or longer than any hold could be (a clock that was wrong): gone.
                UserDefaults.standard.removeObject(forKey: Self.rateLimitHoldKey)
            }
        }
        self.session = session ?? URLSession(
            configuration: Self.makeAnonymousSessionConfiguration()
        )
        self.initialNextAllowedRequestAt = nextAllowedRequestAt
        self.nextAllowedRequestAt = nextAllowedRequestAt
        self.paceSleep = paceSleep ?? { wait in
            try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
        self.clock = clock ?? { Date() }
    }

    /// For pictures in saved HTML copies (`picture(at:)`, which waits for `pace()` as every
    /// request does). Nothing of the reader's goes along: no cookies, no saved sign-ins, no
    /// cache, and no page the request came from.
    nonisolated static let pictureSession: URLSession = {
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

    /// The configuration for this client's one session (T-100). Cookie handling is
    /// enabled into a **private, in-memory, per-process** jar (`.ephemeral` —
    /// never `HTTPCookieStorage.shared`, never touched by another app or by
    /// WebKit's own store) so AO3's Cloudflare front door recognizes repeat
    /// requests instead of challenging every single one as a brand-new client
    /// (T-93 disabled cookie handling outright, which fixed A5-F1's identity leak
    /// but also discarded Cloudflare's own `cf_clearance`/`__cf_bm` — the regression
    /// that started serving a CAPTCHA/managed challenge).
    ///
    /// This must not reopen A5-F1: the AO3 **auth** session cookie
    /// (`AO3RequestDefaults.sessionCookieName`) is the only cookie capable of
    /// carrying account identity, so it is explicitly purged from this jar after
    /// every anonymous fetch (`purgeSessionCookie`, called from `performFetch`) —
    /// it can only ever appear here transiently if AO3 sets one on a *signed-out*
    /// response (a guest Rails session, never an authenticated one, since
    /// anonymous requests never send a Cookie header in the first place).
    /// Authenticated/write requests still build their `Cookie` header explicitly
    /// from `AO3AuthService`'s own persisted, per-account `AO3Session` — never
    /// from this ambient jar — so two accounts' authenticated requests can never
    /// race over a single shared cookie value; they only ever *read* this jar's
    /// Cloudflare cookies (`challengeCookieHeader`), a lookup that carries no
    /// identity and is safe under any concurrency. Internal (not private) so the
    /// isolation guarantee is unit-testable without a network call.
    static func makeAnonymousSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        // The shared app identity (browser-like base + product token + contact URL) —
        // single-sourced in AO3RequestDefaults because authenticated requests set the
        // same header per-request, which would silently override a diverging default.
        config.httpAdditionalHeaders = ["User-Agent": AO3RequestDefaults.userAgent]
        config.timeoutIntervalForRequest = 30
        config.httpShouldSetCookies = true
        #if DEBUG
        DemoNetworkBlock.install(into: config)
        #endif
        config.httpCookieAcceptPolicy = .always
        // AO3 serves listing pages with `Cache-Control: max-age=600, public`
        // (measured 2026-08-06), so honouring it turns paging back and forth —
        // 1 → 2 → 1 — into one round trip instead of three, each of which
        // otherwise costs a full `pace()` slot. `RequestCoalescer` only helps
        // callers that overlap in time; this is what helps sequential repeats.
        //
        // Assigning a cache is what switches caching *on*. `.ephemeral` reports a
        // 512 KB `urlCache` of its own, but it is inert — measured, a repeat GET
        // through a stock ephemeral session is a full network load and
        // `currentMemoryUsage` stays 0. So this is 0 → 8 MB, not 512 KB → 8 MB.
        //
        // Two rules follow from switching it on, both enforced elsewhere because
        // `URLCache` keys on the URL alone and knows nothing about either:
        //   - Authenticated requests opt out (`AO3AuthService.authenticatedRequest`)
        //     — the cache is not partitioned by identity, and one account must
        //     never be served another's page.
        //   - Pull-to-refresh drops the cache first (`invalidateCachedResponses`)
        //     — otherwise the gesture returns the same bytes for ten minutes.
        //
        // **Memory only, no disk directory.** This app deliberately keeps mature
        // works behind an obscure/biometric gate, so writing fetched AO3 HTML to
        // an unencrypted on-disk cache would quietly undo that. `.ephemeral` does
        // *not* save us here — measured, it honours an explicitly-assigned disk
        // cache and wrote 168 KB of AO3 HTML to disk on a single page fetch — so
        // `diskCapacity: 0` is load-bearing, not belt-and-braces.
        config.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 0, diskPath: nil)
        config.requestCachePolicy = .useProtocolCachePolicy
        return config
    }

    /// Drops every cached AO3 response. Call this when the user explicitly asks
    /// for fresh data — pull-to-refresh — because the session honours AO3's
    /// `max-age=600`, so without it the gesture would re-render the same bytes
    /// for ten minutes and visibly do nothing.
    ///
    /// **This is the house style for anonymous refreshes; the per-request
    /// `.reloadIgnoringLocalCacheData` in `AO3AuthService.authenticatedRequest` is
    /// the house style for authenticated ones.** Two mechanisms, deliberately, and
    /// the reason they don't collapse into one is that they answer different
    /// questions: the auth policy is a property of *every* request on that path,
    /// so it belongs on the request; a refresh is a property of one *gesture*, so
    /// it belongs at the gesture.
    ///
    /// Threading a `bypassCache:` flag down through `getHTML` was the alternative,
    /// and it looks like it removes the need to keep a call-site list correct. It
    /// doesn't — every `.refreshable` still has to opt in, so the list is the same
    /// length; only the thing you write at each site changes. What it does buy is
    /// not evicting other screens' entries, which against an 8 MB memory-only cache
    /// with a ten-minute life is not worth a parameter on four client methods plus
    /// a coalescer key that has to distinguish the two.
    ///
    /// Deliberately all-or-nothing rather than per-URL: the caller is a view that
    /// knows it wants fresh data, and while the largest one (`SearchView`) could
    /// rebuild its exact URL via `searchURL(filters:page:)`, most callers can't
    /// without duplicating their loader's URL construction.
    ///
    /// Not atomic with the fetch that follows it: a response already in flight when
    /// this runs repopulates the cache afterwards, and the next fetch can read it.
    /// Reproduced, and left alone — the trigger is refreshing during a slow initial
    /// load, where `RequestCoalescer` usually hands over the same pre-gesture body
    /// anyway, and closing it means holding this actor across the fetch.
    func invalidateCachedResponses() {
        session.configuration.urlCache?.removeAllCachedResponses()
        // A pull to refresh is the reader asking AO3 again: one probe, which
        // starts a new hold if AO3 is still down.
        maintenanceHoldUntil = nil
    }

    /// The live session's response cache. Internal purely as a test seam: without
    /// it `invalidateCachedResponses()` can be emptied out and the whole suite
    /// still passes, which is exactly what a mutation run found. `nonisolated` for
    /// the same reason as `challengeCookieHeader` — `session` is an immutable
    /// `Sendable` value once constructed and `URLCache` is thread-safe.
    nonisolated var responseCache: URLCache? { session.configuration.urlCache }

    /// Cloudflare's own bot-management cookies currently held for `url`, joined
    /// as a `Cookie` header fragment — never the AO3 auth cookie, filtered out
    /// defensively even though it cannot legitimately end up here (see
    /// `makeAnonymousSessionConfiguration`). `session` is an immutable `Sendable`
    /// value once constructed and `HTTPCookieStorage.cookies(for:)` is
    /// thread-safe, so this reads off-actor without an `await` — callers building
    /// an authenticated/write request (`AO3AuthService.authenticatedRequest`)
    /// merge this into their own explicit `Cookie` header so those requests also
    /// present a warm `cf_clearance`/`__cf_bm`, not just anonymous reads.
    nonisolated func challengeCookieHeader(for url: URL) -> String? {
        Self.challengeCookieHeader(from: session.configuration.httpCookieStorage?.cookies(for: url) ?? [])
    }

    /// Pure (unit-tested): joins every cookie except the AO3 auth cookie into a
    /// `Cookie` header fragment. nil when nothing remains — either the jar is
    /// empty, or (defensively; this must never legitimately happen — see
    /// `makeAnonymousSessionConfiguration`) it holds only the auth cookie.
    static func challengeCookieHeader(from cookies: [HTTPCookie]) -> String? {
        let pairs = cookies
            .filter { $0.name != AO3RequestDefaults.sessionCookieName }
            .map { "\($0.name)=\($0.value)" }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }

    /// Deletes any cookie named `AO3RequestDefaults.sessionCookieName` from
    /// `storage`. Called after every anonymous fetch as a structural invariant —
    /// the jar exists only to keep Cloudflare's own cookies warm, and must never
    /// be able to carry AO3 account identity, even transiently. Internal (not
    /// private) so the deletion itself is unit-testable against a real, isolated
    /// `HTTPCookieStorage` instance.
    static func purgeSessionCookie(from storage: HTTPCookieStorage?, url: URL) {
        guard let storage else { return }
        for cookie in storage.cookies(for: url) ?? []
            where cookie.name == AO3RequestDefaults.sessionCookieName {
            storage.deleteCookie(cookie)
        }
    }

    // MARK: Pacing

    /// Next instant a request may start. Actors are reentrant — several fetches can
    /// interleave across `await`s despite the actor — so the old "one request at a
    /// time" assumption didn't actually hold. This slot-claiming pacer makes the
    /// politeness real: every network call (GETs, POSTs, EPUB downloads, retries)
    /// claims the next slot synchronously, then sleeps out its own wait, so request
    /// *starts* are always at least `minRequestInterval` apart no matter how many
    /// callers are in flight.
    private let initialNextAllowedRequestAt: Date
    private var nextAllowedRequestAt = Date.distantPast
    private var nextAllowedRankTop100RequestAt = Date.distantPast
    private var nextAllowedQueueSourceRequestAt = Date.distantPast
    private var nextAllowedFollowedTagRequestAt = Date.distantPast
    private var nextAllowedUpdateCheckRequestAt = Date.distantPast
    /// While set and in the future, every request fails fast with `.maintenance`
    /// instead of reaching AO3 (batch refreshes would otherwise each knock on a
    /// site that just said it is down).
    private var maintenanceHoldUntil: Date?
    /// ponytail: one fixed 60 s hold, then the next request probes again; no
    /// backoff or status-page polling until maintenance windows prove to need it.
    static let maintenanceHold: TimeInterval = 60
    /// T-674 shared 429 hold: after any 429, no request starts until this passes, for
    /// every caller of this client. Kept separate from the maintenance hold, and not
    /// cleared by a pull to refresh: AO3 asked us to wait.
    private var rateLimitHoldUntil: Date?
    /// The app's own client keeps the 429 hold across a relaunch, so quitting and
    /// reopening doesn't send AO3 a request it asked us not to send yet.
    private let persistsRateLimitHold: Bool
    private static let rateLimitHoldKey = "ao3.rateLimitHoldUntil"
    /// The hold's end on the device's uptime clock, so a wall clock that is changed
    /// while it runs can't stretch it past what AO3 asked for.
    private var rateLimitHoldUptimeEnd: TimeInterval?
    /// Hold when a 429's Retry-After is missing, unparsable or not positive (DESIGN.md:
    /// the floor Rank Top 100 already uses), and the most this hold will honour (a
    /// longer Retry-After is still passed to the caller in the error).
    static let defaultRateLimitHold: TimeInterval = 120
    static let maxRateLimitHold: TimeInterval = 3600
    private let minRequestInterval: TimeInterval = 0.6
    /// Rolling budget on top of the 0.6 s gap (arch review #3): at most 40 request starts in any 60 s,
    /// i.e. ≤ 200 per 300 s, under otwarchive's default rack_attack throttle of 300 per 300 s per IP
    /// (otwarchive@212662125 config/config.yml RATE_LIMIT_NUMBER/RATE_LIMIT_PERIOD, config/initializers/rack_attack.rb).
    static let requestBudgetLimit = 40
    static let requestBudgetWindow: TimeInterval = 60
    /// Completed request starts still inside the rolling window, plus in-flight
    /// `paceSleep` reservations keyed by id so cancelled/held waits roll back
    /// cleanly without forgetting real in-window starts.
    private var completedRequestStarts: [Date] = []
    private var reservedRequestStarts: [UInt64: Date] = [:]
    private var nextReservationID: UInt64 = 0
    private var lastBudgetLogAt = Date.distantPast
    /// Test seam: counts budget-wait notices emitted by `pace()`.
    private(set) var budgetNoticeCount = 0

    func pace() async throws {
        // Before the claim: a cancelled caller must not book a slot it will never
        // use — the next real request would wait it out (T-255).
        try Task.checkCancellation()
        // Before the slot claim too: a held request books no pacer time.
        try throwIfHeldForMaintenance()
        try throwIfHeldForRateLimit()
        let now = clock()
        let expireBefore = now.addingTimeInterval(-Self.requestBudgetWindow)
        completedRequestStarts.removeAll { $0 <= expireBefore }

        let step = Self.paceStep(now: now, nextAllowed: nextAllowedRequestAt, minInterval: minRequestInterval)
        let plannedStart = now.addingTimeInterval(max(0, step.wait))
        let allStarts = completedRequestStarts + reservedRequestStarts.values
        let budget = Self.budgetedStart(
            plannedStart: plannedStart,
            recentStarts: allStarts,
            limit: Self.requestBudgetLimit,
            window: Self.requestBudgetWindow
        )
        let wait = budget.start.timeIntervalSince(now)
        if budget.start > plannedStart {
            if now.timeIntervalSince(lastBudgetLogAt) >= Self.requestBudgetWindow {
                lastBudgetLogAt = now
                budgetNoticeCount += 1
                let limit = Self.requestBudgetLimit
                let window = Int(Self.requestBudgetWindow)
                Log.network.notice(
                    """
                    Pacer budget: \(limit, privacy: .public) starts in \(window, privacy: .public)s \
                    reached, waiting \(wait, privacy: .public)s
                    """
                )
            }
        } else if wait > 5 {
            Log.network.notice("Pacer backlog: waiting \(wait, privacy: .public)s")
        }

        if wait <= 0 {
            completedRequestStarts.append(budget.start)
            nextAllowedRequestAt = budget.start.addingTimeInterval(minRequestInterval)
            return
        }

        // Reserve the slot across `paceSleep` so concurrent callers cannot claim it;
        // roll it back if the wait is cancelled or trips a maintenance hold.
        nextReservationID &+= 1
        let reservationID = nextReservationID
        reservedRequestStarts[reservationID] = budget.start
        // `step.nextAllowed` is plannedStart + gap; the budget can only move the start later.
        nextAllowedRequestAt = budget.start.addingTimeInterval(minRequestInterval)
        do {
            // Read-only. Every screen waiting on a coalesced fetch is on the hub
            // under `AO3PacingFetchKey`, the one that started it too, and gets a
            // hold for this sleep only. The task-local token is held here only
            // outside such a fetch: inside one it is the starter's, who may have
            // left. The sleep is the same call as before.
            let fetchKey = AO3PacingFetchKey.current
            let pacingToken = fetchKey == nil ? AO3PacingWaitScope.tokenID : nil
            let joined = AO3PacingWaitHub.shared.beginJoinedHolds(key: fetchKey)
            AO3PacingWaitHub.shared.beginHold(pacingToken)
            defer {
                AO3PacingWaitHub.shared.endJoinedHolds(joined)
                AO3PacingWaitHub.shared.endHold(pacingToken)
            }
            try await paceSleep(wait)
            try Task.checkCancellation()
            // A request that waited here must not go out after another one met
            // the maintenance page or a 429 meanwhile.
            try throwIfHeldForMaintenance()
            try throwIfHeldForRateLimit()
        } catch {
            reservedRequestStarts.removeValue(forKey: reservationID)
            let latestStart = (completedRequestStarts + reservedRequestStarts.values).max()
            nextAllowedRequestAt = max(
                initialNextAllowedRequestAt,
                latestStart?.addingTimeInterval(minRequestInterval) ?? .distantPast
            )
            throw error
        }
        reservedRequestStarts.removeValue(forKey: reservationID)
        let actualStart = max(budget.start, clock())
        completedRequestStarts.append(actualStart)
        nextAllowedRequestAt = max(nextAllowedRequestAt, actualStart.addingTimeInterval(minRequestInterval))
    }

    var isHeldForMaintenance: Bool {
        if let until = maintenanceHoldUntil, clock() < until {
            return true
        }
        return false
    }

    /// While true every request is refused before it is sent, so a background check that
    /// runs now must not mark anything as checked.
    var isHeldForAnyReason: Bool { isHeldForMaintenance || rateLimitHoldRemaining != nil }

    func throwIfHeldForMaintenance() throws {
        if isHeldForMaintenance {
            throw AO3Error.maintenance
        }
    }

    /// A redirect URLSession followed inside one paced GET is a second request to
    /// AO3. DESIGN.md: every hop is counted. Book it as a start now, so the next
    /// request waits its gap and the 40-per-60 s budget sees it.
    func countFollowedRedirect() {
        let now = clock()
        completedRequestStarts.append(now)
        nextAllowedRequestAt = max(nextAllowedRequestAt, now.addingTimeInterval(minRequestInterval))
    }

    /// True when the final URL is not the one asked for, so a redirect was followed.
    nonisolated static func wasRedirected(from requested: URL, to final: URL?) -> Bool {
        guard let final else { return false }
        return final.host?.lowercased() != requested.host?.lowercased()
            || final.path != requested.path
    }

    /// Seconds left on the shared 429 hold, or nil when there is none.
    var rateLimitHoldRemaining: TimeInterval? {
        guard let until = rateLimitHoldUntil else { return nil }
        var remaining = until.timeIntervalSince(clock())
        if let uptimeEnd = rateLimitHoldUptimeEnd {
            remaining = min(remaining, uptimeEnd - ProcessInfo.processInfo.systemUptime)
        }
        return remaining > 0 ? remaining : nil
    }

    /// Sleeps until the shared 429 hold ends. A long run (the download queue) waits
    /// here instead of failing every item that is left while the hold runs.
    func waitOutRateLimitHold() async throws {
        while let remaining = rateLimitHoldRemaining {
            try await Task.sleep(nanoseconds: UInt64(min(remaining, Self.maxRateLimitHold) * 1_000_000_000) + 1)
        }
    }

    func throwIfHeldForRateLimit() throws {
        if let remaining = rateLimitHoldRemaining {
            throw AO3Error.rateLimited(retryAfter: remaining)
        }
    }

    /// Starts or lengthens the shared 429 hold. A shorter deadline never cuts a longer
    /// one that is already running.
    func holdForRateLimit(retryAfter: TimeInterval?) {
        // DESIGN.md: a missing or non-positive value holds for the default.
        let asked = retryAfter.flatMap { $0 > 0 ? $0 : nil } ?? Self.defaultRateLimitHold
        let seconds = min(asked, Self.maxRateLimitHold)
        let until = clock().addingTimeInterval(seconds)
        // By time left, not by date: a wall clock moved back can leave an old date
        // ahead of a new hold that is still running for less.
        if let remaining = rateLimitHoldRemaining, remaining >= seconds { return }
        rateLimitHoldUntil = until
        rateLimitHoldUptimeEnd = ProcessInfo.processInfo.systemUptime + seconds
        if persistsRateLimitHold {
            UserDefaults.standard.set(until.timeIntervalSince1970, forKey: Self.rateLimitHoldKey)
        }
        Log.network.notice("AO3 answered 429; holding requests for \(seconds, privacy: .public)s")
    }

    /// Rank Top 100's stricter start-to-start floor. This runs after the normal
    /// pacer so coordinator or global-pacer waiting cannot compress the actual
    /// URLSession starts below three seconds.
    private func paceRankTop100() async throws {
        try Task.checkCancellation()
        try throwIfHeldForMaintenance()
        let step = Self.paceStep(
            now: Date(),
            nextAllowed: nextAllowedRankTop100RequestAt,
            minInterval: RankTop100Feature.requestSpacing
        )
        nextAllowedRankTop100RequestAt = step.nextAllowed
        if step.wait > 0 {
            try await paceSleep(step.wait)
        }
        try throwIfHeldForRateLimit()
    }

    private func paceQueueSource() async throws {
        try Task.checkCancellation()
        try throwIfHeldForMaintenance()
        let step = Self.paceStep(
            now: Date(), nextAllowed: nextAllowedQueueSourceRequestAt, minInterval: 3
        )
        nextAllowedQueueSourceRequestAt = step.nextAllowed
        if step.wait > 0 { try await paceSleep(step.wait) }
        try throwIfHeldForMaintenance()
        try throwIfHeldForRateLimit()
    }

    func paceFollowedTag() async throws {
        try Task.checkCancellation()
        try throwIfHeldForMaintenance()
        let step = Self.paceStep(
            now: Date(), nextAllowed: nextAllowedFollowedTagRequestAt, minInterval: 3
        )
        nextAllowedFollowedTagRequestAt = step.nextAllowed
        if step.wait > 0 { try await paceSleep(step.wait) }
        try throwIfHeldForMaintenance()
        try throwIfHeldForRateLimit()
    }

    func paceUpdateCheck() async throws {
        try Task.checkCancellation()
        try throwIfHeldForMaintenance()
        let step = Self.paceStep(
            now: Date(), nextAllowed: nextAllowedUpdateCheckRequestAt, minInterval: 3
        )
        nextAllowedUpdateCheckRequestAt = step.nextAllowed
        if step.wait > 0 { try await paceSleep(step.wait) }
        try throwIfHeldForMaintenance()
        try throwIfHeldForRateLimit()
    }

    /// The slot-claiming computation behind `pace()`, pure so the politeness math
    /// is unit-testable (the actor state + sleep around it are not).
    static func paceStep(
        now: Date,
        nextAllowed: Date,
        minInterval: TimeInterval
    ) -> (wait: TimeInterval, nextAllowed: Date) {
        (
            wait: nextAllowed.timeIntervalSince(now),
            nextAllowed: max(now, nextAllowed).addingTimeInterval(minInterval)
        )
    }

    // MARK: Requests

    /// Internal (not private) so feature extensions in other files (e.g.
    /// `AO3Client+Comments`) fetch through the same coalesced/retried/paced GET
    /// pipeline instead of growing a second one.
    func getHTML(_ url: URL, feature: AO3AutomatedFeature? = nil) async throws -> String {
        try await fetchHTMLWithURL(from: url, feature: feature).html
    }

    private func fetchHTMLWithURL(
        from url: URL,
        feature: AO3AutomatedFeature? = nil
    ) async throws -> (html: String, finalURL: URL?) {
        let (data, finalURL) = try await fetchDataWithURL(from: url, feature: feature)
        return (Self.htmlString(from: data), finalURL)
    }

    /// Fetches an AO3-hosted image through the same paced, coalesced GET pipeline
    /// as HTML. Comment avatars use this rather than creating unpaced `AsyncImage`
    /// requests outside the app's AO3 networking policy.
    func imageData(at url: URL) async throws -> Data {
        try await fetchData(from: url)
    }

    static func htmlString(from data: Data) -> String {
        // Preserve the existing lossy UTF-8 behavior for AO3 HTML with bad bytes.
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: data, as: UTF8.self)
    }

    /// Coalesces concurrent identical GETs so two callers requesting the same page
    /// at once share one network round-trip (politeness: no duplicate requests).
    private let coalescer = RequestCoalescer<URL, (Data, URL?)>()

    /// Same, for authenticated GETs. Keyed by URL *and* Cookie header so a mid-flight
    /// account switch can never hand one session's response to another. The value
    /// carries the final response URL instead of `URLResponse` (not Sendable) for
    /// both the login-redirect check and passive tag-alias learning.
    private let authCoalescer = RequestCoalescer<String, (Data, URL?)>()

    /// Fetches a URL's body, validating the HTTP status and retrying transient
    /// failures with backoff (see `withRetry`). Concurrent requests for the same URL
    /// are coalesced into a single fetch.
    ///
    /// Host allow-list (M6) is applied *before* coalescing or `pace()` so a
    /// hostile `imageData`/`getHTML` URL cannot become an app-origin beacon
    /// to an arbitrary host.
    private func fetchData(from url: URL) async throws -> Data {
        try await fetchDataWithURL(from: url).data
    }

    private func fetchDataWithURL(
        from url: URL,
        feature: AO3AutomatedFeature? = nil
    ) async throws -> (data: Data, finalURL: URL?) {
        try Self.rejectIfUntrusted(url)
        // A screen that joins this URL's in-flight fetch never runs the closure
        // below, so its token is not the one `pace()` reads off the task. The
        // watch is how that screen's "Waiting on AO3…" line still lights.
        let paceKey = url.absoluteString
        let watch = AO3PacingWaitHub.shared.watch(paceKey, token: AO3PacingWaitScope.tokenID)
        defer { AO3PacingWaitHub.shared.unwatch(watch) }
        return try await coalescer.shared(url, onCancelled: {
            AO3PacingWaitHub.shared.unwatch(watch)
        }) { [self] in
            try await AO3PacingFetchKey.$current.withValue(paceKey) {
                try await performFetch(from: url, feature: feature)
            }
        }
    }

    /// Internal so the allow-list is unit-testable without a network call.
    static func rejectIfUntrusted(_ url: URL) throws {
        guard AO3RequestDefaults.isTrustedURL(url) else {
            throw AO3Error.untrustedHost
        }
    }

    private func performFetch(
        from url: URL,
        feature: AO3AutomatedFeature? = nil
    ) async throws -> (Data, URL?) {
        // An address says what is being read or searched for, and whose account it is: never
        // public text in the log (audit A21).
        Log.network.debug("GET \(url.absoluteString, privacy: .private)")
        return try await withRetry {
            // Feature gap first, then the global slot (as Rank Top 100 does): the other order
            // claims a 0.6 s slot and then sleeps past it, letting another request share it.
            if feature == .updateChecks || feature == .updateSearch {
                try await paceUpdateCheck()
            }
            try await pace()
            let (data, response): (Data, URLResponse)
            if let feature {
                var request = URLRequest(url: url)
                request.setValue(
                    AO3RequestDefaults.userAgent(feature: feature),
                    forHTTPHeaderField: "User-Agent"
                )
                (data, response) = try await session.data(for: request)
            } else {
                (data, response) = try await session.data(from: url)
            }
            // `defer`, not after `check`: a non-2xx response still completed a
            // round-trip and may have set a cookie, so the purge must run
            // regardless of whether the status throws.
            defer { Self.purgeSessionCookie(from: session.configuration.httpCookieStorage, url: url) }
            // A redirect followed inside this GET (a chaptered work's page goes to
            // chapter 1) was one more request to AO3; book it like the downloads do.
            if Self.wasRedirected(from: url, to: response.url) { countFollowedRedirect() }
            try checkStatus(response) { data }
            return (data, response.url)
        }
    }

    /// `check` for a response this client sent: AO3's maintenance page also
    /// starts the `maintenanceHold`. `body` is read only for a non-2xx answer.
    func checkStatus(_ response: URLResponse, body: () -> Data?) throws {
        do {
            try Self.check(response, body: body)
        } catch AO3Error.maintenance {
            holdForMaintenance()
            throw AO3Error.maintenance
        } catch let AO3Error.rateLimited(retryAfter) {
            holdForRateLimit(retryAfter: retryAfter)
            throw AO3Error.rateLimited(retryAfter: retryAfter)
        }
    }

    private func holdForMaintenance() {
        maintenanceHoldUntil = clock().addingTimeInterval(Self.maintenanceHold)
        Log.network.notice("AO3 is down for maintenance; holding requests for \(Self.maintenanceHold, privacy: .public)s")
    }

    private static func check(_ response: URLResponse, body: () -> Data?) throws {
        guard let http = response as? HTTPURLResponse else {
            throw AO3Error.network("No response from AO3.")
        }
        if http.statusCode == 418 { throw AO3Error.maintenance }
        if (200 ... 299).contains(http.statusCode) { return }
        // Only a failed answer is read: a work's own text may say the words.
        if let body = body(), isMaintenancePage(body) {
            throw AO3Error.maintenance
        }
        switch http.statusCode {
        case 429: throw AO3Error.rateLimited(retryAfter: retryAfter(from: http))
        case 403: throw AO3Error.forbidden
        case 404: throw AO3Error.notFound
        case 500 ... 599: throw AO3Error.server(status: http.statusCode)
        default: throw AO3Error.http(status: http.statusCode)
        }
    }

    /// AO3's own maintenance page: `<h2>The archive is down for maintenance.</h2>`
    /// under a generic "Request temporarily denied." title (captured 2026-11-03,
    /// `KudosTests/Fixtures/ao3_maintenance.html`). Matched as the page's own `<h2>`:
    /// a rejected form that echoes the reader's text back has it escaped, never as
    /// markup. Internal for tests.
    static func isMaintenancePage(_ body: Data) -> Bool {
        String(decoding: body.prefix(64 * 1024), as: UTF8.self).range(
            of: #"<h2[^>]*>\s*the archive is down for maintenance"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// The write path's rule, the same as `check`'s: every 418, or AO3's maintenance
    /// page on any other failed answer. Internal for tests.
    static func isWriteMaintenance(status: Int, body: Data) -> Bool {
        status == 418 || (!(200 ... 299).contains(status) && isMaintenancePage(body))
    }

    /// HTTP 418, or AO3's maintenance page on a failed answer. For a caller that
    /// handles every other status itself (the session check in `AO3AuthService`).
    static func checkForMaintenance(statusCode: Int, body: Data) throws {
        if statusCode == 418 || (!(200 ... 299).contains(statusCode) && isMaintenancePage(body)) {
            throw AO3Error.maintenance
        }
    }

    static func checkHTTPResponse(
        statusCode: Int, body: Data, retryAfter: TimeInterval? = nil
    ) throws {
        // As `check`: a 2xx body is never read (a work's own text may carry the words).
        if statusCode == 418 { throw AO3Error.maintenance }
        if (200 ... 299).contains(statusCode) { return }
        if isMaintenancePage(body) { throw AO3Error.maintenance }
        switch statusCode {
        case 429: throw AO3Error.rateLimited(retryAfter: retryAfter)
        case 403: throw AO3Error.forbidden
        case 404: throw AO3Error.notFound
        case 500 ... 599: throw AO3Error.server(status: statusCode)
        default: throw AO3Error.http(status: statusCode)
        }
    }

    /// Parses a `Retry-After` header (seconds, or an HTTP-date) into a delay.
    private static func retryAfter(from http: HTTPURLResponse) -> TimeInterval? {
        guard let value = http.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value) {
            // `Double("nan")` and `"inf"` parse; a wait built from them traps.
            return seconds.isFinite ? min(max(seconds, 0), 86_400) : nil
        }
        if let date = retryAfterDateFormatter.date(from: value) { return max(0, date.timeIntervalSinceNow) }
        return nil
    }

    /// HTTP-date parser for `Retry-After`. Hoisted out of `retryAfter(from:)`:
    /// `DateFormatter` construction is expensive and the format is fixed.
    private static let retryAfterDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    // MARK: Retry

    /// Runs `operation`, retrying up to `maxRetries` times on *transient* failures
    /// with exponential backoff (~0.5s, then 1s). Network drop-outs/timeouts,
    /// HTTP 5xx, and 429 (honouring Retry-After) are retried; 404 / other 4xx and
    /// parse errors are not. Cancellation propagates immediately.
    private func withRetry<T>(maxRetries: Int = 2, _ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlError as URLError where urlError.code == .cancelled && Task.isCancelled {
                // URLSession reports a cancelled load as `URLError.cancelled`, not
                // `CancellationError`, so callers that (reasonably) catch the
                // latter would otherwise treat a deliberate cancel as a failure
                // and show an error. Normalize it here, once, rather than making
                // every call site know this. Gated on `Task.isCancelled` so a
                // genuine server-side cancellation still surfaces as itself.
                throw CancellationError()
            } catch {
                attempt += 1
                // While the shared 429 hold runs, surface the 429 at once: sleeping it
                // out here would leave the reader on a spinner for minutes, and every
                // waiting caller would wake together and spend the budget in a burst.
                if case AO3Error.rateLimited = error, rateLimitHoldRemaining != nil { throw error }
                guard attempt <= maxRetries,
                      let delay = Self.retryDelay(for: error, attempt: attempt)
                else { throw error }
                Log.network.warning(
                    "Request failed (\(error.localizedDescription, privacy: .public)); retry \(attempt) in \(delay)s"
                )
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    /// Backoff (seconds) before retrying a transient error, or nil if it should
    /// not be retried. Base 0.5s, doubled per attempt; 429 respects Retry-After.
    /// Internal (not private) so the retry policy itself is unit-testable.
    static func retryDelay(for error: Error, attempt: Int) -> TimeInterval? {
        let backoff = 0.5 * pow(2, Double(attempt - 1)) // 0.5, 1.0, 2.0…
        switch error {
        case let AO3Error.rateLimited(retryAfter):
            return max(retryAfter ?? 0, backoff)
        case AO3Error.server:
            return backoff
        case let urlError as URLError where transientURLErrorCodes.contains(urlError.code):
            return backoff
        default:
            return nil
        }
    }

    /// URLSession transport failures worth retrying (transient connectivity).
    private static let transientURLErrorCodes: Set<URLError.Code> = [
        .timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost,
        .notConnectedToInternet, .dnsLookupFailed, .secureConnectionFailed, .badServerResponse
    ]

    /// Runs a works search for the given filters. `page` is 1-based.
    ///
    /// `request`, when supplied, is an authenticated request from
    /// `AO3AuthService.authenticatedRequest(for:)` (its `.url` is overwritten with
    /// the real search URL below — same pattern as `workMetadata`). AO3 excludes
    /// restricted works ("only registered users") from search/browse results
    /// entirely for anonymous requests, not just from the work's own page —
    /// confirmed empirically (64 sampled work IDs across several unauthenticated
    /// `/works/search` queries, zero restricted). Signed in, results should match
    /// what the user sees browsing AO3 themselves.
    /// `additionalQueryClause` is ANDed into `work_search[query]` alongside the
    /// filters' own clauses. Browse's family pages use it to send the
    /// `filter_ids:(A OR B)` union, which no structured field can express.
    func search(
        filters: AO3SearchFilters,
        page: Int = 1,
        request: URLRequest? = nil,
        additionalQueryClause: String? = nil
    ) async throws -> AO3SearchPage {
        guard let url = Self.searchURL(
            filters: filters,
            page: page,
            additionalQueryClause: additionalQueryClause
        ) else {
            throw AO3Error.network("Bad search URL.")
        }
        let html: String
        if var request {
            request.url = url
            html = try await authenticatedPageHTML(for: request)
        } else {
            html = try await getHTML(url)
        }
        return try Self.parseSearchPage(html, page: page)
    }

    /// Batched `/works/search` read used by Home update checks (anonymous) and
    /// the subscriptions scan (authenticated, `retryTransientFailures: false`).
    /// Built via `AO3Client.searchURL`, tagged `feature=update-search`, paced
    /// through `AO3Client`, and validated so search error flashes or unexpected
    /// empty pages trigger per-work fallback instead of looking unchanged.
    func updateSearchPage(
        for batch: AO3WorkUpdateSearch.Batch,
        page: Int = 1,
        request: URLRequest? = nil,
        retryTransientFailures: Bool = true
    ) async throws -> AO3SearchPage {
        guard let url = AO3WorkUpdateSearch.searchURL(for: batch, page: page) else {
            throw AO3Error.network("Bad update search URL.")
        }
        let html: String
        if var request {
            request.url = url
            request.setValue(
                AO3RequestDefaults.userAgent(feature: .updateSearch),
                forHTTPHeaderField: "User-Agent"
            )
            html = try await authenticatedHTML(
                for: request,
                retryTransientFailures: retryTransientFailures
            )
        } else {
            html = try await getHTML(url, feature: .updateSearch)
        }
        return try Self.parseUpdateSearchPage(html, page: page)
    }

    /// Batched `/works/search` read for Favorites → Authors newest-work prefetch
    /// (T-662). Built via `AO3Client.searchURL`, tagged `feature=favorite-authors-search`,
    /// paced through `AO3RequestCoordinator` + `AO3Client.pace()`, and validated
    /// with `parseUpdateSearchPage` so `.flash.error` or unrecognized empty pages
    /// trigger per-author fallback instead of hiding authors.
    func favoriteAuthorsSearchPage(
        for batch: AO3FavoriteAuthorSearch.Batch,
        request: URLRequest? = nil
    ) async throws -> AO3SearchPage {
        guard let url = AO3FavoriteAuthorSearch.searchURL(for: batch, page: 1) else {
            throw AO3Error.network("Bad favorite authors search URL.")
        }
        try Self.rejectIfUntrusted(url)
        let html: String
        if var authRequest = request {
            authRequest.url = url
            authRequest.setValue(
                AO3RequestDefaults.userAgent(feature: .favoriteAuthorsSearch),
                forHTTPHeaderField: "User-Agent"
            )
            let prepared = authRequest
            html = try await AO3RequestCoordinator.shared.withSlot { [self] in
                try await authenticatedHTML(for: prepared)
            }
        } else {
            html = try await AO3RequestCoordinator.shared.withSlot { [self] in
                try await getHTML(url, feature: .favoriteAuthorsSearch)
            }
        }
        return try Self.parseUpdateSearchPage(html, page: 1)
    }

    /// One Rank Top 100 page through the existing session, allow-list, pacer and
    /// global request coordinator. Lookahead deliberately does not use
    /// `withRetry`: its stricter policy stops the run on the first 429, 403,
    /// 502–504, or other error instead of turning one reader tap into hidden retries.
    func rankTop100Page(
        _ pageRequest: RankTop100PageRequest,
        authenticatedRequest: URLRequest? = nil
    ) async throws -> AO3SearchPage {
        try Self.rejectIfUntrusted(pageRequest.url)
        do {
            return try await AO3RequestCoordinator.shared.withSlot { [self] in
                try await performRankTop100Fetch(pageRequest, authenticatedRequest: authenticatedRequest)
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }

    /// UserDefaults key for the process-wide 429 hold on queue-source counts.
    nonisolated static let queueSourceHoldKey = "queueSources.retryAfterUntil"

    /// Queue counts are anonymous: signed-in Find More loads its own page.
    func queueSourcePage(_ url: URL) async throws -> AO3SearchPage {
        try await queueSourceFetch(url).page
    }

    /// Anonymous page-1 fetch for any queue source listing (saved search, author
    /// works, series, or tag works), returning both the parsed page and the raw
    /// HTML so Find More can reuse the fetched page without a second request.
    func queueSourceFetch(_ url: URL) async throws -> QueueSourceFetchedPage {
        try Self.rejectIfUntrusted(url)
        guard QueueSourceChecks.isPageOneListing(url) else {
            throw AO3Error.network("Queue counts may fetch page 1 only.")
        }
        try Self.throwIfQueueSourceHeld()
        do {
            return try await Self.queueSourceCoordinator.withSlot { [self] in
                try await AO3RequestCoordinator.shared.withSlot {
                    try Self.throwIfQueueSourceHeld()
                    try await pace()
                    try await paceQueueSource()
                    try Task.checkCancellation()
                    try Self.throwIfQueueSourceHeld()
                    do {
                        var request = URLRequest(url: url)
                        request.httpShouldHandleCookies = false
                        request.setValue(AO3RequestDefaults.userAgent(feature: .queueSourceCounts),
                                         forHTTPHeaderField: "User-Agent")
                        let (body, response) = try await session.data(for: request)
                        defer { Self.purgeSessionCookie(from: session.configuration.httpCookieStorage, url: url) }
                        try checkStatus(response) { body }
                        let html = Self.htmlString(from: body)
                        let parsed = try Self.parseSearchPage(
                            html,
                            page: 1,
                            requestedURL: url,
                            finalURL: response.url
                        )
                        return QueueSourceFetchedPage(url: url, page: parsed, html: html)
                    } catch AO3Error.rateLimited(let retryAfter) {
                        // Save before releasing the coordinator slot to close the 429 race.
                        let delay = retryAfter.flatMap { $0.isFinite ? max($0, 0) : nil } ?? 6 * 60 * 60
                        let until = Date().addingTimeInterval(delay)
                        let current = UserDefaults.standard.object(forKey: Self.queueSourceHoldKey) as? Date
                            ?? .distantPast
                        UserDefaults.standard.set(max(until, current), forKey: Self.queueSourceHoldKey)
                        throw AO3Error.rateLimited(retryAfter: retryAfter)
                    }
                }
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }

    nonisolated static func throwIfQueueSourceHeld(now: Date = Date()) throws {
        if let until = UserDefaults.standard.object(forKey: queueSourceHoldKey) as? Date, until > now {
            throw AO3Error.rateLimited(retryAfter: until.timeIntervalSinceNow)
        }
    }

    private func performRankTop100Fetch(
        _ pageRequest: RankTop100PageRequest,
        authenticatedRequest: URLRequest?
    ) async throws -> AO3SearchPage {
        var request = authenticatedRequest ?? URLRequest(url: pageRequest.url)
        request.url = pageRequest.url
        request.setValue(
            AO3RequestDefaults.userAgent(feature: .rankTop100),
            forHTTPHeaderField: "User-Agent"
        )
        try await paceRankTop100()
        try await pace()

        let data: Data
        if authenticatedRequest != nil {
            request.httpShouldHandleCookies = false
            let (body, response) = try await session.data(for: request, delegate: redirectCookieRelay)
            defer { evictFromSharedCache(request, responseURL: response.url) }
            try checkStatus(response) { body }
            if Self.isLoginRedirect(path: response.url?.path) {
                throw AO3Error.authenticationRequired
            }
            data = body
        } else {
            let (body, response) = try await session.data(for: request)
            defer {
                Self.purgeSessionCookie(
                    from: session.configuration.httpCookieStorage,
                    url: pageRequest.url
                )
            }
            try checkStatus(response) { body }
            data = body
        }
        return try Self.parseSearchPage(Self.htmlString(from: data), page: pageRequest.page)
    }

    /// One page of a fandom's works, from AO3's own tag listing — Browse's
    /// endpoint. Takes the same filters as `search`; see `fandomWorksURL` for why
    /// Browse asks the tag page rather than `/works/search`. `request` — see
    /// `search`'s own doc comment for why this matters here too.
    func fandomWorksPage(
        fandom: String, filters: AO3SearchFilters, page: Int = 1, request: URLRequest? = nil
    ) async throws -> AO3SearchPage {
        guard let url = Self.fandomWorksURL(fandom: fandom, filters: filters, page: page) else {
            throw AO3Error.network("Bad fandom URL.")
        }
        let result: (html: String, finalURL: URL?)
        if var request {
            request.url = url
            result = try await authenticatedPageHTMLWithURL(for: request)
        } else {
            result = try await fetchHTMLWithURL(from: url)
        }
        return try Self.parseSearchPage(
            result.html,
            page: page,
            requestedURL: url,
            finalURL: result.finalURL,
            hintKind: .fandom
        )
    }

    /// The `/works/search` URL for a filter set. Pure and static so every
    /// `work_search[...]` parameter name, id, and multi-value convention is
    /// unit-testable without a network call — these are load-bearing constants
    /// copied from AO3's own form, and a typo in one would degrade to an empty
    /// result page rather than an error.
    /// Every `work_search[...]` query item for a filter set, plus `page`.
    ///
    /// Shared by both listing endpoints, because they are the same
    /// `WorkSearchForm` server-side: `/works/search` backs the Search tab, and
    /// `/tags/<tag>/works` backs Browse. The tag page's *visible* sidebar offers
    /// fewer fields than this emits, but the endpoint honours all of them —
    /// verified live 2026-08-06 for title, creators, rating_ids, word_count,
    /// single_chapter, revised_at, hits, character_names, sort_column and
    /// excluded_tag_names, each of which measurably changed the result count.
    static func workSearchQueryItems(
        filters: AO3SearchFilters,
        page: Int,
        additionalQueryClause: String? = nil
    ) -> [URLQueryItem] {
        var items: [URLQueryItem] = []

        func add(_ name: String, _ value: String?) {
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            items.append(URLQueryItem(name: name, value: value))
        }

        // AO3's structured search has no multi-rating field, and no exclusion for
        // warnings or categories. `searchQuery` folds those into AO3's documented
        // text-search syntax. Excluded *tags* have their own field, below.
        // The union clause and the filters' own clauses are both AND-ed by AO3's
        // query field, which is what makes "any of these fandoms, rated Teen"
        // expressible at all.
        add("work_search[query]", [additionalQueryClause, filters.searchQuery]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " "))
        add("work_search[excluded_tag_names]", filters.excludedTagNames)

        add("work_search[title]", filters.title)
        add("work_search[creators]", filters.creators)

        add("work_search[fandom_names]", filters.fandom)
        add("work_search[character_names]", filters.characters)
        add("work_search[relationship_names]", filters.relationships)
        add("work_search[freeform_names]", filters.additionalTags)

        add("work_search[rating_ids]", filters.structuredRatingID)
        // Sorted, not just iterated. `Set` iteration order isn't stable across
        // equal sets — two filter sets holding the same warnings emit their query
        // items in different orders depending on how each was built — and both
        // `RequestCoalescer` and the response cache key on the whole URL. AO3
        // doesn't care about the order; those two do, so an unsorted emission
        // silently loses de-duplication and cache hits.
        for warning in filters.warnings.map(\.ao3ID).sorted() {
            items.append(URLQueryItem(name: "work_search[archive_warning_ids][]", value: warning))
        }
        for category in filters.categories.map(\.ao3ID).sorted() {
            items.append(URLQueryItem(name: "work_search[category_ids][]", value: category))
        }
        add("work_search[crossover]", filters.crossover.value)
        add("work_search[complete]", filters.completion.value)
        add("work_search[single_chapter]", filters.chapterCount.value)
        // AO3 parses the same range grammar (">100", "100-200", "<50") for every
        // one of these five numeric fields — see otwarchive's SearchRange.
        add("work_search[word_count]", AO3SearchFilters.rangeExpression(from: filters.wordsFrom, to: filters.wordsTo))
        add("work_search[hits]", AO3SearchFilters.rangeExpression(from: filters.hitsFrom, to: filters.hitsTo))
        add("work_search[kudos_count]", AO3SearchFilters.rangeExpression(from: filters.kudosFrom, to: filters.kudosTo))
        add(
            "work_search[comments_count]",
            AO3SearchFilters.rangeExpression(from: filters.commentsFrom, to: filters.commentsTo)
        )
        add(
            "work_search[bookmarks_count]",
            AO3SearchFilters.rangeExpression(from: filters.bookmarksFrom, to: filters.bookmarksTo)
        )
        add("work_search[revised_at]", filters.updated.value)
        // Absolute bounds on the same `revised_at` axis as the relative window
        // above (otwarchive `date_range_filter`), which AO3 ANDs together.
        add("work_search[date_from]", filters.dateFrom.map(AO3SearchFilters.dateBoundFormatter.string(from:)))
        add("work_search[date_to]", filters.dateTo.map(AO3SearchFilters.dateBoundFormatter.string(from:)))
        add("work_search[language_id]", filters.language.code)
        add("work_search[sort_column]", filters.sort.column)
        // Only sent alongside an explicit column. Not because a direction is
        // meaningless on relevance — AO3 honours it, and applies it to the `id`
        // tiebreaker too (otwarchive `WorkQuery.sort`) — but precisely *because*
        // it works: `sort_direction=asc` with no column reorders the whole result
        // set worst-match-first. Measured, it turns the top hit from work
        // 89979316 into 7499. Nobody who last picked "ascending" on a Title sort
        // means that when they go back to Best Match.
        if filters.sort.column != nil {
            add("work_search[sort_direction]", filters.sortDirection.value)
        }

        // Deliberately *no* `view_adult`. It is a work-page parameter: it clears
        // AO3's adult-content interstitial, and listing pages don't have one —
        // measured, an identical search with and without it returns the same 20
        // works in the same order, Explicit ones included. Sending it is not
        // merely redundant, it is costly: AO3 answers `/works/search` with
        // `Cache-Control: max-age=600, public`, but adding `view_adult=true`
        // flips that to `private, max-age=0, no-store, no-cache, must-revalidate`
        // and the response cache in `makeAnonymousSessionConfiguration` can never
        // fire. (Both measured 2026-08-06 — see docs/reports/ao3-networking-review.md.)
        items.append(URLQueryItem(name: "page", value: String(page)))
        return items
    }

    /// The `/works/search` URL for a filter set — the **Search tab's** endpoint.
    /// Pure and static so every parameter name, id, and multi-value convention is
    /// unit-testable without a network call.
    static func searchURL(
        filters: AO3SearchFilters,
        page: Int,
        additionalQueryClause: String? = nil
    ) -> URL? {
        guard var components = URLComponents(string: "https://archiveofourown.org/works/search") else {
            return nil
        }
        components.queryItems = workSearchQueryItems(
            filters: filters,
            page: page,
            additionalQueryClause: additionalQueryClause
        )
        return components.url
    }

    /// The numeric filter id for a fandom tag, read from its own works page and
    /// cached for the process: AO3 tag ids are stable, so a second family page in
    /// the same browse never re-fetches one it has seen.
    ///
    /// One request per sibling, through the shared coordinator like every other
    /// fan-out here. `nil` when neither the feed nor the named fandom checkbox
    /// supplies an ID; the caller keeps its all-or-nothing union fallback.
    func fandomFilterID(for fandomName: String) async throws -> Int? {
        let key = fandomName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        if let cached = await FandomFilterIDCache.shared.id(for: key) { return cached }
        guard let url = Self.fandomWorksURL(fandom: key, filters: AO3SearchFilters(), page: 1) else {
            return nil
        }
        let html = try await AO3RequestCoordinator.shared.withSlot {
            try await getHTML(url)
        }
        guard let id = AO3FandomUnion.filterID(fromTagWorksPage: html, tagName: key) else { return nil }
        await FandomFilterIDCache.shared.store(id, for: key)
        return id
    }

    /// The `/tags/<fandom>/works` URL for a filter set — **Browse's** endpoint.
    ///
    /// Browse asks AO3 for a tag's own works list rather than a search scoped to
    /// that tag. Same works (142,327 both ways, measured) and the same filters,
    /// but the tag page states its own heading — "1 - 20 of 142,327 Works in
    /// Naruto (Anime & Manga)" — where `/works/search` answers only "142,327
    /// Found". So the subject and range on the results card come from AO3
    /// instead of being derived here.
    ///
    /// The trade-off is deliberate: AO3 serves tag lists `no-cache` where it
    /// serves `/works/search` `max-age=600`, so paging back and forth on Browse
    /// re-fetches instead of replaying a cached page. `pace()` still bounds the
    /// request rate; the cache only ever saved a repeat.
    ///
    /// `filters.fandom` is left in rather than stripped as redundant: the path
    /// already scopes to this tag, so `fandom_names` can only ever re-select the
    /// same works (verified — the count is unchanged with it present), whereas
    /// removing it would *widen* the results if that field ever held more than
    /// the one fandom the screen was opened for.
    static func fandomWorksURL(fandom: String, filters: AO3SearchFilters, page: Int) -> URL? {
        guard let segment = tagPathSegment(fandom),
              var components = URLComponents(string: "https://archiveofourown.org/tags/\(segment)/works")
        else { return nil }
        components.queryItems = workSearchQueryItems(filters: filters, page: page)
        return components.url
    }

    /// AO3's works listing URL for a tag name (`/tags/<segment>/works`).
    static func tagWorksURL(tagName: String) -> URL? {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let segment = tagPathSegment(trimmed),
              let url = URL(string: "https://archiveofourown.org/tags/\(segment)/works")
        else { return nil }
        return url
    }

    /// AO3 writes a handful of characters as `*x*` escapes inside a tag's URL
    /// path rather than percent-encoding them — `&` becomes `*a*`, so
    /// "Naruto (Anime & Manga)" is `/tags/Naruto%20(Anime%20*a*%20Manga)/works`.
    static func tagPathSegment(_ tag: String) -> String? {
        var escaped = tag
        for (from, to) in [("/", "*s*"), ("&", "*a*"), (".", "*d*"), ("?", "*q*"), ("#", "*h*")] {
            escaped = escaped.replacingOccurrences(of: from, with: to)
        }
        return escaped.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
    }

    /// The URL of a user's "Marked for Later" reading list. AO3 renders it at
    /// `/users/<name>/readings?show=to-read`, paginated, using the same work-blurb
    /// markup as search results — so `parseSearchPage` reads it directly.
    static func markedForLaterURL(username: String, page: Int) -> URL? {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var components = URLComponents(string: "https://archiveofourown.org")
        components?.path = "/users/\(name)/readings"
        var items = [URLQueryItem(name: "show", value: "to-read")]
        if page > 1 { items.append(URLQueryItem(name: "page", value: String(page))) }
        components?.queryItems = items
        return components?.url
    }

    /// The URL of a user's AO3 reading history — the readings page with no filter.
    ///
    /// The work blurbs are search-shaped, so `worksPage` / `parseSearchPage`
    /// read them. **But the page is NOT only work blurbs**: otwarchive renders
    /// `readings/_reading_blurb`, which wraps each `works/work_module` in a
    /// `li.reading.work` and adds a `div.user.module` carrying the visit count,
    /// last-visited date, version note and Marked-for-Later / Flagged-to-skip
    /// flags. This comment used to say the markup was simply "the same as
    /// search", and that is why 1t's visit counts were discarded for so long.
    /// `parseReadingEntries` reads the rest; the two are meant to be used
    /// together.
    static func historyURL(username: String, page: Int) -> URL? {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var components = URLComponents(string: "https://archiveofourown.org")
        components?.path = "/users/\(name)/readings"
        if page > 1 { components?.queryItems = [URLQueryItem(name: "page", value: String(page))] }
        return components?.url
    }

    /// The URL of a user's AO3 *work* subscriptions. The subscriptions page is a
    /// `<dl>` of work/series/user subscriptions — not work-blurb markup — so it needs
    /// `parseSubscriptionsPage`, not `parseSearchPage`. `?type=works` narrows it to
    /// work subscriptions server-side (so pagination counts works too).
    static func subscriptionsURL(username: String, page: Int, type: String = "works") -> URL? {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var components = URLComponents(string: "https://archiveofourown.org")
        components?.path = "/users/\(name)/subscriptions"
        var items = [URLQueryItem(name: "type", value: type)]
        if page > 1 { items.append(URLQueryItem(name: "page", value: String(page))) }
        components?.queryItems = items
        return components?.url
    }

    static func subscriptionsURL(
        username: String, page: Int, type: AO3SubscriptionListType
    ) -> URL? {
        subscriptionsURL(username: username, page: page, type: type.rawValue)
    }

    /// The URL of a user's AO3 bookmarks page (their bookmarked works), paginated.
    static func bookmarksURL(username: String, page: Int) -> URL? {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var components = URLComponents(string: "https://archiveofourown.org")
        components?.path = "/users/\(name)/bookmarks"
        if page > 1 { components?.queryItems = [URLQueryItem(name: "page", value: String(page))] }
        return components?.url
    }

    /// The URL of a user's own posted works (`/users/<name>/works`). Standard
    /// `li.work.blurb` markup, so `worksPage` / `parseSearchPage` read it directly.
    static func myWorksURL(username: String, page: Int) -> URL? {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var components = URLComponents(string: "https://archiveofourown.org")
        components?.path = "/users/\(name)/works"
        if page > 1 { components?.queryItems = [URLQueryItem(name: "page", value: String(page))] }
        return components?.url
    }

    /// The URL of a user's collections index (`/users/<name>/collections`).
    static func collectionsURL(username: String, page: Int) -> URL? {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var components = URLComponents(string: "https://archiveofourown.org")
        components?.path = "/users/\(name)/collections"
        if page > 1 { components?.queryItems = [URLQueryItem(name: "page", value: String(page))] }
        return components?.url
    }

    /// The works in a collection (`/collections/<name>/works`). Standard work-blurb
    /// markup, so `worksPage` reads it directly.
    static func collectionWorksURL(name: String, page: Int) -> URL? {
        let slug = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !slug.isEmpty else { return nil }
        var components = URLComponents(string: "https://archiveofourown.org")
        components?.path = "/collections/\(slug)/works"
        if page > 1 { components?.queryItems = [URLQueryItem(name: "page", value: String(page))] }
        return components?.url
    }

    /// An authenticated collections-index page parsed into `AO3Collection`s.
    func collectionsPage(for request: URLRequest) async throws -> [AO3Collection] {
        try await Self.parseCollections(from: authenticatedHTML(for: request))
    }

    /// The same index, with the blurb's counts and flags and AO3's page count.
    /// `parseCollections` keeps the thin name/title/byline read for older callers.
    func collectionsIndex(for request: URLRequest, page: Int) async throws -> AO3CollectionsIndexPage {
        try await Self.parseCollectionsIndex(from: authenticatedHTML(for: request), page: page)
    }

    /// One page of a user's collections index. `currentPage` is the page that
    /// was requested; `totalPages` is the largest number in AO3's pager.
    static func parseCollectionsIndex(from html: String, page: Int) throws -> AO3CollectionsIndexPage {
        let doc = try SwiftSoup.parse(html)
        return AO3CollectionsIndexPage(
            collections: try parseCollectionBlurbs(from: html),
            currentPage: page,
            totalPages: try paginationTotal(in: doc, currentPage: page)
        )
    }

    /// Parses a collections index (`li.collection.blurb`) into name/title/byline.
    static func parseCollections(from html: String) throws -> [AO3Collection] {
        let doc = try SwiftSoup.parse(html)
        var result: [AO3Collection] = []
        for li in try doc.select("li.collection.blurb").array() {
            guard let link = try li.select("h4.heading a[href*=/collections/]").first() else { continue }
            let href = (try? link.attr("href")) ?? ""
            // /collections/<name>[/...] → slug
            guard let range = href.range(of: "/collections/") else { continue }
            let slug = String(href[range.upperBound...]).split(separator: "/").first.map(String.init) ?? ""
            guard !slug.isEmpty else { continue }
            let title = (try? link.text()) ?? slug
            let maintainerLinks = try li.select("h4.heading a[href*='/users/']").array()
            let maintainerNames = try maintainerLinks.map { try $0.text() }
            let maintainerIdentities = try maintainerLinks.compactMap { link in
                try AO3AuthorIdentity(displayName: link.text(), href: link.attr("href"))
            }
            let fallbackByline = (try? li.select(".byline, .heading .byline").first()?.text()) ?? ""
            result.append(AO3Collection(
                name: slug,
                title: title,
                byline: maintainerNames.isEmpty ? fallbackByline : maintainerNames.joined(separator: ", "),
                maintainerNames: maintainerNames,
                maintainerIdentities: maintainerIdentities
            ))
        }
        return result
    }

    /// Fetches an authenticated AO3 page and returns its HTML. The `request` must
    /// already carry the user's session cookies — build it with
    /// `AO3AuthService.authenticatedRequest(for:)`. A bounce to AO3's login page is
    /// surfaced as `AO3Error.authenticationRequired` so the caller can re-auth.
    private func authenticatedHTML(
        for request: URLRequest, retryTransientFailures: Bool = true
    ) async throws -> String {
        try await authenticatedHTMLWithURL(
            for: request, retryTransientFailures: retryTransientFailures
        ).html
    }

    private func authenticatedHTMLWithURL(
        for request: URLRequest, retryTransientFailures: Bool = true
    ) async throws -> (html: String, finalURL: URL?) {
        var request = request
        // The session cookies are attached explicitly by the auth service; don't let
        // URLSession's shared cookie storage add a second, possibly stale, set.
        request.httpShouldHandleCookies = false
        Log.network.debug("GET (auth) \(request.url?.absoluteString ?? "?", privacy: .private)")

        let key = Self.authCoalescingKey(
            url: request.url,
            cookieHeader: request.value(forHTTPHeaderField: "Cookie")
        ) + "|retry=\(retryTransientFailures)"
        // Capture a let so the coalescer closure does not close over the mutable `var request`.
        let fetchRequest = request
        // Same join as `fetchDataWithURL`. The key matches `authCoalescer`, so an
        // anonymous fetch of this URL cannot light a signed-in screen.
        let watch = AO3PacingWaitHub.shared.watch(key, token: AO3PacingWaitScope.tokenID)
        defer { AO3PacingWaitHub.shared.unwatch(watch) }
        let (data, responseURL) = try await authCoalescer.shared(key, onCancelled: {
            AO3PacingWaitHub.shared.unwatch(watch)
        }) { [self] in
            try await AO3PacingFetchKey.$current.withValue(key) {
                try await performAuthenticatedFetch(
                    for: fetchRequest, retryTransientFailures: retryTransientFailures
                )
            }
        }
        if Self.isLoginRedirect(path: responseURL?.path) {
            throw AO3Error.authenticationRequired
        }
        return (Self.htmlString(from: data), responseURL)
    }

    /// Whether AO3 bounced an authenticated request to its login page — the
    /// signal that the session cookies are no longer valid.
    private static func isLoginRedirect(path: String?) -> Bool {
        path?.contains("/users/login") == true
    }

    /// The `authCoalescer` key: URL *and* Cookie header, so a mid-flight account
    /// switch can never share an in-flight result with another account (A5-F1) — two
    /// different sessions requesting the same URL always produce different keys, and
    /// this coalescer is never touched by the anonymous `coalescer` pipeline at all.
    /// Internal + static so the scoping rule is unit-testable without a network call.
    static func authCoalescingKey(url: URL?, cookieHeader: String?) -> String {
        (url?.absoluteString ?? "") + "|" + (cookieHeader ?? "")
    }

    private func performAuthenticatedFetch(
        for request: URLRequest, retryTransientFailures: Bool = true
    ) async throws -> (Data, URL?) {
        try await withRetry(maxRetries: retryTransientFailures ? 2 : 0) {
            try await pace()
            let (data, response) = try await session.data(for: request, delegate: redirectCookieRelay)
            // `defer`, not after `check`: a non-2xx authenticated response still has
            // a body `URLCache` may have stored, so the eviction runs regardless of
            // status — same reasoning as `purgeSessionCookie` on the anonymous path.
            defer { evictFromSharedCache(request, responseURL: response.url) }
            // A followed redirect was one more request to AO3; book it.
            if let requested = request.url, Self.wasRedirected(from: requested, to: response.url) {
                countFollowedRedirect()
            }
            try checkStatus(response) { data }
            return (data, response.url)
        }
    }

    /// Removes an authenticated response from the shared `URLCache`.
    ///
    /// `authenticatedRequest`'s `.reloadIgnoringLocalCacheData` only stops the
    /// *read* — measured, an authenticated-shaped request still stores its response,
    /// where an anonymous request for the same URL can retrieve it. This is the
    /// write half.
    ///
    /// **It evicts rather than prevents, and the difference is a real (if tiny)
    /// window**: the entry exists between the response landing and this running, so
    /// a concurrent anonymous request for the same URL could in principle read it.
    /// Prevention is `willCacheResponse` returning nil, and that is not available
    /// here: measured, it is never delivered under `await session.data(for:delegate:)`
    /// — not to a task delegate, not to a session delegate, in either spelling. It
    /// fires only on the classic `dataTask` + session-delegate path, which would
    /// mean unpicking this whole function from async/await *and* attaching a
    /// session-wide delegate to a session whose anonymous traffic we deliberately
    /// do want cached. Not worth it for a hazard AO3's own
    /// `private, max-age=0` on cookie-bearing responses already covers; this line
    /// exists so the app is not relying on that alone.
    private func evictFromSharedCache(_ request: URLRequest, responseURL: URL?) {
        guard let cache = session.configuration.urlCache else { return }
        cache.removeCachedResponse(for: request)
        // A redirect caches under the *final* URL, which is not `request`'s.
        if let responseURL, responseURL != request.url {
            cache.removeCachedResponse(for: URLRequest(url: responseURL))
        }
    }

    // MARK: - Write actions (authenticated, single-shot POSTs)

    /// HTML of an authenticated page for a write flow that first needs the page's CSRF
    /// token (a polite GET — retried/coalesced like other reads).
    func authenticatedPageHTML(for request: URLRequest) async throws -> String {
        try await authenticatedHTML(for: request)
    }

    /// Authenticated GET returning both the HTML and the final response URL after
    /// any redirects (still paced, coalesced, retried, and login-redirect checked).
    func authenticatedPageHTMLWithURL(
        for request: URLRequest
    ) async throws -> (html: String, finalURL: URL?) {
        try await authenticatedHTMLWithURL(for: request)
    }

    /// Header `writeRequest` uses to remember which auth service and generation
    /// attached the explicit Cookie. Stripped before `URLSession` sees the request.
    static let preparedWriteSessionHeader = "X-Kudos-Prepared-Write-Session"

    static func attachPreparedWriteSession(_ stamp: String, to request: inout URLRequest) {
        request.setValue(stamp, forHTTPHeaderField: preparedWriteSessionHeader)
    }

    /// Reads and removes the preparing session. Absent when a caller built
    /// the request without `writeRequest`.
    static func takePreparedWriteSession(from request: inout URLRequest) -> String? {
        defer { request.setValue(nil, forHTTPHeaderField: preparedWriteSessionHeader) }
        return request.value(forHTTPHeaderField: preparedWriteSessionHeader)
    }

    /// Submits a single authenticated POST and returns its status + body. **Never
    /// retried or coalesced** — replaying a write would double-post (kudos/comments).
    /// 429s are surfaced (not auto-retried) so the UI can ask the user to try later.
    ///
    /// The Cookie header belongs to the auth service and generation that built
    /// the request. `pace()` suspends after claiming its slot, and logout, account
    /// replacement, or an accepted cookie refresh during that wait must not send
    /// the old cookie. A mismatch throws `CancellationError` and does not call
    /// `URLSession`. Explicit-cookie and redirect handling are unchanged.
    func submitWrite(
        _ request: URLRequest,
        isCurrentWriteSession: @escaping @MainActor @Sendable (String) -> Bool
    ) async throws -> (status: Int, body: String) {
        let result = try await submitWriteWithURL(
            request,
            isCurrentWriteSession: isCurrentWriteSession
        )
        return (result.status, result.body)
    }

    /// Single-shot authenticated POST returning the final URL (from the followed
    /// response or an unfollowed 3xx `Location` header) alongside status and body.
    func submitWriteWithURL(
        _ request: URLRequest,
        isCurrentWriteSession: @escaping @MainActor @Sendable (String) -> Bool
    ) async throws -> (status: Int, body: String, finalURL: URL?) {
        var request = request
        request.httpShouldHandleCookies = false
        guard let prepared = Self.takePreparedWriteSession(from: &request) else {
            throw CancellationError()
        }
        try await requireCurrentWriteSession(prepared, using: isCurrentWriteSession)
        try await pace()
        try await requireCurrentWriteSession(prepared, using: isCurrentWriteSession)
        Log.network.debug("POST (auth) \(request.url?.absoluteString ?? "?", privacy: .private)")
        let (data, response) = try await session.data(for: request, delegate: redirectCookieRelay)
        guard let http = response as? HTTPURLResponse else {
            throw AO3Error.network("No response from AO3.")
        }
        let finalURL: URL? = if (300 ... 399).contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location")?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !location.isEmpty,
           let base = http.url ?? request.url,
           let resolved = URL(string: location, relativeTo: base)?.absoluteURL,
           AO3RequestDefaults.isTrustedURL(resolved) {
            resolved
        } else {
            http.url
        }
        if Self.isLoginRedirect(path: finalURL?.path) {
            throw AO3Error.authenticationRequired
        }
        // The maintenance page answers at the edge: the write never reached AO3.
        // Before 429, as in `check`, and with the same hold.
        if Self.isWriteMaintenance(status: http.statusCode, body: data) {
            holdForMaintenance()
            throw AO3Error.maintenance
        }
        if http.statusCode == 429 {
            let retryAfter = Self.retryAfter(from: http)
            holdForRateLimit(retryAfter: retryAfter)
            throw AO3Error.rateLimited(retryAfter: retryAfter)
        }
        // AO3 asked for the write to be sent again elsewhere; the relay did not
        // (T-417). Never a success: the write may or may not have landed.
        if http.statusCode == 307 || http.statusCode == 308 {
            throw AO3WriteError.unconfirmed
        }
        return (http.statusCode, Self.htmlString(from: data), finalURL)
    }

    /// Single-shot `GET /token_dispenser.json` for `AO3HitReporter` (T-663).
    /// Follows `submitWrite`'s dispatch rules — never retried, never coalesced,
    /// paced, maintenance-held, and fenced by session generation before and after
    /// `pace()`. Returns the minted CSRF token plus the explicit `Cookie` header
    /// to carry on the paired `POST /works/<id>/hit_count.json` (merging any
    /// `Set-Cookie: _otwarchive_session` without touching the ambient jar).
    func fetchHitCountToken(
        _ request: URLRequest,
        isCurrentWriteSession: @escaping @MainActor @Sendable (String) -> Bool
    ) async throws -> (token: String, cookieHeader: String?) {
        guard let url = request.url else {
            throw AO3Error.untrustedHost
        }
        try Self.rejectIfUntrusted(url)
        var request = request
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let prepared = Self.takePreparedWriteSession(from: &request) else {
            throw CancellationError()
        }
        try await requireCurrentWriteSession(prepared, using: isCurrentWriteSession)
        try await pace()
        try await requireCurrentWriteSession(prepared, using: isCurrentWriteSession)
        Log.network.debug("GET (hit-token) \(url.absoluteString, privacy: .private)")
        let (data, response) = try await session.data(for: request, delegate: redirectCookieRelay)
        defer {
            evictFromSharedCache(request, responseURL: response.url)
            Self.purgeSessionCookie(from: session.configuration.httpCookieStorage, url: url)
        }
        guard let http = response as? HTTPURLResponse else {
            throw AO3Error.network("No response from AO3.")
        }
        if Self.isLoginRedirect(path: http.url?.path) {
            throw AO3Error.authenticationRequired
        }
        try checkStatus(response) { data }
        guard let token = AO3HitReporter.parseToken(from: data) else {
            throw AO3Error.parse
        }
        let cookieHeader = AO3HitReporter.cookieHeaderWithRefreshedSession(
            currentHeader: request.value(forHTTPHeaderField: "Cookie"),
            responseHeaderFields: http.allHeaderFields,
            url: http.url ?? url
        )
        return (token, cookieHeader)
    }

    /// Drops the POST when the session that built its Cookie is no longer current.
    /// The caller supplies the exact auth service that prepared the request, so
    /// another service with the same integer generation cannot satisfy the fence.
    private func requireCurrentWriteSession(
        _ prepared: String,
        using isCurrentWriteSession: @escaping @MainActor @Sendable (String) -> Bool
    ) async throws {
        guard await isCurrentWriteSession(prepared) else {
            throw CancellationError()
        }
    }

    /// The Rails CSRF authenticity token from a page's `<meta name="csrf-token">`.
    static func parseCSRFToken(from html: String) -> String? {
        guard let doc = try? SwiftSoup.parse(html),
              let token = try? doc.select("meta[name=csrf-token]").first()?.attr("content")
        else { return nil }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The pseud id the fetched form would submit (e.g. `comment[pseud_id]` for
    /// comments, `bookmark[pseud_id]` for bookmarks). Single-pseud accounts get a
    /// **hidden input** (otwarchive `_comment_form.html.erb` renders
    /// `f.hidden_field :pseud_id` unless `current_user.pseuds.count > 1`), whose
    /// value must still be POSTed — the server never defaults a missing pseud, it
    /// applies guest validations and rejects the write. Precedence mirrors
    /// `ao3_api`'s `get_pseud_id`: hidden input first, then the `<select>`
    /// (explicitly-selected option, else the first). nil when the page renders no
    /// pseud control at all — an interstitial/login/formless page, never a
    /// postable form.
    static func parseDefaultPseudID(from html: String, field: String = "comment[pseud_id]") -> String? {
        guard let doc = try? SwiftSoup.parse(html) else { return nil }
        let hidden = try? doc.select("input[name=\"\(field)\"]").first()?.attr("value")
        if let hidden, !hidden.isEmpty { return hidden }
        let select = try? doc.select("select[name=\"\(field)\"]").first()
        let selected = try? select?.select("option[selected]").first()?.attr("value")
        if let selected, !selected.isEmpty { return selected }
        let first = try? select?.select("option").first()?.attr("value")
        return (first?.isEmpty == false) ? first : nil
    }

    /// Every pseud AO3 rendered as an authorized choice in a form's pseud
    /// `<select>`. The default flag: the explicitly-selected option, else the
    /// first. Empty when the form has no pseud select — single-pseud accounts get
    /// a hidden input instead, which `parseDefaultPseudID` reads (its value must
    /// still be POSTed; the server rejects a pseud-less signed-in comment rather
    /// than defaulting it — otwarchive `comment.rb` guest validations).
    static func parsePostingPseudOptions(
        from html: String,
        field: String = "comment[pseud_id]"
    ) -> [AO3PostingPseudOption] {
        guard let doc = try? SwiftSoup.parse(html),
              let select = try? doc.select("select[name=\"\(field)\"]").first(),
              let options = try? select.select("option").array()
        else { return [] }
        var results: [AO3PostingPseudOption] = []
        var sawSelected = false
        for option in options {
            let id = (try? option.attr("value")) ?? ""
            let name = ((try? option.text()) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !name.isEmpty else { continue }
            let isSelected = option.hasAttr("selected")
            results.append(AO3PostingPseudOption(id: id, name: name, isDefault: isSelected))
            if isSelected { sawSelected = true }
        }
        if !sawSelected, let first = results.first {
            results[0] = AO3PostingPseudOption(id: first.id, name: first.name, isDefault: true)
        }
        return results
    }

    /// A recognised Subscribe form: a `/subscriptions` create form (not delete or `/subscriptions/<id>`).
    static func hasSubscribeForm(in html: String) -> Bool {
        guard let doc = try? SwiftSoup.parse(html),
              let form = try? doc.select("form[action*=/subscriptions]").first() else { return false }
        let method = (try? form.select("input[name=_method]").first()?.attr("value"))?.lowercased() ?? ""
        guard method != "delete",
              let rawAction = try? form.attr("action")
        else { return false }
        let trimmed = rawAction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let path = URLComponents(string: trimmed)?.path else { return false }
        return path.hasSuffix("/subscriptions")
    }

    /// Whether the user is currently subscribed to the work, read from the work page's
    /// subscribe/unsubscribe form. When subscribed, AO3 renders a delete form whose
    /// action is the unsubscribe path (`/users/X/subscriptions/<id>`); that path is
    /// returned so the caller can unsubscribe.
    static func parseSubscription(from html: String) -> (isSubscribed: Bool, unsubscribePath: String?) {
        guard let doc = try? SwiftSoup.parse(html),
              let form = try? doc.select("form[action*=/subscriptions]").first()
        else { return (false, nil) }
        let action = (try? form.attr("action")) ?? ""
        let method = (try? form.select("input[name=_method]").first()?.attr("value"))?
            .lowercased() ?? ""
        if method == "delete" {
            return (true, action.isEmpty ? nil : action)
        }
        return (false, nil)
    }

    /// A recognised work-page Create Bookmark form: a POST form to `/works/<id>/bookmarks`
    /// with no `_method` override (`otwcode/otwarchive@452391b6`
    /// `app/views/bookmarks/_bookmark_form.html.erb`, `app/helpers/bookmarks_helper.rb`,
    /// `app/views/comments/_commentable.html.erb`).
    static func hasCreateBookmarkForm(in html: String, workID: Int) -> Bool {
        guard let doc = try? SwiftSoup.parse(html),
              let forms = try? doc.select("form[action*=/bookmarks]").array() else { return false }
        return forms.contains { form in
            let formMethod = ((try? form.attr("method")) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard formMethod.lowercased() == "post" else { return false }
            let methodOverride = ((try? form.select("input[name=_method]").first()?.attr("value")) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard methodOverride.isEmpty else { return false }
            guard let rawAction = try? form.attr("action") else { return false }
            let trimmed = rawAction.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let path = URLComponents(string: trimmed)?.percentEncodedPath else { return false }
            return path == "/works/\(workID)/bookmarks"
        }
    }

    /// The signed-in user's existing bookmark of this work, read from the work
    /// page's embedded bookmark form. When already bookmarked, AO3 renders that
    /// form as an *edit*: `action="/bookmarks/<id>"` carrying `_method=put`,
    /// prefilled with the bookmark's current values (verified live 2026-07-16).
    /// A not-yet-bookmarked work renders a create form
    /// (`action="/works/<id>/bookmarks"`, no method override) → nil.
    static func parseExistingBookmark(from html: String) -> AO3ExistingBookmark? {
        guard let doc = try? SwiftSoup.parse(html),
              let form = try? doc.select("form[action*=/bookmarks]").first(),
              let action = try? form.attr("action"),
              action.contains("/bookmarks/"),
              let method = try? form.select("input[name=_method]").first()?.attr("value"),
              method.lowercased() == "put"
        else { return nil }

        var input = AO3AuthService.BookmarkInput()
        if let notes = try? form.select("textarea[name='bookmark[bookmarker_notes]']").first()?.text() {
            input.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        input.tags = (try? form.select("input[name='bookmark[tag_string]']").first()?
            .attr("value")) ?? ""
        input.isPrivate = (try? form.select("input[type=checkbox][name='bookmark[private]']").first()?
            .hasAttr("checked")) ?? false
        input.isRec = (try? form.select("input[type=checkbox][name='bookmark[rec]']").first()?
            .hasAttr("checked")) ?? false
        let collections = (try? form.select("input[name='bookmark[collection_names]']").first()?
            .attr("value")) ?? ""
        return AO3ExistingBookmark(editPath: action, collectionNames: collections, input: input)
    }

    /// The first error AO3 renders after a rejected write (so the UI can show the
    /// real reason), or nil when the page carries no recognized error. Covers the
    /// validation error list plus every flash class otwarchive uses for failed
    /// writes: `flash[:error]` (`.flash.error`), `flash[:comment_error]`
    /// (`.flash.comment_error` — blocked comments and failed deletes;
    /// `comments_controller.rb`), and `flash[:caution]` (`.flash.caution` — the
    /// Inbox mass-edit failure branch, `inbox_controller.rb`). The CSS classes
    /// don't overlap (`flash_div` emits `class="flash <key>"`), so `.flash.error`
    /// alone never matched the latter two. `#error li` is the validation list
    /// itself: `error_messages_for` renders `<div id="error" class="error">`
    /// holding an `h4` and a `ul`, which none of the others match, so a form
    /// AO3 re-rendered with its reasons read as "no error" (audit A4-3).
    static func writeErrorMessage(in html: String) -> String? {
        guard let doc = try? SwiftSoup.parse(html) else { return nil }
        let text = try? doc.select(
            "#error li, .errorlist li, .error p, .flash.error, .flash.comment_error, .flash.caution"
        ).first()?.text()
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    /// The success flash otwarchive renders after a completed comment or Inbox
    /// write: `flash[:comment_notice]` on comment create/update and most deletes,
    /// `flash[:notice]` on the unreviewed-delete branch and Inbox mass-edits.
    /// Rendered by the comment region (`_commentable.html.erb`,
    /// `comments/show.html.erb`) and the application layout respectively — this is
    /// the positive evidence a final-200 write actually landed. Deliberately
    /// requires both classes (`div.flash.notice`): the moderated-work note inside
    /// the comment form is a bare `p.notice` and must not read as success.
    static func writeSuccessMessage(in html: String) -> String? {
        guard let doc = try? SwiftSoup.parse(html) else { return nil }
        let text = try? doc.select(".flash.comment_notice, .flash.notice").first()?.text()
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    /// Honest reading of a comment/Inbox write response (CAA-2). A final 2xx/3xx
    /// page is only `success` with positive evidence (`writeSuccessMessage`);
    /// a recognized error flash/list is `rejected` (with AO3's own reason when one
    /// parsed); anything else that returned 2xx/3xx — maintenance pages, blank
    /// bodies, interstitials that render neither flash — is `unconfirmed`: the
    /// write may or may not have been recorded, so callers must treat it as
    /// ambiguous (verification for posts/replies, a visible "couldn't confirm"
    /// for edit/delete/Inbox), never as success. Pure and static so the
    /// classification is unit-testable without a network call.
    enum CommentWriteVerdict: Equatable {
        case success
        /// AO3's parsed reason, or nil when only the status code condemned it
        /// (callers supply their own action-specific fallback message).
        case rejected(String?)
        case unconfirmed
    }

    static func commentWriteVerdict(status: Int, body: String) -> CommentWriteVerdict {
        if let message = writeErrorMessage(in: body) { return .rejected(message) }
        guard (200 ... 399).contains(status) else { return .rejected(nil) }
        if writeSuccessMessage(in: body) != nil { return .success }
        return .unconfirmed
    }

    /// An authenticated reading-list / search-style page (work blurbs + pagination),
    /// e.g. the Marked-for-Later list.
    func worksPage(for request: URLRequest, page: Int) async throws -> AO3SearchPage {
        let result = try await authenticatedHTMLWithURL(for: request)
        return try Self.parseSearchPage(
            result.html,
            page: page,
            requestedURL: request.url,
            finalURL: result.finalURL
        )
    }

    /// `/users/:id/readings`, in both its forms — History and, with
    /// `?show=to-read`, Marked for Later.
    ///
    /// The blurbs are search-shaped, so the work parse is unchanged; this fetches
    /// the page ONCE and runs the reading parse over the same HTML rather than
    /// asking AO3 for it twice. A failure to read the extra block leaves the
    /// works intact — the list is worth more than the annotations on it.
    func readingsPage(for request: URLRequest, page: Int) async throws -> AO3SearchPage {
        let html = try await authenticatedHTML(for: request)
        var parsed = try Self.parseSearchPage(html, page: page)
        parsed.readingEntries = (try? Self.parseReadingEntries(from: html)) ?? []
        return parsed
    }

    /// Loads an arbitrary AO3 works listing URL (e.g. a tag's `/tags/<name>/works`
    /// page, tapped in a work's preface) and parses its work blurbs. Adds the page
    /// number, and keeps `view_adult=true` because the caller may hand us any AO3
    /// listing URL, including ones this app can't vouch for.
    ///
    /// `search()` deliberately does *not* send it (see `searchURL`), because on
    /// `/works/search` it costs the response cache. **That does not generalize,
    /// and it was measured here rather than assumed:** `/users/<n>/works` answered
    /// `max-age=600, public` with *or* without `view_adult`, and `/tags/<t>/works`
    /// answered `no-cache, public` either way. So the interaction is specific to
    /// `/works/search`; keeping `view_adult` on this path is free.
    ///
    /// **These are samples, not contracts.** Re-measured on 2026-08-06, AO3 varies
    /// `Cache-Control` by which of its caching backends serves the request
    /// (`x-ao3-caching-backend` is present on some responses and absent on others):
    /// `/tags/<t>/works` returned `no-cache, public` twice and
    /// `private, max-age=0, no-store` once in three consecutive requests, and
    /// `/works/<id>` — recorded elsewhere in this range as `max-age=600, public` —
    /// answered `no-cache, public` on all three. `/works/search` was the one value
    /// stable across every run, which is fortunate, because it is the one every
    /// caching decision in this file rests on. Treat any single reading here as
    /// evidence, and re-measure before building something new on it.
    func worksPage(at url: URL, page: Int) async throws -> AO3SearchPage {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var items = (components?.queryItems ?? []).filter { $0.name != "page" && $0.name != "view_adult" }
        items.append(URLQueryItem(name: "view_adult", value: "true"))
        if page > 1 { items.append(URLQueryItem(name: "page", value: String(page))) }
        components?.queryItems = items
        let resolved = components?.url ?? url
        let result = try await fetchHTMLWithURL(from: resolved)
        return try Self.parseSearchPage(
            result.html,
            page: page,
            requestedURL: resolved,
            finalURL: result.finalURL
        )
    }

    /// The same arbitrary listing URL, but asking AO3 to apply the filter panel's
    /// settings rather than filtering what comes back.
    ///
    /// `/tags/<t>/works` honours every `work_search[...]` parameter `/works/search`
    /// does — all 23 measured live and identical on both, see
    /// `docs/reports/filter-parity-2026-08-07.md` — so a tag listing can be a real
    /// search rather than a page to sift through by hand.
    /// `request` — see `search`'s own doc comment for why this matters: AO3
    /// excludes restricted works from anonymous listing results, tag pages
    /// included, so this is the path `TagWorksView` (Browse's tag search) needs
    /// authenticated too.
    func worksPage(
        at url: URL, filters: AO3SearchFilters, page: Int, request: URLRequest? = nil
    ) async throws -> AO3SearchPage {
        let resolved = Self.filteredWorksURL(url, filters: filters, page: page)
        let result: (html: String, finalURL: URL?)
        if var request {
            request.url = resolved
            result = try await authenticatedPageHTMLWithURL(for: request)
        } else {
            result = try await fetchHTMLWithURL(from: resolved)
        }
        return try Self.parseSearchPage(
            result.html,
            page: page,
            requestedURL: resolved,
            finalURL: result.finalURL
        )
    }

    /// The URL for the call above, split out so the merge is testable without a
    /// network round trip.
    ///
    /// The incoming URL is whatever was tapped, and may already carry query items.
    /// Its own `work_search[...]`, `page` and `view_adult` are dropped in favour of
    /// the panel's, so applying a filter twice can't accumulate two conflicting
    /// values for the same parameter; anything else it carries is preserved.
    static func filteredWorksURL(_ url: URL, filters: AO3SearchFilters, page: Int) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (components.queryItems ?? []).filter {
            !$0.name.hasPrefix("work_search[") && $0.name != "page" && $0.name != "view_adult"
        }
        // Kept for the same reason the unfiltered path keeps it: the caller may
        // hand us any AO3 listing URL, and on `/tags/<t>/works` it is free
        // (`no-cache, public` with or without it — measured).
        items.append(URLQueryItem(name: "view_adult", value: "true"))
        items.append(contentsOf: workSearchQueryItems(filters: filters, page: page))
        components.queryItems = items
        return components.url ?? url
    }

    /// An authenticated AO3 bookmarks page (the user's bookmarked works).
    func bookmarksPage(for request: URLRequest, page: Int) async throws -> AO3SearchPage {
        try await Self.parseBookmarksPage(authenticatedHTML(for: request), page: page)
    }

    /// The same authenticated GET as `bookmarksPage`, parsed as bookmark rows.
    ///
    /// `bookmarksPage` keeps only the work blurb. The note, tags, privacy flag,
    /// and date are already read by `parseAuthorBookmarksPage` for an author's
    /// Bookmarks tab; the Account hub's own list needs those fields too. This
    /// does not post.
    func accountBookmarksPage(for request: URLRequest, page: Int) async throws -> AO3AuthorBookmarksPage {
        let html = try await authenticatedHTML(for: request)
        return try Self.accountBookmarksPage(from: html, page: page)
    }

    /// The account list's reading of one bookmarks page.
    ///
    /// `parseAuthorBookmarksPage` throws when blurbs are present and none of
    /// them parse. A page of only series, external, and deleted bookmarks is
    /// that case, and the author profile keeps the throw. The account list
    /// used to show the page empty. It does again, and only for that page: a
    /// heading that links `/works/<id>` is a work bookmark the parser missed,
    /// and the throw stands. No rows at all is a different failure (the page
    /// was not a bookmarks index) and still throws.
    static func accountBookmarksPage(from html: String, page: Int) throws -> AO3AuthorBookmarksPage {
        do {
            return try parseAuthorBookmarksPage(html, page: page)
        } catch {
            guard (try? bookmarkBlurbsLackWorkHeading(html)) == true else { throw error }
            return AO3AuthorBookmarksPage(
                bookmarks: [],
                currentPage: page,
                totalPages: accountBookmarksTotalPages(in: html, page: page)
            )
        }
    }

    /// True when every `li.bookmark.blurb` lacks a `/works/<id>` heading link.
    /// Zero blurbs is not this case.
    private static func bookmarkBlurbsLackWorkHeading(_ html: String) throws -> Bool {
        let doc = try SwiftSoup.parse(html)
        let blurbs = try doc.select("li.bookmark.blurb").array()
        guard !blurbs.isEmpty else { return false }
        for element in blurbs {
            guard let href = try element.select("h4.heading a[href*=/works/]").first()?.attr("href"),
                  workID(fromPath: href) != nil else { continue }
            return false
        }
        return true
    }

    /// The page's own pagination, or 1 when the markup has none we recognize.
    private static func accountBookmarksTotalPages(in html: String, page: Int) -> Int {
        guard let doc = try? SwiftSoup.parse(html) else { return 1 }
        let selector = "ol.pagination li, nav.pagination a, .pagination li"
        guard (try? doc.select(selector).first()) != nil else { return 1 }
        return (try? paginationTotal(in: doc, currentPage: page)) ?? 1
    }

    /// An authenticated AO3 subscriptions page (the user's *work* subscriptions).
    func subscriptionsPage(
        for request: URLRequest, page: Int, retryTransientFailures: Bool = true
    ) async throws -> AO3SearchPage {
        let html = try await authenticatedHTML(
            for: request, retryTransientFailures: retryTransientFailures
        )
        return try Self.parseSubscriptionsIndex(html, page: page).page
    }

    /// The same GET as `subscriptionsPage`, keeping each row's unsubscribe form.
    ///
    /// The action is already in that HTML. This does not post. Series and user
    /// subscriptions are `namedSubscriptions`: those are not work rows.
    func subscriptionsIndex(
        for request: URLRequest, page: Int
    ) async throws -> AO3SubscriptionsIndex {
        let html = try await authenticatedHTML(for: request)
        return try Self.parseSubscriptionsIndex(html, page: page)
    }

    /// The same authenticated GET for 1p.4's Series and Authors scopes.
    func namedSubscriptions(
        for request: URLRequest, scope: AO3SubscriptionsScope, page: Int
    ) async throws -> AO3NamedSubscriptionsPage {
        let html = try await authenticatedHTML(for: request)
        return try Self.parseNamedSubscriptions(html, scope: scope, page: page)
    }

    func subscriptionIndex(
        for request: URLRequest, page: Int, type: AO3SubscriptionListType
    ) async throws -> AO3SubscriptionIndexPage {
        let html = try await authenticatedHTML(for: request)
        return try Self.parseSubscriptionIndex(html, page: page, type: type)
    }

    /// Downloads a work's EPUB to a temp file. AO3 accepts any filename slug, so
    /// we don't need to scrape the exact link — the work id is enough.
    /// A series page URL with the given page number. Strips any existing `page`
    /// query item and adds it back only for pages past the first.
    static func seriesPageURL(_ seriesURL: URL, page: Int) -> URL? {
        guard var components = URLComponents(url: seriesURL, resolvingAgainstBaseURL: false) else { return nil }
        var items = (components.queryItems ?? []).filter { $0.name != "page" }
        if page > 1 { items.append(URLQueryItem(name: "page", value: String(page))) }
        components.queryItems = items.isEmpty ? nil : items
        return components.url
    }

    /// Every work in a series, across all of the series page's pages. The series
    /// page lists works with the same `li.work.blurb` markup as search, so it reuses
    /// `parseSearchPage`. Used by the download queue to fetch a whole series.
    func seriesWorks(seriesURL: URL) async throws -> [AO3WorkSummary] {
        var all: [AO3WorkSummary] = []
        var page = 1
        while let pageURL = Self.seriesPageURL(seriesURL, page: page) {
            let result = try await Self.parseSearchPage(getHTML(pageURL), page: page)
            all.append(contentsOf: result.works)
            if result.works.isEmpty || page >= result.totalPages { break }
            page += 1
        }
        return all
    }

    /// The first page of a series, including AO3's parsed total page count. This is
    /// intentionally bounded to one request so callers can decide whether an
    /// automatic small-series action is safe before crawling every page.
    func seriesPreview(seriesURL: URL) async throws -> AO3SeriesPreview {
        guard let pageURL = Self.seriesPageURL(seriesURL, page: 1) else {
            throw AO3Error.network("Bad series URL.")
        }
        let result = try await Self.parseSearchPage(getHTML(pageURL), page: 1)
        return AO3SeriesPreview(
            works: result.works,
            currentPage: result.currentPage,
            totalPages: result.totalPages
        )
    }

    /// `onProgress` gets 0…1 as the file arrives, when AO3 sends its size.
    func downloadEPUB(workID: Int, onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        Log.network.info("Downloading EPUB for work \(workID, privacy: .private(mask: .hash))")
        guard let url = URL(string: "\(base)/downloads/\(workID)/work.epub") else {
            throw AO3Error.network("Bad download URL.")
        }
        let tempURL = try await withRetry { () -> URL in
            try await pace()
            let (tempURL, response) = try await session.download(
                from: url, delegate: onProgress.map(DownloadProgressDelegate.init)
            )
            defer { Self.purgeSessionCookie(from: session.configuration.httpCookieStorage, url: url) }
            // While AO3 has EPUB downloads off this redirects to /404: a second request.
            if Self.wasRedirected(from: url, to: response.url) { countFollowedRedirect() }
            do {
                // A restricted work sends an anonymous request to the sign-in page,
                // which answers 200; it must never be taken for the EPUB.
                if Self.isLoginRedirect(path: response.url?.path) { throw AO3Error.authenticationRequired }
                try checkStatus(response) { try? Data(contentsOf: tempURL) }
            } catch {
                // An error page (e.g. the /404 while EPUB is off) isn't kept.
                try? FileManager.default.removeItem(at: tempURL)
                throw error
            }
            return tempURL
        }
        let destination = Storage.tempDownloadURL(suggestedName: "\(workID).epub")
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)
        return destination
    }

    /// T-674 (phone test build). One paced GET of a work page (or one of its chapter
    /// pages) for its download menu. `AO3DownloadPlan` builds the URL: `view_adult=true`
    /// and never `view_full_work` (DESIGN.md). A chaptered work redirects to its first
    /// chapter and the menu is read there. `request` carries the signed-in session (a
    /// restricted work); nil is the anonymous client.
    func workPageForDownload(
        url: URL, request: URLRequest? = nil
    ) async throws -> (html: String, finalURL: URL?) {
        try Self.rejectIfUntrusted(url)
        let page: (html: String, finalURL: URL?)
        if var request {
            request.url = url
            page = try await authenticatedHTMLWithURL(for: request)
        } else {
            page = try await fetchHTMLWithURL(from: url)
        }
        // A chaptered work answers with a redirect to chapter 1, followed in the
        // same paced GET; the fetch itself books that hop.
        return page
    }

    /// T-674 (phone test build). One paced, retried GET of an HTML download link,
    /// judged by `AO3DownloadGuard` here, where the response is still in hand. The link
    /// must be an AO3 address (M6). `request` carries the signed-in session; nil
    /// downloads anonymously. A login page is `authenticationRequired`.
    func downloadHTML(
        from url: URL, workID: Int, request: URLRequest? = nil
    ) async throws -> (data: Data, assessment: AO3DownloadGuard.Assessment) {
        try Self.rejectIfUntrusted(url)
        let archiveHost = URL(string: base)?.host ?? "archiveofourown.org"
        Log.network.info("Downloading HTML for work \(workID, privacy: .private(mask: .hash))")
        return try await withRetry {
            try await pace()
            let data: Data
            let response: URLResponse
            if var authenticated = request {
                authenticated.url = url
                authenticated.httpShouldHandleCookies = false
                // Each hop counted, capped and kept on https AO3, as signed out; the
                // relay keeps the cookie current on AO3 only.
                let hops = AO3SignedInDownloadHopGuard(relay: redirectCookieRelay)
                defer { for _ in 0..<hops.hops { countFollowedRedirect() } }
                (data, response) = try await session.data(for: authenticated, delegate: hops)
                evictFromSharedCache(authenticated, responseURL: response.url)
            } else {
                // Counts each hop as a request start, also when the GET then fails,
                // and refuses any hop off https AO3 or past three hops.
                let hops = AO3DownloadHopGuard()
                defer { for _ in 0..<hops.hops { countFollowedRedirect() } }
                (data, response) = try await session.data(for: URLRequest(url: url), delegate: hops)
                Self.purgeSessionCookie(from: session.configuration.httpCookieStorage, url: url)
            }
            try checkStatus(response) { data }
            guard let http = response as? HTTPURLResponse else {
                throw AO3Error.network("No HTTP response.")
            }
            if Self.isLoginRedirect(path: http.url?.path) {
                throw AO3Error.authenticationRequired
            }
            let assessment = AO3DownloadGuard.assess(
                body: data, response: http, format: .html, workID: workID, archiveHost: archiveHost
            )
            return (data, assessment)
        }
    }

    /// Fetches a work's canonical tags from its AO3 page (fandoms, relationships,
    /// characters, freeform, warnings, categories — the rating is stored separately).
    /// `view_adult=true` clears the adult interstitial; works locked to registered
    /// users return no tags, which the caller treats as "leave the EPUB tags".
    func workTags(workID: Int, feature: AO3AutomatedFeature? = nil) async throws -> AO3WorkTagGroups {
        guard let url = URL(string: "\(base)/works/\(workID)?view_adult=true") else {
            throw AO3Error.network("Bad work URL.")
        }
        let html = try await getHTML(url, feature: feature)
        return try Self.parseWorkTags(from: html)
    }

    /// Fetches a work's refreshable metadata from its AO3 page. Callers must treat
    /// any thrown error as a non-destructive refresh failure; only this successful,
    /// fully parsed value should be merged into local `SavedWork` records.
    func workMetadata(
        workID: Int,
        request: URLRequest? = nil,
        currentUsername: String? = nil,
        retryTransientFailures: Bool = true
    ) async throws -> AO3WorkMetadata {
        guard let url = URL(string: "\(base)/works/\(workID)?view_adult=true") else {
            throw AO3Error.network("Bad work URL.")
        }
        let html: String
        if var request {
            request.url = url
            html = try await authenticatedHTML(
                for: request, retryTransientFailures: retryTransientFailures
            )
        } else {
            html = try await getHTML(url)
        }
        do {
            return try Self.parseWorkMetadata(from: html, workID: workID, currentUsername: currentUsername)
        } catch AO3Error.parse where request == nil && Self.isSignInPage(html) {
            // A work for registered users: AO3 answered, and its page didn't change.
            throw AO3Error.authenticationRequired
        }
    }

    /// AO3's sign-in page, where a work for registered users sends an anonymous visitor (the
    /// anonymous GET drops the final URL). The page's own form, not the small one in the
    /// header of every signed-out page.
    static func isSignInPage(_ html: String) -> Bool {
        guard let form = try? SwiftSoup.parse(html).select("#main form#new_user").first() else { return false }
        return (try? form.select("#user_login, input[name='user[login]']").first()) != nil
    }

    /// Parses a work page's canonical tag groups + stats from its HTML. Split out
    /// from `workTags(workID:)` so it can be unit-tested against fixture HTML
    /// without a network round-trip.
    static func parseWorkTags(from html: String) throws -> AO3WorkTagGroups {
        try parseWorkMetadata(from: html).tagGroups
    }

    // Lint: parser stays cohesive to avoid changing scraping behavior.
    /// Parses a work page's refreshable metadata from its HTML. This intentionally
    /// returns a value type, leaving merge/safety decisions to the refresh service.
    static func parseWorkMetadata( // swiftlint:disable:this function_body_length
        from html: String,
        workID: Int = 0,
        // Only ever used to check for a positive match (see
        // AO3WorkMetadata.kudosGivenByCurrentUser's own doc comment for why absence
        // isn't reliable) — nil for every caller that isn't opting into that check.
        currentUsername: String? = nil
    ) throws -> AO3WorkMetadata {
        let doc = try SwiftSoup.parse(html)

        func clean(_ text: String?) -> String {
            (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func firstText(_ selectors: [String]) -> String {
            for selector in selectors {
                let value = clean(try? doc.select(selector).first()?.text())
                if !value.isEmpty { return value }
            }
            return ""
        }

        func unique(_ values: [String]) -> [String] {
            var seen = Set<String>()
            var result: [String] = []
            for raw in values {
                let value = clean(raw)
                guard !value.isEmpty, seen.insert(value.lowercased()).inserted else { continue }
                result.append(value)
            }
            return result
        }

        func tags(_ kind: String) throws -> [String] {
            var seen = Set<String>()
            var result: [String] = []
            for element in try doc.select("dd.\(kind).tags a.tag").array() {
                let tag = try clean(element.text())
                if !tag.isEmpty, seen.insert(tag.lowercased()).inserted { result.append(tag) }
            }
            return result
        }

        func stat(_ cls: String) -> String {
            firstText(["dl.stats dd.\(cls)", "dd.\(cls)"])
        }

        func statInt(_ cls: String) -> Int? {
            Int(stat(cls).filter(\.isNumber))
        }

        func authorByline() throws -> (names: [String], identities: [AO3AuthorIdentity]) {
            let selectors = [
                "h3.byline.heading a[rel=author]",
                "h3.byline a[rel=author]",
                "h3.byline.heading a",
                "h3.byline a"
            ]
            for selector in selectors {
                let links = try doc.select(selector).array()
                let names = try unique(links.map { try $0.text() })
                if !names.isEmpty {
                    let identities = try links.compactMap { link -> AO3AuthorIdentity? in
                        try AO3AuthorIdentity(
                            displayName: clean(link.text()),
                            href: link.attr("href")
                        )
                    }
                    return (names, identities)
                }
            }
            let anonymousName = firstText(["h3.byline.heading", "h3.byline"])
            if !anonymousName.isEmpty {
                return ([], [.nonNavigable(anonymousName, kind: .anonymous)])
            }
            return ([], [])
        }

        func absoluteAO3URL(_ href: String) -> String? {
            let trimmed = clean(href)
            guard !trimmed.isEmpty else { return nil }
            return trimmed.hasPrefix("http") ? trimmed : "https://archiveofourown.org\(trimmed)"
        }

        func firstNumber(in text: String) -> Int? {
            let parts = text.components(separatedBy: CharacterSet.decimalDigits.inverted)
            return parts.lazy.compactMap { Int($0) }.first
        }

        func completionStatus(chapters: String, statusLabel: String) -> Bool? {
            let label = statusLabel.lowercased()
            if label.contains("completed") { return true }
            if label.contains("updated") { return false }
            let parts = chapters.split(separator: "/")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count == 2 else { return nil }
            if let posted = Int(parts[0]), let total = Int(parts[1]), total > 0 {
                return posted >= total
            }
            if parts[1] == "?" { return false }
            return nil
        }

        /// AO3 doesn't class the "Completed:"/"Updated:" <dt> label itself — only its
        /// sibling <dd class="status"> carries a class. Read the label from that dt's
        /// text instead of a (nonexistent) `dt.status` selector.
        func statusDTLabel() -> String {
            guard let statusDD = try? doc.select("dd.status").first() else { return "" }
            return clean(try? statusDD.previousElementSibling()?.text())
        }

        let title = firstText(["h2.title.heading", "h2.title"])
        let byline = try authorByline()
        let authors = byline.names
        let fandoms = try tags("fandom")
        let relationships = try tags("relationship")
        let characters = try tags("character")
        let freeforms = try tags("freeform")
        let warnings = try tags("warning")
        let categories = try tags("category")
        let rating = try tags("rating").first ?? firstText(["dd.rating.tags"])
        let language = firstText(["dd.language"])
        let chapters = stat("chapters")
        let seriesLink = try doc.select("dd.series a[href*=\"/series/\"]").first()
        let seriesTitle = try clean(seriesLink?.text())
        let rawSeriesURL = try seriesLink?.attr("href")
        let seriesPositionText = firstText(["dd.series span.position", "dd.series"])

        let metadata = AO3WorkMetadata(
            id: workID,
            title: title,
            authors: authors,
            authorIdentities: byline.identities,
            summary: firstText(["div.summary blockquote.userstuff", "blockquote.userstuff.summary"]),
            rating: rating,
            fandoms: fandoms,
            relationships: relationships,
            characters: characters,
            freeforms: freeforms,
            warnings: warnings,
            categories: categories,
            language: language,
            words: statInt("words"),
            chapters: chapters,
            kudos: statInt("kudos"),
            comments: statInt("comments"),
            bookmarks: statInt("bookmarks"),
            hits: statInt("hits"),
            datePublished: firstText(["dd.published"]),
            dateUpdated: firstText(["dd.status", "dd.updated"]),
            isComplete: completionStatus(chapters: chapters, statusLabel: statusDTLabel()),
            seriesTitle: seriesTitle.isEmpty ? nil : seriesTitle,
            seriesURL: rawSeriesURL.flatMap(absoluteAO3URL),
            seriesPosition: firstNumber(in: seriesPositionText),
            kudosGivenByCurrentUser: currentUsername.map { username in
                // Exact href match, not a text/name search — a username can legally be
                // a substring of another (or of unrelated page text), while the href
                // path is an unambiguous, exact identifier AO3 itself uses as the link.
                (try? doc.select("#kudos a[href=\"/users/\(username)\"]").first()) != nil
            } ?? false,
            isRestricted: Self.hasRestrictedIcon(in: doc, selector: "h2.title img")
        )

        guard !metadata.title.isEmpty
            || !metadata.tagGroups.isEmpty
            || metadata.words != nil
            || !metadata.chapters.isEmpty
        else { throw AO3Error.parse }
        return metadata
    }

    /// Live tag search via AO3's autocomplete endpoints (returns canonical tag
    /// names for the given kind). Used by the filter tag pickers.
    ///
    /// When `fandoms` is non-empty and `kind` is `.character` or `.relationship`,
    /// queries AO3's fandom-scoped endpoints (`character_in_fandom` /
    /// `relationship_in_fandom`, otwcode/otwarchive@212662125ae5d7e67b2c3e32f8c592848b54c740
    /// `config/routes.rb`, `app/controllers/autocomplete_controller.rb`,
    /// `app/models/tag.rb` `Tag.autocomplete_fandom_lookup`), falling back to the
    /// unscoped `/autocomplete/<kind>` endpoint when no fandom is chosen or for
    /// kinds without a fandom-scoped route. Both shapes return the same
    /// `[{"id": name, "name": name}]` JSON and run through `fetchData(from:)`
    /// (allow-listed, coalesced, and paced).
    ///
    /// This is what keeps tag *case* correct, and the case matters more than it
    /// looks: otwarchive resolves a tag name in the DB case-insensitively but
    /// computes its "missing" set with a case-*sensitive* array difference, so a
    /// wrongly-cased name is treated as both found and missing and gets two
    /// filters instead of one (see `AO3SearchFilters.excludedTagNames`). Because
    /// every tag in the filter panel arrives from here — `TagSelectField` offers
    /// no free-text entry — the app never sends a name AO3 did not spell itself.
    func autocompleteTags(
        kind: AO3TagKind,
        term: String,
        fandoms: [String] = []
    ) async throws -> [String] {
        guard let url = Self.autocompleteURL(kind: kind, term: term, fandoms: fandoms) else { return [] }
        return try Self.parseAutocomplete(try await fetchData(from: url))
    }

    /// Pure (unit-tested): AO3's autocomplete URL for a tag kind, optionally scoped
    /// to chosen fandoms for characters and relationships.
    ///
    /// Ground truth (otwcode/otwarchive@212662125ae5d7e67b2c3e32f8c592848b54c740):
    /// - `config/routes.rb` exposes `/autocomplete/character_in_fandom` and
    ///   `/autocomplete/relationship_in_fandom` alongside the unscoped routes
    ///   (`/autocomplete/tag` also accepts `?type=<kind>`, aliased by the
    ///   per-kind routes).
    /// - `app/models/tag.rb` (`Tag.autocomplete_fandom_lookup`) and
    ///   `lib/autocomplete_source.rb` (`Tag.get_search_terms`) accept `fandom` as a
    ///   comma-separated string (or array), splitting on `,` and trimming/downcasing
    ///   each name (commas are disallowed in AO3 tag names by `Tag` validation).
    ///
    /// The path segments are load-bearing constants — a wrong one 404s into an empty
    /// suggestion list, which reads as "AO3 has no such tag" rather than as an
    /// error. nil for a blank term, so no request is made.
    static func autocompleteURL(
        kind: AO3TagKind,
        term: String,
        fandoms: [String] = []
    ) -> URL? {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let scopedFandoms = Self.normalizedAutocompleteFandoms(fandoms)
        let scopedPath: String? = if !scopedFandoms.isEmpty {
            switch kind {
            case .character: "character_in_fandom"
            case .relationship: "relationship_in_fandom"
            case .fandom, .freeform, .tag: nil
            }
        } else {
            nil
        }

        // Host spelled out, like `searchURL` and `commentsPageURL` — the instance
        // `base` isn't reachable from a static, and these builders are static so
        // they stay testable without a client.
        let path = scopedPath ?? kind.rawValue
        var components = URLComponents(string: "https://archiveofourown.org/autocomplete/\(path)")
        var items = [URLQueryItem(name: "term", value: trimmed)]
        if scopedPath != nil {
            items.append(URLQueryItem(name: "fandom", value: scopedFandoms.joined(separator: ",")))
        }
        components?.queryItems = items
        // URLComponents leaves `+` unencoded in query values, but Rack/Rails decodes
        // `+` as space under x-www-form-urlencoded. Percent-encoding it preserves
        // literal `+` in fandom or tag names.
        if let encoded = components?.percentEncodedQuery {
            components?.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        return components?.url
    }

    private static func normalizedAutocompleteFandoms(_ fandoms: [String]) -> [String] {
        var seen = Set<String>()
        var normalized: [String] = []
        for raw in fandoms {
            for part in raw.split(separator: ",") {
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if seen.insert(trimmed.lowercased()).inserted {
                    normalized.append(trimmed)
                }
            }
        }
        return normalized
    }

    /// Pure (unit-tested): AO3 answers with `[{"id": …, "name": …}]` where both
    /// fields carry the same canonical tag name. `name` is the one taken — `id`
    /// happens to match today, but it is the identifier, not the label.
    static func parseAutocomplete(_ data: Data) throws -> [String] {
        try JSONDecoder().decode([AutocompleteItem].self, from: data).map(\.name)
    }

    private struct AutocompleteItem: Decodable { let id: String; let name: String }

    /// The most-used tags of a kind for a fandom, read from that fandom's works-page
    /// filter sidebar (AO3 lists the top ~10 with work counts). Used to seed the tag
    /// pickers with fandom-relevant suggestions before the user searches. Returns an
    /// empty list (rather than throwing) when the fandom page can't be loaded.
    func popularTags(forFandom fandom: String, kind: AO3TagKind) async throws -> [String] {
        let field: String
        switch kind {
        case .character: field = "character_ids"
        case .relationship: field = "relationship_ids"
        case .freeform, .tag: field = "freeform_ids"
        case .fandom: return [] // no parent-fandom context for the fandom field
        }
        guard let url = fandomWorksURL(fandom) else { return [] }
        let html = try await getHTML(url)
        let doc = try SwiftSoup.parse(html)

        let target = "include_work_search[\(field)][]"
        var seen = Set<String>()
        var result: [String] = []
        for input in try doc.select("input[type=checkbox]").array() {
            guard (try? input.attr("name")) == target, let label = input.parent() else { continue }
            // The label reads "Tag Name (12345)" — strip only a trailing numeric count
            // (tag names can themselves contain parentheses, e.g. "Naruto (Anime...)").
            let name = try Self.strippingTrailingCount(label.text().trimmingCharacters(in: .whitespacesAndNewlines))
            if !name.isEmpty, seen.insert(name).inserted { result.append(name) }
        }
        return result
    }

    /// Builds a fandom's `/tags/<escaped>/works` URL, applying AO3's tag escaping
    /// (`&`→`*a*`, `/`→`*s*`, `.`→`*d*`, `?`→`*q*`, `#`→`*h*`) before percent-encoding.
    private func fandomWorksURL(_ fandom: String) -> URL? {
        guard let encoded = Self.tagPathSegment(fandom) else { return nil }
        return URL(string: "\(base)/tags/\(encoded)/works")
    }

    private static func strippingTrailingCount(_ text: String) -> String {
        guard let range = text.range(of: #"\s*\(\d[\d,]*\)\s*$"#, options: .regularExpression) else { return text }
        return String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Fetches AO3's `/media` page: each media category with its featured fandoms.
    /// The fandom link text is the canonical tag name, ready for a fandom search.
    func mediaCategories() async throws -> [AO3MediaCategory] {
        guard let url = URL(string: "\(base)/media") else {
            throw AO3Error.network("Bad media URL.")
        }
        let html = try await getHTML(url)
        let doc = try SwiftSoup.parse(html)
        var categories: [AO3MediaCategory] = []
        for li in try doc.select("ul.media.fandom.index.group li.medium.listbox.group").array() {
            let heading = try li.select("h3.heading a").first()
            let name = try heading?.text().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // The heading link points at the category's full fandom index page.
            let fandomsURL = try (heading?.attr("href")) ?? ""
            // The category-name link in the heading isn't an `a.tag`, so this picks
            // up only the featured fandom links.
            let fandoms = try li.select("a.tag").array().compactMap { element -> AO3Fandom? in
                let fandom = try element.text().trimmingCharacters(in: .whitespacesAndNewlines)
                return fandom.isEmpty ? nil : AO3Fandom(name: fandom)
            }
            if !name.isEmpty, !fandoms.isEmpty {
                categories.append(AO3MediaCategory(name: name, fandoms: fandoms, fandomsURL: fandomsURL))
            }
        }
        guard !categories.isEmpty else { throw AO3Error.parse }
        return categories
    }

    /// Fetches the full fandom index for a media category (every fandom plus its
    /// work count), from the category's `/media/<name>/fandoms` page. `path` is the
    /// relative href captured in `mediaCategories()`.
    func fandoms(atPath path: String) async throws -> [AO3Fandom] {
        let absolute = path.hasPrefix("http") ? path : base + path
        guard let url = URL(string: absolute) else { throw AO3Error.network("Bad fandoms URL.") }
        let html = try await getHTML(url)
        let result = Self.parseFandomIndex(html)
        guard !result.isEmpty else { throw AO3Error.parse }
        return result
    }

    /// Extracts every fandom (+work count) from a `/media/<name>/fandoms` index page
    /// with a single linear string scan — deliberately **not** SwiftSoup.
    ///
    /// These pages are enormous (the big categories list 10k+ fandoms; multiple MB of
    /// HTML). Building a full DOM for them, then running a `select` per `<li>`, cost
    /// seconds of pegged CPU and a transient memory balloon well past 1GB (SwiftSoup's
    /// per-select query-index rebuilds over a several-hundred-thousand-node tree) —
    /// enough for iOS to jetsam the app on device the moment Browse opened (BUG-5's
    /// second, deeper root cause; the first was the per-render stats storm).
    ///
    /// The page's relevant markup is flat and regular — one `<ol class="fandom index
    /// group">` per letter, each `<li>` holding `<a class="tag" href="…">Name</a>
    /// (1,234)` — so a cursor scan is exact, order-of-attributes tolerant, and runs in
    /// O(page) time with O(result) memory. Static + internal for fixture tests,
    /// matching `parseSearchPage`'s convention.
    static func parseFandomIndex(_ html: String) -> [AO3Fandom] {
        var result: [AO3Fandom] = []
        var seen = Set<String>()
        var cursor = html.startIndex

        // Each letter section is its own <ol class="fandom index group">.
        while let olOpen = html.range(of: "<ol", range: cursor..<html.endIndex) {
            guard let olTagEnd = html.range(of: ">", range: olOpen.upperBound..<html.endIndex) else { break }
            cursor = olTagEnd.upperBound
            let olClasses = Self.classList(in: html[olOpen.upperBound..<olTagEnd.lowerBound])
            guard olClasses.contains("fandom"), olClasses.contains("index") else { continue }
            let blockEnd = html.range(of: "</ol>", range: cursor..<html.endIndex)?.lowerBound ?? html.endIndex

            // Every fandom link inside the block: <a … class="tag" …>Name</a> (count)
            var linkCursor = cursor
            while let aOpen = html.range(of: "<a ", range: linkCursor..<blockEnd) {
                guard let aTagEnd = html.range(of: ">", range: aOpen.upperBound..<blockEnd) else { break }
                linkCursor = aTagEnd.upperBound
                let aAttrs = html[aOpen.upperBound..<aTagEnd.lowerBound]
                guard Self.classList(in: aAttrs).contains("tag") else { continue }
                guard let aClose = html.range(of: "</a>", range: aTagEnd.upperBound..<blockEnd) else { break }

                let rawName = String(html[aTagEnd.upperBound..<aClose.lowerBound])
                let name = rawName.decodingHTMLEntities()
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                // The text between </a> and the next tag is the work count, e.g.
                // " (1,234)" (same digits-only read the old DOM parse used).
                let tailEnd = html.range(of: "<", range: aClose.upperBound..<blockEnd)?.lowerBound ?? blockEnd
                let digits = html[aClose.upperBound..<tailEnd].filter(\.isNumber)
                let count = Int(digits)

                if !name.isEmpty, seen.insert(name).inserted {
                    result.append(AO3Fandom(name: name, workCount: count))
                }
                linkCursor = aClose.upperBound
            }
            cursor = blockEnd
        }
        return result
    }

    /// The space-separated class names from a tag's attribute text — so matching
    /// `class="tag"` keeps CSS `a.tag` semantics (word membership, any order,
    /// tolerant of extra classes), not an exact-string comparison.
    private static func classList(in attributes: Substring) -> [Substring] {
        guard let attrStart = attributes.range(of: "class=\"") else { return [] }
        let valueStart = attrStart.upperBound
        guard let valueEnd = attributes[valueStart...].firstIndex(of: "\"") else { return [] }
        return attributes[valueStart..<valueEnd].split(separator: " ")
    }

    // MARK: Parsing (ported selectors)

    /// Parses a works-search results page (works list + pagination). `static` and
    /// internal so it can be unit-tested against fixture HTML without a network call.
    static func parseSearchPage(
        _ html: String,
        page: Int,
        requestedURL: URL? = nil,
        finalURL: URL? = nil,
        hintKind: TagAliasKind? = nil
    ) throws -> AO3SearchPage {
        try parseWorksList(
            html,
            page: page,
            blurbSelector: "li.work.blurb",
            requestedURL: requestedURL,
            finalURL: finalURL,
            hintKind: hintKind
        )
    }

    /// Parses a `/works/search` results page for batched update checks. Rejects
    /// `.flash.error` (e.g. otwarchive `Query#search` Elasticsearch syntax errors,
    /// returned as HTTP 200) and unrecognized empty pages lacking `search_results.html.erb`
    /// landmarks so callers fall back to per-work fetches instead of stamping
    /// works unchanged on a broken response (otwarchive `212662125a`).
    static func parseUpdateSearchPage(_ html: String, page: Int = 1) throws -> AO3SearchPage {
        let doc = try SwiftSoup.parse(html)
        if try doc.select(".flash.error").first() != nil {
            throw AO3Error.parse
        }
        let parsed = try parseSearchPage(html, page: page)
        if parsed.works.isEmpty {
            let hasSearchHeading = (try? doc.select("h2.heading").array().contains {
                (try? $0.text())?.localizedCaseInsensitiveContains("search results") == true
            }) ?? false
            let hasNoResults = (try? doc.select("p").array().contains {
                (try? $0.text())?.localizedCaseInsensitiveContains("no results found") == true
            }) ?? false
            guard hasSearchHeading || hasNoResults else {
                throw AO3Error.parse
            }
        }
        return parsed
    }

    /// Parses a user's AO3 bookmarks page. Bookmark blurbs are `li.bookmark.blurb`
    /// (id `bookmark_<n>`, not the work id), so `parseBlurb` reads the work id from
    /// the `/works/<id>` title link. Series and external-work bookmarks have no such
    /// link and are skipped — only bookmarked works are surfaced.
    static func parseBookmarksPage(_ html: String, page: Int) throws -> AO3SearchPage {
        // `requireParseableBlurbs: false` — see `parseWorksList`. A bookmarks page
        // holding only series/external/deleted bookmarks parses zero works and is
        // still a perfectly ordinary page, so the parser-health check that search
        // gets cannot be applied here.
        try parseWorksList(html, page: page, blurbSelector: "li.bookmark.blurb", requireParseableBlurbs: false)
    }

    /// Parses a user's AO3 subscriptions page. Unlike search/readings, it's a
    /// `<dl class="subscription index group">` of `<dt>` items mixing work, series, and
    /// user subscriptions — not `li.work.blurb` markup. Each `<dt>` holds a link to the
    /// subscribed item plus a byline; we keep the ones linking to `/works/<id>` and
    /// build a sparse summary (title + author only — the page carries no stats).
    static func parseSubscriptionsPage(_ html: String, page: Int) throws -> AO3SearchPage {
        try parseSubscriptionsIndex(html, page: page).page
    }

    /// The work rows plus each row's unsubscribe action.
    ///
    /// The action is the next sibling `<dd>`'s `<form action>`. A work `<dt>`
    /// with no such sibling keeps the work and omits the path, so the row
    /// stays and the swipe has nothing to post. A series or user `<dt>` is
    /// skipped before its form is read: those links are not `/works/<id>`,
    /// and this screen does not scope the index to series or authors.
    static func parseSubscriptionsIndex(_ html: String, page: Int) throws -> AO3SubscriptionsIndex {
        let doc = try SwiftSoup.parse(html)
        // otwarchive 452391b6 `app/views/subscriptions/index.html.erb` always renders
        // this list, including when `@subscriptions` is empty. Without it, a 200
        // whose markup drifted would look like "you follow no works".
        guard try doc.select("dl.subscription.index.group").first() != nil else {
            throw AO3Error.parse
        }
        var works: [AO3WorkSummary] = []
        var paths: [Int: String] = [:]
        for dt in try doc.select("dl.subscription dt").array() {
            // The work link points at /works/<id>; series/user subscriptions have no
            // such link and are skipped.
            guard let workLink = try dt.select("a[href*=\"/works/\"]").first(),
                  let id = try Self.workID(fromPath: workLink.attr("href")) else { continue }
            let title = try workLink.text()
            // The remaining links are the byline pseuds (/users/...) — the author(s).
            let authorLinks = try dt.select("a[href*=\"/users/\"]").array()
            let authors = try authorLinks.map { try $0.text() }
            let identities = try authorLinks.compactMap { link in
                try AO3AuthorIdentity(displayName: link.text(), href: link.attr("href"))
            }
            works.append(.subscription(
                id: id,
                title: title,
                authors: authors,
                authorIdentities: identities
            ))
            if paths[id] == nil, let action = try unsubscribeAction(after: dt) {
                paths[id] = action
            }
        }
        let totalPages = try Self.paginationTotal(in: doc, currentPage: page)
        return AO3SubscriptionsIndex(
            page: AO3SearchPage(works: works, currentPage: page, totalPages: totalPages),
            unsubscribePaths: paths
        )
    }

    /// The unsubscribe form AO3 puts in the `<dd>` after a subscription `<dt>`.
    /// Nil when that sibling is missing, is not a `<dd>`, or has no action.
    static func unsubscribeAction(after heading: Element) throws -> String? {
        guard let details = try heading.nextElementSibling(), details.tagName() == "dd",
              let form = try details.select("form").first()
        else { return nil }
        let action = try form.attr("action").trimmingCharacters(in: .whitespacesAndNewlines)
        return action.isEmpty ? nil : action
    }

    /// `requireParseableBlurbs` is the caller's assertion that every blurb its
    /// selector matches *is* a work. True for `li.work.blurb`, where AO3 always
    /// emits `id="work_<n>"`. **False for `li.bookmark.blurb`**: otwarchive's
    /// `bookmarks/_bookmark_item_module` branches four ways, so the same selector
    /// also matches bookmarks of series, external works and deleted items, none
    /// of which name a work. A user whose bookmarks page happens to hold only
    /// those parses zero works and is not broken — checked against live AO3,
    /// which will happily serve 20 such blurbs on one page.
    private static func parseWorksList(
        _ html: String,
        page: Int,
        blurbSelector: String,
        requireParseableBlurbs: Bool = true,
        requestedURL: URL? = nil,
        finalURL: URL? = nil,
        hintKind: TagAliasKind? = nil
    ) throws -> AO3SearchPage {
        let doc = try SwiftSoup.parse(html)
        let blurbs = try doc.select(blurbSelector).array()
        // Skip any single malformed / non-work blurb rather than failing the page.
        let works = blurbs.compactMap { try? Self.parseBlurb($0) }
        // Blurb elements present but not one parsed is unambiguously a broken
        // parser, never a legitimately empty page — an empty page has no blurb
        // elements at all. Surfacing it stops an AO3 markup change from
        // degrading into a silent "no results" the user can't act on.
        if requireParseableBlurbs, !blurbs.isEmpty, works.isEmpty {
            Log.network.error(
                "Parsed 0 of \(blurbs.count, privacy: .public) '\(blurbSelector, privacy: .public)' blurbs — markup changed?"
            )
            throw AO3Error.parse
        }
        let totalPages = try Self.paginationTotal(in: doc, currentPage: page)
        let facets = Self.parseFacets(in: doc)
        let learnedAlias: LearnedTagAlias? = if let requestedURL, let finalURL {
            Self.learnedTagAlias(
                requestedURL: requestedURL,
                finalURL: finalURL,
                in: doc,
                facets: facets,
                works: works,
                hintKind: hintKind
            )
        } else {
            nil
        }
        return AO3SearchPage(
            works: works,
            currentPage: page,
            totalPages: totalPages,
            summary: try? Self.resultSummary(in: doc),
            facets: facets,
            feedTagID: AO3FandomUnion.feedTagID(in: doc),
            finalURL: finalURL,
            learnedTagAlias: learnedAlias
        )
    }

    /// AO3's result-count heading. `/works/search` puts it in an `h3.heading`
    /// ("92,495 Found"); tag and user works lists use an `h2.heading`
    /// ("1 - 20 of 142,322 Works in <tag>"). Both live under `#main`, so this takes
    /// the first heading there that parses rather than guessing per endpoint.
    ///
    /// nil is a normal outcome, not a failure: a search with no matches omits the
    /// heading entirely (measured — a zero-result `/works/search` renders only
    /// "Search Results"), and the count is decoration, so it must never fail a page
    /// that parsed its works fine.
    private static func resultSummary(in doc: Document) throws -> AO3ResultSummary? {
        for heading in try doc.select("#main h2.heading, #main h3.heading").array() {
            if let summary = Self.parseResultSummary(try heading.text()) { return summary }
        }
        return nil
    }

    /// Pure (unit-tested): AO3's heading text → total + scope.
    ///
    /// Handles the three live shapes with one pass, because they differ only in
    /// which noun follows the number and whether a "1 - 20 of" range precedes it:
    ///   - `92,495 Found`
    ///   - `1 - 20 of 142,322 Works in Naruto (Anime & Manga)`
    ///   - `1 - 20 of 535 Works by astolat`
    /// The number taken is always the one immediately before `Works`/`Found`, so a
    /// leading range can never be mistaken for the total — that is the whole reason
    /// this is anchored on the noun rather than on "the first number".
    static func parseResultSummary(_ text: String) -> AO3ResultSummary? {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let nounRange = collapsed.range(
            of: #"([\d,]+)\s+(Works|Work|Found)\b"#, options: .regularExpression
        ) else { return nil }

        let matched = collapsed[nounRange]
        let digits = matched.prefix { $0.isNumber || $0 == "," }.filter(\.isNumber)
        guard let total = Int(digits) else { return nil }

        // "1 - 20 of " immediately before the total — which works this page shows.
        // Anchored to the end of the prefix (`$`) so it can only be the range that
        // belongs to this count, never a stray pair of numbers from elsewhere in
        // the heading. Absent on `/works/search`, which states no range.
        let prefix = collapsed[collapsed.startIndex ..< nounRange.lowerBound]
        var range: ClosedRange<Int>?
        if let rangeMatch = prefix.range(
            of: #"([\d,]+)\s*-\s*([\d,]+)\s+of\s+$"#, options: .regularExpression
        ) {
            let bounds = prefix[rangeMatch]
                .split(whereSeparator: { !$0.isNumber && $0 != "," })
                .compactMap { Int($0.filter(\.isNumber)) }
            if bounds.count == 2, bounds[0] <= bounds[1] { range = bounds[0] ... bounds[1] }
        }

        // What follows the noun is AO3's qualifier, kept verbatim (preposition
        // included) so the UI reads the way the site does instead of re-phrasing it.
        // It is always "in <tag>" or "by <user>", and requiring that is not
        // pedantry: `/works/search` appends a help link inside the same heading, so
        // the heading's *text* is "92,495 Found  ?" and a naive "everything after
        // the noun" would make the scope "?".
        var rest = collapsed[nounRange.upperBound...].trimmingCharacters(in: .whitespaces)
        // A tag list says "N Works in <tag>" — but the moment a `work_search[query]`
        // is active it says "N Works **found** in <tag>" instead. Browse sends a
        // query for excluded warnings and categories, so this is the common case
        // there, not an oddity. Measured live.
        if rest.hasPrefix("found ") { rest = String(rest.dropFirst("found ".count)) }
        let scope = ["in ", "by "].contains(where: rest.hasPrefix) ? rest : nil
        return AO3ResultSummary(total: total, scope: scope, range: range)
    }

    /// Extracts the numeric work id from a `/works/<id>[/...]` path.
    private static func workID(fromPath path: String) -> Int? {
        guard let range = path.range(of: "/works/") else { return nil }
        return Int(path[range.upperBound...].prefix { $0.isNumber })
    }

    /// Splits one `ul.required-tags` icon label into its values.
    ///
    /// That row is a *summary*: AO3 draws one symbol per facet and puts every
    /// value in its single label, comma-joined — `"F/F, M/M"`,
    /// `"Graphic Depictions Of Violence, Rape/Non-Con, Underage Sex"`. Verified
    /// against live `/tags/<t>/works` markup.
    static func splitRequiredTag(_ label: String?) -> [String] {
        guard let label, !label.isEmpty else { return [] }
        return label
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func parseBlurb(_ el: Element) throws -> AO3WorkSummary {
        // Search/readings blurbs are `li id="work_<id>"`; bookmark blurbs are
        // `li id="bookmark_<id>"`, so fall back to the work's `/works/<id>` link.
        let id: Int
        if let workID = Int(el.id().replacingOccurrences(of: "work_", with: "")) {
            id = workID
        } else if let href = try el.select("h4.heading a[href^=\"/works/\"]").first()?.attr("href"),
                  let workID = Self.workID(fromPath: href) {
            id = workID
        } else {
            throw AO3Error.parse
        }

        let title = try el.select("h4.heading a").first()?.text() ?? "Untitled"
        let authorLinks = try el.select("h4.heading a[rel=author]").array()
        let authors = try authorLinks.map { try $0.text() }
        var authorIdentities = try authorLinks.compactMap { link in
            try AO3AuthorIdentity(displayName: link.text(), href: link.attr("href"))
        }
        if authorLinks.isEmpty, try isAnonymousBlurb(el) {
            authorIdentities = [.nonNavigable("Anonymous", kind: .anonymous)]
        }
        let fandoms = try el.select("h5.fandoms a.tag").array().map { try $0.text() }

        let rating = try el.select("ul.required-tags .rating .text").first()?.text() ?? ""
        // `.category` is a *summary icon*, not a list: one `<span class="text">`
        // holding every value comma-joined ("F/F, M/M"). Read literally it is one
        // unrecognized category, which is why a multi-category work showed "N/A".
        let categories = Self.splitRequiredTag(try el.select("ul.required-tags .category .text").first()?.text())
        let wipText = try el.select("ul.required-tags .iswip .text").first()?.text() ?? ""
        let isComplete: Bool? = wipText.isEmpty ? nil : wipText.lowercased().contains("complete")

        let date = try el.select("p.datetime").first()?.text() ?? ""
        // The blurb groups tags by class inside `ul.tags`. Pull out relationships and
        // characters; "Additional Tags" is the catch-all — every remaining tag in the
        // list (freeforms, plus anything that doesn't fit a category) so none drop out.
        let allTagTexts = try el.select("ul.tags li a.tag").array().map { try $0.text() }
        let relationships = try el.select("ul.tags li.relationships a.tag").array().map { try $0.text() }
        let characters = try el.select("ul.tags li.characters a.tag").array().map { try $0.text() }
        let warningTags = try el.select("ul.tags li.warnings a.tag").array().map { try $0.text() }
        let categorized = Set(relationships + characters + warningTags)
        let freeforms = allTagTexts.filter { !categorized.contains($0) }

        // Warnings come from `ul.tags`, where AO3 repeats them one `<li>` each —
        // the same icon-summary problem as categories, and here it undercounted:
        // a work warned for three things reported "1 Warning Applies". The icon
        // text is the fallback for markup that omits the repeat, split the same
        // way. Both AO3 vocabularies are closed sets with no comma in any member,
        // so splitting on ", " cannot cut a name in half.
        let warnings = warningTags.isEmpty
            ? Self.splitRequiredTag(try el.select("ul.required-tags .warnings .text").first()?.text())
            : warningTags
        let summary = try el.select("blockquote.userstuff.summary").first()?.text() ?? ""

        func stat(_ cls: String) -> String {
            (try? el.select("dl.stats dd.\(cls)").first()?.text() ?? "") ?? ""
        }
        func statInt(_ cls: String) -> Int? {
            Self.statInt(cls, in: el)
        }

        // Series block: "Part <strong>N</strong> of <a href="/series/ID">Title</a>".
        let seriesLink = try el.select("ul.series li a").first()
        let seriesTitle = try seriesLink?.text()
        let seriesURL = try AO3URLResolver.resolve(seriesLink?.attr("href"))?.absoluteString
        let seriesPosition = Int((try? el.select("ul.series li strong").first()?.text() ?? "") ?? "")

        return AO3WorkSummary(
            id: id,
            title: title,
            authors: authors,
            authorIdentities: authorIdentities,
            fandoms: fandoms,
            rating: rating,
            warnings: warnings,
            categories: categories,
            relationships: relationships,
            characters: characters,
            isComplete: isComplete,
            dateUpdated: date,
            tags: freeforms,
            summary: summary,
            language: stat("language"),
            words: statInt("words"),
            chapters: stat("chapters"),
            comments: statInt("comments"),
            kudos: statInt("kudos"),
            bookmarks: statInt("bookmarks"),
            hits: statInt("hits"),
            seriesTitle: seriesTitle?.isEmpty == false ? seriesTitle : nil,
            seriesURL: seriesURL,
            seriesPosition: seriesPosition,
            // Q7: `_work_module` prints "for" and the recipients after the
            // byline; a real pseud links to /users/<login>/gifts, a free-text
            // recipient to /gifts?recipient=<name>.
            giftRecipients: try el.select("h4.heading a[href*=/gifts]").array().map { try $0.text() },
            isRestricted: Self.hasRestrictedIcon(in: el, selector: "h4.heading img")
        )
    }

    /// Blue restricted-work lock on a blurb (`_work_module.html.erb`) or work
    /// preface (`_preface.html.erb`, otwarchive `212662125a`). Scoped to the
    /// heading image so summary text mentioning "restricted" never triggers it.
    static func hasRestrictedIcon(in element: Element, selector: String) -> Bool {
        let images = (try? element.select(selector).array()) ?? []
        for image in images {
            let src = (try? image.attr("src"))?.lowercased() ?? ""
            let title = (try? image.attr("title")) ?? ""
            let alt = (try? image.attr("alt")) ?? ""
            if src.contains("lockblue") { return true }
            if title.localizedCaseInsensitiveCompare("Restricted") == .orderedSame { return true }
            if alt.localizedCaseInsensitiveContains("restricted") { return true }
        }
        return false
    }

    /// AO3 marks a blurb as anonymous two ways depending on listing type: a class
    /// on the blurb `<li>` itself, or on its inner `div.header.module`. Shared by
    /// every blurb-shaped parser (works, series, bookmarks) so the detection can't
    /// drift between them.
    static func isAnonymousBlurb(_ element: Element) throws -> Bool {
        if element.hasClass("anonymous") { return true }
        return try element.select("div.header.module.anonymous").first() != nil
    }
}

/// Forwards a download task's `Progress` to a closure — the async
/// `download(from:delegate:)` hands over the task in `didCreateTask`.
private final class DownloadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(_ onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [onProgress] progress, _ in
            onProgress(progress.fractionCompleted)
        }
    }
}
