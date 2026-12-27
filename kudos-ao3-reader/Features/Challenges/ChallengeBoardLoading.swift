import SwiftUI

// How `ChallengeBoardLoadingSkeleton` arrives and leaves, once for every challenge
// screen. The timing is `LoadingHandoff`'s. A challenge screen keeps its real header in
// the list while the rest loads, and what lands is rows of every shape, so the skeleton
// is one row on the way in and a copy lying over the list, where that row was, on the
// way out.

/// What a challenge screen's session task does before it touches AO3.
enum ChallengeBoardSessionStep: Equatable {
    /// This signed-in generation has not loaded. Drop the previous one first.
    case reload
    /// This generation is already on screen. Appearing again must not refetch.
    case keep
    /// Signed out. Drop the previous account and say so.
    case signedOut(String)

    /// What `authenticatedRequest` throws when there is no session. A one-frame
    /// card and the load that follows it say the same sentence.
    static var needsSignIn: String {
        AO3AuthenticatedRequestError.notAuthenticated.errorDescription
            ?? "Log in to AO3 before using this feature."
    }
}

/// What `ChallengeBoardLoadSections` puts under the header.
enum ChallengeBoardPresentation: Equatable {
    /// Nothing loaded yet, including the moment before the skeleton appears.
    case skeleton
    /// The first read failed, so there are no rows to keep.
    case failure(String)
    /// Rows, or this screen's empty state, are on screen. A failed refresh names itself.
    case content(refreshFailure: String?)
}

/// How far a challenge screen's AO3 read has got.
enum ChallengeBoardPhase: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
}

/// One read of AO3, from the moment it starts. Its answer counts only while the same
/// session is signed in and no later read, or another account, has taken its place.
@MainActor
struct ChallengeBoardTurn {
    fileprivate let board: ChallengeBoardLoad
    fileprivate let auth: AO3AuthService
    fileprivate let number: Int
    fileprivate let session: Int

    var isCurrent: Bool {
        board.loadNumber == number && auth.isLoggedIn && auth.sessionGeneration == session
    }

    /// Between two requests of one read, so a read that no longer counts asks AO3 for
    /// nothing more, and never as the next account. Outside `try?`.
    func check() throws {
        guard isCurrent else { throw CancellationError() }
    }
}

/// An editable form as it was when a refresh began. The refresh's copy takes its place
/// only if the reader changed nothing before or since, and nothing was saved since.
/// Otherwise the copy is dropped: what the reader typed is worth more than what AO3 has.
struct ChallengeFormSnapshot<Form: Equatable> {
    private let started: Form?
    private let wasUntouched: Bool

    /// `loaded` is the form as AO3 last gave it, before any edit.
    init(form: Form?, loaded: Form?) {
        started = form
        wasUntouched = form == loaded
    }

    func takesAnswer(form: Form?, loaded: Form?) -> Bool {
        guard let form else { return true }
        return wasUntouched && form == started && loaded == started
    }
}

/// Kudos' own messages about a form are not the reader's edits.
extension AO3ChallengeSignUpForm {
    var withoutMessages: Self {
        var form = self
        form.fieldErrors = [:]
        form.generalErrors = []
        return form
    }
}

extension AO3ChallengeSettingsForm {
    var withoutMessages: Self {
        var form = self
        form.fieldErrors = [:]
        form.generalErrors = []
        return form
    }
}

/// One challenge screen's load: its phase, whether it has something to show, and its
/// skeleton. The screen keeps one in `@State` and reads AO3 through `load(for:read:store:)`.
@MainActor
@Observable
final class ChallengeBoardLoad {
    /// "Assignments": what VoiceOver hears is loading.
    let sectionName: String
    let style: ChallengeBoardLoadingSkeleton.Style
    let pacingWait = AO3PacingWaitToken()

    var phase: ChallengeBoardPhase = .idle {
        didSet { if phase == .loaded { hasContent = true } }
    }

    /// Something loaded and is on screen. A refresh keeps it there, failed or not.
    private(set) var hasContent = false
    private(set) var handoff = LoadingHandoffModel()
    /// The session whose answer, or failure, is on screen. Nil has loaded none.
    private(set) var loadedSession: Int?
    @ObservationIgnored fileprivate var loadNumber = 0
    /// Where the skeleton row is, in the list. The copy that fades out lies there.
    fileprivate var skeletonFrame: CGRect?

    init(_ sectionName: String, style: ChallengeBoardLoadingSkeleton.Style) {
        self.sectionName = sectionName
        self.style = style
    }

    /// Idle is a load that is about to start, not an empty page.
    var handoffPhase: LoadingHandoffPhase {
        if hasContent { return .loaded }
        if case .failed = phase { return .failed }
        return .loading
    }

    /// The message when nothing could be shown.
    var failure: String? {
        guard !hasContent, case let .failed(message) = phase else { return nil }
        return message
    }

    /// The message when what is on screen could not be refreshed.
    var refreshFailure: String? {
        guard hasContent, case let .failed(message) = phase else { return nil }
        return message
    }

