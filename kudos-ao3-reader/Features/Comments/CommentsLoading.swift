import Foundation

/// What the Comments list draws for the state its model is in.
enum CommentsLoading {
    /// `loaded` with no page is the turn between the two reads of a newest-first
    /// load. Nothing can be shown for it yet, least of all "No Comments Yet".
    static func phase(_ phase: CommentsModel.Phase, hasPage: Bool, isEmpty: Bool) -> LoadingHandoffPhase {
        switch phase {
        case .idle, .loading: .loading
        case .failed: .failed
        case .loaded where !hasPage: .loading
        case .loaded: isEmpty ? .empty : .loaded
        }
    }
}
