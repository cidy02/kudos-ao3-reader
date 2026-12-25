#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// What the Inbox shows while it loads, and that its skeleton is the real row's size.
@MainActor
struct InboxLoadingTests {
    @Test func rowsStayThroughARefreshAndGiveWayToANewFilter() {
        typealias Handoff = AccountInboxHandoff
        #expect(Handoff.phase(.idle, isEmpty: true, isChangingFilter: false) == .loading)
        #expect(Handoff.phase(.loading, isEmpty: true, isChangingFilter: false) == .loading)
        #expect(Handoff.phase(.loaded, isEmpty: false, isChangingFilter: false) == .loaded)
        #expect(Handoff.phase(.loaded, isEmpty: true, isChangingFilter: false) == .empty)
        #expect(Handoff.phase(.failed("No"), isEmpty: true, isChangingFilter: false) == .failed)
        #expect(Handoff.phase(.loaded, isEmpty: false, isChangingFilter: true) == .loading)
        let failedTurn = AO3InboxModel.Phase.paginationFailed(requestedPage: 2, message: "No")
        #expect(Handoff.phase(failedTurn, isEmpty: false, isChangingFilter: false) == .loaded)
    }

    @Test func onlyAFailedPageTurnIsSaidAtTheBottom() {
        #expect(!AccountInboxHandoff.failsAboveRows(requestedPage: 2, currentPage: 1, sameFilter: true))
        #expect(AccountInboxHandoff.failsAboveRows(requestedPage: 1, currentPage: 1, sameFilter: true))
        #expect(AccountInboxHandoff.failsAboveRows(requestedPage: 1, currentPage: 2, sameFilter: false))
    }

    /// Through the real model: a filter with nothing in it is loading, then empty,
    /// and never the old rows in between.
    @Test func anEmptyFilterIsReachedThroughLoading() async throws {
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "alice", password: "password")
        let model = AO3InboxModel(pageLoader: { url, _, _, _, _ in
            let query = url.absoluteString.removingPercentEncoding ?? url.absoluteString
            let isReplied = query.contains("filters[replied_to]=true")
            return AO3AuthorProfileFetcher.Page(html: Self.html(replied: isReplied), isStale: false)
        })
        func landing() -> LoadingHandoffPhase {
            AccountInboxHandoff.phase(
                model.phase, isEmpty: model.items.isEmpty, isChangingFilter: model.isChangingFilter
            )
        }

        model.syncAuthenticationContext(auth: auth)
        await model.refresh(auth: auth)
        #expect(landing() == .loaded)

        model.applyFilters(AO3InboxPill.replied.values, auth: auth)
        #expect(!model.items.isEmpty)
        #expect(landing() == .loading)
        for _ in 0..<400 where landing() == .loading {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(landing() == .empty)
        #expect(!model.isChangingFilter)
    }

    /// The row the owner reads, against the one that stands in for it.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theSkeletonIsAsTallAsAMessage(size: DynamicTypeSize) {
        let item = AO3InboxItem(
            id: 7,
            commenterName: "anne_at_lyme",
            isGuest: false,
            subjectTitle: "Chapter 3 of The Long Winter Under the Northern Lights",
            excerpt: "I read this chapter twice on the train and missed my stop both times. "
                + "The scene at the harbour is the best thing you have written, and I will be "
                + "thinking about it all week.",
            postedAgo: "2 hours ago",
            isUnread: true,
            isReplied: false,
            canReply: true
        )
        let real = height(AccountInboxItemRow(item: item, onOpen: {}), size: size)
        let skeleton = height(InboxMessageRowSkeleton(), size: size)
        #expect(skeleton > 0)
        #expect(abs(skeleton - real) <= 1, "\(size): skeleton \(skeleton), message \(real)")
    }

    /// `defaultHeight` decides how many rows fill the screen. 24 is the row's insets.
    @Test func theAssumedSkeletonHeightIsTheRealOne() {
        let measured = height(InboxMessageRowSkeleton(), size: .large) + 24
        #expect(abs(measured - InboxMessageRowSkeleton.defaultHeight) <= 8, "\(measured)")
    }

    private func height(_ view: some View, size: DynamicTypeSize) -> CGFloat {
        let host = UIHostingController(rootView: view
            .fixedSize(horizontal: false, vertical: true)
            .environment(ThemeManager())
            .environment(AO3AuthService())
            .dynamicTypeSize(size))
        // A 393 pt phone less the row's 10 and 16 pt insets.
        return host.sizeThatFits(in: CGSize(width: 367, height: 10_000)).height
    }

    private static func html(replied: Bool) -> String {
        func checked(_ on: Bool) -> String { on ? " checked=\"checked\"" : "" }
        let item = """
          <li class="unread comment group even" role="article" id="feedback_comment_9001">
            <h4 class="heading byline">
              <a href="/users/reader1/pseuds/ReaderOne">ReaderOne</a> on
              <a href="/works/123456/comments/9001">My Great Fic</a>
              <span class="posted datetime">3 days ago</span>
            </h4>
            <div class="icon"></div>
            <blockquote class="userstuff"><p>Nice!</p></blockquote>
          </li>
        """
        return """
        <html><body>
        <h2 class="heading">My Inbox (5 comments, 5 unread)</h2>
        <ol class="comment index group">\(replied ? "" : item)</ol>
        <form id="inbox-filters" action="/users/alice/inbox" method="get">
          <input type="radio" name="filters[read]" value="all" id="r_all" checked="checked">
          <input type="radio" name="filters[read]" value="false" id="r_false">
          <input type="radio" name="filters[replied_to]" value="all" id="p_all"\(checked(!replied))>
          <input type="radio" name="filters[replied_to]" value="false" id="p_false">
          <input type="radio" name="filters[replied_to]" value="true" id="p_true"\(checked(replied))>
        </form>
        </body></html>
        """
    }
}
#endif
