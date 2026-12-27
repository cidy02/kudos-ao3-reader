import Foundation
@testable import Kudos
import Testing

@MainActor
struct ReaderOpeningFadeTests {
    /// Only the value. That both readers use it, for page and position controls together, is
    /// checked by eye in the simulator.
    @Test func theOpeningFadeLastsAsLongAsTheSkeletonHandoff() {
        #expect(ReaderOpeningFade.duration(reduceMotion: false) == 0.180)
        #expect(ReaderOpeningFade.duration(reduceMotion: true) == 0.150)
    }

    #if os(macOS)
    /// The legacy reader's skeleton leaves on this flag: a chapter that cannot load must raise it.
    @Test func aChapterThatCannotLoadStillUncoversTheReader() async throws {
        let controller = ReaderController()
        controller.layoutTimeout = .seconds(120) // the failure itself must lift it, not the timeout
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())/none.xhtml")
        #expect(!controller.hasLaidOutPage)
        controller.load(missing, readAccess: missing.deletingLastPathComponent(), landOnLast: false)
        for _ in 0 ..< 100 where !controller.hasLaidOutPage {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.hasLaidOutPage)
    }
    #endif
}
