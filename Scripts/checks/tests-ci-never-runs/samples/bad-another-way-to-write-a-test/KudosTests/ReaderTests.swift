import Testing
import XCTest

#if os(macOS)
struct ReaderTests {
    @MainActor @Test("Opens nothing else") func opensNothingElse() {}
}

final class OlderReaderTests: XCTestCase {
    func testOpensNothingElse() {}
}
#endif
