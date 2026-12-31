import SwiftUI

private struct LibraryShelfShortcuts: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Binding var path: NavigationPath
    let onOpen: () -> Void

    func body(content: Content) -> some View {
        // `initial` catches a shortcut chosen before Library was ever opened.
        content.onChange(of: router.pendingLibraryShelf, initial: true) { _, shelf in
            guard shelf != nil else { return }
            // The tab changes at the same moment, so the section is simply there: no second push.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if router.consumeLibraryShelf(into: &path) { onOpen() }
            }
        }
        .onChange(of: path.count) { _, count in router.libraryPathChanged(to: count) }
    }
}

extension View {
    /// Library's stack answers `AppRouter.openLibraryShelf`, also with a page over its dashboard.
    /// `onOpen` runs with a new page: a Select mode left on there would open the section selecting too.
    func libraryShelfShortcuts(path: Binding<NavigationPath>, onOpen: @escaping () -> Void) -> some View {
        modifier(LibraryShelfShortcuts(path: path, onOpen: onOpen))
    }
}
