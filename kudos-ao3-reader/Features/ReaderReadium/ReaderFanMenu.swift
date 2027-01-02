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
    /// Set on the kudos button: its glyph is the shared `KudosHeart`.
    var kudos: KudosPhase?
    let action: () -> Void
    /// Optional companion command. Read Aloud uses it for settings.
    var settingsAction: (() -> Void)?

    /// A pending kudos is filled but not yet given, so VoiceOver does not call it selected.
    var isSelected: Bool { isEmphasized && kudos != .pending }

    func withSettingsAction(_ handler: @escaping () -> Void) -> ReaderFanRoundAction {
        var copy = self
        copy.settingsAction = handler
        return copy
    }
}

/// The Duo reader's native "more" menu (the iPhone opens `ReaderPhoneFanMenu`, T-645). A MenuTopRow with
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
        let resolved = self.resolved
        Menu {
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
                .accessibilityAddTraits(action.isSelected ? [.isSelected] : [])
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
        .readerSheetControl(.more)
        .tint(Color.primary)
        // The rail's menu opens upward from low on the screen; keep the board's
        // order (top row first) instead of the system's mirrored one.
        .menuOrder(groupButtonSize == nil ? .automatic : .fixed)
    }

    var triggerGlyph: some View {
        // Like Close, the icon is fixed inside its hit target and has a large content viewer.
        Image(systemName: "ellipsis")
            .font(.system(size: 18, weight: groupButtonSize == nil ? .semibold : .regular))
    }

    private func rowTitle(for action: ReaderFanRoundAction) -> String {
        switch action.id {
        case "original": return "Original File"
        case "rotationLock": return "Rotation Lock"
        case "bookmark": return "Bookmark"
        default: return action.accessibilityLabel
        }
    }
}

/// The iPhone reader's top-right fan (owner's call 2026-12-05, T-645; supersedes T-489's native
/// menu for the iPhone reader only): the ••• glass button morphs into separate glass pills
/// (Contents, Bookmarks, Find, Comments, Rebuild, Themes & Settings, Work Details), then a row
/// of round quick actions (Share, Kudos, Original, Read Aloud, Rotation Lock, Bookmark). Restored
/// from `092aac230^`. The Duo bars keep `ReaderFanMenu`'s native menu.
///
/// As in Apple Books, the button is replaced by the menu: open hides it, close brings it back.
/// The host supplies the tap-anywhere-else backdrop (`dismissBackdrop`); VoiceOver gets the
/// standard escape gesture. The morph is the system's Liquid Glass one: a
/// `GlassEffectContainer` plus a `glassEffectID` per item that the button shares with the first pill.
struct ReaderPhoneFanMenu: View {
    @Binding var isOpen: Bool
    /// The menu `ReaderPhoneChrome.more` builds: its items, share URL, colour and hidden ids.
    let menu: ReaderFanMenu
    let reduceMotion: Bool
    /// The width the fan may take: a six-button row (an AO3 work converted from a file) is wider
    /// than a 320 pt screen, so the buttons narrow to fit.
    var availableWidth: CGFloat = .infinity
    /// The reading page's colour, laid inside the glass so words over text can be read.
    var pageFill: Color?

    @Namespace private var glassNamespace

    private static let roundActionWidth: CGFloat = 52
    private static let roundActionHeight: CGFloat = 46
    /// A round button with its one-word name under the symbol.
    private static let namedActionHeight: CGFloat = 58
    private static let rowSpacing: CGFloat = 9
    /// The button shares this with the first pill, so the system morphs one into the other.
    private static let rootGlassID = "reader-fan-root"

    /// The fan's pills and round actions, after the caller's hidden ids (the end card's bookmark).
    /// Extracted so tests check exactly what `body` lays out.
    static func items(of menu: ReaderFanMenu) -> (pills: [ReaderFanMenuPill], round: [ReaderFanRoundAction]) {
        (menu.pills.filter { !menu.hidesIDs.contains($0.id) },
         menu.roundActions.filter { !menu.hidesIDs.contains($0.id) })
    }

    private var items: (pills: [ReaderFanMenuPill], round: [ReaderFanRoundAction]) { Self.items(of: menu) }

    /// Pills span the round row beneath them, so the menu reads as one block with flush edges; never
    /// narrower than the longest row title needs at the fixed 15.5 pt label, never wider than `available`.
    static func widths(roundCount: Int, available: CGFloat) -> (pill: CGFloat, round: CGFloat) {
        let count = CGFloat(max(roundCount, 1))
        let spacing = (count - 1) * rowSpacing
        let round = min(roundActionWidth, ((available - spacing) / count).rounded(.down))
        return (max(count * round + spacing, min(250, available)), round)
    }

    private var widths: (pill: CGFloat, round: CGFloat) {
        Self.widths(roundCount: items.round.count + (menu.shareURL == nil ? 0 : 1), available: availableWidth)
    }

    private var pillWidth: CGFloat { widths.pill }

