import Foundation

/// Native collection writes. Each action fetches one CSRF page, then a **single**
/// `submitWrite` POST — never retried, never coalesced. Batch item updates still
/// POST one item at a time, sequentially, each `submitWrite` inside a coordinator
/// slot.
///
/// Unexercised against a live AO3 session — a release gate, not a reason these
/// endpoints are unbuilt.
///
/// Closing stays on AO3 because revealing hidden works/creators is irreversible.
/// Collection deletion is owner-only and has its own confirmed native write.
enum AO3CollectionWriteError: LocalizedError, Equatable {
    case notSignedIn
    case noCSRFToken
    case deleteUnavailable
    case rejected(String)
    case unconfirmed
    case invalidName

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Log in to AO3 first."
        case .noCSRFToken: "Couldn't prepare the request. Try again, or open the collection on AO3."
        case .deleteUnavailable:
            "AO3 did not offer the collection delete confirmation. It was not deleted."
        case let .rejected(reason): reason
        case .unconfirmed:
            "AO3 replied but didn't confirm the change went through. Check on AO3 before trying again."
        case .invalidName:
            "That URL name isn't valid on AO3. Use letters, numbers, and underscores, and don't start or end with an underscore."
        }
    }
}

extension AO3AuthService {

    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt. Single-shot `submitWrite`; never retried or coalesced.
    /// AO3's New Collection form — the hidden fields, the CSRF token and whatever
    /// defaults the account carries. Fetched rather than assumed, so a form the app
    /// posts is the form AO3 served.
    func collectionNewForm() async throws -> AO3CollectionForm {
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        let request = try authenticatedRequest(for: AO3CollectionURL.new())
        return try await AO3Client.shared.collectionNewForm(request: request)
    }

    /// `expectedGeneration` is the session the form was loaded under. Checked on
    /// entry and again after the CSRF GET, as `postComment` does: the T-239 fence
    /// only compares the POST with its own GET, so a form loaded as one account
    /// would otherwise post under whichever account is signed in at Save.
    /// `client`: as `submitWrite`'s, so a test can stub both requests.
    func createCollection(
        _ form: AO3CollectionForm, expectedGeneration: Int, using client: AO3Client = .shared
    ) async throws -> AO3CollectionSaveOutcome {
        try requireSessionGeneration(expectedGeneration)
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        guard AO3Client.collectionNameFormatIsValid(form.name) else {
            var invalid = form
            invalid.fieldErrors[AO3CollectionParam.name] = AO3CollectionWriteError.invalidName.errorDescription ?? ""
            return .invalid(invalid)
        }
        let (html, token) = try await fetchCSRFPage(at: AO3CollectionURL.new(), using: client)
        try requireSessionGeneration(expectedGeneration)
        var posted = form
        posted.csrfToken = token
        if posted.actionURL.absoluteString.isEmpty {
            posted.actionURL = AO3CollectionURL.create()
        }
        return try await submitCollectionForm(
            posted, referer: AO3CollectionURL.new(), fallbackHTML: html, using: client
        )
    }

    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt. Single-shot `submitWrite`; never retried or coalesced.
    /// `expectedGeneration` and `client`: as `createCollection`.
    func updateCollection(
        slug: String, form: AO3CollectionForm, expectedGeneration: Int, using client: AO3Client = .shared
    ) async throws -> AO3CollectionSaveOutcome {
        try requireSessionGeneration(expectedGeneration)
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        let referer = AO3CollectionURL.edit(slug: slug)
        let (html, token) = try await fetchCSRFPage(at: referer, using: client)
        try requireSessionGeneration(expectedGeneration)
        var posted = form
        posted.csrfToken = token
        posted.collectionSlug = slug
        if posted.nameIsLocked { posted.name = slug }
        return try await submitCollectionForm(posted, referer: referer, fallbackHTML: html, using: client)
    }

