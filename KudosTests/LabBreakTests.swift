import Testing

struct LabBreakTests {
    @Test(.disabled("planted")) func skippedAndNotOnTheList() {}

    @Test func knownIssueAndNotOnTheList() {
        withKnownIssue("planted") { Issue.record("planted") }
    }

    @Test func theProcessDies() {
        if !CommandLine.arguments.isEmpty { fatalError("planted") }
    }

    @Test func aNewWarning() {
        var neverChanged = 1
        #expect(neverChanged == 1)
    }
}
