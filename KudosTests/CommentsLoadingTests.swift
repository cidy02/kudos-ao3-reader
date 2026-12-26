#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// What the Comments list shows while it loads, and where a Delete asks its question.
@MainActor
struct CommentsLoadingTests {
    @Test func everyModelStateHasOnePlaceInTheHandoff() {
        #expect(CommentsLoading.phase(.idle, hasPage: false, isEmpty: true) == .loading)
        #expect(CommentsLoading.phase(.loading, hasPage: false, isEmpty: true) == .loading)
        #expect(CommentsLoading.phase(.failed("No"), hasPage: false, isEmpty: true) == .failed)
        #expect(CommentsLoading.phase(.loaded, hasPage: true, isEmpty: true) == .empty)
        #expect(CommentsLoading.phase(.loaded, hasPage: true, isEmpty: false) == .loaded)
        // Between the two reads of a newest-first load: not "No Comments Yet".
        #expect(CommentsLoading.phase(.loaded, hasPage: false, isEmpty: true) == .loading)
    }

    /// The list's handoff reads each row's place off the row, across every
    /// conversation on the page, not off a copy made with `enumerated()`.
    @Test func eachRowCarriesItsPlaceOnThePage() {
        var first = AO3Comment(id: 1, author: "A", isGuest: false)
        first.replies = [AO3Comment(id: 2, author: "B", isGuest: false)]
        let second = AO3Comment(id: 3, author: "C", isGuest: false)
        let rows = CommentConversationBuilder.rows(
            roots: [first, second],
            repliesByRoot: [first.id: CommentThreadGeometry.flattenedReplies(from: first)],
            expandedRootIDs: [first.id],
            visibleReplyCounts: [:]
        )
        #expect(rows.count >= 3)
        #expect(rows.map(\.position) == Array(rows.indices))
    }

    @Test func anEmptyPageOfSeveralKeepsItsPager() {
        #expect(CommentsLoading.showsPager(.empty, totalPages: 3))
        #expect(CommentsLoading.showsPager(.loaded, totalPages: 3))
        #expect(!CommentsLoading.showsPager(.empty, totalPages: 1))
        #expect(!CommentsLoading.showsPager(.loading, totalPages: 3))
    }

    /// The button itself: a SwiftUI menu's items cannot be pressed from a test, so
    /// this reads the line that hands them the button's route.
    @Test func theMenuButtonIsWiredToItsOwnDeleteRoute() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "kudos-ao3-reader/Features/Comments/CommentThreadRow.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        #expect(source.contains("commentMenuItems(showsReply: showsReply, handlers: handlers.forOverflowMenu)"))
    }

    /// The "…" button's Delete and the swipe's take different ways to the question.
    @Test func onlyTheMenuButtonsDeleteAsksFromTheButton() {
        var asked: [String] = []
        var handlers = CommentThreadHandlers.noop
        handlers.onDelete = { _ in asked.append("alert") }
        handlers.onDeleteFromMenu = { _ in asked.append("button") }
        let comment = AO3Comment(id: 7, author: "Reader", isGuest: false)

        handlers.forOverflowMenu.onDelete(comment)
        handlers.onDelete(comment)
        #expect(asked == ["button", "alert"])
    }

    /// A list with no button route (none is wired) still deletes.
    @Test func aMenuWithNoRouteOfItsOwnFallsBackToTheAlert() {
        var asked = 0
        var handlers = CommentThreadHandlers.noop
        handlers.onDelete = { _ in asked += 1 }
        handlers.forOverflowMenu.onDelete(AO3Comment(id: 7, author: "Reader", isGuest: false))
        #expect(asked == 1)
    }

    /// `defaultHeight` decides how many rows fill the screen, so it has to be the
    /// row's own height at the default text size.
    @Test func theAssumedSkeletonHeightIsTheRealOne() {
        let host = UIHostingController(rootView: CommentSkeletonRow()
            .fixedSize(horizontal: false, vertical: true)
            .environment(ThemeManager())
            .dynamicTypeSize(.large))
        let height = host.sizeThatFits(in: CGSize(width: 361, height: 10_000)).height
            + CommentThreadGeometry.rowTopPadding
        #expect(abs(height - CommentSkeletonRow.defaultHeight) <= 8, "\(height)")
    }
}
#endif
