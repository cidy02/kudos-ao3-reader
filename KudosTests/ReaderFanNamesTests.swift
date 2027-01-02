#if os(iOS)
import Testing
@testable import Kudos

@MainActor struct ReaderFanNamesTests {
    @Test func everyRoundButtonHasAOneWordName() {
        let names = [
            ("readAloud", "Read Aloud"), ("rotationLock", "Lock rotation"), ("original", "Original file"),
            ("kudos", "Give kudos"), ("bookmark", "Bookmark this page"), ("find", "Find in work"),
            ("comments", "Comments"),
        ].map { ReaderPhoneFanMenu.shortName(id: $0.0, label: $0.1) }
        #expect(names == ["Listen", "Rotation", "Original", "Kudos", "Bookmark", "Find", "Comments"])
        #expect(names.allSatisfy { !$0.contains(" ") })
        #expect(ReaderPhoneFanMenu.shortName(id: "readAloud", label: "Stop reading aloud", isActive: true) == "Stop")
    }
}
#endif
