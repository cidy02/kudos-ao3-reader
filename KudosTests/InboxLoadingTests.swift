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

    /// A message's place is its place among the messages; the stale banner's
    /// row is added where the list uses it, as before.
    @Test func eachSegmentCarriesItsPlaceAmongTheMessages() {
        let items = (1 ... 3).map { id in
            AO3InboxItem(
                id: id, commenterName: "reader\(id)", isGuest: false, subjectTitle: "A Work",
                excerpt: "Lovely.", postedAgo: "1 day ago", isUnread: false, isReplied: false, canReply: true
            )
        }
        for banner in [false, true] {
            let segments = AccountInboxPanelSegment.rows(items: items, hasStaleBanner: banner)
            #expect(segments.map(\.index) == [0, 1, 2])
            #expect(segments.map(\.item.id) == [1, 2, 3])
        }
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

    /// Each skeleton row is a row of the list, and none is left behind: a row
    /// modifier around the group made one of them all, and a blank one after.
    @Test func skeletonRowsAreListRowsAndNoneIsLeftBehind() async throws {
        let key = "inbox.all"
        let defaultsKey = SkeletonRowCount.keyPrefix + key
        let saved = UserDefaults.standard.object(forKey: defaultsKey)
        defer { UserDefaults.standard.set(saved, forKey: defaultsKey) }
        SkeletonRowCount.remember(3, key: key)

        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "alice", password: "password")
        let (gate, open) = AsyncStream<Void>.makeStream()
        defer { open.finish() }
        let model = AO3InboxModel(pageLoader: { _, _, _, _, _ in
            for await _ in gate {}
            return AO3AuthorProfileFetcher.Page(html: Self.html(replied: false), isStale: false)
        })
        let host = try window(model, auth: auth)
        defer { host.close() }

        model.activate(auth: auth)
        // The counts line's place, and three skeleton rows.
        try await expectRows(4, in: host)
        // Past the show delay, so the rows fade.
        try await Task.sleep(for: .milliseconds(300))
        open.finish()
        // The counts line and the one message.
        try await expectRows(2, in: host)
    }

    /// A page of the Inbox is not a result count, and an empty filter is not "0 results".
    @Test func voiceOverHearsThatTheInboxLoaded() async throws {
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "alice", password: "password")
        var isHeld = true
        let model = AO3InboxModel(pageLoader: { url, _, _, _, _ in
            while isHeld { try await Task.sleep(for: .milliseconds(10)) }
            let query = url.absoluteString.removingPercentEncoding ?? url.absoluteString
            let isReplied = query.contains("filters[replied_to]=true")
            return AO3AuthorProfileFetcher.Page(html: Self.html(replied: isReplied), isStale: false)
        })
        var heard: [String] = []
        let host = try window(model, auth: auth) { heard.append($0) }
        defer { host.close() }

        model.activate(auth: auth)
        // Past the show delay: nothing is said for a load nobody saw.
        try await Task.sleep(for: .milliseconds(500))
        #expect(heard.isEmpty)
        isHeld = false
        for _ in 0..<150 where heard.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(heard == ["Inbox loaded"])

        #expect(try await host.read(until: "5 comments", attempts: 12).contains("5 comments"))

        isHeld = true
        model.applyFilters(AO3InboxPill.replied.values, auth: auth)
        try await Task.sleep(for: .milliseconds(500))
        // The last filter's counts do not stand over the new one's skeleton.
        #expect(!(try await host.read(until: "Loading Inbox", attempts: 12).contains("5 comments")))
        isHeld = false
        for _ in 0..<150 where heard.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        // Long enough to hear a second one that should not come.
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.items.isEmpty)
        #expect(heard == ["Inbox loaded", "Inbox loaded"])
    }

    /// Deleting the only message on page 2 leaves a page with a way back, and asks
    /// AO3 for nothing more than the reload every delete already makes.
    /// A failed request from there takes neither the page controls nor the retry.
    @Test func anEmptiedLaterPageKeepsItsWayBack() async throws {
        struct Offline: Error {}
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "alice", password: "password")
        let fixture = try #require(
            Bundle(for: BundleAnchor.self).url(forResource: "ao3_inbox_manage", withExtension: "html")
        )
        let full = try String(contentsOf: fixture, encoding: .utf8)
        let list = try #require(full.range(
            of: "<ol class=\"comment index group\">[\\s\\S]*?</ol>", options: .regularExpression
        ))
        let emptied = full.replacingCharacters(in: list, with: "<ol class=\"comment index group\"></ol>")
        var isDeleted = false
        var isOffline = false
        var pages: [Int] = []
        let model = AO3InboxModel(
            pageLoader: { url, _, _, _, _ in
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let page = items.first { $0.name == "page" }.flatMap { Int($0.value ?? "") } ?? 1
                pages.append(page)
                if isOffline { throw Offline() }
                return AO3AuthorProfileFetcher.Page(
                    html: page == 2 && isDeleted ? emptied : full, isStale: false
                )
            },
            bulkActionSubmitter: { action, _, _, _, _ in
                isDeleted = true
                return action.successMessage
            }
        )
        model.syncAuthenticationContext(auth: auth)
        await model.refresh(auth: auth)
        model.goToPage(2, auth: auth)
        for _ in 0..<150 where model.currentPage != 2 { try await Task.sleep(for: .milliseconds(20)) }
        let item = try #require(model.items.first)
        let host = try window(model, auth: auth)
        defer { host.close() }

        await model.startItemAction(.delete, item: item, auth: auth)?.value
        #expect(model.items.isEmpty)
        #expect(pages == [1, 2, 2])

        isOffline = true
        #expect(try await host.activate("Previous page"))
        for _ in 0..<150 {
            if case .failed = model.phase { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(pages == [1, 2, 2, 1])
        #expect(try await host.read(until: "Try Again", attempts: 40).contains("Try Again"))

        isOffline = false
        #expect(try await host.activate("Previous page"))
        for _ in 0..<150 where model.items.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.currentPage == 1)
        #expect(pages == [1, 2, 2, 1, 1])
    }

    private struct Asked: Equatable {
        let page: Int
        let replied: String?
        var date: String? = "desc"
    }

    /// An Inbox open on page 2 of its unread messages, from an AO3 that checks the
    /// filters it was asked for.
    @MainActor
    private final class FilteredInbox {
        struct Offline: Error {}
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        var isDeleted = false
        var isOffline = false
        var isHeld = false
        /// A replaced request ends as a lost connection, not as a cancellation.
        var failsWhenReplaced = false
        var whileWriting: () async throws -> Void = {}
        var asked: [Asked] = []
        private let unread: String
        private let emptied: String
        private let replied: String

        private(set) lazy var model = AO3InboxModel(
            pageLoader: { url, _, _, _, _ in try await self.page(at: url) },
            bulkActionSubmitter: { action, _, _, _, _ in
                try await self.whileWriting()
                self.isDeleted = true
                return action.successMessage
            }
        )

        init() async throws {
            let fixture = try #require(
                Bundle(for: BundleAnchor.self).url(forResource: "ao3_inbox_manage", withExtension: "html")
            )
            // The page as it opens: unread messages, replied to or not.
            let unread = try String(contentsOf: fixture, encoding: .utf8)
            let list = try #require(unread.range(
                of: "<ol class=\"comment index group\">[\\s\\S]*?</ol>", options: .regularExpression
            ))
            let checked = " checked=\"checked\""
            var replied = unread
            for (off, on) in [("read_false", "read_all"), ("replied_to_all", "replied_to_true")] {
                replied = replied
                    .replacingOccurrences(of: "id=\"filters_\(off)\"" + checked, with: "id=\"filters_\(off)\"")
                    .replacingOccurrences(of: "id=\"filters_\(on)\"", with: "id=\"filters_\(on)\"" + checked)
            }
            self.unread = unread
            self.replied = replied
            emptied = unread.replacingCharacters(in: list, with: "<ol class=\"comment index group\"></ol>")

            await auth.login(username: "alice", password: "password")
            model.syncAuthenticationContext(auth: auth)
            await model.refresh(auth: auth)
            model.goToPage(2, auth: auth)
            for _ in 0..<150 where model.currentPage != 2 { try await Task.sleep(for: .milliseconds(20)) }
        }

        private func page(at url: URL) async throws -> AO3AuthorProfileFetcher.Page {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            let page = value("page").flatMap { Int($0) } ?? 1
            asked.append(Asked(
                page: page, replied: value("filters[replied_to]"), date: value("filters[date]")
            ))
            do {
                while isHeld { try await Task.sleep(for: .milliseconds(10)) }
            } catch where failsWhenReplaced {
                throw Offline()
            }
            if isOffline { throw Offline() }
            if value("filters[replied_to]") == "true" { return .init(html: replied, isStale: false) }
            return .init(html: page == 2 && isDeleted ? emptied : unread, isStale: false)
        }

        func settle(after count: Int) async throws {
            for _ in 0..<150 where asked.count < count || model.isChangingFilter || model.phase == .loading {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    /// After a failed filter change the page controls still count the last filter's
    /// pages, so they turn those. Try Again asks for the filter that failed. From a
    /// page the last delete emptied, and from one with its messages still on it.
    @Test(arguments: [true, false])
    func thePagerTurnsThePagesItCountsAfterAFailedFilter(fromAnEmptiedPage: Bool) async throws {
        let inbox = try await FilteredInbox()
        let (model, auth) = (inbox.model, inbox.auth)
        let host = try window(model, auth: auth)
        defer { host.close() }
        if fromAnEmptiedPage {
            let item = try #require(model.items.first)
            await model.startItemAction(.delete, item: item, auth: auth)?.value
        }
        #expect(model.items.isEmpty == fromAnEmptiedPage)
        #expect(AO3InboxPill.selected(in: model.currentFilterValues) == .unread)

        inbox.isOffline = true
        inbox.asked = []
        model.applyFilters(AO3InboxPill.replied.values, auth: auth)
        try await inbox.settle(after: 1)
        #expect(try await host.read(until: "Try Again", attempts: 40).contains("Try Again"))
        #expect(try await host.activate("Try Again"))
        try await inbox.settle(after: 2)
        #expect(inbox.asked == [Asked(page: 1, replied: "true"), Asked(page: 1, replied: "true")])

        inbox.isOffline = false
        #expect(try await host.activate("Previous page"))
        for _ in 0..<150 where model.currentPage != 1 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(inbox.asked.dropFirst(2) == [Asked(page: 1, replied: "all")])
        #expect(model.currentPage == 1)
        #expect(!model.items.isEmpty)
        #expect(try await host.read(until: "showing Unread", attempts: 40).contains("showing Unread"))
        #expect(AO3InboxPill.selected(in: model.currentFilterValues) == .unread)
        // The page that landed is what the next request starts from.
        #expect(model.filterValues == model.currentFilterValues)
    }

    enum PageAct: CaseIterable, Sendable { case refresh, delete, newPill }

    /// After a failed filter change, what is done to the page on screen asks for that
    /// page's filter, not for the one that failed.
    @Test(arguments: PageAct.allCases)
    func thePageOnScreenKeepsItsFilterAfterAFailedOne(act: PageAct) async throws {
        let inbox = try await FilteredInbox()
        let model = inbox.model
        inbox.isOffline = true
        model.applyFilters(AO3InboxPill.replied.values.merging(["filters[date]": "asc"]) { $1 }, auth: inbox.auth)
        try await inbox.settle(after: 3)
        inbox.isOffline = false
        inbox.asked = []

        switch act {
        case .refresh:
            await model.refresh(auth: inbox.auth)
            #expect(inbox.asked == [Asked(page: 2, replied: "all")])
        case .delete:
            let item = try #require(model.items.first)
            await model.startItemAction(.delete, item: item, auth: inbox.auth)?.value
            #expect(inbox.asked == [Asked(page: 2, replied: "all")])
        case .newPill:
            model.applyFilters(AO3InboxPill.awaitingReply.values, auth: inbox.auth)
            try await inbox.settle(after: 1)
            #expect(inbox.asked == [Asked(page: 1, replied: "false")])
        }
        #expect(model.phase == .loaded)
        #expect(model.filterValues == model.currentFilterValues)
    }

    /// Through the real sheet: it opens on the page's filter, so one change asks for
    /// that change and nothing of the filter that failed.
    @Test func theFilterSheetStartsFromThePageOnScreen() async throws {
        let inbox = try await FilteredInbox()
        inbox.isOffline = true
        inbox.model.applyFilters(AO3InboxPill.replied.values, auth: inbox.auth)
        try await inbox.settle(after: 3)
        inbox.isOffline = false
        inbox.asked = []

        // At this size each choice is a row of its own.
        let host = try SweepWindow(
            root: AnyView(AccountInboxFilterSheet(model: inbox.model)
                .environment(ThemeManager())
                .environment(inbox.auth)
                .dynamicTypeSize(.accessibility1)),
            size: CGSize(width: 393, height: 1_800)
        )
        defer { host.close() }
        #expect(try await host.activate("Oldest"))
        #expect(try await host.activate("Apply"))
        try await inbox.settle(after: 1)
        #expect(inbox.asked == [Asked(page: 1, replied: "all", date: "asc")])
    }

    /// A refresh while another filter is on its way asks for that filter's first page,
    /// not for its page 2, and the old rows stay hidden until it lands.
    @Test func aRefreshKeepsTheFilterOnItsWay() async throws {
        let inbox = try await FilteredInbox()
        let model = inbox.model
        inbox.asked = []
        inbox.isHeld = true
        model.applyFilters(AO3InboxPill.replied.values, auth: inbox.auth)
        for _ in 0..<150 where inbox.asked.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let refresh = Task { await model.refresh(auth: inbox.auth) }
        for _ in 0..<150 where inbox.asked.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        // Long enough for the request it replaced to end.
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.isChangingFilter)
        inbox.isHeld = false
        await refresh.value
        #expect(inbox.asked == [Asked(page: 1, replied: "true"), Asked(page: 1, replied: "true")])
        #expect(AO3InboxPill.selected(in: model.currentFilterValues) == .replied)
        #expect(!model.isChangingFilter)
    }

    enum Pending: CaseIterable, Sendable { case filter, failingFilter, refreshedFilter, page }

    /// An action ends before the page the reader chose has landed: its reload asks for
    /// that page again, now without the message, and the choice is what is left.
    @Test(arguments: Pending.allCases)
    func anActionThatEndsFirstLeavesTheReadersChoice(pending: Pending) async throws {
        let inbox = try await FilteredInbox()
        let model = inbox.model
        let item = try #require(model.items.first)
        let chosen = pending == .page ? Asked(page: 3, replied: "all") : Asked(page: 1, replied: "true")
        inbox.asked = []
        inbox.isHeld = true
        if pending == .page {
            model.goToPage(3, auth: inbox.auth)
        } else {
            model.applyFilters(AO3InboxPill.replied.values, auth: inbox.auth)
        }
        for _ in 0..<150 where inbox.asked.isEmpty { try await Task.sleep(for: .milliseconds(20)) }

        let action = model.startItemAction(.delete, item: item, auth: inbox.auth)
        for _ in 0..<150 where inbox.asked.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        // Long enough for the request it replaced to end.
        try await Task.sleep(for: .milliseconds(100))
        #expect(inbox.asked == [chosen, chosen])
        #expect(model.isChangingFilter == (pending != .page))
        #expect(model.filterValues[AO3InboxPill.repliedField] == chosen.replied)

        inbox.isOffline = pending == .failingFilter
        inbox.isHeld = false
        await action?.value
        if pending == .failingFilter {
            // Try Again is still for the filter that was picked.
            guard case .paginationFailed(requestedPage: 1, _) = model.phase else {
                Issue.record("Expected the pick to have failed, got \(model.phase)")
                return
            }
            inbox.isOffline = false
            model.retry(auth: inbox.auth)
            try await inbox.settle(after: 3)
        } else if pending == .refreshedFilter {
            await model.refresh(auth: inbox.auth)
        }
        // Long enough for an old page that should not land.
        try await Task.sleep(for: .milliseconds(100))
        #expect(inbox.asked.allSatisfy { $0 == chosen })
        #expect(model.currentPage == chosen.page)
        #expect(AO3InboxPill.selected(in: model.currentFilterValues) == (pending == .page ? .unread : .replied))
        #expect(model.phase == .loaded)
    }

    /// A second pick while the first is on its way, after an action: the last one wins,
    /// and the request it replaced says nothing when it fails late.
    @Test func aSecondPickAfterAnActionWins() async throws {
        let inbox = try await FilteredInbox()
        let model = inbox.model
        let item = try #require(model.items.first)
        inbox.asked = []
        inbox.isHeld = true
        model.applyFilters(["filters[date]": "asc"], auth: inbox.auth)
        for _ in 0..<150 where inbox.asked.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        inbox.failsWhenReplaced = true
        let action = model.startItemAction(.delete, item: item, auth: inbox.auth)
        for _ in 0..<150 where inbox.asked.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.phase == .loaded)
        inbox.isHeld = false
        await action?.value

        inbox.isHeld = true
        model.applyFilters(AO3InboxPill.awaitingReply.values, auth: inbox.auth)
        for _ in 0..<150 where inbox.asked.count < 3 { try await Task.sleep(for: .milliseconds(20)) }
        model.applyFilters(AO3InboxPill.replied.values, auth: inbox.auth)
        for _ in 0..<150 where inbox.asked.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.phase == .loaded)
        inbox.isHeld = false
        try await inbox.settle(after: 4)
        #expect(inbox.asked.map(\.replied) == ["all", "all", "false", "true"])
        #expect(AO3InboxPill.selected(in: model.currentFilterValues) == .replied)
    }

    /// Another filter lands while an action is being sent: the reload is of that page.
    @Test func anActionReloadsThePageThatLandedMeanwhile() async throws {
        let inbox = try await FilteredInbox()
        let model = inbox.model
        let item = try #require(model.items.first)
        inbox.asked = []
        inbox.isHeld = true
        inbox.whileWriting = {
            inbox.isHeld = false
            try await inbox.settle(after: 1)
        }
        model.applyFilters(AO3InboxPill.replied.values, auth: inbox.auth)
        await model.startItemAction(.delete, item: item, auth: inbox.auth)?.value
        #expect(inbox.asked == [Asked(page: 1, replied: "true"), Asked(page: 1, replied: "true")])
        #expect(AO3InboxPill.selected(in: model.currentFilterValues) == .replied)
    }

    /// While another filter loads its old rows are hidden, so Select, Select All
    /// and the bulk actions cannot reach them; a retry of a failed filter hides
    /// them again and ends a selection made over them.
    @Test func selectionWaitsForANewFilterToLand() async throws {
        struct Offline: Error {}
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "alice", password: "password")
        let fixture = try #require(
            Bundle(for: BundleAnchor.self).url(forResource: "ao3_inbox_manage", withExtension: "html")
        )
        let full = try String(contentsOf: fixture, encoding: .utf8)
        var isHeld = false
        var isOffline = false
        let model = AO3InboxModel(pageLoader: { _, _, _, _, _ in
            while isHeld { try await Task.sleep(for: .milliseconds(10)) }
            if isOffline { throw Offline() }
            return AO3AuthorProfileFetcher.Page(html: full, isStale: false)
        })
        model.syncAuthenticationContext(auth: auth)
        await model.refresh(auth: auth)
        #expect(model.canSelectItems)

        isHeld = true
        model.applyFilters(AO3InboxPill.replied.values, auth: auth)
        #expect(model.isChangingFilter)
        #expect(!model.canSelectItems)
        model.beginSelection()
        #expect(!model.isSelecting)
        isHeld = false
        for _ in 0..<150 where model.isChangingFilter { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.canSelectItems)

        // A failed pick leaves the old rows in view, where selecting is fine.
        isOffline = true
        model.applyFilters(AO3InboxPill.awaitingReply.values, auth: auth)
        for _ in 0..<150 where model.isChangingFilter { try await Task.sleep(for: .milliseconds(20)) }
        guard case .paginationFailed = model.phase else {
            Issue.record("Expected a failed filter change, got \(model.phase)")
            return
        }
        model.beginSelection()
        #expect(model.isSelecting)

        isOffline = false
        isHeld = true
        model.retry(auth: auth)
        #expect(model.isChangingFilter)
        #expect(!model.isSelecting)
        #expect(!model.canSelectItems)
        isHeld = false
        for _ in 0..<150 where model.isChangingFilter { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.canSelectItems)
    }

    private final class BundleAnchor {}

    private func window(
        _ model: AO3InboxModel, auth: AO3AuthService, hears: @escaping (String) -> Void = { _ in }
    ) throws -> SweepWindow {
        let screen = NavigationStack {
            AccountInboxScreen(
                model: model, onOpen: { _ in }, onReply: { _ in }, onOpenChapter: { _ in },
                workContext: { AO3CommentsWorkContext(title: $0.workTitle, authors: []) },
                metadataTaskID: "", onEnrichVisible: {}
            )
        }
        return try SweepWindow(
            root: AnyView(screen
                .environment(\.loadingHandoffAnnouncer, hears)
                .environment(ThemeManager())
                .environment(auth)
                .environment(AppRouter())
                .environment(PrivacyGate())),
            size: CGSize(width: 393, height: 800)
        )
    }

    private func expectRows(_ count: Int, in host: SweepWindow) async throws {
        for _ in 0..<100 where rowCount(in: host.window) != count {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(rowCount(in: host.window) == count)
    }

    private func rowCount(in view: UIView) -> Int? {
        if let list = view as? UICollectionView {
            return (0 ..< list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }
        }
        return view.subviews.lazy.compactMap { rowCount(in: $0) }.first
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
