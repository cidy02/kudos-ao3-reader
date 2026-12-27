#if os(iOS)
import SwiftUI
import Testing
@testable import Kudos

/// One of each remaining kind of screen, hosted: a challenge form, tag suggestions and
/// Browse. The account lists are `AccountWorksScreenTests`. Each fails when its screen
/// stops handing its skeleton to what loaded.
@MainActor
struct LoadingScreenHandoffTests {
    @Test func aChallengeForm() async throws {
        try await HandoffScreenHost.expectHandoff(of: "Sign-up") { answers in
            NavigationStack { ChallengeTestScreen.signUp.view(answers: answers) }
        }
    }

    @Test func tagSuggestions() async throws {
        try await HandoffScreenHost.expectHandoff(of: "popular tags") { answers in
            var picker = TagPickerView(
                title: "Characters", kind: .character,
                included: .constant([]), excluded: .constant([]), fandomContext: ["Dune"]
            )
            picker.fetchPopular = { _ in try await answers.next { [$0] } }
            return picker
        }
    }

    @Test func browse() async throws {
        try await HandoffScreenHost.expectHandoff(of: "categories") { answers in
            var browse = MediaBrowserView { _, _ in }
            browse.fetchCategories = {
                try await answers.next {
                    [AO3MediaCategory(name: $0, fandoms: [AO3Fandom(name: "Dune", workCount: 200)])]
                }
            }
            return NavigationStack { browse }
        }
    }
}
#endif
