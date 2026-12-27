#if os(iOS)
import SwiftUI
import Testing
@testable import Kudos

/// `AO3AccountWorksList` as the app shows it, answered from memory.
@MainActor
struct AccountWorksScreenTests {
    nonisolated static let kinds: [AO3AccountWorksList.Kind] = [
        .markedForLater, .bookmarks, .history, .subscriptions, .collection(name: "salt", title: "Salt works")
    ]

    /// The first load is the list's skeleton, and while AO3 holds the request its first
    /// row says so.
    @Test(arguments: kinds)
    func theSkeletonSaysItWaitsAndHandsOverToTheWorks(kind: AO3AccountWorksList.Kind) async throws {
        try await HandoffScreenHost.expectHandoff(of: kind.title) { Self.screen(kind, answers: $0) }
    }

    /// The bars do not grow with the text, so at the largest size the line takes both.
    @Test func theWaitingLineIsDrawnAtTheLargestTextSize() async throws {
        try await HandoffScreenHost.expectHandoff(of: "History", size: .accessibility5) {
            Self.screen(.history, answers: $0)
        }
    }

    private static func screen(_ kind: AO3AccountWorksList.Kind, answers: ChallengeAnswers) -> some View {
        var list = AO3AccountWorksList(kind: kind)
        list.fetchPage = { _ in
            // Complete, so no row asks AO3 for the rest of it.
            try await answers.next { AO3SearchPage(works: [AO3WorkSummary(
                id: 1, title: $0, authors: ["Wren"], fandoms: ["Dune"], rating: "General Audiences",
                warnings: [], categories: ["Gen"], isComplete: true, dateUpdated: "2026-01-02", tags: [],
                summary: "", language: "English", words: 2, chapters: "1/1"
            )], currentPage: 1, totalPages: 1) }
        }
        return NavigationStack { list }
    }
}
#endif
