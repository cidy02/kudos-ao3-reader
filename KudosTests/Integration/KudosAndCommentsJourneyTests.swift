import Foundation
import Testing
@testable import Kudos

extension IntegrationSuites {
    /// What a signed-in reader leaves on AO3. Each test asks the made-up AO3
    /// what it holds afterwards, because the app saying "posted" is not proof.
    @MainActor
    struct KudosAndCommentsJourneyTests {
        private typealias Work = FakeAO3.Work

        private static let text = "I read this twice, it's that good: 5 < 6 & “naïve” is fine."
            + "\n\nThe lamp 🏮 stays with me."

        // MARK: Kudos

        /// Kudos count once. The second tap is told so, and the work's page knows this reader's heart.
        @Test func kudosAreLeftOnce() async throws {
            try await journey { phone in
                let auth = try await phone.signedIn()
                #expect(try await auth.giveKudos(workID: Work.short, using: phone.client) == "Kudos left.")
                #expect(try await FakeAO3.work(Work.short).kudos == [FakeAO3.reader.name])

                let again = try await auth.giveKudos(workID: Work.short, using: phone.client)
                #expect(again == "You've already left kudos here.")
                #expect(try await FakeAO3.work(Work.short).kudos == [FakeAO3.reader.name])

                let page = try await phone.client.workMetadata(
                    workID: Work.short, request: auth.authenticatedRequest(), currentUsername: auth.username
                )
                #expect(page.kudosGivenByCurrentUser)
                #expect(page.kudos == 12)

                // An adult work's notice does not stand in the way.
                #expect(try await auth.giveKudos(workID: Work.adult, using: phone.client) == "Kudos left.")
                #expect(try await FakeAO3.work(Work.adult).kudos == [FakeAO3.reader.name])
            }
        }

        /// Without a session nothing is sent in anybody's name.
        @Test func aGuestSendsNothing() async throws {
            try await journey { phone in
                let auth = phone.authService()
                await auth.restoreSession()
                await #expect(throws: AO3WriteError.notSignedIn) {
                    try await auth.giveKudos(workID: Work.short, using: phone.client)
                }
                await #expect(throws: AO3WriteError.notSignedIn) { try await post(Self.text, as: auth, on: phone) }
                let sent = try await FakeAO3.requests("POST")
                #expect(sent.isEmpty)
            }
        }

        // MARK: Comments

        /// A comment arrives word for word, once, under the reader's name, and is in the thread they see next.
        @Test func aCommentAppearsOnceAsWritten() async throws {
            try await journey { phone in
                let auth = try await phone.signedIn()
                #expect(try await post(Self.text, as: auth, on: phone) == "Comment posted.")

                let stored = try await FakeAO3.work(Work.short).comments
                #expect(stored.count == 1)
                #expect(stored.first?.author == FakeAO3.reader.name)
                #expect(stored.first?.pseud == FakeAO3.reader.name)
                #expect(stored.first?.text.replacingOccurrences(of: "\r\n", with: "\n") == Self.text)

                let page = try await phone.client.commentsPage(
                    workID: Work.short, request: auth.authenticatedRequest()
                )
                #expect(page.comments.map(\.bodyText) == [Self.text])
                #expect(page.comments.first?.author == FakeAO3.reader.name)
                #expect(page.comments.first?.isGuest == false)
            }
        }

        /// The comment goes out under the name the reader chose for posting.
        @Test func theChosenPseudIsTheOneThatPosts() async throws {
            try await journey { phone in
                let auth = try await phone.signedIn(as: FakeAO3.twoNames)
                _ = try await post("First, under the default name.", as: auth, on: phone)
                auth.setPreferredPostingPseudName("night_pen")
                _ = try await post("Then under the other one.", as: auth, on: phone)

                let stored = try await FakeAO3.work(Work.short).comments
                #expect(stored.map(\.pseud) == ["two_pens", "night_pen"])
                #expect(stored.map(\.author) == ["two_pens", "two_pens"])
            }
        }

        /// The line goes dead after AO3 took the comment. It is never sent twice,
        /// and looking at the thread tells the reader that it did arrive.
        @Test func aLostAnswerNeverPostsTwice() async throws {
            try await journey { phone in
                let auth = try await phone.signedIn()
                try await FakeAO3.go(wrong: .loseAnswer, at: "/comments$", method: "POST")
                let sentAt = Date()
                await #expect(throws: (any Error).self) { try await post(Self.text, as: auth, on: phone) }

                #expect(try await FakeAO3.requests("POST", "/works/\(Work.short)/comments").count == 1)
                #expect(try await FakeAO3.work(Work.short).comments.count == 1)
                #expect(try await verify(sentAt: sentAt, as: auth) == .found)
            }
        }

        /// AO3 fails before it took the comment: nothing is retried behind the
        /// reader's back, and the thread says it is not there, so they may send it again.
        @Test func aRefusedCommentIsNotThereAndCanBeSentAgain() async throws {
            try await journey { phone in
                let auth = try await phone.signedIn()
                try await FakeAO3.go(wrong: .error, at: "/comments$", method: "POST")
                let sentAt = Date()
                await #expect(throws: (any Error).self) { try await post(Self.text, as: auth, on: phone) }

                #expect(try await FakeAO3.requests("POST", "/works/\(Work.short)/comments").count == 1)
                #expect(try await FakeAO3.work(Work.short).comments.isEmpty)
                #expect(try await verify(sentAt: sentAt, as: auth) == .absent)

                #expect(try await post(Self.text, as: auth, on: phone) == "Comment posted.")
                #expect(try await FakeAO3.work(Work.short).comments.count == 1)
            }
        }

        /// Where the creator reviews comments first, one that is not in the thread
        /// yet is not called missing, which would invite a second copy.
        @Test func aCommentWaitingForReviewIsNotCalledMissing() async throws {
            try await journey { phone in
                let auth = try await phone.signedIn()
                var mayBeHidden: Bool?
                let sentAt = Date()
                let answer = try await auth.postComment(
                    workID: Work.moderated, content: Self.text, expectedGeneration: auth.sessionGeneration,
                    using: phone.client, onFormPrepared: { mayBeHidden = $0 }
                )
                #expect(answer == "Comment posted.")
                #expect(mayBeHidden == true)
                #expect(try await FakeAO3.work(Work.moderated).comments.count == 1)
                let verdict = try await auth.verifyCommentPosted(
                    context: AO3CommentContext(workID: Work.moderated), body: Self.text, submittedAt: sentAt,
                    commentMayBeHidden: mayBeHidden == true, expectedGeneration: auth.sessionGeneration
                )
                #expect(verdict != .absent)
            }
        }

        // MARK: Helpers

        @discardableResult
        private func post(_ text: String, as auth: AO3AuthService, on phone: Phone) async throws -> String {
            try await auth.postComment(
                workID: Work.short, content: text, expectedGeneration: auth.sessionGeneration, using: phone.client
            )
        }

        private func verify(sentAt: Date, as auth: AO3AuthService) async throws
            -> AO3AuthService.CommentVerification {
            try await auth.verifyCommentPosted(
                context: AO3CommentContext(workID: Work.short), body: Self.text, submittedAt: sentAt,
                expectedGeneration: auth.sessionGeneration
            )
        }
    }
}