    /// What the list shows under the header. A refresh of rows already on screen
    /// stays `.content`: the skeleton is only for a screen with nothing yet.
    var presentation: ChallengeBoardPresentation {
        if handoffPhase == .loading { return .skeleton }
        if let message = failure { return .failure(message) }
        return .content(refreshFailure: refreshFailure)
    }

    /// The rows were loaded for this signed-in generation. Nil has loaded none.
    /// A sign-out fails it in the same pass that observes the sign-out, so the
    /// previous account's rows are not drawn while the task catches up.
    static func showsRows(loadedGeneration: Int?, sessionGeneration: Int, isLoggedIn: Bool) -> Bool {
        isLoggedIn && loadedGeneration == sessionGeneration
    }

    /// The load task should run. Signed out does not fetch. A generation that
    /// already loaded does not fetch again just because the screen appeared.
    static func shouldFetch(loadedGeneration: Int?, sessionGeneration: Int, isLoggedIn: Bool) -> Bool {
        isLoggedIn && loadedGeneration != sessionGeneration
    }

    /// What a `.task(id:)` does with the generation it captured. Signed out
    /// never fetches. A generation that already loaded is a reappearance.
    static func sessionStep(
        loadedGeneration: Int?,
        sessionGeneration: Int,
        isLoggedIn: Bool,
        signedOutMessage: String
    ) -> ChallengeBoardSessionStep {
        if !isLoggedIn { return .signedOut(signedOutMessage) }
        if shouldFetch(
            loadedGeneration: loadedGeneration,
            sessionGeneration: sessionGeneration,
            isLoggedIn: true
        ) {
            return .reload
        }
        return .keep
    }

    /// What one list pass draws. Another session's `.content` is not drawn:
    /// signed out is the failure card, and a generation that has not loaded
    /// yet is the skeleton. The task then clears the stored rows.
    static func shown(
        _ presentation: ChallengeBoardPresentation,
        ownsRows: Bool,
        signedOutMessage: String?
    ) -> ChallengeBoardPresentation {
        if let signedOutMessage, case .content = presentation {
            return .failure(signedOutMessage)
        }
        if !ownsRows, case .content = presentation {
            return .skeleton
        }
        return presentation
    }

    /// The stored rows are the signed-in session's own.
    func ownsRows(for auth: AO3AuthService) -> Bool {
        Self.showsRows(
            loadedGeneration: loadedSession,
            sessionGeneration: auth.sessionGeneration,
            isLoggedIn: auth.isLoggedIn
        )
    }

    /// A screen's `.task(id:)`. A reappearance of the same session does not refetch.
    /// Another session, or none, drops what the previous one loaded before anything else.
    func followSession(of auth: AO3AuthService, drop: () -> Void, load: () async -> Void) async {
        switch Self.sessionStep(
            loadedGeneration: loadedSession,
            sessionGeneration: auth.sessionGeneration,
            isLoggedIn: auth.isLoggedIn,
            signedOutMessage: ChallengeBoardSessionStep.needsSignIn
        ) {
        case .keep:
            return
        case let .signedOut(message):
            drop()
            forget()
            phase = .failed(message)
        case .reload:
            drop()
            forget()
            await load()
        }
    }

    /// Every way a load starts: the first one, Try Again, pull to refresh, Load more.
    /// `read` only collects. `store` runs, and the failure shows, only if the session and
    /// this load are still the ones it started with.
    func load<Answer>(
        for auth: AO3AuthService,
        read: (ChallengeBoardTurn) async throws -> Answer,
        store: (Answer) -> Void
    ) async {
        loadNumber += 1
        guard auth.isLoggedIn else {
            phase = .failed(ChallengeBoardSessionStep.needsSignIn)
            return
        }
        let turn = ChallengeBoardTurn(
            board: self, auth: auth, number: loadNumber, session: auth.sessionGeneration
        )
        let before = phase
        phase = .loading
        do {
            let answer = try await pacingWait.scoped { try await read(turn) }
            guard turn.isCurrent else { return }
            store(answer)
            loadedSession = turn.session
            phase = .loaded
        } catch {
            guard turn.isCurrent else { return }
            let message = UserFacingError.message(for: error)
            if Task.isCancelled || error is CancellationError {
                // Left before it answered. Whatever was on screen is still true.
                phase = before != .loading ? before : hasContent ? .loaded : .failed(message)
            } else {
                loadedSession = turn.session
                phase = .failed(message)
            }
        }
    }

    /// For another account: nothing on screen is this one's, and what the last load's
    /// skeleton did must not make the next one fade or speak. A read still out is retired.
    func forget() {
        loadNumber += 1
        loadedSession = nil
        hasContent = false
        phase = .idle
        handoff = handoff.fresh()
    }

    /// Reads AO3 as this screen's own request, for "Waiting on AO3…".
    func paced(_ load: () async -> Void) async {
        await pacingWait.scoped { await load() }
    }
}

