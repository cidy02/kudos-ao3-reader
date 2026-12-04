#if os(iOS)
import SwiftUI

/// The reader's floating close button (44pt glass circle), shared by the top bar
/// and the failed-to-open state so both offer the exact same way out.
struct ReaderChromeCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // The board's xmark (owner's call, 2026-12-03), at the Duo close button's size.
            Image(systemName: "xmark")
                .font(.system(size: 17, weight: .semibold))
                // Neutral, not the theme tint — Close has no active state to
                // signal, same reasoning as the fan menu's own controls.
                .foregroundStyle(Color.primary)
                .frame(width: 44, height: 44)
                // A thin glyph is a very small hit target on its own; the
                // content shape restores the full 44pt circle a .plain button
                // would otherwise not accept taps across.
                .contentShape(Circle())
        }
        // .plain so the color above is this view's own explicit choice rather
        // than whatever the ambient button style would impose.
        .buttonStyle(.plain)
        .glassEffect(.regular, in: Circle())
        .accessibilityLabel("Close reader")
        // A fixed-size glyph in a fixed circle: the large content viewer stands in for Dynamic Type.
        .accessibilityShowsLargeContentViewer()
    }
}

/// The reader's floating top chrome (`iPhone-Reader`, owner's call 2026-12-03): Close at the
/// leading edge, `Aa` and More in one glass capsule at the trailing edge, and no title. Work
/// Details, which the old title pill opened, is a row in More.
struct ReaderChromeTopBar: View {
    /// Themes & Settings, the reader's existing item ("Aa").
    let settings: ReaderDuoGroupItem?
    /// `Aa` and More come and go with the chrome; Close also stays up while the book opens.
    var showsActions = true
    let onClose: () -> Void
    let more: ReaderFanMenu

    /// Where every other page's round bar buttons sit: 16pt from the screen's edge,
    /// their top on the safe area's. The reader's own were 12pt in and 8pt lower, so
    /// the back button jumped down and sideways on the way into a work.
    static let edgeInset: CGFloat = 16
    /// Each half of the trailing capsule (the board's 46 × 44).
    static let actionButtonSize = CGSize(width: 46, height: 44)
    /// The group item the capsule shows; Contents, Bookmark and Read Aloud are the bottom bar's.
    static let settingsID = "settings"

    var body: some View {
        // Leading before trailing, so VoiceOver reads Close, then Aa, then More.
        HStack(spacing: 10) {
            ReaderChromeCloseButton(action: onClose)
            Spacer(minLength: 0)
            actions
                // Stays mounted and fades: a glass view removed outright snaps (T-562b).
                .opacity(showsActions ? 1 : 0)
                .allowsHitTesting(showsActions)
                .accessibilityHidden(!showsActions)
        }
        // The host layer adds no inset of its own.
        .padding(.horizontal, Self.edgeInset)
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if let settings {
                Button(action: settings.action) {
                    Text(settings.text ?? "Aa")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: Self.actionButtonSize.width, height: Self.actionButtonSize.height)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!settings.isEnabled)
                .accessibilityLabel(settings.accessibilityLabel)
                .accessibilityShowsLargeContentViewer()
            }
            more
        }
        .glassEffect(.regular, in: Capsule())
    }

    /// Work Details, which the removed title pill opened, as a row in More.
    static func workDetailsPill(open: @escaping () -> Void) -> ReaderFanMenuPill {
        ReaderFanMenuPill(id: "details", title: "Work Details", systemImage: "info.circle", action: open)
    }

    /// Close (and the bottom title pill) show with the chrome, and also while the book opens
    /// (`States-Loading`) so a slow open can be left. A failed open draws its own Close.
    static func showsClose(chromeVisible: Bool, isFailed: Bool, isOpening: Bool) -> Bool {
        chromeVisible || (isOpening && !isFailed)
    }
}

/// The iPhone reader's chrome in each state (T-627). The reader builds its bottom pill, the
/// position bar's buttons and More from this, so whatever the bars leave out is in More.
enum ReaderPhoneChrome: Equatable {
    /// Close and the work's title over an empty track (`States-Loading`).
    case opening
    /// Aa and More above; Contents, Bookmark and Read Aloud beside the slider.
    case reading
    /// Aa and More above; the end card in place of the position bar, so More takes back
    /// Contents, Bookmark and Read Aloud.
    case end

    /// The opening pill (with Close) wins until the first page shows: a reload (a new font)
    /// keeps the last end flag until Readium reports a viewport.
    static func resolve(hasPresentedFirstPage: Bool, isAtPublicationEnd: Bool) -> Self {
        guard hasPresentedFirstPage else { return .opening }
        return isAtPublicationEnd ? .end : .reading
    }

    /// The reader's group items (`ReaderFanMenu.groupItemIDs`) the bars show in this state.
    var barItemIDs: Set<String> {
        let card = self == .reading ? ReaderPositionCardActions.leadingIDs + ReaderPositionCardActions.trailingIDs : []
        return Set([ReaderChromeTopBar.settingsID] + card)
    }

    /// The position bar's buttons: none on the opening pill, and no bar under the end card.
    func cardActions(_ items: [ReaderDuoGroupItem]) -> ReaderPositionCardActions? {
        self == .reading ? ReaderPositionCardActions(items) : nil
    }

    /// More in the top bar's capsule: the reader's menu plus Work Details (the removed title
    /// pill's), less what the bars show.
    func more(
        pills: [ReaderFanMenuPill], shareURL: URL?, roundActions: [ReaderFanRoundAction],
        accentColor: Color, openWorkDetails: @escaping () -> Void
    ) -> ReaderFanMenu {
        ReaderFanMenu(
            pills: pills + [ReaderChromeTopBar.workDetailsPill(open: openWorkDetails)],
            shareURL: shareURL, roundActions: roundActions, accentColor: accentColor,
            groupButtonSize: ReaderChromeTopBar.actionButtonSize, groupShows: barItemIDs
        )
    }
}
#endif
