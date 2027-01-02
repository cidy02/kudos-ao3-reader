import Testing
@testable import Kudos

@MainActor
struct EmptyPageCopyTests {
    @Test func everyShelfSaysItsStateAndOneLine() {
        for kind in LibrarySectionKind.allCases {
            #expect(!kind.emptyTitle.isEmpty)
            #expect(kind.emptyTitle != kind.title)
            #expect(!kind.emptyLine.isEmpty)
        }
        #expect(LibrarySectionKind.readingNow.emptyTitle == "Nothing in progress")
        #expect(LibrarySectionKind.collections.emptyTitle == BrowseBoardCopy.emptyCollections)
    }

    @Test func emptyHomeAsksForALogInOnlyWhenSignedOut() {
        #expect(HomeEmptyShelf.note(isLoggedIn: false).contains("Log in"))
        #expect(!HomeEmptyShelf.note(isLoggedIn: true).contains("Log in"))
    }
}
