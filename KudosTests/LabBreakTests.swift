import Testing

struct LabBreakTests {
    @Test func theProcessDies() {
        if !CommandLine.arguments.isEmpty { fatalError("planted") }
    }
}