/// Everything under a challenge screen's header: its skeleton, its failure card, or its
/// sections. The list it is in takes `challengeBoardLoading(_:)`.
struct ChallengeBoardLoadSections<Content: View, Failure: View>: View {
    let load: ChallengeBoardLoad
    var gutter: CGFloat = SubjectMetrics.accountGutter
    var refreshFailedTitle = "Couldn't refresh"
    /// False when the stored rows belong to another generation. That pass draws
    /// the skeleton, not those rows. The task then clears them.
    var ownsRows = true
    /// Set while signed out. A `.content` pass becomes this failure, so the
    /// previous account's rows are not on screen for even one frame.
    var signedOutMessage: String? = nil
    let retry: () async -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let failure: (String) -> Failure

    /// What this pass draws. The load's own presentation still describes the
    /// stored phase; this one refuses another session's rows.
    private var shown: ChallengeBoardPresentation {
        ChallengeBoardLoad.shown(
            load.presentation,
            ownsRows: ownsRows,
            signedOutMessage: signedOutMessage
        )
    }

    var body: some View {
        if case let .content(message?) = shown {
            Section {
                RefreshFailedNotice(title: refreshFailedTitle, message: message) { Task { await retry() } }
                    .pageBodyRow(top: 8, gutter: gutter)
            }
        }
        switch shown {
        case .skeleton:
            Section {
                LoadingHandoffSkeletonRows(
                    load.handoff, phase: .loading, sectionName: load.sectionName, count: 1
                ) { _ in
                    ChallengeBoardLoadingSkeleton(style: load.style)
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named(ChallengeBoardListSpace.name))
                        } action: { load.skeletonFrame = $0 }
                }
                .pageBodyRow(top: 20, gutter: gutter)
            }
        case let .failure(message):
            Section {
                failure(message)
                    .handoffRow(load.handoff, phase: .failed, index: 0, count: 0) { EmptyView() }
                    .pageBodyRow(top: 14, gutter: gutter)
            }
        case .content:
            // Built here, so a frame of the fade does not build the sections again.
            ChallengeBoardArriving(load: load, content: content())
        }
    }
}

/// Fades in while the skeleton fades out. Also for a header row that needs the load,
/// such as the figures strip.
struct ChallengeBoardArriving<Content: View>: View {
    let load: ChallengeBoardLoad
    let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // `opacity` on a group in a list applies to each of its rows. At 0 a row is out of
    // VoiceOver's reach too.
    var body: some View {
        content.opacity(opacity)
    }

    private var opacity: Double {
        // Asked for only while fading: settled rows do not follow the clock.
        guard load.handoff.stage(for: load.handoffPhase) == .fading else { return 1 }
        return load.handoff.visual(phase: load.handoffPhase, reduceMotion: reduceMotion).contentOpacity
    }
}

private enum ChallengeBoardListSpace {
    static let name = "ChallengeBoardList"
}

/// The skeleton on its way out, where its row was.
private struct ChallengeBoardLeavingSkeleton: View {
    let load: ChallengeBoardLoad

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let handoff = load.handoff
        if handoff.stage(for: load.handoffPhase) == .fading, handoff.skeletonDidShow,
           let frame = load.skeletonFrame {
            ChallengeBoardLoadingSkeleton(style: load.style)
                .environment(\.skeletonPulseSource, handoff)
                .environment(\.skeletonWaitingLine, LoadingHandoffModel.waitingLine(
                    opacity: handoff.waitingAtResolution == true ? 1 : 0,
                    isLeaving: true, reduceMotion: reduceMotion
                ))
                .frame(width: frame.width, height: frame.height, alignment: .top)
                .offset(x: frame.minX, y: frame.minY)
                .opacity(handoff.visual(phase: load.handoffPhase, reduceMotion: reduceMotion).skeletonOpacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct ChallengeBoardLoadingList: ViewModifier {
    let load: ChallengeBoardLoad

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.loadingHandoffAnnouncer) private var announcer

    func body(content: Content) -> some View {
        content
            .coordinateSpace(.named(ChallengeBoardListSpace.name))
            .overlay(alignment: .topLeading) { ChallengeBoardLeavingSkeleton(load: load) }
            .loadingHandoff(
                load.handoff, phase: load.handoffPhase, sectionName: load.sectionName,
                waitingOnAO3: load.pacingWait.isWaiting, refreshWaiting: { load.pacingWait.refresh() }
            )
            // VoiceOver was on the skeleton. The sections that land have no one first
            // row to send it to, so they are announced instead. A failure card takes it.
            .onChange(of: load.handoff.contentFocused) { _, wantsFocus in
                guard wantsFocus, load.handoffPhase != .failed else { return }
                let text = LoadingHandoffState.loadedAnnouncement(
                    sectionName: load.sectionName, resultCount: nil
                )
                if let announcer {
                    announcer(text)
                } else if voiceOver {
                    AccessibilityNotification.Announcement(text).post()
                }
            }
    }
}

extension View {
    /// Runs a challenge screen's skeleton. On the `List`, before its background.
    func challengeBoardLoading(_ load: ChallengeBoardLoad) -> some View {
        modifier(ChallengeBoardLoadingList(load: load))
    }
}
