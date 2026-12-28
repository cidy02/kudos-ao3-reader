import Testing

struct ReaderTests {
    #if canImport(UIKit) && !os(macOS)
    @Test func runs() {}
    #else
    @Test func never() {}
    #endif
}
