#if os(iOS)
import SwiftUI
import Testing
@testable import Kudos

/// A screen in a window as the app shows it, signed in as alice, with its reads of AO3
/// answered from memory. Nothing here contacts AO3.
@MainActor
struct HandoffScreenHost {
    let window: SweepWindow
    let answers: ChallengeAnswers
    let fixture: ConcealedWorkSweepFixture
    private let heard: Heard

    var heardTexts: [String] { heard.texts }

    /// What the handoffs would have VoiceOver say.
    @MainActor
    private final class Heard {
        var texts: [String] = []
    }

    init(
        size: DynamicTypeSize = .large,
        prepare: (ChallengeAnswers) -> Void = { _ in },
        screen: (ChallengeAnswers) -> some View
    ) async throws {
        let auth = try await AO3AuthService.signedInAsAlice()
        let answers = ChallengeAnswers(auth: auth)
        prepare(answers)
        let heard = Heard()
        let fixture = try ConcealedWorkSweepFixture(screen: .waiting)
        let page = screen(answers)
            .environment(auth)
            .environment(\.loadingHandoffAnnouncer) { heard.texts.append($0) }
            .dynamicTypeSize(size)
        window = try SweepWindow(root: fixture.root(hosting: page))
        self.answers = answers
        self.fixture = fixture
        self.heard = heard
    }

    /// The first load, from the skeleton to the rows. While AO3 holds the request the
    /// skeleton's first line says so. Then what loaded takes its place, and VoiceOver
    /// hears that it did. A screen that stops using the handoff does none of the three.
    static func expectHandoff(
        of section: String, size: DynamicTypeSize = .large, screen: (ChallengeAnswers) -> some View
    ) async throws {
        let host = try await HandoffScreenHost(size: size, prepare: {
            $0.isHeld = true
            $0.isPaced = true
        }, screen: screen)
        defer { host.close() }

        let waiting = "Loading \(section). Waiting on AO3."
        #expect(try await host.window.read(until: waiting, attempts: 40).contains(waiting))
        // The line fades in after VoiceOver has it, so wait for it to be drawn.
        var skeleton = try await host.window.read(until: "Waiting on AO3…")
        for _ in 0..<20 where !skeleton.paint.contains(where: { $0.contains("Waiting on") }) {
            skeleton = try await host.window.read(until: "Waiting on AO3…")
        }
        #expect(skeleton.paint.contains { $0.contains("Waiting on") }, "\(skeleton.paint)")
        #expect(!skeleton.contains(ChallengeAnswers.alice))
        #expect(host.heard.texts.isEmpty)

        host.answers.release()
        await host.answers.isEmptied()
        let page = try await host.window.read(until: ChallengeAnswers.alice, attempts: 40)
        #expect(page.contains(ChallengeAnswers.alice))
        #expect(!page.accessibility.contains { $0.hasPrefix("Loading ") })
        #expect(host.heard.texts == ["\(section) loaded"])
        #expect(host.answers.requests == 1)
    }

    func close() {
        answers.release()
        window.close()
        fixture.cleanUp()
    }
}
#endif
