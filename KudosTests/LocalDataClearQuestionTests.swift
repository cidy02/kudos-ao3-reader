#if os(iOS)
import SwiftUI
import Testing
@testable import Kudos

/// Each clear asks from its own button now. These prove the question still comes up on
/// both pages that offer it, and that its answer still clears.
extension ConcealedWorkSweepTests {
    @MainActor @Test func clearingPositionsFromPrivacySettingsAsksThenClears() async throws {
        try await askAndClearPositions(button: "Clear… Reading positions") {
            AnyView(NavigationStack { SettingsPrivacyPage() })
        }
    }

    @MainActor @Test func clearingPositionsFromPrivacyAndLocalDataAsksThenClears() async throws {
        try await askAndClearPositions(button: "Clear Reading Positions") {
            AnyView(NavigationStack { PrivacyDataView() })
        }
    }

    @MainActor private func askAndClearPositions(
        button: String, page: () -> AnyView
    ) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        try #require(LocalDataClearing.selectReadingPositions(from: [fixture.work]).count == 1)
        let host = try SweepWindow(root: fixture.root(hosting: page()))
        defer { host.close() }

        let pressed = try await host.activate(button, matchSubstring: true)
        try #require(pressed)
        let asked = try await host.read(until: "Clear Reading Positions?", attempts: 24)
        try #require(asked.contains("Clear Reading Positions?"))
        #expect(LocalDataClearing.selectReadingPositions(from: [fixture.work]).count == 1)
        let confirmed = try await host.activate("Clear 1 Position")
        try #require(confirmed)
        for _ in 0..<25 where !LocalDataClearing.selectReadingPositions(from: [fixture.work]).isEmpty {
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(LocalDataClearing.selectReadingPositions(from: [fixture.work]).isEmpty)
    }
}
#endif
