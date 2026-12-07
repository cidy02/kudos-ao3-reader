import Foundation

/// Bumped by every subscribe or unsubscribe write (whether or not it succeeded), so a
/// screen holding AO3's subscription lists knows to load them again (T-597).
@MainActor
enum AO3SubscriptionWrites {
    private(set) static var revision = 0
    static func note() { revision += 1 }
}

/// Native AO3 *write* actions (kudos, comments). Each fetches the work page once for
/// its Rails CSRF `authenticity_token`, then submits a **single** authenticated POST
/// (never retried — a replayed write would double-post). Failures are surfaced
/// honestly; nothing is ever faked as success.
///
/// Endpoints/params mirror AO3's own forms. They can only be confirmed against a live
/// signed-in session, so they're kept as named constants here for easy adjustment.
extension AO3AuthService {
    /// Binds the client-side dispatch fence to the same auth service that built
    /// the explicit Cookie and generation stamp.
    func submitWrite(
        _ request: URLRequest, using client: AO3Client = .shared
    ) async throws -> (status: Int, body: String) {
        try await client.submitWrite(
            request,
            isCurrentWriteSession: { [weak self] prepared in
                self?.writeSessionStamp == prepared
            }
        )
    }

    /// Leaves kudos on a work. Returns a short user-facing message on success (incl.
    /// the benign "already left kudos" case); throws `AO3WriteError`/`AO3Error` on
    /// failure (rate-limited, signed-out, rejected, …).
    func giveKudos(workID: Int, using client: AO3Client = .shared) async throws -> String {
        guard let account = username else { throw AO3WriteError.notSignedIn }
        let expectedGeneration = sessionGeneration
        let workURL = Self.workURL(workID)
        let (_, token) = try await fetchCSRFPage(at: workURL, using: client)
        try requireSessionGeneration(expectedGeneration)

        let body = Self.formEncoded([
            ("authenticity_token", token),
            ("kudo[commentable_id]", String(workID)),
            ("kudo[commentable_type]", "Work")
        ])
        let request = try writeRequest(
            to: Self.kudosEndpoint, body: body, csrf: token, referer: workURL, ajax: true
        )
        let (status, responseBody) = try await submitWrite(request, using: client)
        switch status {
        case 200 ... 299:
            recordInsightsAction(.kudos, workID: workID, account: account)
            return "Kudos left."
        case 422 where responseBody.localizedCaseInsensitiveContains("already left kudos"):
            recordInsightsAction(.kudos, workID: workID, account: account)
            return "You've already left kudos here."
        default:
            throw AO3WriteError.rejected(
                AO3Client.writeErrorMessage(in: responseBody) ?? "AO3 didn't accept the kudos."
            )
        }
    }

    /// Posts a comment on a work under the resolved posting pseud. The caller must
    /// have confirmed the user's intent. Returns a success message; throws on failure.
    func postComment(
        workID: Int,
        content: String,
        expectedGeneration: Int,
        using client: AO3Client = .shared,
        onFormPrepared: (Bool) -> Void = { _ in }
    ) async throws -> String {
        try requireSessionGeneration(expectedGeneration)
        guard let account = username else { throw AO3WriteError.notSignedIn }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AO3WriteError.emptyComment }

        // One GET serves the CSRF token and the pseud control. `view_adult=true`
        // because the adult interstitial page still carries the CSRF meta but not
        // the comment form — without it, an adult work's top-level comment would
        // POST pseud-less and be rejected (CAA-1).
        let formURL = Self.commentFormURL(workID: workID)
        let (html, token) = try await fetchCSRFPage(at: formURL, using: client)
        try requireSessionGeneration(expectedGeneration)

