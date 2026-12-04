#if os(iOS)
import SwiftUI

/// One labelled row in the fanned-out menu (Contents, Bookmarks & Notes, Find,
/// Themes & Settings).
struct ReaderFanMenuPill: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    /// False for capabilities not yet wired up (e.g. Find in Work before its
    /// search integration lands) — shown, but inert and visibly dimmed rather
    /// than silently doing nothing.
    var isEnabled = true
    let action: () -> Void
}

/// One of the reader's existing quick actions, retained when the old fan is
/// presented as a native menu.
struct ReaderFanRoundAction: Identifiable {
    let id: String
    let systemImage: String
    let accessibilityLabel: String
    var isEnabled = true
    /// When true, the symbol is filled and uses the app colour.
    var isEmphasized = false
    let action: () -> Void
    /// Optional companion command. Read Aloud uses it for settings.
    var settingsAction: (() -> Void)?

    func withSettingsAction(_ handler: @escaping () -> Void) -> ReaderFanRoundAction {
        var copy = self
        copy.settingsAction = handler
        return copy
    }
}

/// The top-right "more" menu for the reader. Features a MenuTopRow with
/// Find, Comments, Read Aloud, Share, followed by rows for Contents,
/// Bookmarks & Highlights, Themes & Settings, etc.
/// (Spec board 27 and component `Menu top row`).
struct ReaderFanMenu: View {
    let pills: [ReaderFanMenuPill]
    /// The work's AO3 URL, shared via a native `ShareLink`. nil for works with no AO3 origin (imported EPUBs).
    let shareURL: URL?
    let roundActions: [ReaderFanRoundAction]
    /// The app control colour (`ThemeManager.effectiveTint`), kept independent
    /// of the work, fandom, queue, and reader paper colours.
    let accentColor: Color
    /// Set when the button sits in an action group (the Duo rail or top bar) at this
    /// size: the menu drops what the bars show (`groupShows`), and the button takes
    /// the group's glass. The iPhone's button is on its own, so this stays nil there.
    var groupButtonSize: CGSize?
    /// The group items the bars beside this button show. The Duo bars hold all four.
    var groupShows: Set<String> = ReaderFanMenu.groupItemIDs
    /// Rows the caller hides on top of the group filter. The iPhone end card hides
    /// the page bookmark when that card is the one toggle for it.
    var hidesIDs: Set<String> = []
    var isAccessibilityHidden = false

    #if DEBUG
    // The peel host owns a separate hosting controller. Observe the visible phone menu
    // here so a hosted test can press its items without opening the native popover.
    static var observePhoneMenuItemsForTests: ((AnyView) -> Void)?
    #endif

    /// Items the Duo action group shows itself (T-562a, Duo boards).
    static let groupItemIDs: Set<String> = ["contents", "settings", "bookmark", "readAloud"]

    /// Resolved menu entries for either the standard menu or the Duo rail/top-bar
    /// menu. Extracted so tests exercise the exact filtering `body` renders.
    struct ResolvedItems {
        let find: ReaderFanMenuPill?
        let comments: ReaderFanMenuPill?
        let readAloud: ReaderFanRoundAction?
        let pillRows: [ReaderFanMenuPill]
        let roundActionRows: [ReaderFanRoundAction]
        let readAloudSettings: (() -> Void)?
        let rebuild: ReaderFanMenuPill?
    }

    static func resolvedItems(
        pills: [ReaderFanMenuPill],
        roundActions: [ReaderFanRoundAction],
        inGroup: Bool,
        groupShows: Set<String> = groupItemIDs,
        hidesIDs: Set<String> = []
    ) -> ResolvedItems {
        let shown: (String) -> Bool = { !hidesIDs.contains($0) && (!inGroup || !groupShows.contains($0)) }
        let readAloudEntry = roundActions.first { $0.id == "readAloud" }
        return ResolvedItems(
            find: pills.first { $0.id == "find" },
            comments: pills.first { $0.id == "comments" },
            readAloud: shown("readAloud") ? readAloudEntry : nil,
            pillRows: pills.filter {
                $0.id != "find" && $0.id != "comments" && $0.id != "rebuild" && shown($0.id)
            },
            roundActionRows: roundActions.filter { $0.id != "readAloud" && shown($0.id) },
            // Shown even while Read Aloud can't start: since T-562b this and the mini
            // player are the reader's only ways to the voice settings (the Themes &
            // Settings form no longer carries them), and a missing voice is exactly
            // when they are needed.
            readAloudSettings: readAloudEntry?.settingsAction,
            rebuild: pills.first { $0.id == "rebuild" }
        )
    }

