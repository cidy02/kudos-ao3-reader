import SwiftUI

/// The shared "On AO3" overflow-menu content. Comments always opens the unified
/// native read/write screen; Bookmark and the other authenticated actions remain
/// native. Only "Open on AO3" opens the website.
struct AO3WorkActionsMenu: View {
    let workID: Int
    @Bindable var actions: AO3WorkActionsModel
    /// Context for the native comments screen ("Comments"); optional so
    /// existing call sites keep working with just an id.
    var workContext = AO3CommentsWorkContext(title: "", authors: [])
    /// When shown from a reader, the AO3 story chapter to open comments on so the
    /// user lands on the chapter they're reading. nil (Work Detail) → All comments.
    var commentsInitialChapterPosition: Int?
    /// Fired when the requested subscribed state is confirmed, including an
    /// already-subscribed response. nil at call sites with nothing to
    /// hook, such as the reader.
    var onSubscribeSuccess: (() -> Void)? = nil
    var onKudosSuccess: (() -> Void)? = nil
    var shareURL: URL? = nil
    var hasGivenKudos: Bool = false
    var showsTopRow: Bool = true
    var commentCount: Int? = nil

    @Environment(AppRouter.self) private var router
    @Environment(AO3AuthService.self) private var auth

    var body: some View {
        if showsTopRow {
            AO3WorkActionsTopRow(
                workID: workID,
                actions: actions,
                onSubscribeSuccess: onSubscribeSuccess,
                onKudosSuccess: onKudosSuccess,
                shareURL: shareURL,
                hasGivenKudos: hasGivenKudos
            )
        }
        Section("On AO3") {
            Button {
                actions.startViewingComments(context: workContext,
                                             initialChapterPosition: commentsInitialChapterPosition)
            } label: {
                // One shape either way. A conditional Label-versus-tuple is a
                // different view type, and a menu can drop the icon on that branch.
                Text("Comments")
                if let text = WorkDetailCommentsRow.countText(commentCount) {
                    Text(text)
                }
                Image(systemName: "bubble.left.and.bubble.right")
            }
            .accessibilityLabel(WorkDetailCommentsRow.accessibilityLabel(count: commentCount))

            Button { actions.markForLater(workID: workID, auth: auth) } label: {
                Label("Mark for Later", systemImage: "clock.badge")
            }
            .disabled(actions.isWorking)

            // Always available — opens the work on AO3 in the in-app browser.
            Button { openWeb("/works/\(workID)") } label: {
                Label("Open on AO3", systemImage: "safari")
            }
        }
    }

    private func openWeb(_ path: String) {
        if let url = URL(string: "https://archiveofourown.org\(path)") {
            router.open(url)
        }
    }
}

struct AO3WorkActionsTopRow: View {
    let workID: Int
    @Bindable var actions: AO3WorkActionsModel
    var onSubscribeSuccess: (() -> Void)?
    var onKudosSuccess: (() -> Void)?
    /// The screen under the menu says why a kudos failed (Work Detail's stats card does).
    /// The macOS reader has no such place outside its end card.
    var showsKudosFailure = false
    var shareURL: URL?
    var hasGivenKudos: Bool
    /// The `sheetOrigin` id of the button that opened this menu, for the bookmark composer.
    var bookmarkOrigin: String?

    @Environment(AO3AuthService.self) private var auth
    @Environment(\.accentFill) private var accentFill

    var body: some View {
        MenuTopRow {
            let kudos = actions.kudosPhase(workID: workID, auth: auth, saved: hasGivenKudos)
            Button {
                let showsKudosFailure = showsKudosFailure
                actions.giveKudos(
                    workID: workID,
                    auth: auth,
                    failureShowsInPlace: { showsKudosFailure },
                    onSuccess: onKudosSuccess
                )
            } label: {
                Label(
                    kudos.title,
                    systemImage: MenuTopRowRules.kudosSymbol(isGiven: kudos.isFilled)
                )
            }
            .disabled(actions.isWorking || kudos.isFilled)
            .tint(kudos.isFilled ? accentFill : Color.primary)
            .accessibilityLabel(kudos.actionLabel)
            .accessibilityAddTraits(kudos == .given ? [.isSelected] : [])

            let isBookmarked = actions.isBookmarked(workID: workID, auth: auth)
            Button { actions.startBookmark(workID: workID, auth: auth, origin: bookmarkOrigin) } label: {
                Label(
                    isBookmarked ? "Edit Bookmark" : "Bookmark",
                    systemImage: MenuTopRowRules.bookmarkSymbol(isBookmarked: isBookmarked)
                )
            }
            .tint(isBookmarked ? accentFill : Color.primary)
            .accessibilityLabel(
                isBookmarked
                    ? "Edit Bookmark" : "Bookmark"
            )
            .accessibilityAddTraits(
                isBookmarked ? [.isSelected] : []
            )

            let isSubscribed = actions.workPageStates?.isSubscribed == true
            Button {
                actions.subscribe(
                    workID: workID, to: !isSubscribed, auth: auth, onSubscribed: onSubscribeSuccess
                )
            } label: {
                Label(
                    isSubscribed ? "Unsubscribe" : "Subscribe",
                    systemImage: MenuTopRowRules.subscribeSymbol(isSubscribed: isSubscribed)
                )
            }
            .disabled(actions.isWorking)
            .tint(isSubscribed ? accentFill : Color.primary)
            .accessibilityLabel(isSubscribed ? "Unsubscribe" : "Subscribe")
            .accessibilityAddTraits(
                isSubscribed ? [.isSelected] : []
            )

            ShareLink(item: shareURL ?? AO3AuthService.workURL(workID)) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
        // Menu content builds when the menu opens, so this fetch is user-driven.
        .onAppear { actions.refreshWorkPageStates(workID: workID, auth: auth) }
    }
}