        let pseud = try requiredCommentPseudID(from: html)
        // Preserve this exact form-page evidence if the POST outcome becomes
        // ambiguous. Verification must not call an intentionally hidden,
        // unreviewed comment "absent" and release the duplicate-post guard.
        onFormPrepared(AO3Client.commentFormMayHidePostedComment(html, commentableID: workID))
        let params: [(String, String)] = [
            ("authenticity_token", token),
            ("comment[comment_content]", text),
            ("comment[pseud_id]", pseud)
        ]
        let request = try writeRequest(
            to: Self.commentsEndpoint(workID: workID),
            body: Self.formEncoded(params), csrf: token, referer: formURL, ajax: false
        )
        let (status, responseBody) = try await submitWrite(request, using: client)
        let message = try commentWriteResult(
            status: status, body: responseBody,
            onSuccess: "Comment posted.",
            rejectionFallback: "AO3 couldn't post the comment."
        )
        recordInsightsAction(.comment, workID: workID, account: account)
        return message
    }

    /// Reads the work page once for CSRF and subscription state. With `want`, AO3's
    /// fresh state decides whether to write, never which action the reader requested.
    /// `nil` preserves the plain toggle for callers without an intended state.
    func toggleSubscribe(
        workID: Int, to want: Bool? = nil, using client: AO3Client = .shared
    ) async throws -> String {
        try await toggleSubscribe(
            subscribableID: workID,
            subscribableType: "Work",
            pageURL: Self.workFormURL(workID: workID),
            want: want,
            using: client
        )
    }

    /// Subscribes to (or, if already subscribed, unsubscribes from) a series using the
    /// same subscriptions POST/delete flow as `toggleSubscribe(workID:)`, with
    /// `subscription[subscribable_type] = "Series"` (otwarchive `SubscriptionsController#create`,
    /// `SeriesController#show`, `series/_series_navigation.html.erb`, `subscriptions/_form.html.erb`).
    /// `want` is the state the reader asked for. With it, AO3's fresh page decides only whether a
    /// write is needed, never which one: a stale screen or a retry after a lost answer can no longer
    /// send the opposite write (Codex's T-549 review). `nil` keeps the plain toggle.
    func toggleSubscribe(seriesID: Int, to want: Bool? = nil, using client: AO3Client = .shared) async throws -> String {
        try await toggleSubscribe(
            subscribableID: seriesID,
            subscribableType: "Series",
            pageURL: AO3Client.seriesURL(seriesID: seriesID),
            want: want,
            using: client
        )
    }

    private func toggleSubscribe(
        subscribableID: Int,
        subscribableType: String,
        pageURL: URL,
        want: Bool? = nil,
        using client: AO3Client
    ) async throws -> String {
        try Task.checkCancellation()
        guard isLoggedIn, let username else { throw AO3WriteError.notSignedIn }
        defer { AO3SubscriptionWrites.note() }
        let expectedGeneration = sessionGeneration
        let (html, token) = try await fetchCSRFPage(at: pageURL, using: client)
        try Task.checkCancellation()
        try requireSessionGeneration(expectedGeneration)

        // Public pages still return 200 with a guest CSRF meta when the session
        // has expired; fail before reading forms or POSTing instead of treating
        // a signed-out page as "not subscribed" or sending an unauthenticated write.
        let parsedPage = await AO3Client.parseOffMainActor(
            label: "AO3WriteActions.parseSubscriptionState"
        ) { () -> SubscriptionPageParse in
            guard LiveAO3SessionValidator.isLoggedIn(html: html) else {
                return SubscriptionPageParse(
                    isLoggedIn: false, isSubscribed: false, unsubscribePath: nil, hasSubscribeForm: false
                )
            }
            let state = AO3Client.parseSubscription(from: html)
            let hasForm = state.isSubscribed ? false : AO3Client.hasSubscribeForm(in: html)
            return SubscriptionPageParse(
                isLoggedIn: true,
                isSubscribed: state.isSubscribed,
                unsubscribePath: state.unsubscribePath,
                hasSubscribeForm: hasForm
            )
        }
        try Task.checkCancellation()
        try requireSessionGeneration(expectedGeneration)
        guard parsedPage.isLoggedIn else {
            throw AO3Error.authenticationRequired
        }

        let unsubscribeURL = parsedPage.unsubscribePath.flatMap { raw -> URL? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let url = Self.absoluteURL(trimmed),
                  AO3RequestDefaults.isTrustedURL(url)
            else { return nil }
            return url
        }
        // otwarchive@41d3878b subscriptions/_form.html.erb renders a create-or-delete form;
        // with neither recognised the state is unknown, and nothing is written or claimed.
        let recognised = parsedPage.isSubscribed
            ? unsubscribeURL != nil
            : parsedPage.hasSubscribeForm
        guard recognised else { throw AO3Error.parse }
        if let want {
            if want == parsedPage.isSubscribed {
                return want ? "You're already subscribed." : "Unsubscribed."
            }
        }
        if parsedPage.isSubscribed {
            guard let url = unsubscribeURL else { throw AO3Error.parse }
            // AO3's unsubscribe form is a POST carrying `_method=delete`.
            let body = Self.formEncoded([("_method", "delete"), ("authenticity_token", token)])
            let request = try writeRequest(to: url, body: body, csrf: token, referer: pageURL, ajax: false)
            let (status, responseBody) = try await submitWrite(request, using: client)
            return try Self.readingsWriteResult(
                status: status, body: responseBody,
                success: "Unsubscribed.", rejectedFallback: "Couldn't unsubscribe."
            )
        }

        let body = Self.formEncoded([
            ("authenticity_token", token),
            ("subscription[subscribable_id]", String(subscribableID)),
            ("subscription[subscribable_type]", subscribableType)
        ])
        let request = try writeRequest(
            to: Self.subscriptionsEndpoint(username: username),
            body: body, csrf: token, referer: pageURL, ajax: false
        )
        let (status, responseBody) = try await submitWrite(request, using: client)
        if let error = AO3Client.writeErrorMessage(in: responseBody),
           error.localizedCaseInsensitiveContains("already subscribed") {
            return "You're already subscribed."
        }
        return try Self.readingsWriteResult(
            status: status, body: responseBody,
            success: "Subscribed.", rejectedFallback: "Couldn't subscribe."
        )
    }

    /// Unsubscribes using the form action the subscriptions index already
    /// rendered (`/users/<name>/subscriptions/<id>`). The path is not read off
    /// the work page again: the list had it.
    ///
    /// The POST body is the same pair `toggleSubscribe` sends for its
    /// unsubscribe branch: `_method=delete` and the CSRF token. The token
    /// comes from a fresh GET of the subscriptions index, the page that
    /// rendered the form — the same split `deleteReading` uses. The generation
    /// is checked before that GET and again before the POST. A row is removed
    /// only when this returns. The classification is `readingsWriteResult`,
    /// the one history's destroy uses, so a maintenance page is not treated
    /// as an unsubscribe.
    ///
    /// The POST itself has not been sent against a live session.
    func unsubscribe(path: String, page: Int) async throws -> String {
        defer { AO3SubscriptionWrites.note() }
        let generation = sessionGeneration
        try requireSessionGeneration(generation)
        guard isLoggedIn, let username else { throw AO3WriteError.notSignedIn }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let endpoint = Self.absoluteURL(trimmed),
              AO3RequestDefaults.isTrustedURL(endpoint),
              let referer = AO3Client.subscriptionsURL(username: username, page: max(page, 1))
        else { throw AO3WriteError.rejected("Couldn't build the subscription address.") }

        let (_, token) = try await fetchCSRFPage(at: referer)
        try requireSessionGeneration(generation)
        // AO3's unsubscribe form is a POST carrying `_method=delete`.
        let body = Self.formEncoded([("_method", "delete"), ("authenticity_token", token)])
        let request = try writeRequest(
            to: endpoint, body: body, csrf: token, referer: referer, ajax: false
        )
        let (status, responseBody) = try await submitWrite(request)
        return try Self.readingsWriteResult(
            status: status, body: responseBody,
            success: "Unsubscribed.", rejectedFallback: "Couldn't unsubscribe."
        )
    }

    /// Unfollows a work without ever taking the toggle's subscribe branch.
    func unsubscribe(workID: Int) async throws -> String {
        defer { AO3SubscriptionWrites.note() }
        guard isLoggedIn else { throw AO3WriteError.notSignedIn }
        let workURL = Self.workURL(workID)
        let pageRequest = try authenticatedRequest(for: workURL)
        let html = try await AO3Client.shared.authenticatedPageHTML(for: pageRequest)
        let parsed = await AO3Client.parseOffMainActor(
            label: "AO3WriteActions.parseUnsubscribePage"
        ) { () -> UnsubscribePageParse in
            let token = AO3Client.parseCSRFToken(from: html)
            let state = AO3Client.parseSubscription(from: html)
            let loggedIn = state.isSubscribed ? true : LiveAO3SessionValidator.isLoggedIn(html: html)
            return UnsubscribePageParse(
                token: token,
                isSubscribed: state.isSubscribed,
                unsubscribePath: state.unsubscribePath,
                isLoggedIn: loggedIn
            )
        }
        guard let token = parsed.token else { throw AO3WriteError.noCSRFToken }

        guard parsed.isSubscribed,
              let path = parsed.unsubscribePath,
              let url = Self.absoluteURL(path)
        else {
            guard parsed.isLoggedIn else {
                throw AO3WriteError.notSignedIn
            }
            return "You're not following this."
        }

        let body = Self.formEncoded([("_method", "delete"), ("authenticity_token", token)])
        let request = try writeRequest(to: url, body: body, csrf: token, referer: workURL, ajax: false)
        let (status, responseBody) = try await submitWrite(request)
        return try Self.readingsWriteResult(
            status: status, body: responseBody,
            success: "Unsubscribed.", rejectedFallback: "Couldn't unsubscribe."
        )
    }

    /// Adds the work to the user's Marked-for-Later reading list. AO3's control is
    /// a `button_to` form — `POST /works/<id>/mark_for_later` carrying
    /// `_method=patch` (verified live 2026-07-16); without the Rails method
    /// override the POST matches no route and the action always failed.
    func markForLater(workID: Int) async throws -> String {
        guard isLoggedIn else { throw AO3WriteError.notSignedIn }
        let workURL = Self.workURL(workID)
        let (_, token) = try await fetchCSRFPage(at: workURL)
        let body = Self.formEncoded([("_method", "patch"), ("authenticity_token", token)])
        let request = try writeRequest(
            to: Self.markForLaterEndpoint(workID: workID),
            body: body, csrf: token, referer: workURL, ajax: false
        )
        let (status, responseBody) = try await submitWrite(request)
        // AO3's evidence, as `unmarkForLater`: any 2xx used to count, so a
        // maintenance page said "Marked for later." (audit A4-6).
        return try Self.readingsWriteResult(
            status: status, body: responseBody,
            success: "Marked for later.", rejectedFallback: "Couldn't mark for later."
        )
    }

    /// Takes the work off the user's Marked-for-Later list — the mirror of
    /// `markForLater`: `patch :mark_as_read` beside `patch :mark_for_later`
    /// (otwarchive `config/routes.rb:398-399`), which runs
    /// `Reading.mark_to_read_later(work, current_user, false)` and redirects
    /// back (Q19). Same `button_to` shape, so the same POST with
    /// `_method=patch`, CSRF from the work page.
    ///
    /// `expectedGeneration` is the session the reader tapped Unmark under,
    /// read in the tap itself: a sign-in change before this runs, or during
    /// the GET, posts nothing. Success needs AO3's evidence
    /// (`readingsWriteResult`): a final 200 with no flash, such as a
    /// maintenance page, is `.unconfirmed`, and the row stays.
    ///
    /// The POST itself has not been sent against a live session.
    func unmarkForLater(
        workID: Int, expectedGeneration: Int, using client: AO3Client = .shared
    ) async throws -> String {
        try requireSessionGeneration(expectedGeneration)
        guard isLoggedIn else { throw AO3WriteError.notSignedIn }
        let workURL = Self.workURL(workID)
        let (_, token) = try await fetchCSRFPage(at: workURL, using: client)
        try requireSessionGeneration(expectedGeneration)
        let body = Self.formEncoded([("_method", "patch"), ("authenticity_token", token)])
        let request = try writeRequest(
            to: Self.markAsReadEndpoint(workID: workID),
            body: body, csrf: token, referer: workURL, ajax: false
        )
        let (status, responseBody) = try await submitWrite(request, using: client)
        return try Self.readingsWriteResult(
            status: status, body: responseBody,
            success: "Unmarked.", rejectedFallback: "Couldn't unmark that work."
        )
    }

    /// Removes one row from AO3's reading history.
    ///
    /// Routes confirmed 2026-09-21 against otwarchive master, not guessed:
    /// `resources :readings` under `resources :users` (`config/routes.rb`),
    /// `ReadingsController#destroy`, and `_reading_blurb.html.erb`'s
    /// `form_tag user_reading_path(..., method: 'delete')` plus
    /// `hidden_field_tag :reading, reading.id`. The readings fixture's
    /// `form.ajax-remove` action is that same path. The CSRF page is the
    /// history index, which is the page that renders the form.
    ///
    /// The POST itself has not been sent against a live session.
    func deleteReading(readingID: Int, page: Int) async throws -> String {
        let generation = sessionGeneration
        try requireSessionGeneration(generation)
        guard isLoggedIn, let username else { throw AO3WriteError.notSignedIn }
        guard let history = AO3Client.historyURL(username: username, page: max(page, 1)),
              let endpoint = AO3Client.deleteReadingURL(
                username: username, readingID: readingID, page: page
              )
        else { throw AO3WriteError.rejected("Couldn't build the history address.") }

        let (_, token) = try await fetchCSRFPage(at: history)
        try requireSessionGeneration(generation)
        // Rails `form_tag method: 'delete'` is a POST with `_method=delete`.
        let body = Self.formEncoded([
            ("_method", "delete"),
            ("authenticity_token", token),
            ("reading", String(readingID))
        ])
        let request = try writeRequest(
            to: endpoint, body: body, csrf: token, referer: history, ajax: false
        )
        let (status, responseBody) = try await submitWrite(request)
        return try Self.readingsWriteResult(
            status: status, body: responseBody,
            success: "Removed from history.", rejectedFallback: "Couldn't remove that from history."
        )
    }

    /// Clears the signed-in user's entire AO3 reading history.
    ///
    /// `GET .../readings/confirm_clear` is the page whose form posts to
    /// `POST .../readings/clear` (`form_with method: :post`, no `_method`
    /// override — `confirm_clear.html.erb` and `post :clear`). CSRF comes from
    /// that confirm page, the same way every other write reads the page that
    /// holds its form.
    ///
    /// The POST itself has not been sent against a live session.
    func clearReadingHistory() async throws -> String {
        let generation = sessionGeneration
        try requireSessionGeneration(generation)
        guard isLoggedIn, let username else { throw AO3WriteError.notSignedIn }
        guard let confirm = AO3Client.confirmClearReadingsURL(username: username),
              let endpoint = AO3Client.clearReadingsURL(username: username)
        else { throw AO3WriteError.rejected("Couldn't build the history address.") }

        let (_, token) = try await fetchCSRFPage(at: confirm)
        try requireSessionGeneration(generation)
        let body = Self.formEncoded([("authenticity_token", token)])
        let request = try writeRequest(
            to: endpoint, body: body, csrf: token, referer: confirm, ajax: false
        )
        let (status, responseBody) = try await submitWrite(request)
        return try Self.readingsWriteResult(
            status: status, body: responseBody,
            success: "History cleared.", rejectedFallback: "Couldn't clear history."
        )
    }

    /// Shared by `deleteReading`/`clearReadingHistory`. Both routes end in a
    /// Rails destroy-style redirect, not a re-rendered page — matches the
    /// error → flash notice → bare redirect layering `AO3WorkActions`' own
    /// write path already uses, rather than the weaker "2xx/3xx and no error
    /// flash" this pair originally checked, which read a maintenance page or
    /// blank interstitial as a confirmed delete. `.unconfirmed` is exactly
    /// what its own doc comment says delete/history writes should surface: an
    /// explicit "couldn't confirm" rather than a claimed success with nothing
    /// behind it.
    /// Internal, not `private`, for the same reason `AO3Client.commentWriteVerdict`
    /// is: pure and static, so the classification is unit-testable without a
    /// network call.
    static func readingsWriteResult(
        status: Int, body: String, success: String, rejectedFallback: String
    ) throws -> String {
        if let error = AO3Client.writeErrorMessage(in: body) {
            throw AO3WriteError.rejected(error)
        }
        if AO3Client.writeSuccessMessage(in: body) != nil { return success }
        if (300 ... 399).contains(status) { return success }
        // No prose fallback: a flashless page whose text says "successfully"
        // (a work's own summary, say) is not AO3 confirming this write.
        if (200 ... 399).contains(status) { throw AO3WriteError.unconfirmed }
        throw AO3WriteError.rejected(rejectedFallback)
    }

    /// The fields of a new AO3 bookmark. `nonisolated` so the nonisolated
    /// work-page parser (`AO3Client.parseExistingBookmark`) can build the
    /// prefill without inheriting this service's MainActor isolation.
    nonisolated struct BookmarkInput: Equatable, Sendable {
        var notes = ""
        var tags = "" // comma-separated
        var isPrivate = false
        var isRec = false
    }

    /// One authenticated work-page read for the action labels and the bookmark
    /// composer. Writes still re-read the page at submit time.
    func workActionStates(
        workID: Int, using client: AO3Client = .shared
    ) async throws -> AO3WorkActionStates {
        guard let account = username else { throw AO3WriteError.notSignedIn }
        let expectedGeneration = sessionGeneration
        let (html, _) = try await fetchCSRFPage(at: Self.workFormURL(workID: workID), using: client)
        try requireSessionGeneration(expectedGeneration)
        let parsed = await AO3Client.parseOffMainActor(
            label: "AO3WriteActions.parseWorkActionStates"
        ) { () -> WorkActionStatesParse in
            guard LiveAO3SessionValidator.isLoggedIn(html: html) else {
                return WorkActionStatesParse(
                    isLoggedIn: false, recognized: false, isSubscribed: false, existingBookmark: nil
                )
            }
            let existingBookmark = AO3Client.parseExistingBookmark(from: html)
            if existingBookmark == nil, !AO3Client.hasCreateBookmarkForm(in: html, workID: workID) {
                return WorkActionStatesParse(
                    isLoggedIn: true, recognized: false, isSubscribed: false, existingBookmark: nil
                )
            }
            return WorkActionStatesParse(
                isLoggedIn: true,
                recognized: true,
                isSubscribed: AO3Client.parseSubscription(from: html).isSubscribed,
                existingBookmark: existingBookmark
            )
        }
        try requireSessionGeneration(expectedGeneration)
        guard parsed.isLoggedIn else {
            throw AO3Error.authenticationRequired
        }
        guard parsed.recognized else {
            throw AO3Error.parse
        }
        let existingBookmark = parsed.existingBookmark
        if let existingBookmark {
            recordInsightsAction(
                .bookmark, workID: workID, account: account,
                bookmarkIsPrivate: existingBookmark.input.isPrivate, observed: true
            )
        }
        return AO3WorkActionStates(
            isSubscribed: parsed.isSubscribed,
            existingBookmark: existingBookmark
        )
    }

    /// Creates — or, when the fetched work page carries the user's existing
    /// bookmark, updates — the bookmark under the chosen "Posting As" pseud when
    /// the form offers it, else the form's own default (see
    /// resolvedPostingPseudID). The page itself distinguishes the two cases: an
    /// existing bookmark renders an *edit* form (`/bookmarks/<id>` +
    /// `_method=put`, verified live 2026-07-16) whose action is reused here, so
    /// a stale menu label can never turn an update into a duplicate create.
    func saveBookmark(
        workID: Int, input: BookmarkInput, expectedBookmark: AO3ExistingBookmark?,
        using client: AO3Client = .shared
    ) async throws -> String {
        // Before any await: the GET below is the window where the account can change.
        let expectedGeneration = sessionGeneration
        guard let account = username else { throw AO3WriteError.notSignedIn }
        // Adult works answer this URL with the real edit form. The plain work URL
        // is the interstitial (a CSRF token and no bookmark form), so the POST
        // below would create a second bookmark.
        let workURL = Self.workFormURL(workID: workID)
        let (html, token) = try await fetchCSRFPage(at: workURL, using: client)
        try requireSessionGeneration(expectedGeneration)
        let preferredPseudName = preferredPostingPseudName
        let parsed = await AO3Client.parseOffMainActor(
            label: "AO3WriteActions.parseBookmarkPage"
        ) { () -> BookmarkPageParse in
            guard LiveAO3SessionValidator.isLoggedIn(html: html) else {
                return BookmarkPageParse(isLoggedIn: false, recognized: false, existing: nil, pseud: nil)
            }
            let existing = AO3Client.parseExistingBookmark(from: html)
            if existing == nil, !AO3Client.hasCreateBookmarkForm(in: html, workID: workID) {
                return BookmarkPageParse(isLoggedIn: true, recognized: false, existing: nil, pseud: nil)
            }
            let pseud = Self.resolvePostingPseudID(
                in: html, preferredName: preferredPseudName, field: "bookmark[pseud_id]"
            )
            return BookmarkPageParse(isLoggedIn: true, recognized: true, existing: existing, pseud: pseud)
        }
        try requireSessionGeneration(expectedGeneration)
        guard parsed.isLoggedIn else {
            throw AO3Error.authenticationRequired
        }
        guard parsed.recognized else {
            throw AO3Error.parse
        }
        let existing = parsed.existing
        guard existing == expectedBookmark else { throw AO3BookmarkChanged(existing: existing) }
        var params: [(String, String)] = []
        if existing != nil { params.append(("_method", "put")) }
        params.append(contentsOf: [
            ("authenticity_token", token),
            ("bookmark[bookmarker_notes]", input.notes),
            ("bookmark[tag_string]", input.tags),
            // Collections aren't edited in the app's composer — carry the
            // form's current value through so an update never strips them.
            ("bookmark[collection_names]", existing?.collectionNames ?? ""),
            ("bookmark[private]", input.isPrivate ? "1" : "0"),
            ("bookmark[rec]", input.isRec ? "1" : "0")
        ])
        if let pseud = parsed.pseud {
            params.append(("bookmark[pseud_id]", pseud))
        }
        let endpoint = existing.flatMap { Self.absoluteURL($0.editPath) }
            ?? Self.bookmarksEndpoint(workID: workID)
        let request = try writeRequest(
            to: endpoint,
            body: Self.formEncoded(params), csrf: token, referer: workURL, ajax: false
        )
        let submittedAt = Date()
        let (status, responseBody) = try await submitWrite(request, using: client)
        if (200 ... 399).contains(status), AO3Client.writeErrorMessage(in: responseBody) == nil {
            recordInsightsAction(
                .bookmark, workID: workID, account: account, bookmarkIsPrivate: input.isPrivate, at: submittedAt
            )
            return existing == nil ? "Bookmarked." : "Bookmark updated."
        }
        throw AO3WriteError.rejected(
            AO3Client.writeErrorMessage(in: responseBody)
                ?? (existing == nil ? "Couldn't bookmark this work." : "Couldn't update the bookmark.")
        )
    }

    // MARK: - Helpers

    /// Fetches a page and its CSRF token together — the common first step of
    /// every AO3 write action. Callers that also need the page HTML (pseud/
    /// subscription-state parsing, form-drift detection) read it from the same
    /// fetch; callers that only need the token (kudos, mark-for-later, comment
    /// delete/edit) just discard it. Internal (not private) so sibling
    /// write-action extensions (`AO3CommentActions`) share the one
    /// implementation instead of forking it. `client`: as `submitWrite`'s.
    func fetchCSRFPage(
        at url: URL, using client: AO3Client = .shared
    ) async throws -> (html: String, token: String) {
        let request = try authenticatedRequest(for: url)
        let html = try await client.authenticatedPageHTML(for: request)
        let parsedToken = await AO3Client.parseOffMainActor(
            label: "AO3WriteActions.parseCSRFToken"
        ) {
            AO3Client.parseCSRFToken(from: html)
        }
        guard let token = parsedToken else {
            throw AO3WriteError.noCSRFToken
        }
        return (html, token)
    }

    /// Turns AO3's write-verdict for a comment-shaped POST (post/reply/edit/
    /// delete/Inbox-bulk-action) into either `onSuccess()` or a thrown error
    /// carrying `rejectionFallback()` when AO3 gave no specific reason.
    /// Deliberately **not** used by `giveKudos` — kudos has its own
    /// "already left kudos" 2xx/422 semantics with no flash-message equivalent,
    /// so folding it in here would be a real behavior change, not deduplication.
    /// Internal (not private) so sibling write-action extensions
    /// (`AO3CommentActions`, `AO3InboxActions`) share the one implementation.
    func commentWriteResult(
        status: Int,
        body: String,
        onSuccess: @autoclosure () -> String,
        rejectionFallback: @autoclosure () -> String
    ) throws -> String {
        switch AO3Client.commentWriteVerdict(status: status, body: body) {
        case .success:
            return onSuccess()
        case .unconfirmed:
            throw AO3WriteError.unconfirmed
        case let .rejected(reason):
            throw AO3WriteError.rejected(reason ?? rejectionFallback())
        }
    }

    /// Builds an authenticated `POST` carrying the CSRF token, form body, and (for
    /// AO3's UJS endpoints like kudos) the AJAX headers AO3 expects. Internal (not
    /// private) so sibling write-action extensions (`AO3CommentActions`) share the
    /// one implementation instead of forking it.
    func writeRequest(
        to url: URL, body: Data, csrf: String, referer: URL, ajax: Bool
    ) throws -> URLRequest {
        var request = try authenticatedRequest(for: url, method: "POST")
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8",
                         forHTTPHeaderField: "Content-Type")
        request.setValue(csrf, forHTTPHeaderField: "X-CSRF-Token")
        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        if ajax {
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            request.setValue("text/javascript, application/javascript, */*",
                             forHTTPHeaderField: "Accept")
        }
        // Same turn as the Cookie header above. submitWrite strips this before
        // URLSession and refuses the POST if this auth session has moved.
        AO3Client.attachPreparedWriteSession(writeSessionStamp, to: &request)
        return request
    }

    // MARK: - Endpoints & encoding (mirror AO3's forms; verify against a live session)

    static func workURL(_ workID: Int) -> URL {
        URL(string: "https://archiveofourown.org/works/\(workID)")!
    }

    static let kudosEndpoint = URL(string: "https://archiveofourown.org/kudos.js")!
    static func commentsEndpoint(workID: Int) -> URL {
        URL(string: "https://archiveofourown.org/works/\(workID)/comments")!
    }

    /// A work page carrying `view_adult=true` so adult works render their real
    /// forms (comments, subscription, bookmark) instead of the interstitial.
    static func workFormURL(workID: Int) -> URL {
        URL(string: "https://archiveofourown.org/works/\(workID)?view_adult=true")!
    }

    /// The page a top-level comment's CSRF + pseud are scraped from. `view_adult`
    /// so an adult work renders the real comment form, not the interstitial.
    static func commentFormURL(workID: Int) -> URL {
        workFormURL(workID: workID)
    }

    static func subscriptionsEndpoint(username: String) -> URL {
        URL(string: "https://archiveofourown.org/users/\(username)/subscriptions")!
    }

    static func markForLaterEndpoint(workID: Int) -> URL {
        URL(string: "https://archiveofourown.org/works/\(workID)/mark_for_later")!
    }

    static func markAsReadEndpoint(workID: Int) -> URL {
        URL(string: "https://archiveofourown.org/works/\(workID)/mark_as_read")!
    }

    static func bookmarksEndpoint(workID: Int) -> URL {
        URL(string: "https://archiveofourown.org/works/\(workID)/bookmarks")!
    }

    /// Resolves an AO3 form `action` (usually a site-relative path) to an absolute URL.
    static func absoluteURL(_ path: String) -> URL? {
        if path.hasPrefix("http") { return URL(string: path) }
        return URL(string: "https://archiveofourown.org\(path.hasPrefix("/") ? "" : "/")\(path)")
    }

    /// `application/x-www-form-urlencoded` body. Ordered so callers control field
    /// order; keys/values are percent-encoded (RFC 3986 unreserved kept).
    static func formEncoded(_ params: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let pairs = params.map { key, value -> String in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }
}

