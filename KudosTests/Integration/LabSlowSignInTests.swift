import Testing
@testable import Kudos

extension IntegrationSuites {
    @MainActor
    struct LabSlowSignInTests {
        @Test(arguments: 1 ... 3) func theSameWebViewAgain(_: Int) async throws {
            try await journey { phone in
                try await FakeAO3.go(wrong: .slow, at: "/users/login", times: 1, seconds: 40)
                let auth = phone.authService()
                await auth.restoreSession()
                await auth.login(username: FakeAO3.reader.name, password: FakeAO3.reader.password)
                #expect(auth.status == .usingFallback)
                auth.cancelLogin()
                let start = ContinuousClock.now
                await auth.login(username: FakeAO3.reader.name, password: FakeAO3.reader.password)
                #expect(auth.status == .signedIn(username: FakeAO3.reader.name), "after \(ContinuousClock.now - start)")
            }
        }

        @Test(arguments: 1 ... 3) func aWebViewOfItsOwn(_: Int) async throws {
            try await journey { phone in
                try await FakeAO3.go(wrong: .slow, at: "/users/login", times: 1, seconds: 40)
                _ = try await phone.signedIn()
            }
        }
    }
}
