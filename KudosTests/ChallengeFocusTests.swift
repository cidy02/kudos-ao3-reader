#if os(iOS)
import SwiftUI
import Testing
@testable import Kudos

/// VoiceOver was on a challenge screen's skeleton when the load ended. It goes to the
/// first real row, or to the failure card, and nothing is announced over it. VoiceOver is
/// off in a test, so these read where the screen sends the focus, not where it lands.
@MainActor
struct ChallengeFocusTests {
    @Test(arguments: ChallengeTestScreen.allCases)
    func theFocusGoesToTheFirstRow(screen: ChallengeTestScreen) async throws {
        let firstRow = switch screen {
        case .signUp: "Request 1"
        case .signUps: ChallengeAnswers.alice
        case .hub: "Items"
        case .maintainers: "Maintainers"
        case .settingsEdit: "Schedule"
        }
        try await expectFocus(on: firstRow, afterLoading: screen, fails: false)
    }

    @Test(arguments: ChallengeTestScreen.allCases)
    func theFocusGoesToTheFailureCard(screen: ChallengeTestScreen) async throws {
        try await expectFocus(on: "Try Again", afterLoading: screen, fails: true)
    }

    private func expectFocus(
        on label: String, afterLoading screen: ChallengeTestScreen, fails: Bool
    ) async throws {
        let log = Log()
        let host = try await HandoffScreenHost(prepare: {
            $0.isHeld = true
            $0.failures = fails ? 1 : 0
        }, screen: { answers in
            NavigationStack {
                screen.view(answers: answers).environment(\.loadingFocusObserver) { log.frames.append($0) }
            }
        })
        defer { host.close() }
        await host.answers.reaches(1)
        // Past the skeleton's own show delay.
        try await Task.sleep(for: .milliseconds(500))
        #expect(log.frames.isEmpty)

        host.answers.release()
        await host.answers.isEmptied()
        let page = try await host.window.read(until: label, attempts: 40)
        try await Task.sleep(for: .milliseconds(300))
        let focus = try #require(log.frames.last, "The focus was sent nowhere")
        let rows = page.named.filter { $0.key.hasPrefix(label) }.values.joined().map(\.accessibilityFrame)
        func holds(_ outer: CGRect, _ inner: CGRect) -> Bool { outer.contains(CGPoint(x: inner.midX, y: inner.midY)) }
        // A row's element takes in its list inset, and a card holds its button: either way round.
        #expect(
            rows.contains { holds($0, focus) || holds(focus, $0) },
            "Sent to \(focus), and \(label) is at \(Array(rows))"
        )
        #expect(host.heardTexts.isEmpty)
    }

    @MainActor
    private final class Log {
        var frames: [CGRect] = []
    }
}
#endif
