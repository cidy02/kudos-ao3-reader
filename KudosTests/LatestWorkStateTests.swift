import Testing
@testable import Kudos

@MainActor
struct LatestWorkStateTests {
    @Test func loadingIsNotAFailure() {
        for phase in [AO3AuthorProfileModel.Phase.idle, .loading] {
            #expect(LatestWorkState.of(
                hasHeader: false, readRecentWorks: false, headerPhase: phase, isRetrying: false
            ) == .loading)
        }
    }

    @Test func onlyARealFailureSaysSo() {
        #expect(LatestWorkState.of(
            hasHeader: false, readRecentWorks: false, headerPhase: .failed("x"), isRetrying: false
        ) == .failed)
        #expect(LatestWorkState.of(
            hasHeader: true, readRecentWorks: false, headerPhase: .loaded, isRetrying: false
        ) == .failed)
        #expect(LatestWorkState.of(
            hasHeader: true, readRecentWorks: false, headerPhase: .loaded, isRetrying: true
        ) == .loading)
        #expect(LatestWorkState.of(
            hasHeader: true, readRecentWorks: true, headerPhase: .loaded, isRetrying: false
        ) == .empty)
    }
}
