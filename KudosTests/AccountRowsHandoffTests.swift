#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// A series, a named subscriptions list and a collection's items, each hosted as the app
/// shows it and answered from memory.
@MainActor
struct AccountRowsHandoffTests {
    enum Screen: CaseIterable {
        case series, followedSeries, followedAuthors, collectionItems

        var section: String {
            switch self {
            case .series: "Works"
            case .followedSeries: "Series"
            case .followedAuthors: "Authors"
            case .collectionItems: "Collection items"
            }
        }
    }

    @Test(arguments: Screen.allCases)
    func theSkeletonSaysItWaitsAndHandsOverToTheRows(screen: Screen) async throws {
        try await HandoffScreenHost.expectHandoff(of: screen.section) { Self.view(screen, answers: $0) }
    }

    /// The first load fails: the message, once, in the skeleton's place. Try Again is the
    /// skeleton again and one more request.
    @Test(arguments: Screen.allCases)
    func tryAgainGoesBackToTheSkeleton(screen: Screen) async throws {
        let host = try await HandoffScreenHost(prepare: { $0.failures = 1 }) { Self.view(screen, answers: $0) }
        defer { host.close() }
        #expect(try await host.window.read(until: "Try Again", attempts: 40).contains("Try Again"))
        try await Task.sleep(for: .milliseconds(300))

        host.answers.isHeld = true
        #expect(try await host.window.activate("Try Again"))
        let loading = "Loading \(screen.section)"
        let skeleton = try await host.window.read(until: loading, attempts: 40)
        #expect(skeleton.accessibility.contains(loading))
        #expect(!skeleton.contains("Try Again"))

        host.answers.release()
        await host.answers.isEmptied()
        #expect(try await host.window.read(until: "Elmwood", attempts: 40).contains("Elmwood"))
        #expect(host.answers.requests == 2)
    }

    /// Alice's answer is still out when bob signs in. Bob sees bob's rows and never hers.
    @Test(arguments: Screen.allCases)
    func aReadFromThePreviousAccountChangesNothing(screen: Screen) async throws {
        let host = try await HandoffScreenHost(prepare: { $0.isHeld = true }) { Self.view(screen, answers: $0) }
        defer { host.close() }
        await host.answers.reaches(1)
        try #require(host.answers.waiting == 1)
        host.answers.isHeld = false

        await host.answers.auth.logout()
        try await Task.sleep(for: .milliseconds(100))
        await host.answers.auth.login(username: "bob", password: "fixture")
        #expect(try await host.window.read(until: "Birchwood", attempts: 40).contains("Birchwood"))
        host.answers.release()
        await host.answers.isEmptied()
        let page = try await host.window.read(until: "Birchwood", attempts: 10)
        #expect(page.contains("Birchwood"))
        #expect(!page.contains("Elmwood"))
    }

    /// A refresh that fails leaves the rows, under a notice that says so.
    @Test(arguments: [Screen.series, .collectionItems])
    func aFailedRefreshKeepsTheRows(screen: Screen) async throws {
        let host = try await HandoffScreenHost { Self.view(screen, answers: $0) }
        defer { host.close() }
        #expect(try await host.window.read(until: "Elmwood", attempts: 40).contains("Elmwood"))
        host.answers.failures = 1
        try host.window.pullToRefresh()
        await host.answers.reaches(2)
        let failed = try await host.window.read(until: "Couldn't refresh", attempts: 40)
        #expect(failed.contains("Couldn't refresh"))
        #expect(failed.contains("Elmwood"))
        #expect(!failed.accessibility.contains { $0.hasPrefix("Loading ") })
    }

    /// Back from the page a row opened, the list reads AO3 again. When that fails its
    /// rows stay too.
    @Test func aFollowedListKeepsItsRowsWhenReadingItAgainFails() async throws {
        let path = HandoffTestPath()
        let host = try await HandoffScreenHost { answers in
            HandoffTestStack(path: path) { Self.list(.followedSeries, answers: answers) }
        }
        defer { host.close() }
        #expect(try await host.window.read(until: "Elmwood", attempts: 40).contains("Elmwood"))
        path.pushed = [1]
        #expect(try await host.window.read(until: "Pushed page", attempts: 40).contains("Pushed page"))
        host.answers.failures = 1
        path.pushed = []
        let failed = try await host.window.read(until: "Couldn't refresh", attempts: 40)
        #expect(failed.contains("Couldn't refresh"))
        #expect(failed.contains("Elmwood"))
    }

    /// Another tab's rows are not this one's: its own load starts from the skeleton.
    @Test func anotherTabOfTheItemsStartsFromTheSkeleton() async throws {
        let host = try await HandoffScreenHost { Self.view(.collectionItems, answers: $0) }
        defer { host.close() }
        #expect(try await host.window.read(until: "Elmwood", attempts: 40).contains("Elmwood"))
        host.answers.isHeld = true
        #expect(try await host.window.activate("Rejected", matchSubstring: true))
        let skeleton = try await host.window.read(until: "Loading Collection items", attempts: 40)
        #expect(skeleton.accessibility.contains("Loading Collection items"))
        #expect(!skeleton.contains("Elmwood"))
    }

