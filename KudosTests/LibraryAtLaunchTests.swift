#if os(iOS)
import SwiftUI
import Testing
@testable import Kudos

@MainActor
@Suite(.serialized)
struct LibraryAtLaunchTests {
    /// The screen says that the library didn't open and why, and its button opens it once that's possible.
    @Test func theReaderCanTryAgain() async throws {
        var full = true
        let library = LibraryAtLaunch {
            if full { throw OlderSavedSearches.StoreError(errorDescription: "No room left") }
            return MyApp.sharedModelContainer
        }
        let host = try SweepWindow(root: AnyView(LibraryGate(library: library) { Text("The shelves") }))
        defer { host.close() }
        let closed = try await host.read(until: "Your Library Didn't Open", alsoContaining: "No room left")
        #expect(closed.contains("Your Library Didn't Open") && closed.contains("No room left"))
        #expect(!closed.contains("The shelves"))
        #expect(try await host.activate("Try Again"))
        #expect(library.container == nil)

        full = false
        #expect(try await host.activate("Try Again"))
        let open = try await host.read(until: "The shelves")
        #expect(open.contains("The shelves") && !open.contains("Your Library Didn't Open"))
    }
}
#endif
