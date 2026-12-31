import SwiftUI

/// Where one work's kudos stands for the reader looking at it (owner-approved, Dec 22): the
/// heart fills on the tap, and only AO3's answer makes it count.
nonisolated enum KudosPhase: Equatable, Sendable {
    case notGiven
    /// Sent, not answered. The heart is filled, but nothing says "given" yet.
    case pending
    case given
    /// AO3 or the network said no; the message is what the reader is told.
    case failed(String)

    var isFilled: Bool { self == .pending || self == .given }

    var failureMessage: String? {
        if case let .failed(message) = self { message } else { nil }
    }

    /// Short title under or beside a heart button.
    var title: String {
        switch self {
        case .notGiven, .pending: "Kudos"
        case .given: "Kudos Given"
        case .failed: "Try Again"
        }
    }

    /// The full title, and what VoiceOver reads.
    var actionLabel: String {
        switch self {
        case .notGiven: "Give Kudos"
        case .pending: "Sending kudos"
        case .given: "Kudos Given"
        case .failed: "Kudos not sent, try again"
        }
    }
}

/// Every kudos this app session has sent, by work. One for the whole app rather than one per
/// screen: Work Detail and the reader opened from it show the same heart, and leaving a screen
/// while AO3 answers neither loses the answer nor lets a second tap send again. In memory only;
/// `SavedWork.hasGivenKudos` is what lasts, and it is written after AO3 confirms.
@MainActor
@Observable
final class KudosLedger {
    static let shared = KudosLedger()

    private struct Entry {
        /// Tells a retry's entry from the failed one it replaced.
        let id: Int
        /// The sign-in that sent it, told apart across windows: each has an auth service of its
        /// own, and two can count the same `sessionGeneration`.
        let session: String
        let account: String?
        var phase: KudosPhase = .pending
        /// The count on screen when the reader tapped.
        let countBefore: Int?
        /// AO3 took it now, rather than saying it already had one.
        var isNew = false
        /// The count on the work's page, once it has been fetched since the tap.
        var refreshedCount: Int?
    }

    private var entries: [Int: Entry] = [:]
    /// The last count a screen showed, so a confirmation knows what to add one to.
    @ObservationIgnored private var shownCounts: [Int: Int] = [:]
    @ObservationIgnored private var lastEntryID = 0
    /// How long a failed kudos keeps saying so before its heart goes back to plain.
    private let failureLifetime: Duration

    init(failureLifetime: Duration = .seconds(15)) {
        self.failureLifetime = failureLifetime
    }

    /// A heart belongs to the account that tapped it, in every window signed in to it, so
    /// signing out or switching never shows someone else's.
    func phase(workID: Int, auth: AO3AuthService) -> KudosPhase {
        guard let entry = entries[workID], auth.isLoggedIn, entry.account == auth.username
        else { return .notGiven }
        return entry.phase
    }

    /// False when there is nothing to send: one is on its way, or already given.
    func begin(workID: Int, auth: AO3AuthService, savedCount: Int? = nil) -> Bool {
        guard !phase(workID: workID, auth: auth).isFilled else { return false }
        lastEntryID += 1
        entries[workID] = Entry(
            id: lastEntryID, session: auth.writeSessionStamp, account: auth.username,
            countBefore: shownCounts[workID] ?? savedCount
        )
        return true
    }

    func confirm(workID: Int, session: String, isNew: Bool) {
        update(workID, session) {
            $0.phase = .given
            $0.isNew = isNew
        }
    }

    /// The failure shows on every screen for a while, then the heart is plain again.
    func fail(workID: Int, session: String, message: String) {
        guard let id = entries[workID]?.id else { return }
        update(workID, session) { $0.phase = .failed(message) }
        let lifetime = failureLifetime
        Task {
            try? await Task.sleep(for: lifetime)
            guard let entry = self.entries[workID], entry.id == id,
                  entry.phase.failureMessage != nil else { return }
            self.entries[workID] = nil
        }
    }

    /// Ends a request that finished without an answer (cancelled, or the session went away).
    func dropPending(workID: Int, session: String) {
        guard let entry = entries[workID], entry.session == session, entry.phase == .pending else { return }
        entries[workID] = nil
    }

    private func update(_ workID: Int, _ session: String, _ change: (inout Entry) -> Void) {
        // An older session's answer must not touch the heart that replaced it.
        guard var entry = entries[workID], entry.session == session, entry.phase == .pending else { return }
        change(&entry)
        entries[workID] = entry
    }

    func noteShownCount(_ count: Int?, workID: Int) {
        shownCounts[workID] = count
    }

    /// AO3's work page has just brought a count. From then on nothing is added to it, whether or
    /// not AO3 had answered the kudos yet: the page may already hold it, and must not count twice.
    func noteRefreshed(_ count: Int, workID: Int) {
        entries[workID]?.refreshedCount = count
    }

    /// `fetched`, plus the reader's own kudos until the work's page is fetched again. A card that
    /// did not get that page itself, and still holds an older listing's count, shows the page's.
    func count(fetched: Int?, workID: Int) -> Int? {
        guard let fetched, let entry = entries[workID], entry.isNew else { return fetched }
        if let refreshed = entry.refreshedCount { return max(fetched, refreshed) }
        guard let before = entry.countBefore else { return fetched }
        return max(fetched, before + 1)
    }
}

/// The kudos heart, wherever the app draws one: an outline, a filled heart that pulses while AO3
/// answers, and one bounce when AO3 confirms. Native symbol effects only. Under Reduce Motion the
/// pending heart is dimmed instead and nothing moves. Font and colour come from the caller.
struct KudosHeart: View {
    let phase: KudosPhase

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blooms = 0

    var body: some View {
        Image(systemName: phase.isFilled ? "heart.fill" : "heart")
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.pulse, options: .repeating, isActive: phase == .pending && !reduceMotion)
            .symbolEffect(.bounce.up, value: blooms)
            .opacity(phase == .pending && reduceMotion ? 0.6 : 1)
            .animation(unlessReduced: .snappy, value: phase.isFilled)
            .onChange(of: phase) { old, new in
                if Self.blooms(from: old, to: new), !reduceMotion { blooms += 1 }
            }
            .accessibilityHidden(true)
    }

    /// Only AO3's answer to a tap: a synced or already-saved kudos just shows filled.
    static func blooms(from old: KudosPhase, to new: KudosPhase) -> Bool {
        old == .pending && new == .given
    }
}