    /// Owner-only collection deletion. AO3 serves the CSRF token on its
    /// confirmation page, then expects one method-override POST to the collection.
    /// `expectedGeneration` owns the form/confirmation the reader approved.
    /// Unexercised against a live AO3 session; tests use a local URLProtocol stub.
    func deleteCollection(
        slug: String, expectedGeneration: Int, using client: AO3Client = .shared
    ) async throws -> String {
        try requireSessionGeneration(expectedGeneration)
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        guard let action = AO3CollectionURL.show(slug: slug) else { throw AO3Error.parse }
        let referer = AO3CollectionURL.confirmDelete(slug: slug)
        let (html, _) = try await fetchCSRFPage(at: referer, using: client)
        try requireSessionGeneration(expectedGeneration)
        guard let token = AO3Client.collectionDestroyToken(from: html) else {
            throw AO3CollectionWriteError.deleteUnavailable
        }
        let request = try writeRequest(
            to: action,
            body: Self.formEncoded([
                ("_method", "delete"),
                ("authenticity_token", token)
            ]),
            csrf: token,
            referer: referer,
            ajax: false
        )
        let (status, response) = try await submitWrite(request, using: client)
        try throwIfCollectionWriteFailed(
            status: status, body: response, fallback: "AO3 couldn't delete that collection."
        )
        return AO3Client.writeSuccessMessage(in: response) ?? "Collection deleted."
    }

    /// Confirmed one-way reveal. Unchecks `unrevealed` on the live edit form and
    /// POSTs the whole form so other fields are not wiped. Unexercised against a
    /// live AO3 session — a release gate, not a reason this endpoint is unbuilt.
    func revealCollection(slug: String) async throws -> String {
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        let generation = sessionGeneration
        var form = try await collectionEditForm(slug: slug)
        form.isUnrevealed = false
        switch try await updateCollection(slug: slug, form: form, expectedGeneration: generation) {
        case let .saved(message, _): return message
        case let .invalid(invalid):
            throw AO3CollectionWriteError.rejected(invalid.generalErrors.first ?? "Couldn't reveal the collection.")
        }
    }

    /// Confirmed one-way un-anon. Unchecks `anonymous` on the live edit form and
    /// POSTs the whole form. Unexercised against a live AO3 session — a release
    /// gate, not a reason this endpoint is unbuilt.
    func unanonCollection(slug: String) async throws -> String {
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        let generation = sessionGeneration
        var form = try await collectionEditForm(slug: slug)
        form.isAnonymous = false
        switch try await updateCollection(slug: slug, form: form, expectedGeneration: generation) {
        case let .saved(message, _): return message
        case let .invalid(invalid):
            throw AO3CollectionWriteError.rejected(invalid.generalErrors.first ?? "Couldn't un-anon the collection.")
        }
    }

    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt. Single-shot `submitWrite`; never retried or coalesced.
    /// On failure the item remains in the queue — this method only throws.
    func approveCollectionItem(slug: String, itemID: Int) async throws {
        try await updateCollectionItems(
            slug: slug,
            drafts: [
                AO3CollectionItemDraft(itemID: itemID, moderatorApproval: .approved)
            ]
        )
    }

    /// AO3's item form has no reason field and sends no mail on rejection
    /// (otwarchive Q6: `collection_items_controller` permits only approval/
    /// unrevealed/anonymous/remove), so a rejection is the approval status alone.
    /// On failure the item remains in the queue.
    ///
    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt.
    func rejectCollectionItem(slug: String, itemID: Int) async throws {
        try await updateCollectionItems(
            slug: slug,
            drafts: [
                AO3CollectionItemDraft(itemID: itemID, moderatorApproval: .rejected)
            ]
        )
    }

    /// 1s stages then submits. Each item is still one `submitWrite`, sequential,
    /// never coalesced, never parallel; each POST takes a coordinator slot.
    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt.
    func updateCollectionItems(
        slug: String,
        drafts: [AO3CollectionItemDraft],
        using client: AO3Client = .shared
    ) async throws {
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        guard !drafts.isEmpty else { return }
        // Captured once and rechecked after the CSRF GET and before each item.
        // The token and the form action belong to whoever was signed in at the
        // GET. This loops, so a sign-out or account switch between items must
        // not prepare the next POST under the replacement session's cookie.
        // Same seams as `updateUserCollectionItems`.
        let expectedSessionGeneration = sessionGeneration
        let referer = AO3CollectionURL.items(slug: slug, tab: .unreviewed, page: 1)
        let (html, token) = try await fetchCSRFPage(at: referer, using: client)
        try requireSessionGeneration(expectedSessionGeneration)
        let page = try await AO3Client.parseOffMainActor(
            label: "AO3CollectionActions.parseCollectionItemsPage"
        ) {
            try AO3Client.parseCollectionItemsPage(html, slug: slug, tab: .unreviewed, page: 1)
        }
        try requireSessionGeneration(expectedSessionGeneration)
        for draft in drafts {
            try Task.checkCancellation()
            try requireSessionGeneration(expectedSessionGeneration)
            let params = AO3Client.collectionItemParameters(
                draft, csrf: token, methodOverride: page.httpMethodOverride ?? "patch"
            )
            let request = try writeRequest(
                to: page.actionURL,
                body: Self.formEncoded(params),
                csrf: token,
                referer: referer,
                ajax: false
            )
            let (status, body) = try await AO3RequestCoordinator.shared.withSlot {
                try await submitWrite(request, using: client)
            }
            try throwIfCollectionWriteFailed(
                status: status, body: body, fallback: "AO3 couldn't update that collection item."
            )
        }
    }

