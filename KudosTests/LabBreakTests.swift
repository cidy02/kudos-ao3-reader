import Testing

@Test func labBreak() async throws {
    #expect(!(try await labAnswer()))
}

func labAnswer() async throws -> Bool { false }
