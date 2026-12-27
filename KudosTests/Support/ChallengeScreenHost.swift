#if os(iOS)
import SwiftUI
import Testing
@testable import Kudos

/// The challenge screens that read AO3 through `ChallengeBoardLoad.load`, each hosted as
/// the app shows it and answered from memory. Nothing here contacts AO3.
enum ChallengeTestScreen: CaseIterable {
    case signUp, signUps, hub, maintainers, settingsEdit

    @MainActor
    func view(answers: ChallengeAnswers) -> AnyView {
        switch self {
        case .signUp:
            var screen = ChallengeSignUpView(collectionSlug: "exchange", collectionTitle: "Winter Exchange")
            screen.fetchForm = { try await answers.next { Self.signUpForm(fandom: $0) } }
            return AnyView(screen)
        case .signUps:
            var screen = ChallengeSignUpsView(collectionSlug: "exchange", collectionTitle: "Winter Exchange")
            screen.fetchAnswer = {
                let word = try await answers.next { $0 }
                var pages = AO3LoadMorePages<AO3ChallengeSignUp>()
                try await pages.loadNext { _ in
                    ([AO3ChallengeSignUp(id: 1, collectionSlug: "exchange", pseud: word)], 1)
                }
                return ChallengeSignUpsView.LoadAnswer(pages: pages)
            }
            return AnyView(screen)
        case .hub:
            var screen = ChallengeSettingsView(
                collectionSlug: "exchange", collectionTitle: "Winter Exchange", viewerIsOwner: true
            )
            screen.fetchAnswer = {
                try await answers.next {
                    ChallengeSettingsView.LoadAnswer(
                        form: Self.settingsForm(closes: $0), signUpTotal: 3, matchedCount: 1, unmatchedCount: 1
                    )
                }
            }
            return AnyView(screen)
        case .maintainers:
            var screen = CollectionMaintainersView(collectionSlug: "exchange", collectionTitle: "Winter Exchange")
            screen.fetchParticipants = {
                try await answers.next {
                    [AO3CollectionParticipant(id: 1, collectionSlug: "exchange", pseud: $0, role: .owner)]
                }
            }
            return AnyView(screen)
        case .settingsEdit:
            var screen = ChallengeSettingsEditView(
                collectionSlug: "exchange", collectionTitle: "Winter Exchange", viewerIsOwner: true
            )
            screen.fetchAnswer = {
                try await answers.next {
                    ChallengeSettingsEditView.LoadAnswer(
                        form: Self.settingsForm(closes: $0), collectionForm: .blank
                    )
                }
            }
            return AnyView(screen)
        }
    }

    static func signUpForm(fandom: String, notes: String = "") -> AO3ChallengeSignUpForm {
        AO3ChallengeSignUpForm(
            actionURL: AO3ChallengeURL.newSignUp(slug: "exchange"), csrfToken: "token",
            collectionSlug: "exchange", pseudID: "1",
            requests: [AO3ChallengePrompt(id: 1, kind: .request, promptText: notes, fandoms: [fandom])],
            offers: []
        )
    }

    /// `closes` is a date AO3 worded in a way Kudos can't read, so it is shown as sent.
    static func settingsForm(closes: String) -> AO3ChallengeSettingsForm {
        var settings = AO3ChallengeSettings(collectionSlug: "exchange", kind: .giftExchange)
        settings.signupOpen = true
        settings.signupsCloseAt = AO3ChallengeInstant(wireString: closes)
        return AO3ChallengeSettingsForm(
            actionURL: AO3ChallengeURL.giftExchangeEdit(slug: "exchange"), csrfToken: "token",
            kind: .giftExchange, collectionSlug: "exchange", settings: settings
        )
    }
}

/// Answers a screen's loads and counts them. What it says names the account that asked.
@MainActor
final class ChallengeAnswers {
    static let alice = "Elmwood"
    static let bob = "Birchwood"

