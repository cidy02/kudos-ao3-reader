#if os(iOS)

import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// The questions at the foot of the work form open from their own rows. Deleting first asks AO3 what
/// would go, and by the time that answer comes back the row can be far off screen.
@MainActor
@Suite(.serialized)
struct WorkEditDeleteQuestionTests {
    private static let caution = "ZZQ caution 4471"

    @Test(arguments: [true, false])
    func theQuestionAppearsOnceAfterTheRowScrolledAway(isPosted: Bool) async throws {
        let stage = try Stage(isPosted: isPosted)
        defer { stage.close() }
        try await stage.askToDelete()
        try await stage.scrollToTop()

        stage.answer()
        try await stage.host.waitForSheetDepth(1)
        let question = try await stage.host.read(until: Self.caution, attempts: 12, minimumSheetDepth: 1)
        #expect(question.contains(isPosted ? "Delete this work?" : "Delete this draft?"))
        #expect(question.contains(Self.caution))

        try await stage.host.escape()
        try await stage.host.waitForSheetDepth(0)
        try await Task.sleep(for: .milliseconds(500))
        try await stage.host.waitForSheetDepth(0)
        #expect(stage.checks == 1)
    }

    /// With the row still on screen nothing moves.
    @Test func theQuestionOpensWhereTheRowIs() async throws {
        let stage = try Stage(isPosted: true)
        defer { stage.close() }
        // The whole panel, not only the row: a panel cut off by an edge is brought in first.
        try await stage.scrollToBottom()
        try await stage.askToDelete()
        let offset = try stage.list().contentOffset
        stage.answer()
        try await stage.host.waitForSheetDepth(1)
        let after = try stage.list().contentOffset
        #expect(after == offset)
    }

    /// The caution names the work. A check that comes back to a locked app must not ask, then or later.
    @Test func aLockDuringTheCheckDropsTheQuestion() async throws {
        let stage = try Stage(isPosted: true)
        defer { stage.close() }
        try await stage.askToDelete()
        stage.fixture.gate.handleScenePhase(.background)
        let covered = try await stage.host.read(until: "Hidden mature work", attempts: 12)
        try #require(covered.contains("Hidden mature work"))

        stage.answer()
        try await Task.sleep(for: .milliseconds(300))
        try await stage.host.waitForSheetDepth(0)
        let revealed = try await stage.host.activate("Reveal")
        try #require(revealed)
        // Bring the row back too: a question still set would open from it.
        let form = try await stage.host.read(until: "Required Tags", attempts: 12)
        try #require(form.contains("Required Tags"))
        try await stage.scrollToBottom()
        try await Task.sleep(for: .milliseconds(500))
        try await stage.host.waitForSheetDepth(0)

        // Dropped, not stuck: the next tap asks.
        try await stage.askToDelete()
        try await stage.host.waitForSheetDepth(1)
    }

    @Test(arguments: [true, false])
    func removeMeAsksFromItsRow(isPosted: Bool) async throws {
        let stage = try Stage(isPosted: isPosted)
        defer { stage.close() }
        let pressed = try await stage.host.activate("Remove Me as Co-Creator")
        try #require(pressed)
        try await stage.host.waitForSheetDepth(1)
        let title = "Remove yourself as co-creator?"
        let question = try await stage.host.read(until: title, attempts: 12, minimumSheetDepth: 1)
        #expect(question.contains(title))
    }

    @MainActor
    private final class Stage {
        let fixture: ConcealedWorkSweepFixture
        let host: SweepWindow
        private let check = AsyncStream<Void>.makeStream()
        private let log = Log()
        private let rowTitle: String

        var checks: Int { log.checks }

        private final class Log { var checks = 0 }

        init(isPosted: Bool) throws {
            fixture = try ConcealedWorkSweepFixture(screen: .workEdit)
            fixture.reveal()
            rowTitle = isPosted ? "Delete Work on AO3" : "Delete Draft"
            var form = fixture.workForm
            form.isPosted = isPosted
            form.isDraft = !isPosted
            form.canRemoveMe = true
            let implications = AO3DeleteImplications(
                title: form.title, isDraft: form.isDraft, actionURL: form.actionURL, csrfToken: "",
                cautionText: WorkEditDeleteQuestionTests.caution
            )
            let editor = WorkEditView(form: form, loadDeleteImplications: { [log, stream = check.stream] _ in
                log.checks += 1
                for await _ in stream {}
                return implications
            })
            host = try SweepWindow(
                root: fixture.root(hosting: NavigationStack { editor }), size: CGSize(width: 390, height: 480)
            )
        }

        func close() {
            check.continuation.finish()
            host.close()
            fixture.cleanUp()
        }

        func askToDelete() async throws {
            let before = checks
            let pressed = try await host.activate(rowTitle)
            try #require(pressed)
            for _ in 0..<50 where checks == before { try await Task.sleep(for: .milliseconds(20)) }
            try #require(checks == before + 1)
        }

        /// AO3 answers the delete check.
        func answer() { check.continuation.finish() }

        func list() throws -> UICollectionView {
            func find(in view: UIView) -> UICollectionView? {
                (view as? UICollectionView) ?? view.subviews.lazy.compactMap(find).first
            }
            return try #require(find(in: host.window))
        }

        /// The last section is the panel with the delete row.
        private func showsPanel(_ list: UICollectionView) -> Bool {
            list.indexPathsForVisibleItems.contains { $0.section == list.numberOfSections - 1 }
        }

        func scrollToTop() async throws {
            let list = try list()
            try #require(showsPanel(list))
            list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
            try await Task.sleep(for: .milliseconds(300))
            try #require(!showsPanel(list))
        }

        func scrollToBottom() async throws {
            for _ in 0..<8 {
                let list = try list()
                let bottom = list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom
                list.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
                try await Task.sleep(for: .milliseconds(60))
            }
            let list = try list()
            try #require(showsPanel(list))
        }
    }
}

#endif
