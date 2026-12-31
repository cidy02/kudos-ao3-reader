import Foundation
import Testing
@testable import Kudos

extension IntegrationSuites {
    /// Signing in with the app's own web view, and what is left of it afterwards.
    @MainActor
    struct SignInJourneyTests {
        /// The right password signs the reader in, under their own name, and AO3 agrees.
        @Test func theRightPasswordSignsIn() async throws {
            try await journey { phone in
                let auth = phone.authService()
                await auth.restoreSession()
                #expect(auth.status == .signedOut)

                await auth.login(username: FakeAO3.reader.name, password: FakeAO3.reader.password)

                #expect(auth.status == .signedIn(username: FakeAO3.reader.name), "\(auth.errorMessage ?? "")")
                #expect(auth.errorMessage == nil)
                #expect(try phone.vault.load()?.username == FakeAO3.reader.name)
                let form = try #require(try await FakeAO3.requests("POST", "/users/login").first?.form)
                #expect(form["user[login]"] == FakeAO3.reader.name)
                #expect(try await FakeAO3.requests("POST", "/users/login").count == 1)

                // AO3 knows the session, not just the app.
                await auth.verifySession()
                #expect(isHealthy(auth.sessionHealth), "\(auth.sessionHealth)")
                #expect(try await FakeAO3.requests("GET", "/").last?.signedInAs == FakeAO3.reader.name)
            }
        }

        /// A wrong password says so in AO3's words, keeps nothing, and leaves the next try open.
        @Test func aWrongPasswordIsRefusedAndNothingIsKept() async throws {
            try await journey { phone in
                let auth = phone.authService()
                await auth.restoreSession()

                await auth.login(username: FakeAO3.reader.name, password: "not the password")

                #expect(auth.status == .signedOut)
                #expect(auth.errorMessage?.contains("user name or password you entered is wrong") == true,
                        "\(auth.errorMessage ?? "no message")")
                #expect(try phone.vault.load() == nil)
                #expect(auth.authenticatedRequest() == nil)
                // One wrong try is one try: AO3 locks accounts that keep guessing.
                let tries = try await FakeAO3.requests("POST", "/users/login")
                #expect(tries.count == 1)

                await auth.login(username: FakeAO3.reader.name, password: FakeAO3.reader.password)
                #expect(auth.status == .signedIn(username: FakeAO3.reader.name), "\(auth.errorMessage ?? "")")
            }
        }

        /// Closing and opening the app does not ask for the password again.
        @Test func theSessionSurvivesARelaunch() async throws {
            try await journey { phone in
                _ = try await phone.signedIn()
                let signIns = try await FakeAO3.requests("POST", "/users/login").count

                let relaunched = phone.authService()
                await relaunched.restoreSession()

                #expect(relaunched.status == .signedIn(username: FakeAO3.reader.name))
                #expect(try await FakeAO3.requests("POST", "/users/login").count == signIns)
                await relaunched.verifySession()
                #expect(isHealthy(relaunched.sessionHealth), "\(relaunched.sessionHealth)")
            }
        }

        /// A session that AO3 ended is noticed, said, and not tried again after a relaunch.
        @Test func aSessionAO3EndedSignsTheReaderOut() async throws {
            try await journey { phone in
                let auth = try await phone.signedIn()
                try await FakeAO3.endSessions()

                await auth.verifySession()

                #expect(auth.status == .signedOut)
                #expect(auth.sessionHealth == .expired)
                #expect(auth.noticeMessage?.isEmpty == false)
                let relaunched = phone.authService()
                await relaunched.restoreSession()
                #expect(relaunched.status == .signedOut)
            }
        }

        /// AO3 being down is not the reader being signed out.
        @Test func maintenanceDoesNotSignTheReaderOut() async throws {
            try await journey { phone in
                let auth = try await phone.signedIn()
                try await FakeAO3.go(wrong: .maintenance, at: ".", times: 3)

                await auth.verifySession()

                #expect(auth.isLoggedIn)
                #expect(!isHealthy(auth.sessionHealth), "\(auth.sessionHealth)")
                #expect(try phone.vault.load()?.username == FakeAO3.reader.name)
            }
        }

        /// Signing out leaves no session on the phone, in the web view or after a relaunch.
        @Test func signingOutLeavesNothingBehind() async throws {
            try await journey { phone in
                let auth = try await phone.signedIn()

                await auth.logout()

                #expect(auth.status == .signedOut)
                #expect(try phone.vault.load() == nil)
                #expect(await AO3CookieBridge.captureAO3Cookies().isEmpty)
                #expect(auth.authenticatedRequest() == nil)
                let relaunched = phone.authService()
                await relaunched.restoreSession()
                #expect(relaunched.status == .signedOut)
                #expect(!relaunched.isLoggedIn)
            }
        }

        private func isHealthy(_ health: AO3SessionHealth) -> Bool {
            if case .healthy = health { return true }
            return false
        }
    }
}
