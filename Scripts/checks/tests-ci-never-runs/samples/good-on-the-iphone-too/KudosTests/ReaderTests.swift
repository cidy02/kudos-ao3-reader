import Testing

#if os(iOS) || os(macOS)
struct ReaderTests {
    #if os(macOS)
    let window = 1
    #elseif DEBUG // the usual
    @Test func runs() {}
    #endif
    @Test func runsToo() {}
}
#endif