    var body: some View {
        // Landscape and the largest sizes: the open fan scrolls rather than run off screen.
        ViewThatFits(in: .vertical) {
            container
            ScrollView(.vertical) { container }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: pillWidth)
        }
        .tint(menu.accentColor)
        // Open, the fan is modal: the reader hides everything else from VoiceOver too (`fanMenuOpen`).
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isOpen ? .isModal : [])
        .accessibilityHidden(menu.isAccessibilityHidden)
        // Over the container's glass: drawn inside it, the mark came out at a third of its strength.
        // Kept outside `.accessibilityHidden(menu.isAccessibilityHidden)` so `false` does not undo
        // this decorative glyph's own hidden flag.
        .overlay(alignment: .topTrailing) {
            if !isOpen {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 44, height: 44)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // Where ••• stands, open or folded: the sheet a pill opens grows out of it.
        .overlay(alignment: .topTrailing) {
            Color.clear
                .frame(width: 44, height: 44)
                .readerSheetAnchor(.more)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var container: some View {
        GlassEffectContainer(spacing: Self.rowSpacing) {
            VStack(alignment: .trailing, spacing: Self.rowSpacing) {
                if isOpen {
                    // With the button gone while open, VoiceOver's two-finger scrub closes the fan; only
                    // while open, so a closed ••• does not swallow the reader's own escape.
                    Group {
                        ForEach(items.pills) { pill(for: $0) }
                        // Speaking, the mini player holds these; idle, they get a named row.
                        if let readAloud = items.round.first(where: { $0.id == "readAloud" }),
                           !readAloud.isEmphasized, let settings = readAloud.settingsAction {
                            pill(for: ReaderFanMenuPill(id: "readAloudSettings", title: "Read Aloud Settings",
                                                        systemImage: "gearshape", action: settings))
                        }
                        HStack(spacing: Self.rowSpacing) {
                            if let shareURL = menu.shareURL { shareButton(shareURL) }
                            ForEach(items.round) { roundActionButton($0) }
                        }
                    }
                    .accessibilityAction(.escape) { close() }
                } else {
                    toggleButton
                }
            }
        }
    }

    private func pill(for pill: ReaderFanMenuPill) -> some View {
        Button {
            close()
            pill.action()
        } label: {
            HStack(spacing: 12) {
                // Neutral: plain navigation rows with no on/off state to signal.
                Text(pill.title)
                    .font(.system(size: 15.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(pill.isEnabled ? .primary : .secondary)
                Spacer(minLength: 8)
                // A fixed size, as the label has: left to Dynamic Type it grew out of its 46 pt pill.
                Image(systemName: pill.systemImage)
                    .font(.system(size: 17))
                    .foregroundStyle(pill.isEnabled ? Color.primary : Color.secondary)
            }
            .padding(.horizontal, 18)
            .frame(width: pillWidth, height: Self.roundActionHeight)
            // .plain draws no background, so without this only the glyphs take the tap.
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .background { pageWash }
        .glassEffect(.regular, in: .capsule)
        .glassEffectID(pill.id == items.pills.first?.id ? Self.rootGlassID : pill.id, in: glassNamespace)
        .disabled(!pill.isEnabled)
        .accessibilityLabel(pill.title)
        // Fixed-size text in a fixed pill: the large content viewer stands in for Dynamic Type.
        .accessibilityShowsLargeContentViewer { Label(pill.title, systemImage: pill.systemImage) }
    }

    /// The page's colour at 80% inside a pill's glass. The page is not dimmed.
    @ViewBuilder private var pageWash: some View {
        if let pageFill { Capsule().fill(pageFill.opacity(0.8)) }
    }

    /// One word under each round button's symbol.
    static func shortName(id: String, label: String, isActive: Bool = false) -> String {
        switch id {
        case "readAloud": isActive ? "Stop" : "Listen"
        case "rotationLock": "Rotation"
        case "original": "Original"
        case "kudos": "Kudos"
        case "bookmark": "Bookmark"
        default: label.split(separator: " ").first.map(String.init) ?? label
        }
    }

    private func actionName(_ name: String, color: Color) -> some View {
        Text(name)
            .font(.caption2.weight(.medium))
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.45)
            .padding(.horizontal, 3)
    }

    private func shareButton(_ url: URL) -> some View {
        ShareLink(item: url) {
            VStack(spacing: 3) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 17))
                    .foregroundStyle(Color.primary)
                actionName("Share", color: .primary)
            }
            .frame(width: widths.round)
            .frame(minHeight: Self.namedActionHeight)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .background { pageWash }
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("share", in: glassNamespace)
        .accessibilityLabel("Share")
        .accessibilityShowsLargeContentViewer { Label("Share", systemImage: "square.and.arrow.up") }
    }

    /// Neutral glass by default; an active toggle (locked, speaking, bookmarked, kudos given) is a
    /// solid app-colour fill with a white glyph, so its state is obvious.
    private func roundActionButton(_ action: ReaderFanRoundAction) -> some View {
        // Ink that reads on the app colour, light or dark (a custom accent can be pale).
        let glyphColor: Color = action.isEmphasized
            ? ThemeManager.label(on: menu.accentColor) : (action.isEnabled ? .primary : Color.primary.opacity(0.45))
        // The fan folds as the settings sheet starts, as it does for a pill.
        let settings = action.settingsAction.map { open in { close(); open() } }
        return LongPressableRoundAction(action: action, settings: settings) {
            VStack(spacing: 3) {
                roundActionGlyph(action, color: glyphColor)
                actionName(Self.shortName(id: action.id, label: action.accessibilityLabel,
                                          isActive: action.isEmphasized), color: glyphColor)
            }
            .frame(width: widths.round)
            .frame(minHeight: Self.namedActionHeight)
            .contentShape(.capsule)
        }
        .background { if action.isEmphasized { Capsule().fill(menu.accentColor) } else { pageWash } }
        .glassEffect(action.isEmphasized ? .clear : .regular, in: .capsule)
        .glassEffectID(action.id, in: glassNamespace)
        // Read Aloud stays pressable while it can't speak: its long press is the way to the voice
        // settings, and a missing voice is when they are needed. Its tap does nothing then.
        .disabled(!action.isEnabled && action.settingsAction == nil)
        .accessibilityLabel(action.accessibilityLabel)
        // Only where the button stays enabled (Read Aloud, for its long press); `.disabled` already says "dimmed".
        .accessibilityHint(!action.isEnabled && action.settingsAction != nil ? "Unavailable" : "")
        .accessibilityShowsLargeContentViewer {
            Label(action.accessibilityLabel, systemImage: action.systemImage)
        }
        // VoiceOver cannot long-press: Read Aloud's settings are a custom action too. Offered
        // even while Read Aloud can't start, since a missing voice is when they are needed.
        .accessibilityActions {
            if let settings {
                Button("Read Aloud Settings", action: settings)
            }
        }
        .accessibilityAddTraits(action.isSelected ? [.isSelected] : [])
    }

    @ViewBuilder
    private func roundActionGlyph(_ action: ReaderFanRoundAction, color: Color) -> some View {
        let image = Image(systemName: action.systemImage)
            .font(.system(size: 17))
            .foregroundStyle(color)
            .contentTransition(.symbolEffect(.replace))
        if let kudos = action.kudos {
            KudosHeart(phase: kudos)
                .font(.system(size: 17))
                .foregroundStyle(color)
        } else if action.id == "rotationLock", !reduceMotion {
            image.symbolEffect(.rotate.byLayer, options: .nonRepeating, value: action.isEmphasized)
        } else {
            image
        }
    }

    private var toggleButton: some View {
        Button {
            if reduceMotion { isOpen = true } else { withAnimation(Self.morph) { isOpen = true } }
        } label: {
            // Empty: the mark is drawn over the container's glass (see `body`).
            Color.clear.frame(width: 44, height: 44).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: Circle())
        .glassEffectID(Self.rootGlassID, in: glassNamespace)
        .accessibilityLabel("More")
        .accessibilityShowsLargeContentViewer { Label("More", systemImage: "ellipsis") }
        .readerSheetFocus(.more)
    }

    /// A gently damped spring, shared by open and close so both directions match.
    static let morph: Animation = AppMotion.grow.full

    /// Closes with the open animation, or at once under Reduce Motion.
    static func close(isOpen: Binding<Bool>, reduceMotion: Bool) {
        if reduceMotion { isOpen.wrappedValue = false } else { withAnimation(morph) { isOpen.wrappedValue = false } }
    }

    private func close() { Self.close(isOpen: $isOpen, reduceMotion: reduceMotion) }

    /// An invisible full-screen tap target under the open fan and over the other chrome: the first
    /// tap outside the fan closes it and leaves the chrome up, unlike a tap on the page. Hidden from
    /// VoiceOver, which closes the fan with its escape gesture.
    static func dismissBackdrop(isOpen: Binding<Bool>, reduceMotion: Bool) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { close(isOpen: isOpen, reduceMotion: reduceMotion) }
            .accessibilityHidden(true)
    }

    /// A round action whose tap and long press do not both fire: a completed hold also satisfies the
    /// button's tap on release, so the tap within `suppressTapWindow` of a hold is swallowed. A
    /// timestamp, not a flag, because the hold presents a sheet that may cancel the touch and a
    /// flag could latch and eat the next real tap.
    private struct LongPressableRoundAction<Content: View>: View {
        let action: ReaderFanRoundAction
        /// The hold's action, or nil for a button that has none.
        let settings: (() -> Void)?
        @ViewBuilder var content: () -> Content
        @State private var longPressedAt: Date?

        var body: some View {
            Button {
                if let longPressedAt, Date().timeIntervalSince(longPressedAt) < readerFanSuppressTapWindow {
                    self.longPressedAt = nil
                    return
                }
                guard action.isEnabled else { return }
                action.action()
            } label: {
                content()
            }
            .buttonStyle(.plain)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                    guard let settings else { return }
                    longPressedAt = Date()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    settings()
                }
            )
        }
    }
}

/// File scope because a generic type cannot hold a static stored property.
private let readerFanSuppressTapWindow: TimeInterval = 1.0
#endif
