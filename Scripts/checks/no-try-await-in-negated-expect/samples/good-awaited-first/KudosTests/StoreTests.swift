import Testing
@Test func keeps() async throws {
    let has = try await store.has(1)
    #expect(!has)
    #expect(try await store.isEmpty())
}
