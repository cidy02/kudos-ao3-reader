import Testing
@Test func loses() async throws {
    #expect(!try await store.has(1))
}
