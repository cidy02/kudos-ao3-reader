import SwiftUI

/// `SubjectChip(.pill)`'s measures, for a row whose selected fill slides. That chip draws
/// its fill inside itself, where it cannot slide to the next one.
struct LibraryGlidePill: View {
    let text: String
    let isSelected: Bool
    /// False where several pills in the row are selected: the fill is simply there.
    var glides = true

    @Environment(ThemeManager.self) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var textSize: CGFloat = 13

    var body: some View {
        Text(text)
            .font(.system(size: textSize))
            .monospacedDigit()
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .foregroundStyle(isSelected ? ThemeManager.label(on: theme.effectiveTint) : Color.primary)
            .pillGlideSelection(isSelected: isSelected && glides) { Capsule().fill(theme.effectiveTint) }
            .background { if isSelected, !glides { Capsule().fill(theme.effectiveTint) } }
            .background { Capsule().fill(theme.appTheme.glassFill()) }
            .contentShape(Capsule())
    }
}

/// A single-select rail of pill chips, the selected one filled — 1aj's
/// All / Rereads / Offline / WIP and 1bd's All / Unread works. The Authors rail
/// below stays its own view because its chips can be unavailable.
struct SubjectPillRail<Option: Hashable>: View {
    let options: [Option]
    let title: (Option) -> String
    @Binding var selection: Option

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(options, id: \.self) { option in
                    chip(option)
                }
            }
            .pillGlideRow(selection: selection)
        }
        .horizontalScrollViewport()
        .pillRailHitMargin()
        .dynamicTypeSize(.xSmall ... .accessibility2)
    }

    private func chip(_ option: Option) -> some View {
        let isSelected = selection == option
        return Button {
            selection = option
        } label: {
            LibraryGlidePill(text: title(option), isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .pillHitTarget()
        .accessibilityLabel(title(option))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// 1ak's Authors-only quick filter. Its parent keeps the cache/prefetch policy;
/// this view only renders the current honest state of that policy.
struct FavoriteAuthorFilterRail: View {
    @Binding var selection: FavoriteAuthorQuickFilter
    let isReady: Bool
    let isUnavailable: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(FavoriteAuthorQuickFilter.allCases) { option in
                    chip(option)
                }
            }
            // The chip that looks selected: All until the check is ready.
            .pillGlideRow(selection: isReady ? selection : .all)
        }
        .horizontalScrollViewport()
        .pillRailHitMargin()
        .dynamicTypeSize(.xSmall ... .accessibility2)
    }

    private func chip(_ option: FavoriteAuthorQuickFilter) -> some View {
        let isAvailable = isReady || option == .all
        let isSelected = option == .all
            ? selection == .all || !isReady
            : selection == option && isReady
        let title = option == .withNewWork ? newWorkTitle : option.title
        return Button {
            selection = option
        } label: {
            LibraryGlidePill(text: title, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .pillHitTarget()
        .disabled(!isAvailable)
        .accessibilityLabel(title)
        .accessibilityHint(option == .withNewWork && !isAvailable ? unavailableHint : "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var newWorkTitle: String {
        if isReady { return FavoriteAuthorQuickFilter.withNewWork.title }
        return isUnavailable ? "Couldn't check new work" : "Checking new work…"
    }

    private var unavailableHint: String {
        isUnavailable
            ? "Couldn't check every author. Switch away and back to retry."
            : "Checking every author before this filter is available."
    }
}
