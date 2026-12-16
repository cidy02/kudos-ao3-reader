import Foundation

/// One `/works/search` request that looks up a short list of known work ids at
/// once: `(id:N1 OR id:N2 OR …)` with no date filter.
///
/// Cards that a listing left bare (the subscriptions page lists only title, id
/// and author) used to fetch one work page each. A search blurb carries the
/// same fields a card renders (rating, warnings, fandoms, tags, summary,
/// chapters, words, kudos), so one search fills up to `maxWorkIDs` cards.
///
/// The query is the T-660 builder's (`AO3WorkUpdateSearch`) with no
/// `revised_at` clause, so the otwarchive ground truth cited there applies
/// unchanged. It goes out anonymously, exactly like the per-work fetch it
/// replaces, so a restricted work is missing from both and still falls back.
/// Requests are tagged `feature=work-id-search` and ride `getHTML`: paced,
/// coalesced, retried, and stopped by the shared maintenance hold.
extension AO3Client {
    /// Ids per request. AO3 shows 20 works per search page, so a query of at
    /// most 20 ids is always answered by page 1 and never needs a second
    /// request. (Update checks use 25 and read page 2 when it exists.)
    nonisolated static let workIDSearchMaxWorkIDs = 20

    /// URL for one id lookup, or nil for an empty or oversized list.
    nonisolated static func workIDSearchURL(for workIDs: [Int]) -> URL? {
        var seen = Set<Int>()
        let ids = workIDs.filter { $0 > 0 && seen.insert($0).inserted }
        guard !ids.isEmpty, ids.count <= workIDSearchMaxWorkIDs else { return nil }
        return AO3WorkUpdateSearch.searchURL(
            for: AO3WorkUpdateSearch.Batch(workIDs: ids, sinceDate: nil)
        )
    }

    /// The blurbs AO3 returns for these ids. Ids it does not return (restricted,
    /// hidden, deleted, or not yet indexed) are simply absent; the caller asks
    /// each one's own page.
    ///
    /// With `request` (a signed-in request from `AO3AuthService`), the search
    /// goes out with that session's cookies, so it sees what the reader sees;
    /// without it, anonymously.
    func workIDSearchPage(
        for workIDs: [Int],
        request: URLRequest? = nil
    ) async throws -> AO3SearchPage {
        guard let url = Self.workIDSearchURL(for: workIDs) else {
            throw AO3Error.network("Bad work id search URL.")
        }
        try Self.rejectIfUntrusted(url)
        let html: String
        if var request {
            request.url = url
            request.setValue(
                AO3RequestDefaults.userAgent(feature: .workIDSearch),
                forHTTPHeaderField: "User-Agent"
            )
            html = try await authenticatedPageHTML(for: request)
        } else {
            html = try await getHTML(url, feature: .workIDSearch)
        }
        return try Self.parseUpdateSearchPage(html, page: 1)
    }
}