    let auth: AO3AuthService
    private(set) var requests = 0
    private(set) var waiting = 0
    /// How many loads, from now on, fail.
    var failures = 0
    /// Loads that start while this is set wait for `release()`.
    var isHeld = false
    /// A load that is held is held by AO3's pacing.
    var isPaced = false
    /// What the next answer says, in place of the account's own word.
    var word: String?
    private var releases = 0

    init(auth: AO3AuthService) { self.auth = auth }

    func release() {
        isHeld = false
        releases += 1
    }

    func next<Answer>(_ answer: (String) throws -> Answer) async throws -> Answer {
        requests += 1
        let said = word ?? (auth.username == "bob" ? Self.bob : Self.alice)
        let fails = failures > 0
        if fails { failures -= 1 }
        if isHeld {
            let mine = releases
            waiting += 1
            // What `AO3Client.pace()` does with the token its request carries.
            let token = AO3PacingWaitScope.tokenID
            if isPaced { AO3PacingWaitHub.shared.beginHold(token) }
            let held = isPaced
            defer { if held { AO3PacingWaitHub.shared.endHold(token) } }
            // Outside the caller's task: a cancelled request's answer can still arrive.
            while releases == mine { await Task.detached { try? await Task.sleep(for: .milliseconds(10)) }.value }
            waiting -= 1
        }
        if fails { throw AO3Error.notFound }
        return try answer(said)
    }

    func reaches(_ total: Int) async {
        for _ in 0..<150 where requests < total { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func isEmptied() async {
        for _ in 0..<150 where waiting > 0 { try? await Task.sleep(for: .milliseconds(20)) }
        // The answer is in; give the screen its turn with it.
        try? await Task.sleep(for: .milliseconds(200))
    }
}

extension AO3AuthService {
    static func signedInAsAlice() async throws -> AO3AuthService {
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            sessionHintStore: MemoryAO3SessionHintStore(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "alice", password: "fixture")
        try #require(auth.isLoggedIn)
        return auth
    }
}

extension SweepWindow {
    func views<Found: UIView>(_ type: Found.Type) -> [Found] {
        func search(_ view: UIView) -> [Found] {
            [view as? Found].compactMap(\.self) + view.subviews.flatMap(search)
        }
        return search(window)
    }

    /// What the list's pull to refresh sends.
    func pullToRefresh() throws {
        let control = try #require(views(UIScrollView.self).lazy.compactMap(\.refreshControl).first)
        control.beginRefreshing()
        control.sendActions(for: .valueChanged)
    }
}

/// One challenge screen in a window, signed in as alice.
@MainActor
struct ChallengeScreenHost {
    let window: SweepWindow
    let answers: ChallengeAnswers
    let fixture: ConcealedWorkSweepFixture

    var auth: AO3AuthService { answers.auth }

    init(
        _ screen: ChallengeTestScreen,
        decorate: (AnyView) -> AnyView = { $0 },
        prepare: (ChallengeAnswers) -> Void = { _ in }
    ) async throws {
        let auth = try await AO3AuthService.signedInAsAlice()
        answers = ChallengeAnswers(auth: auth)
        prepare(answers)
        fixture = try ConcealedWorkSweepFixture(screen: .waiting)
        let page = decorate(screen.view(answers: answers))
        window = try SweepWindow(root: fixture.root(hosting: NavigationStack { page }.environment(auth)))
    }

    func switchToBob() async throws {
        await auth.logout()
        try await Task.sleep(for: .milliseconds(100))
        await auth.login(username: "bob", password: "fixture")
        try #require(auth.username == "bob")
    }

    /// What the list's pull to refresh sends.
    func pullToRefresh() throws {
        try window.pullToRefresh()
    }

    /// Types into the first text editor on the page, as the keyboard does.
    func type(_ text: String) throws {
        try #require(window.views(UITextView.self).first { $0.isEditable }).insertText(text)
    }

    func close() {
        answers.release()
        window.close()
        fixture.cleanUp()
    }
}
#endif
