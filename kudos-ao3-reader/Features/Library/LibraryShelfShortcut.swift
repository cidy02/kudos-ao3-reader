import SwiftUI

private struct LibraryShelfShortcuts: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Binding var path: NavigationPath

    func body(content: Content) -> some View {
        // `initial` catches a shortcut chosen before Library was ever opened.
        content.onChange(of: router.pendingLibraryShelf, initial: true) { _, shelf in
            guard shelf != nil else { return }
            // The tab changes at the same moment, so the section is simply there: no second push.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { router.consumeLibraryShelf(into: &path) }
        }
    }
}

extension View {
    /// Library's stack answers `AppRouter.openLibraryShelf`, also with a page over its dashboard.
    func libraryShelfShortcuts(path: Binding<NavigationPath>) -> some View {
        modifier(LibraryShelfShortcuts(path: path))
    }
}
