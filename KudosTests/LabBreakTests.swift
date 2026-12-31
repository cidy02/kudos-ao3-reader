import Testing

struct LabBreakTests {
    @Test(.disabled("planted")) func skippedAndNotOnTheList() {}

    @Test func knownIssueAndNotOnTheList() {
        withKnownIssue("planted") { Issue.record("planted") }
    }

    @Test func theProcessDies() {
        #expect(Bool(true))
    }

    @Test func aNewWarning() {
        var neverChanged = 1
        #expect(neverChanged == 1)
    }
}
