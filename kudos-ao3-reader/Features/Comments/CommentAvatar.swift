import SwiftUI

#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

/// Tappable author avatar for comments — uses `AO3Comment.profileRoute` (same
/// gate as byline / composer). Guests, deleted comments, and missing open
/// handlers stay decorative.
///
/// Prefer this over a bare `Button` + `CommentAvatar` in List rows: comment
/// cards do not use `cardNavigation` today, so a plain Button is fine. If a
/// future change puts these rows behind a NavigationLink, switch the open
/// gesture to `highPriorityGesture` (see `AO3AuthorBylineView`) so the row
/// link does not stack on top of the profile.
struct CommentAuthorAvatarButton: View {
    let comment: AO3Comment
    var size: CGFloat = 40
    /// Layout width of the rail column (defaults to `size`). Keeps the spine
    /// geometry stable even when the hit target is larger than the circle.
    var columnWidth: CGFloat?
    var onOpenAuthor: ((AO3AuthorRoute) -> Void)?

    /// Minimum touch target (HIG); visual avatar may be smaller.
    private let minimumHit: CGFloat = 44

    var body: some View {
        let width = columnWidth ?? size
        let visual = CommentAvatar(comment: comment, size: size)
        let hit = max(minimumHit, size)

        // Layout footprint stays `width × size` for the reply rail. The tappable
        // control is overlaid at ≥44×44 and is allowed to extend slightly into
        // neighboring space (no clip) so hit testing is not clamped by the rail.
        //
        // Centred, not top-aligned: top alignment pinned the 44pt box's top to the
        // slot's, which left the visible circle (centred in that box) sitting
        // `(44 - size) / 2` below its own slot — 11pt at 22pt, far enough for the
        // elbow, which aims at the slot's centre, to miss the avatar entirely.
        ZStack {
            Color.clear
                .frame(width: width, height: size)

            if let route = comment.profileRoute, let open = onOpenAuthor {
                Button {
                    open(route)
                } label: {
                    visual
                        .frame(width: size, height: size)
                        .frame(width: hit, height: hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View \(comment.author)'s profile")
                .accessibilityHint("Opens author profile")
            } else {
                visual
                    .frame(width: width, height: size, alignment: .top)
            }
        }
        .frame(width: width, height: size)
        // Do not `.clipped()` — overflow is intentional for the expanded hit box.
    }
}

struct CommentAvatar: View {
    struct TintPalette: Equatable {
        let background: Color
        let foreground: Color
        let border: Color
    }

    private let isGuest: Bool
    private let avatarURL: URL?
    /// Whose avatar this is, used only for the no-image fallback. Optional so a
    /// caller without a name still gets the generic glyph rather than nothing.
    private let name: String?
    var size: CGFloat = 40

    @Environment(ThemeManager.self) private var theme
    @State private var loadedImage: Image?

    private var imageURL: URL? {
        isGuest ? nil : avatarURL
    }

    init(comment: AO3Comment, size: CGFloat = 40) {
        isGuest = comment.isGuest
        avatarURL = comment.avatarURL
        name = comment.author
        self.size = size
    }

    init(isGuest: Bool, avatarURL: URL?, name: String? = nil, size: CGFloat = 40) {
        self.isGuest = isGuest
        self.avatarURL = avatarURL
        self.name = name
        self.size = size
    }

    /// Deterministic soft per-name tint for a commenter's initial circle.
    /// Hue comes from `CoverArt.hue(for:)` (djb2 over `unicodeScalars`, never
    /// `hashValue`), never the app colour, with >= 4.5:1 contrast for the initial
    /// across all four themes' backgrounds.
    static func tintPalette(forName name: String, theme: ReaderTheme) -> TintPalette {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let hue = CoverArt.hue(for: trimmed)
        if theme.isDarkFamily {
            return TintPalette(
                background: Color(hue: hue, saturation: 0.48, brightness: 0.86).opacity(0.22),
                foreground: Color(hue: hue, saturation: 0.18, brightness: 0.96),
                border: Color(hue: hue, saturation: 0.48, brightness: 0.86).opacity(0.30)
            )
        }
        return TintPalette(
            background: Color(hue: hue, saturation: 0.72, brightness: 0.52).opacity(0.15),
            foreground: Color(hue: hue, saturation: 0.85, brightness: 0.30),
            border: Color(hue: hue, saturation: 0.72, brightness: 0.52).opacity(0.22)
        )
    }

    private var tintPalette: TintPalette? {
        guard !isGuest, initial != nil else { return nil }
        return Self.tintPalette(forName: name ?? "", theme: theme.appTheme)
    }

    var body: some View {
        Group {
            if let loadedImage {
                loadedImage
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .background(circleBackground, in: Circle())
        .clipShape(Circle())
        .overlay {
            Circle()
                .strokeBorder(circleBorder, lineWidth: 0.5)
        }
        // Hidden when decorative; parent Button supplies the profile label when
        // the avatar is a tappable entry point.
        .accessibilityHidden(true)
        .task(id: imageURL) { await loadImage() }
    }

    private var circleBackground: AnyShapeStyle {
        if loadedImage == nil, let tintPalette {
            return AnyShapeStyle(tintPalette.background)
        }
        return AnyShapeStyle(.quaternary.opacity(0.5))
    }

    private var circleBorder: AnyShapeStyle {
        if loadedImage == nil, let tintPalette {
            return AnyShapeStyle(tintPalette.border)
        }
        return AnyShapeStyle(.quaternary)
    }

    private func loadImage() async {
        loadedImage = nil
        guard let imageURL else { return }
        do {
            let data = try await AO3Client.shared.imageData(at: imageURL)
            try Task.checkCancellation()
            loadedImage = Self.image(from: data)
        } catch is CancellationError {
            return
        } catch {
            // The generic avatar is intentionally the fallback: an icon request
            // must never add a visible error or cause an independent retry loop.
            return
        }
    }

    private static func image(from data: Data) -> Image? {
        #if os(iOS)
            UIImage(data: data).map(Image.init(uiImage:))
        #elseif os(macOS)
            NSImage(data: data).map(Image.init(nsImage:))
        #else
            nil
        #endif
    }

    /// Shown when there's no icon to show — which on AO3 is most commenters.
    ///
    /// An initial rather than `person.fill`: a comment section is mostly people
    /// without icons, and the generic glyph made every byline in a long thread
    /// carry the same picture, so the avatar column said nothing and a
    /// back-and-forth between two people looked like a crowd.
    ///
    /// Guests keep the glyph deliberately. AO3 shows every guest as "Guest", so an
    /// initial there would either be a letter they didn't choose or a "G" repeated
    /// down the page — the glyph is the honest answer for someone with no identity.
    @ViewBuilder
    private var placeholder: some View {
        if !isGuest, let initial, let tintPalette {
            Text(initial)
                .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                .foregroundStyle(tintPalette.foreground)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Image(systemName: "person.fill")
                .font(.system(size: size * 0.43, weight: .medium))
                .foregroundStyle(.secondaryInk)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// First character of the display name, uppercased.
    ///
    /// Grapheme-clustered, not `first` on unicode scalars: AO3 usernames carry
    /// emoji and combining marks, and taking a scalar can split one visible
    /// character into a fragment that renders as a box. nil for a name with no
    /// usable character at all, which falls back to the glyph.
    private var initial: String? {
        guard let character = name?.trimmingCharacters(in: .whitespacesAndNewlines).first
        else { return nil }
        return String(character).uppercased()
    }
}
