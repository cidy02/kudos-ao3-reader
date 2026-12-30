import OSLog
import SwiftData
import SwiftUI

/// The reader's library as the app starts. When it can't be opened, the app stays and says so, and the reader can try
/// again. Stopping instead would only repeat itself at every launch.
@Observable
final class LibraryAtLaunch {
    static let shared = LibraryAtLaunch { try MyApp.openLibrary() }

    private(set) var container: ModelContainer?
    private(set) var problem: String?
    private let open: () throws -> ModelContainer

    init(open: @escaping () throws -> ModelContainer) {
        self.open = open
        tryToOpen()
    }

    func tryToOpen() {
        do {
            container = try open()
            problem = nil
        } catch {
            problem = error.localizedDescription
            Log.library.error("The library didn't open: \(String(describing: error), privacy: .public)")
        }
    }
}

/// The app once the library is open, and until then why it isn't.
struct LibraryGate<Content: View>: View {
    let library: LibraryAtLaunch
    @ViewBuilder let content: () -> Content

    var body: some View {
        if let container = library.container {
            content().modelContainer(container)
        } else {
            ContentUnavailableView {
                Label("Your Library Didn't Open", systemImage: "books.vertical")
            } description: {
                Text("Your books and searches are still here. If this \(ThisDevice.name) is full, free some space.")
                if let problem = library.problem { Text(problem).font(.footnote) }
            } actions: {
                Button("Try Again") { library.tryToOpen() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