    /// The account-wide items page (`PATCH /users/:login/collection_items/update_multiple`).
    /// AO3 permits `user_approval_status` and `remove` here, and strips the
    /// maintainer fields. Callers filter drafts with `draftAO3WillStore` first.
    ///
    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt. Single-shot `submitWrite`; never retried or coalesced.
    func updateUserCollectionItems(
        username: String, drafts: [AO3CollectionItemDraft]
    ) async throws {
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        guard !drafts.isEmpty else { return }
        // Captured once and rechecked at both the seams below: the CSRF token
        // and the fetched form action belong to whoever was signed in at the
        // GET, and this is the one collection write that loops — a sign-out or
        // account switch mid-batch would otherwise let later items in the same
        // call post under credentials the reader never approved for them.
        let expectedSessionGeneration = sessionGeneration
        guard let referer = AO3CollectionURL.userItems(username: username, tab: .invited, page: 1),
              let fallbackAction = AO3CollectionURL.userItemsUpdateMultiple(username: username)
        else {
            throw AO3CollectionWriteError.rejected("AO3 didn't give a collection-items page for this account.")
        }
        let (html, token) = try await fetchCSRFPage(at: referer)
        try requireSessionGeneration(expectedSessionGeneration)
        let parsed = try? await AO3Client.parseOffMainActor(
            label: "AO3CollectionActions.parseCollectionItemsPage"
        ) {
            try AO3Client.parseCollectionItemsPage(
                html, slug: "", tab: .invited, page: 1, fallbackAction: fallbackAction
            )
        }
        try requireSessionGeneration(expectedSessionGeneration)
        let action = parsed?.actionURL ?? fallbackAction
        let method = parsed?.httpMethodOverride ?? "patch"
        for draft in drafts {
            try Task.checkCancellation()
            try requireSessionGeneration(expectedSessionGeneration)
            let params = AO3Client.collectionItemParameters(
                draft, csrf: token, methodOverride: method
            )
            let request = try writeRequest(
                to: action,
                body: Self.formEncoded(params),
                csrf: token,
                referer: referer,
                ajax: false
            )
            let (status, body) = try await AO3RequestCoordinator.shared.withSlot {
                try await submitWrite(request)
            }
            try throwIfCollectionWriteFailed(
                status: status, body: body, fallback: "AO3 couldn't update that collection item."
            )
        }
    }

    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt. Single-shot `submitWrite`; never retried or coalesced.
    func acceptMember(
        slug: String, participantID: Int, expectedGeneration: Int,
        using client: AO3Client = .shared
    ) async throws {
        try await updateParticipantRole(
            slug: slug, participantID: participantID, role: .member,
            expectedGeneration: expectedGeneration, using: client
        )
    }

    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt. Single-shot `submitWrite`; never retried or coalesced.
    func declineMember(
        slug: String, participantID: Int, expectedGeneration: Int,
        using client: AO3Client = .shared
    ) async throws {
        try requireSessionGeneration(expectedGeneration)
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        let referer = AO3CollectionURL.participants(slug: slug)
        let (_, token) = try await fetchCSRFPage(at: referer, using: client)
        try requireSessionGeneration(expectedGeneration)
        let body = Self.formEncoded([("_method", "delete"), ("authenticity_token", token)])
        let request = try writeRequest(
            to: AO3CollectionURL.participant(slug: slug, id: participantID),
            body: body, csrf: token, referer: referer, ajax: false
        )
        let (status, response) = try await submitWrite(request, using: client)
        try throwIfCollectionWriteFailed(
            status: status, body: response, fallback: "AO3 couldn't decline that member."
        )
    }

    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt. Single-shot `submitWrite`; never retried or coalesced.
    func inviteMaintainer(slug: String, byline: String) async throws {
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        let invite = byline.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !invite.isEmpty else {
            throw AO3CollectionWriteError.rejected("Name someone to invite.")
        }
        let referer = AO3CollectionURL.participants(slug: slug)
        let (_, token) = try await fetchCSRFPage(at: referer)
        let params: [(String, String)] = [
            ("authenticity_token", token),
            (AO3CollectionParam.participantsToInvite, invite)
        ]
        let request = try writeRequest(
            to: AO3CollectionURL.participantsAdd(slug: slug),
            body: Self.formEncoded(params), csrf: token, referer: referer, ajax: false
        )
        let (status, response) = try await submitWrite(request)
        try throwIfCollectionWriteFailed(
            status: status, body: response, fallback: "AO3 couldn't invite that maintainer."
        )
    }

    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt. Single-shot `submitWrite`; never retried or coalesced.
    func joinCollection(slug: String) async throws {
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        guard let showURL = AO3CollectionURL.show(slug: slug) else {
            throw AO3CollectionWriteError.rejected("Couldn't build that collection URL.")
        }
        let (_, token) = try await fetchCSRFPage(at: showURL)
        let request = try writeRequest(
            to: AO3CollectionURL.participantsJoin(slug: slug),
            body: Self.formEncoded([("authenticity_token", token)]),
            csrf: token, referer: showURL, ajax: false
        )
        let (status, response) = try await submitWrite(request)
        try throwIfCollectionWriteFailed(
            status: status, body: response, fallback: "AO3 couldn't join that collection."
        )
    }

    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt. Single-shot `submitWrite`; never retried or coalesced.
    func leaveCollection(slug: String, participantID: Int) async throws {
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        guard let showURL = AO3CollectionURL.show(slug: slug) else {
            throw AO3CollectionWriteError.rejected("Couldn't build that collection URL.")
        }
        let (_, token) = try await fetchCSRFPage(at: showURL)
        let request = try writeRequest(
            to: AO3CollectionURL.participant(slug: slug, id: participantID),
            body: Self.formEncoded([("_method", "delete"), ("authenticity_token", token)]),
            csrf: token, referer: showURL, ajax: false
        )
        let (status, response) = try await submitWrite(request)
        try throwIfCollectionWriteFailed(
            status: status, body: response, fallback: "AO3 couldn't leave that collection."
        )
    }