    /// What `body` shows.
    var resolved: ResolvedItems {
        Self.resolvedItems(
            pills: pills, roundActions: roundActions, inGroup: groupButtonSize != nil,
            groupShows: groupShows, hidesIDs: hidesIDs
        )
    }

    var body: some View {
        let items = menuItems
        #if DEBUG
        if groupButtonSize == nil, !isAccessibilityHidden {
            Self.observePhoneMenuItemsForTests?(AnyView(items))
        }
        #endif
        return Menu {
            items
        } label: {
            triggerGlyph
                .foregroundStyle(Color.primary)
                .frame(width: groupButtonSize?.width ?? 44, height: groupButtonSize?.height ?? 44)
                .contentShape(groupButtonSize == nil ? AnyShape(Circle()) : AnyShape(Capsule()))
        }
        .buttonStyle(.plain)
        .glassEffect(groupButtonSize == nil ? .regular : .identity, in: Circle())
        .accessibilityLabel("More")
        .accessibilityShowsLargeContentViewer {
            Label("More", systemImage: "ellipsis")
        }
        .accessibilityHidden(isAccessibilityHidden)
        .tint(Color.primary)
        // The rail's menu opens upward from low on the screen; keep the board's
        // order (top row first) instead of the system's mirrored one.
        .menuOrder(groupButtonSize == nil ? .automatic : .fixed)
    }

    @ViewBuilder
    private var menuItems: some View {
        let resolved = self.resolved
        MenuTopRow {
            if let find = resolved.find {
                Button(action: find.action) {
                    Label("Find", systemImage: find.systemImage)
                }
                .disabled(!find.isEnabled)
                .accessibilityLabel("Find")
            }

            if let comments = resolved.comments {
                Button(action: comments.action) {
                    Label(comments.title, systemImage: comments.systemImage)
                }
                .disabled(!comments.isEnabled)
            }

            if let readAloud = resolved.readAloud {
                Button(action: readAloud.action) {
                    Label(
                        readAloud.isEmphasized ? "Stop Read Aloud" : "Read Aloud",
                        systemImage: MenuTopRowRules.readAloudSymbol(
                            isActive: readAloud.isEmphasized
                        )
                    )
                }
                .disabled(!readAloud.isEnabled)
                .tint(readAloud.isEmphasized ? accentColor : Color.primary)
                .accessibilityLabel(readAloud.accessibilityLabel)
                .accessibilityAddTraits(readAloud.isEmphasized ? [.isSelected] : [])
            }

            if let shareURL {
                ShareLink(item: shareURL) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }

        ForEach(resolved.pillRows) { pill in
            Button(action: pill.action) {
                Label(pill.title, systemImage: pill.systemImage)
            }
            .disabled(!pill.isEnabled)
        }

        ForEach(resolved.roundActionRows) { action in
            Button(action: action.action) {
                Label(rowTitle(for: action), systemImage: action.systemImage)
            }
            .disabled(!action.isEnabled)
            .tint(action.isEmphasized ? accentColor : Color.primary)
            .accessibilityLabel(action.accessibilityLabel)
            .accessibilityAddTraits(action.isEmphasized ? [.isSelected] : [])
        }

        if let settings = resolved.readAloudSettings {
            Button(action: settings) {
                Label("Read Aloud Settings", systemImage: "gearshape")
            }
        }

        if let rebuild = resolved.rebuild {
            Divider()
            Button(action: rebuild.action) {
                Label(rebuild.title, systemImage: rebuild.systemImage)
            }
            .disabled(!rebuild.isEnabled)
        }
    }

    var triggerGlyph: some View {
        // Like Close, the icon is fixed inside its hit target and has a large content viewer.
        Image(systemName: "ellipsis")
            .font(.system(size: 18, weight: groupButtonSize == nil ? .semibold : .regular))
    }

    private func rowTitle(for action: ReaderFanRoundAction) -> String {
        switch action.id {
        case "kudos": return ReaderEndCopy.kudosButtonTitle(given: action.isEmphasized)
        case "original": return "Original File"
        case "rotationLock": return "Rotation Lock"
        case "bookmark": return "Bookmark"
        default: return action.accessibilityLabel
        }
    }
}
#endif