    /// The name skeleton is as tall as the row it stands for.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [true, false])
    func theNameSkeletonIsAsTallAsItsRow(size: DynamicTypeSize, hasByline: Bool) async throws {
        func height(_ view: some View) -> CGFloat {
            UIHostingController(rootView: view.fixedSize(horizontal: false, vertical: true).dynamicTypeSize(size))
                .sizeThatFits(in: CGSize(width: 329, height: 10_000)).height
        }
        let author = try #require(AO3AuthorIdentity(displayName: "Wren", href: "/users/Wren"))
        let row = height(AO3NamedSubscriptionLabel(row: AO3NamedSubscription(
            path: "/series/1", name: "Salt", creators: hasByline ? [author] : [], unsubscribePath: nil
        )))
        let skeleton = height(AO3NamedSubscriptionSkeleton(hasByline: hasByline))
        #expect(row > 0)
        #expect(abs(row - skeleton) <= 1, "\(size): skeleton \(skeleton) against row \(row)")
    }

    // MARK: The screens

    private static func view(_ screen: Screen, answers: ChallengeAnswers) -> AnyView {
        AnyView(NavigationStack { list(screen, answers: answers) })
    }

    private static func list(_ screen: Screen, answers: ChallengeAnswers) -> AnyView {
        switch screen {
        case .series:
            var view = AO3SeriesDetailView(series: AO3SeriesSummary(
                id: 77, title: "Water Cycle", creatorNames: ["Wren"], creatorIdentities: [], fandoms: ["Dune"],
                summary: "", workCount: 1, dateUpdated: "", isRestricted: false,
                url: URL(string: "https://archiveofourown.org/series/77")!
            ))
            view.fetchPageHTML = { _ in try await answers.next(seriesHTML) }
            return AnyView(view)
        case .followedSeries, .followedAuthors:
            let scope: AO3SubscriptionsScope = screen == .followedSeries ? .series : .users
            var view = AO3NamedSubscriptionsList(
                tab: .constant(.ao3(scope)), scope: scope,
                palette: ThemeManager().scopePalette, kicker: "AO3 Account"
            )
            view.fetchPage = { _, _ in
                try await answers.next {
                    AO3NamedSubscriptionsPage(rows: [AO3NamedSubscription(
                        path: scope == .series ? "/series/1" : "/users/wren", name: $0,
                        creators: [], unsubscribePath: nil
                    )], currentPage: 1, totalPages: 1)
                }
            }
            return AnyView(view)
        case .collectionItems:
            var view = AO3CollectionItemsView(slug: "salt", title: "Salt works")
            view.fetchItems = { tab, page in
                try await answers.next {
                    AO3CollectionItemsPage(
                        items: [AO3CollectionItem(
                            id: 1, collectionSlug: "salt", collectionTitle: "Salt works", workTitle: $0,
                            userApprovalField: "a", collectionApprovalField: "b", unrevealedField: "c",
                            anonymousField: "d", removeField: "e"
                        )],
                        tab: tab, currentPage: page, totalPages: 1,
                        actionURL: AO3CollectionURL.items(slug: "salt", tab: tab, page: page), csrfToken: "token"
                    )
                }
            }
            return AnyView(view)
        }
    }

    /// A series page with one work. AO3's own blurb markup, as in
    /// `ao3_series_show_signed_in.html`, with the rating a cover would need.
    private static func seriesHTML(title: String) -> String {
        """
        <div id="main" class="series-show region">
          <h2 class="heading">Water Cycle</h2>
          <ul class="series work index group">
            <li id="work_501" class="work blurb group" role="article">
              <div class="header module">
                <h4 class="heading"><a href="/works/501">\(title)</a>
                  by <a rel="author" href="/users/wren/pseuds/wren">wren</a></h4>
                <h5 class="fandoms heading"><a class="tag" href="/tags/Dune/works">Dune</a></h5>
                <ul class="required-tags">
                  <li><a class="help symbol question modal"><span class="rating-general-audience rating" \
        title="General Audiences"><span class="text">General Audiences</span></span></a></li>
                </ul>
                <p class="datetime">12 Oct 2026</p>
              </div>
              <dl class="stats"><dd class="words">1,200</dd><dd class="chapters">1/1</dd></dl>
            </li>
          </ul>
        </div>
        """
    }
}

@MainActor
@Observable
private final class HandoffTestPath {
    var pushed: [Int] = []
}

private struct HandoffTestStack<Root: View>: View {
    @Bindable var path: HandoffTestPath
    @ViewBuilder let root: () -> Root

    var body: some View {
        NavigationStack(path: $path.pushed) {
            root().navigationDestination(for: Int.self) { _ in Text("Pushed page") }
        }
    }
}
#endif
