import SwiftUI

// Which phase `AO3AccountWorksList` hands to `LoadingHandoff`. A page already on
// screen stays there: the skeleton is only the first load, and a refresh that
// fails is a notice, not a new page.

enum AccountWorksLoadPhase: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
}

enum AccountWorksLoading {
    /// `AO3WorkRowSkeleton()` at the default text size, the figure `LoadingHandoff`'s
    /// own example uses for this list.
    static let rowHeight: CGFloat = 220

    static func countKey(_ kind: AO3AccountWorksList.Kind) -> String {
        switch kind {
        case .markedForLater: "account.markedForLater"
        case .bookmarks: "account.bookmarks"
        case .history: "account.history"
        case .subscriptions: "account.subscriptions"
        case let .collection(name, _): "account.collection.\(name)"
        }
    }

    /// `keepsEmptyScreen` is Subscriptions: an empty page is still the browser,
    /// because Series and Authors live on it.
    static func handoffPhase(
        _ phase: AccountWorksLoadPhase, hasWorks: Bool, keepsEmptyScreen: Bool
    ) -> LoadingHandoffPhase {
        if hasWorks { return .loaded }
        switch phase {
        case .idle, .loading: return .loading
        case .loaded: return keepsEmptyScreen ? .loaded : .empty
        case .failed: return .failed
        }
    }

    /// The words for a refresh that failed over rows still on screen. Nil when
    /// there is nothing to keep, which is the failure page instead.
    static func refreshFailure(_ phase: AccountWorksLoadPhase, hasWorks: Bool) -> String? {
        guard hasWorks, case let .failed(message) = phase else { return nil }
        return message
    }
}