/// The signed-in user's live state for a work's "On AO3" actions, scraped from
/// one work-page read: subscription plus any existing bookmark.
nonisolated struct AO3WorkActionStates: Equatable, Sendable {
    var isSubscribed: Bool
    var existingBookmark: AO3ExistingBookmark?
}

/// An already-saved bookmark exactly as AO3's work-page edit form presents it.
/// `editPath` is that form's own action (`/bookmarks/<id>`); `collectionNames`
/// rides along un-edited so an update never strips collection membership; the
/// prefilled `input` lets the composer round-trip the current values.
nonisolated struct AO3ExistingBookmark: Equatable, Sendable {
    var editPath: String
    var collectionNames: String
    var input: AO3AuthService.BookmarkInput
}

/// The submit-time GET saw a different bookmark than the composer showed.
nonisolated struct AO3BookmarkChanged: Error, Sendable {
    let existing: AO3ExistingBookmark?
}

/// Errors specific to native AO3 write actions. (Network/rate-limit/auth errors come
/// through as `AO3Error`.)
enum AO3WriteError: LocalizedError, Equatable {
    case notSignedIn
    case noCSRFToken
    case emptyComment
    /// The fetched page rendered no `comment[pseud_id]` control (hidden input or
    /// select) for a signed-in comment flow — an interstitial, login bounce, or a
    /// page where AO3 didn't offer the form. Thrown **before** any POST: a
    /// pseud-less comment POST is guaranteed-rejected server-side (guest
    /// validations), and the id is only ever scraped, never synthesized.
    case noPseudControl
    /// The write's final 2xx/3xx page carried neither a recognized error flash
    /// nor a recognized success flash — the write may or may not have landed.
    /// Posts/replies route this into the ambiguous-verification path; edit/
    /// delete/Inbox surface it as an explicit "couldn't confirm".
    case unconfirmed
    case rejected(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Log in to AO3 first."
        case .noCSRFToken: "Couldn't prepare the request. Try again, or open the work on AO3."
        case .emptyComment: "Write a comment first."
        case .noPseudControl:
            "AO3 didn't show a comment form here, so nothing was posted. "
                + "The work may restrict comments — try opening it on AO3."
        case .unconfirmed:
            "AO3 replied but didn't confirm the change went through. "
                + "Check on AO3 before trying again."
        case let .rejected(reason): reason
        }
    }
}

private nonisolated struct SubscriptionPageParse: Sendable {
    let isLoggedIn: Bool
    let isSubscribed: Bool
    let unsubscribePath: String?
    let hasSubscribeForm: Bool
}

private nonisolated struct UnsubscribePageParse: Sendable {
    let token: String?
    let isSubscribed: Bool
    let unsubscribePath: String?
    let isLoggedIn: Bool
}

private nonisolated struct WorkActionStatesParse: Sendable {
    let isLoggedIn: Bool
    let recognized: Bool
    let isSubscribed: Bool
    let existingBookmark: AO3ExistingBookmark?
}

private nonisolated struct BookmarkPageParse: Sendable {
    let isLoggedIn: Bool
    let recognized: Bool
    let existing: AO3ExistingBookmark?
    let pseud: String?
}
