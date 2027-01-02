/// What Account's Your Latest shows while it has no work: loading, a real failure, or
/// an account with no recent works.
enum LatestWorkState: Equatable {
    case loading, failed, empty

    static func of(
        hasHeader: Bool,
        readRecentWorks: Bool,
        headerPhase: AO3AuthorProfileModel.Phase,
        isRetrying: Bool
    ) -> LatestWorkState {
        if isRetrying { return .loading }
        if hasHeader { return readRecentWorks ? .empty : .failed }
        switch headerPhase {
        case .failed, .unavailable: return .failed
        case .idle, .loading, .loaded: return .loading
        }
    }
}
