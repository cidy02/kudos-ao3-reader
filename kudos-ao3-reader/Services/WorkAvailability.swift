import Foundation
import OSLog
import SwiftData

/// Confirms whether a work still exists at its source.
///
/// The point is the Library's **Last Copy** badge. That badge reads
/// `SavedWork.ao3Unavailable`, which before this only got set when a *tag refresh*
/// happened to touch the work — and the tag refresh is skipped whenever a work
/// already has its metadata. So the works most likely to be irreplaceable, the ones
/// imported complete with tags from someone else's export, were exactly the ones
/// never checked. Import now asks the question directly.
///
/// Only AO3 can be asked. There is no native path to fanfiction.net or Wattpad (see
/// `WorkOrigin.supportsLiveLookup`), so for those this records nothing rather than
/// guessing — an unchecked work must not look like a confirmed-present one.
@MainActor
enum WorkAvailability {
    /// Fetches a work's page to prove it exists. Injectable so tests can exercise the
    /// state transitions without a network — the same seam
    /// `ReadingQueueService.preserve` uses for its EPUB download.
    typealias MetadataFetch = @Sendable (Int) async throws -> AO3WorkMetadata

    /// Signed in, the check goes through the user's session: a restricted work
    /// login-walls (or 404s) an anonymous fetch, so an anonymous check could neither
    /// clear its flag nor tell it apart from a deleted one. Signed out, it falls back to
    /// the anonymous fetch the tag refresh already uses.
    private static let liveFetch: MetadataFetch = { workID in
        if let auth = await MainActor.run(body: { AO3AuthWindows.shared.anySignedIn() }) {
            return try await WorkMetadataRefresh.remoteMetadata(workID: workID, auth: auth)
        }
        return try await AO3Client.shared.workMetadata(workID: workID)
    }

    /// The user's own session, for a single work they asked about.
    static var signedInFetch: MetadataFetch { liveFetch }

    /// The check without the user's session, for runs over many works (the
    /// background sweep), so a long run is never made from their account.
    static let anonymousFetch: MetadataFetch = { workID in
        try await AO3Client.shared.workMetadata(workID: workID)
    }

    /// Checks the work and records the answer. Never throws: a work that could not be
    /// checked is left exactly as it was.
    ///
    /// Costs at most one request. When a tag refresh is due it delegates, because that
    /// refresh already fetches this very page and already handles 404 — fetching twice
    /// per import would be rude to AO3 for no new information.
    @discardableResult
    static func verify(
        _ work: SavedWork,
        in context: ModelContext,
        fetchMetadata: MetadataFetch? = nil,
        // Anonymous unless a caller checks one work the user asked about: an import of
        // many files must not check each from their account.
        signedIn: Bool = false
    ) async -> Verdict {
        // The caller fires this as a detached task, so the work can be deleted (or its
        // container torn down in tests) before it runs. Same liveness guard the tag
        // refresh uses.
        guard work.modelContext != nil, !work.isPendingDeletion else { return .unchecked }
        guard let id = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) else {
            // No AO3 identity: nothing to ask, and nothing recorded. A community copy
            // from another site stays "unknown", which is the honest answer.
            return .unchecked
        }
        work.ao3WorkID = id

        if fetchMetadata == nil, work.needsAO3Refresh {
            return await WorkTags.refreshFromAO3(for: work, in: context)
        }

        return await confirm(work, in: context, fetchMetadata: fetchMetadata ?? (signedIn ? nil : anonymousFetch))
    }

    /// What one work-page fetch said. `inconclusive` covers a timeout, a 429, AO3
    /// maintenance or a parse failure; `unchecked` means no request was made (no AO3
    /// identity, or the work went away before the answer came back). `signInOnly`: AO3
    /// answered an anonymous check with its sign-in page, so the work is for registered
    /// users. Nothing is recorded for it either.
    enum Verdict: Equatable {
        case present
        case deleted
        case signInOnly
        case inconclusive
        case unchecked
    }

    /// The one-request check behind `verify`, without its tag-refresh delegation, so
    /// a caller that must act on the answer gets it back.
    ///
    /// T-684: AO3 turned EPUB downloads off on 2026-12-04, and the download now
    /// redirects to `/404` (otwarchive `spec/controllers/downloads_controller_spec.rb`
    /// @212662125, lines 9-22), which `AO3Client` maps to `AO3Error.notFound`. A failed
    /// download is therefore no evidence that the work is gone; Preservation asks the
    /// work page through here before recording anything about availability.
    @discardableResult
    static func confirm(
        _ work: SavedWork,
        in context: ModelContext,
        fetchMetadata: MetadataFetch? = nil
    ) async -> Verdict {
        guard work.modelContext != nil, !work.isPendingDeletion else { return .unchecked }
        guard let id = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) else { return .unchecked }
        work.ao3WorkID = id
        do {
            _ = try await (fetchMetadata ?? liveFetch)(id)
            guard work.modelContext != nil, !work.isPendingDeletion else { return .unchecked }
            record(.present, on: work, in: context)
            return .present
        } catch is CancellationError {
            // A cancelled check proves nothing either way.
            return .unchecked
        } catch AO3Error.notFound {
            guard work.modelContext != nil, !work.isPendingDeletion else { return .unchecked }
            Log.library.info("AO3 no longer has work \(id, privacy: .private(mask: .hash)); marking the local copy as the last one")
            record(.deleted, on: work, in: context)
            return .deleted
        } catch AO3Error.authenticationRequired {
            return .signInOnly
        } catch {
            // A timeout or a parse failure says nothing about whether the work exists,
            // so nothing is recorded — including the timestamp, so a later pass still
            // treats this work as unchecked rather than as verified-present.
            let reason = error.localizedDescription
            Log.library.notice("Availability check for work \(id, privacy: .private(mask: .hash)) was inconclusive: \(reason, privacy: .public)")
            return .inconclusive
        }
    }

    /// How long a confirmed-present answer stands in for a fresh check. The series run
    /// confirms a flagged work and then preserves it; without this the download's 404
    /// would fetch the same page a second time a moment later.
    static let recentCheckWindow: TimeInterval = 10 * 60

    /// True when this work's page was proven present within `recentCheckWindow`.
    static func wasRecentlyConfirmedPresent(_ work: SavedWork, now: Date = Date()) -> Bool {
        guard !work.ao3Unavailable, let checked = work.lastAvailabilityCheck else { return false }
        // A stamp from a fast clock (or another device's) is no recent check.
        let age = now.timeIntervalSince(checked)
        return age >= 0 && age < recentCheckWindow
    }

    enum Outcome {
        case present
        case deleted
    }

    /// Applies an outcome. Kept separate so the reverse transition is impossible to
    /// forget: a work that reappears on AO3 (an author un-hiding it, a temporary
    /// admin block lifted) must lose the flag, or `needsAO3Refresh` keeps returning
    /// false and the work is stuck as "deleted" forever — a one-way trap this had.
    static func record(_ outcome: Outcome, on work: SavedWork, in context: ModelContext) {
        let wasUnavailable = work.ao3Unavailable
        work.ao3Unavailable = outcome == .deleted
        work.lastAvailabilityCheck = Date()
        if wasUnavailable != work.ao3Unavailable {
            work.markModified()
            if outcome == .present {
                Log.library.info("Work \(work.ao3WorkID ?? 0, privacy: .private(mask: .hash)) is back on AO3; clearing the last-copy flag")
            }
        }
        context.saveBestEffort(reason: "Saving the availability check failed")
    }
}
