import SwiftUI

/// One Jump Back In chip: the fandom's colour, its name and a short line under it.
/// Browse and the Search tab share it.
struct JumpBackInCard: View {
    let pick: MediaBrowserView.JumpBackInPick
    /// The row's fandoms, so two that share a title keep their author or year.
    let peers: [String]
    var foldPaneWidth: CGFloat?
    let action: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var detailSize: CGFloat = 13

    private var wrapsInFoldPane: Bool { dynamicTypeSize.isAccessibilitySize && foldPaneWidth != nil }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(CoverArt.workGradient(fandoms: [pick.fandom], title: ""))
                    .frame(width: 28, height: 40)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                    )
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(FandomDisplayName.bareTitle(pick.fandom, among: peers))
                        .font(.system(size: titleSize, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(wrapsInFoldPane ? nil : 1)
                        .fixedSize(horizontal: false, vertical: wrapsInFoldPane)

                    if wrapsInFoldPane {
                        wrappedDetail
                            .font(.system(size: detailSize))
                            .foregroundStyle(.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        HStack(spacing: 3) {
                            Text(pick.categoryID)
                            if pick.isFavorite {
                                Text("·")
                                Image(systemName: "star.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(Color.subjectFavoriteGold)
                                Text("favourite")
                            } else if visitedToday {
                                Text("· visited today")
                            } else if let count = pick.workCount, count > 0 {
                                Text("· \(compact(count)) works")
                            }
                        }
                        .font(.system(size: detailSize))
                        .foregroundStyle(.secondaryInk)
                        .lineLimit(1)
                    }
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            .frame(
                maxWidth: MediaBrowserView.jumpBackInChipMaxWidth(
                    isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                    foldPaneWidth: foldPaneWidth
                ),
                alignment: .leading
            )
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(background)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenLabel)
    }

    private var background: Color {
        #if os(iOS)
        themeManager.appTheme.appElevatedBackground ?? Color(uiColor: .secondarySystemBackground)
        #else
        themeManager.appTheme.appElevatedBackground ?? Color(nsColor: .controlBackgroundColor)
        #endif
    }

    private var visitedToday: Bool {
        pick.lastVisitedAt.map { Calendar.current.isDateInToday($0) } ?? false
    }

    private var wrappedDetail: Text {
        let base = Text(pick.categoryID)
        if pick.isFavorite {
            return base
                + Text(" · ")
                + Text(Image(systemName: "star.fill")).foregroundStyle(Color.subjectFavoriteGold)
                + Text(" favourite")
        } else if visitedToday {
            return base + Text(" · visited today")
        } else if let count = pick.workCount, count > 0 {
            return base + Text(" · \(compact(count)) works")
        }
        return base
    }

    private var spokenLabel: String {
        var parts = [pick.fandom, pick.categoryID]
        if pick.isFavorite {
            parts.append("favourite")
        } else if visitedToday {
            parts.append("visited today")
        } else if let count = pick.workCount, count > 0 {
            parts.append("\(compact(count)) works")
        }
        return parts.joined(separator: ", ")
    }

    /// 1_234_567 → "1.2M".
    private func compact(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName))
    }
}
