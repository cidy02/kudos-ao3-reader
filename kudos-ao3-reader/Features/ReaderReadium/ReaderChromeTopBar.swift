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
    let closeVisible: Bool
    let showsActions: Bool
    let mountsActions: Bool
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
                .accessibilityHidden(!closeVisible)
            Spacer(minLength: 0)
            if mountsActions {
                actions
                    // Stays mounted and fades while reading or reloading: removing glass snaps (T-562b).
                    .opacity(showsActions ? 1 : 0)
                    .allowsHitTesting(showsActions)
            }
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
                .accessibilityHidden(!showsActions)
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

    /// The position bar's buttons, from the reader's own group items: the only way to make them.
    /// The Duo bars hold these buttons themselves; the iPhone's bar has them only while reading.
    /// `items` is read only then (building them reads the work's files).
    func cardActions(
        layout: ReaderChromeLayout, items: @autoclosure () -> [ReaderDuoGroupItem]
    ) -> ReaderPositionCardActions {
        ReaderPositionCardActions(layout == .standard && self == .reading ? items() : [])
    }

    /// More in the iPhone's top bar: the reader's menu plus Work Details (the removed title pill's),
    /// less what this state shows outside More. Work Details sets `workDetail`, the binding the
    /// reader's Work Details sheet presents from.
    func more(
        pills: [ReaderFanMenuPill], shareURL: URL?, roundActions: [ReaderFanRoundAction], accentColor: Color,
        endCardBookmarksPage: Bool, workDetail: Binding<Bool>, accessibilityHidden: Bool = false
    ) -> ReaderFanMenu {
        let workDetails = ReaderChromeTopBar.workDetailsPill { workDetail.wrappedValue = true }
        return ReaderFanMenu(
            pills: pills + [workDetails], shareURL: shareURL, roundActions: roundActions,
            accentColor: accentColor, groupButtonSize: ReaderChromeTopBar.actionButtonSize,
            groupShows: shownOutsideMore(endCardBookmarksPage: endCardBookmarksPage),
            isAccessibilityHidden: accessibilityHidden
        )
    }

    /// The reader's group items (`ReaderFanMenu.groupItemIDs`) this state shows outside More: Aa
    /// always, the position bar's three while reading, and at the end the page bookmark when the
    /// end card toggles it (a work with no AO3 page, whose end card has no AO3 Bookmark).
    func shownOutsideMore(endCardBookmarksPage: Bool) -> Set<String> {
        let settings = ReaderChromeTopBar.settingsID
        switch self {
        case .reading:
            return Set([settings] + ReaderPositionCardActions.leadingIDs + ReaderPositionCardActions.trailingIDs)
        case .end: return endCardBookmarksPage ? [settings, "bookmark"] : [settings]
        case .opening: return [settings]
        }
    }
}

/// The iPhone board's buttons beside the compact bar's slider (T-627): Contents and Bookmark
/// before it, Read Aloud after. Each is the reader's existing item, as in the Duo group; the
/// Duo bars hold these themselves, so their card has none. Made only by
/// `ReaderPhoneChrome.cardActions`, so the reader cannot hand the bar a blank set by mistake.
struct ReaderPositionCardActions {
    static let leadingIDs = ["contents", "bookmark"]
    static let trailingIDs = ["readAloud"]

    let leading: [ReaderDuoGroupItem]
    let trailing: [ReaderDuoGroupItem]
    var isEmpty: Bool { leading.isEmpty && trailing.isEmpty }

    fileprivate init(_ items: [ReaderDuoGroupItem]) {
        leading = Self.leadingIDs.compactMap { id in items.first { $0.id == id } }
        trailing = Self.trailingIDs.compactMap { id in items.first { $0.id == id } }
    }
}
#endif
