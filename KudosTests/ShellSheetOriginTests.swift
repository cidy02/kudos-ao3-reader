#if os(iOS)
import Testing
@testable import Kudos

/// Which control a Home or Library sheet closes into.
@MainActor
struct ShellSheetOriginTests {
    @Test func accountGrowsFromTheAvatarOnlyWhenTheAvatarAsked() {
        #expect(AccountSheetOrigin.id(onRail: false, opensRoute: false, homeAtRoot: true) == AccountSheetOrigin.avatar)
        // The Duo rail's avatar is no zoom source.
        #expect(AccountSheetOrigin.id(onRail: true, opensRoute: false, homeAtRoot: true) == nil)
        // A link to a page inside Account.
        #expect(AccountSheetOrigin.id(onRail: false, opensRoute: true, homeAtRoot: true) == nil)
        // Select mode, or a page pushed over Home: no avatar on screen.
        #expect(AccountSheetOrigin.id(onRail: false, opensRoute: false, homeAtRoot: false) == nil)
    }

    @Test func aSheetKeepsTheControlThatAskedUntilTheNextAsk() {
        var ask = SheetAsk()
        #expect(!ask.isPresented)
        #expect(ask.origin == nil)
        ask.ask(from: "menu")
        #expect(ask.isPresented)
        #expect(ask.origin == "menu")
        // It still needs its origin while it closes.
        ask.isPresented = false
        #expect(ask.origin == "menu")
        // A launch route after a tap must not close into the old button.
        ask.ask(from: nil)
        #expect(ask.isPresented)
        #expect(ask.origin == nil)
    }
}
#endif