    /// Unexercised against a live AO3 session — a release gate, not a reason this
    /// endpoint is unbuilt. Single-shot `submitWrite`; never retried or coalesced.
    func submitWorkToCollection(workID: Int, collectionSlug: String) async throws {
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        let workURL = Self.workURL(workID)
        let (_, token) = try await fetchCSRFPage(at: workURL)
        let params: [(String, String)] = [
            ("authenticity_token", token),
            (AO3CollectionParam.collectionNames, collectionSlug)
        ]
        let request = try writeRequest(
            to: AO3CollectionURL.workCollectionItems(workID: workID),
            body: Self.formEncoded(params), csrf: token, referer: workURL, ajax: false
        )
        let (status, response) = try await submitWrite(request)
        try throwIfCollectionWriteFailed(
            status: status, body: response, fallback: "AO3 couldn't submit the work to that collection."
        )
    }

    // MARK: - Internals

    /// AO3's Edit Collection form, prefilled. Internal rather than private since
    /// `AO3CollectionFormView` binds to it — and it stays here, in the collections
    /// networking file, rather than the view building its own request:
    /// `AO3_NETWORKING_POLICY` puts every AO3 request through this layer.
    func collectionEditForm(slug: String) async throws -> AO3CollectionForm {
        let request = try authenticatedRequest(for: AO3CollectionURL.edit(slug: slug))
        return try await AO3Client.shared.collectionEditForm(slug: slug, request: request)
    }

    private func updateParticipantRole(
        slug: String, participantID: Int, role: AO3CollectionParticipantRole,
        expectedGeneration: Int, using client: AO3Client
    ) async throws {
        try requireSessionGeneration(expectedGeneration)
        guard isLoggedIn else { throw AO3CollectionWriteError.notSignedIn }
        let referer = AO3CollectionURL.participants(slug: slug)
        let (_, token) = try await fetchCSRFPage(at: referer, using: client)
        try requireSessionGeneration(expectedGeneration)
        let params: [(String, String)] = [
            ("_method", "patch"),
            ("authenticity_token", token),
            (AO3CollectionParam.participantRole, role.rawValue)
        ]
        let request = try writeRequest(
            to: AO3CollectionURL.participant(slug: slug, id: participantID),
            body: Self.formEncoded(params), csrf: token, referer: referer, ajax: false
        )
        let (status, response) = try await submitWrite(request, using: client)
        try throwIfCollectionWriteFailed(
            status: status, body: response, fallback: "AO3 couldn't update that member."
        )
    }

    private func submitCollectionForm(
        _ form: AO3CollectionForm, referer: URL, fallbackHTML: String, using client: AO3Client
    ) async throws -> AO3CollectionSaveOutcome {
        let params = AO3Client.collectionFormParameters(form)
        let request = try writeRequest(
            to: form.actionURL,
            body: Self.formEncoded(params),
            csrf: form.csrfToken,
            referer: referer,
            ajax: false
        )
        let (status, body) = try await submitWrite(request, using: client)
        let slug = form.collectionSlug
        let parsedResponse = await AO3Client.parseOffMainActor(
            label: "AO3CollectionActions.parseCollectionForm"
        ) { () -> CollectionFormResponseParse in
            let error = AO3Client.writeErrorMessage(in: body)
            let notice = error == nil ? AO3Client.writeSuccessMessage(in: body) : nil
            let parsedForm = try? AO3Client.parseCollectionForm(body, slug: slug)
            return CollectionFormResponseParse(error: error, notice: notice, form: parsedForm)
        }
        if let error = parsedResponse.error {
            var invalid = parsedResponse.form ?? form
            invalid.generalErrors = [error] + invalid.generalErrors.filter { $0 != error }
            return .invalid(invalid)
        }
        if let notice = parsedResponse.notice
            ?? (body.localizedCaseInsensitiveContains("successfully created")
                ? "Collection was successfully created."
                : nil)
            ?? (body.localizedCaseInsensitiveContains("successfully updated")
                ? "Collection was successfully updated."
                : nil) {
            let parsed = parsedResponse.form ?? form
            return .saved(message: notice, form: parsed)
        }
        if (300...399).contains(status) {
            return .saved(message: form.isNew ? "Collection created." : "Collection updated.", form: form)
        }
        if (200...299).contains(status),
           let parsed = parsedResponse.form,
           !parsed.generalErrors.isEmpty || !parsed.fieldErrors.isEmpty {
            return .invalid(parsed)
        }
        throw AO3CollectionWriteError.unconfirmed
    }

    /// Shared by every collection member/item write in this file except
    /// `submitCollectionForm`, which already does this correctly — error flash
    /// → success flash → bare redirect → `.unconfirmed`. This one used to
    /// accept ANY 2xx/3xx with no recognized error as success, which is exactly
    /// the gap the readings writes had (`AO3WriteActions.swift`, fixed
    /// separately): `submitWrite` follows redirects and keeps the resulting
    /// flash, so a final 200 with neither flash is genuinely ambiguous, not a
    /// success by elimination. Matches `submitCollectionForm`'s own layering
    /// so this file has one rule instead of two.
    private func throwIfCollectionWriteFailed(status: Int, body: String, fallback: String) throws {
        if let error = Self.collectionWriteVerdict(status: status, body: body, fallback: fallback) {
            throw error
        }
    }

    /// Pure, static, and internal (not `private`) so it is unit-testable
    /// without a network call — same seam this codebase used to fix the
    /// identical gap in `AO3WriteActions.readingsWriteResult`. Returns the
    /// error to throw, or nil for a confirmed success.
    static func collectionWriteVerdict(
        status: Int, body: String, fallback: String
    ) -> AO3CollectionWriteError? {
        if let error = AO3Client.writeErrorMessage(in: body) {
            return .rejected(error)
        }
        if AO3Client.writeSuccessMessage(in: body) != nil { return nil }
        if (300...399).contains(status) { return nil }
        guard (200...299).contains(status) else {
            return .rejected(fallback)
        }
        return .unconfirmed
    }
}

private nonisolated struct CollectionFormResponseParse: Sendable {
    let error: String?
    let notice: String?
    let form: AO3CollectionForm?
}
