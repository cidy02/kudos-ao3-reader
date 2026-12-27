import SwiftUI

/// Page navigation for AO3 results.
///
/// **Why this isn't a numbered page bar.** AO3's own pagination is a web control —
/// `1 … 5 6 7 … 142` — and porting it verbatim made the app's most-used list read
/// as a website embedded in a native app. Numbered bars solve a problem the web has
/// and iOS doesn't: no gesture layer, no sheets, and a mouse that can hit a 20px
/// target. On a phone that shape spends the full width of a row on ten tap targets,
/// eight of which are wrong, and still can't reach page 2,731 of 5,000.
///
/// What replaced it is the split every first-party app makes between the *common*
/// move and the *rare* one:
///
/// - **Common — one page at a time.** Artboard 1k's switcher pill: a unified
///   thumb-height capsule with prev, the page as a label you tap, and next in
///   accent. The app assumes you are reading forwards.
/// - **Rare — go somewhere far away.** The centre reads `Page 2 / 3,216`, and
///   tapping it opens the page sheet: a number field, the ten nearby pages as
///   tiles, and First / Last. The field is what addresses page 4,017 exactly —
///   the scrubber this replaced (artboard 1k) could only ever get near it,
///   because one thumb pixel is several pages on a long list.
///
/// So the pill shows your position, always, in words and numbers — which the numbered version
/// never actually did — and holds no chrome for a jump you make once a session.
///
/// The pagination *logic* is untouched: `navigationPage` is the
/// same functions, still unit-tested, now feeding a different presentation.
struct SearchPaginationBar: View {
    let currentPage: Int
    let totalPages: Int
    /// A page fetch is in flight. Paging is a network round trip behind a 0.6s
    /// politeness pacer, and until now *nothing* moved when you tapped an arrow:
    /// the previous page stayed on screen, unchanged, for the whole wait, so the
    /// tap read as ignored and the app as slow. It also let a second tap queue a
    /// second fetch a slot behind the first, which genuinely made it slower.
    var isLoading: Bool = false
    /// The subject the results belong to. No longer read: the forward arrow, the
    /// sheet's confirm button and its selected tile are controls, so they take the
    /// app colour whatever the page around them is. Kept so call sites stay as they are.
    var palette: SubjectPalette?
    let onSelect: (Int) -> Void

    @State private var showingPageSheet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ThemeManager.self) private var themeManager
    @ScaledMetric(relativeTo: .footnote) private var currentPageSize: CGFloat = 14
    @ScaledMetric(relativeTo: .caption) private var totalPagesSize: CGFloat = 12

    var body: some View {
        HStack(spacing: 3) {
            navButton(.backward)

            Button { showingPageSheet = true } label: {
                positionLabel
            }
            .buttonStyle(PositionButtonStyle(isLoading: isLoading))
            .disabled(totalPages <= 1 || isLoading)
            .accessibilityLabel("Page \(currentPage) of \(totalPages)")
            .accessibilityHint(totalPages > 1 ? "Opens the page picker." : "")
            // An adjustable element so VoiceOver users can page with a swipe up or
            // down instead of hunting for the two chevrons — the same gesture the
            // system's own steppers answer to.
            .accessibilityAdjustableAction { direction in
                guard !isLoading else { return }
                switch direction {
                case .increment where currentPage < totalPages: onSelect(currentPage + 1)
                case .decrement where currentPage > 1: onSelect(currentPage - 1)
                default: break
                }
            }

            navButton(.forward)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .contentShape(Capsule())
        // The system's glass, so the pill follows the Liquid Glass level set in Settings.
        // Artboard 1k's own grey fill, hairline and shadow held it at one opacity.
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: .infinity)
        // Paging is a discrete move through a list; the tick is the same feedback
        // a picker gives, and it fires on the value actually changing rather than
        // on the tap, so a tap on a disabled edge stays silent.
        .sensoryFeedback(.selection, trigger: currentPage)
        #if DEBUG
        .task { if DebugLaunchRoute.takeSheet("pagejump") { showingPageSheet = true } }
        #endif
        .sheet(isPresented: $showingPageSheet) {
            PageJumpSheet(
                currentPage: currentPage,
                totalPages: totalPages,
                palette: palette,
                onSelect: onSelect
            )
        }
    }

    /// The position, in words. Spec 1k displays `Page 2 / 3,216` with a chevron up
    /// that indicates the tappable page sheet trigger.
    ///
    /// T-375. In a narrow bar at the accessibility sizes "Page 1" was cut to "Pag…":
    /// the one thing the bar is for went missing. Whole variants are tried in turn, the
    /// spec's first: with the word, then the numbers alone ("1 / 3"), then the page
    /// alone. None is ever truncated while a shorter one fits.
    private var positionLabel: some View {
        ViewThatFits(in: .horizontal) {
            positionRow(showsWord: true, showsTotal: true)
            positionRow(showsWord: false, showsTotal: true)
            positionRow(showsWord: false, showsTotal: false)
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func positionRow(showsWord: Bool, showsTotal: Bool) -> some View {
        HStack(spacing: 7) {
            Text(showsWord ? "Page \(currentPage)" : "\(currentPage)")
                .font(.system(size: currentPageSize, weight: .semibold))
                .foregroundStyle(Color.primary)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .snappy, value: currentPage)

            if showsTotal {
                Text("/ \(totalPages.formatted())")
                    .font(.system(size: totalPagesSize, weight: .medium, design: .monospaced))
                    // Primary, as is the chevron: at the clearest glass, grey fades into the
                    // text scrolling behind the pill. Size and weight keep the page first.
                    .foregroundStyle(Color.primary)
            }

            if isLoading {
                ProgressView()
                    .controlSize(.mini)
                    .accentFill()
            } else if totalPages > 1 {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.primary)
            }
        }
        .lineLimit(1)
    }

    private func navButton(_ direction: Direction) -> some View {
        let isBackward = direction == .backward
        let atEdge = isBackward ? currentPage <= 1 : currentPage >= totalPages
        // Disabled while a fetch is running: a second tap used to queue a second
        // request one pacer slot behind the first, so impatience made it slower.
        let enabled = !atEdge && !isLoading
        let page = Self.navigationPage(
            direction, longPress: false, currentPage: currentPage, totalPages: totalPages
        )
        let endPage = Self.navigationPage(
            direction, longPress: true, currentPage: currentPage, totalPages: totalPages
        )
        let endLabel = isBackward ? "First Page" : "Last Page"
        let isAccentedForward = !isBackward && enabled
        let isDark = themeManager.appTheme.isDarkFamily

        return Button {
            onSelect(page)
        } label: {
            Image(systemName: isBackward ? "chevron.backward" : "chevron.forward")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(
                    isAccentedForward ? themeManager.accentInk : Color.primary
                )
                .frame(width: 32, height: 32)
                .background {
                    if isAccentedForward {
                        Circle()
                            .fill(themeManager.effectiveTint.opacity(isDark ? 0.24 : 0.16))
                            .overlay(
                                Circle().strokeBorder(
                                    themeManager.effectiveTint.opacity(isDark ? 0.50 : 0.40),
                                    lineWidth: 0.5
                                )
                            )
                    }
                }
                // 1k draws a 32pt circle; the branch's 44pt tap minimum still
                // applies. Keep the artwork inside a non-overlapping target.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        // `.plain` does not fade a disabled control. This style does, from `\.isEnabled`
        // (an edge, or a write that disabled the whole bar), except while a page loads:
        // the spinner is the wait, and the chevron stays full primary. The tap stays blocked.
        .buttonStyle(PaginationNavButtonStyle(isLoading: isLoading))
        .disabled(!enabled)
        .contextMenu {
            // Long-press to reach an end, unchanged in behaviour. Gated on the
            // arrow being live so a disabled edge's long-press stays inert rather
            // than offering an action that does nothing.
            if enabled {
                Button(endLabel) { onSelect(endPage) }
            }
        }
        .accessibilityLabel(isBackward ? "Previous page" : "Next page")
    }

    enum Direction {
        case backward
        case forward
    }

    static func navigationPage(_ direction: Direction, longPress: Bool,
                               currentPage: Int, totalPages: Int) -> Int {
        switch (direction, longPress) {
        case (.backward, true):
            1
        case (.backward, false):
            max(1, currentPage - 1)
        case (.forward, true):
            totalPages
        case (.forward, false):
            min(totalPages, currentPage + 1)
        }
    }

    /// Strength of a chevron or the page label. Full while a fetch runs. Otherwise
    /// the shared disabled opacity when the control can't be used.
    static func controlOpacity(isEnabled: Bool, isLoading: Bool, theme: ReaderTheme?) -> Double {
        if isEnabled || isLoading { return 1 }
        return KudosButtonStyle.disabledOpacity(isEnabled: false, theme: theme)
    }

}

/// Artboard 1k's page sheet: a number field, the ten nearby pages as tiles, and
/// First / Last for the ends.
///
/// **Why this replaced a scrubber.** The slider it supplanted made a real
/// argument — a thumb travelling 300pt can address 5,000 pages, and ten tiles
/// cannot. The spec's answer is that the *field* addresses all 5,000, and it
/// does so exactly, which is what a thumb never could: one thumb pixel is
/// several pages on a long list, so the slider was good at "somewhere around
/// there" and bad at "page 4,017". The tiles cover the other real case —
/// stepping a few pages from where you are — where a slider is fiddliest.
///
/// **Nothing loads until you confirm.** Paging is a network fetch behind a
/// politeness pacer; a tile that navigated on tap would fire a request per
/// tile-tap. Tiles and First/Last stage a draft, and the confirm button commits
/// it once.
extension SearchPaginationBar {
    /// The pages the sheet offers as tiles: `count` of them, centred on `page`
    /// and slid back inside the range at either end rather than truncated — so
    /// page 2 of 3,216 still offers ten choices instead of two.
    ///
    /// Pure, and separate from the view, because the off-by-one at the ends is
    /// the only part of this control worth a test.
    static func nearbyPageWindow(around page: Int, totalPages: Int, count: Int = 10) -> [Int] {
        guard totalPages > 0 else { return [] }
        let windowSize = min(count, totalPages)
        let centred = page - (windowSize - 1) / 2
        let start = max(1, min(centred, totalPages - windowSize + 1))
        return Array(start ..< (start + windowSize))
    }
}

/// `.plain`, except that a page load doesn't dim it: the old rows stay behind the pill for the
/// whole wait, and dimmed words fade into them at the clearest glass. The spinner shows the wait.
/// Disabled for any other reason, such as a write in the Inbox, it dims with the arrows.
private struct PositionButtonStyle: ButtonStyle {
    let isLoading: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .opacity(SearchPaginationBar.controlOpacity(
                isEnabled: isEnabled, isLoading: isLoading, theme: themeManager?.appTheme
            ))
    }
}

/// The page chevrons. Same strength rule as `PositionButtonStyle`: full during a load,
/// otherwise the shared disabled opacity when `\.isEnabled` is false.
private struct PaginationNavButtonStyle: ButtonStyle {
    var isLoading: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(SearchPaginationBar.controlOpacity(
                isEnabled: isEnabled, isLoading: isLoading, theme: themeManager?.appTheme
            ))
    }
}

private struct PageJumpSheet: View {
    let currentPage: Int
    let totalPages: Int
    var palette: SubjectPalette?
    let onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeManager.self) private var themeManager
    @ScaledMetric(relativeTo: .headline) private var headerTitleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var fieldInputSize: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var totalPagesSize: CGFloat = 12.5
    @ScaledMetric(relativeTo: .headline) private var tileNumberSize: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var endButtonSize: CGFloat = 14
    @State private var draftText: String
    @FocusState private var fieldFocused: Bool

    init(currentPage: Int, totalPages: Int, palette: SubjectPalette?, onSelect: @escaping (Int) -> Void) {
        self.currentPage = currentPage
        self.totalPages = totalPages
        self.palette = palette
        self.onSelect = onSelect
        _draftText = State(initialValue: String(currentPage))
    }

    /// The app colour at the strength a selected chip takes (`SubjectChip.tinted`).
    private func selectedFill(_ opacity: Double) -> Color {
        themeManager.effectiveTint.opacity(opacity)
    }

    /// The typed page, clamped. An empty or unparseable field reads as the page
    /// you are already on, so confirming a half-typed number never jumps
    /// somewhere arbitrary — it just does nothing.
    private var draftPage: Int {
        guard let typed = Int(draftText), typed > 0 else { return currentPage }
        return min(typed, max(totalPages, 1))
    }

    private var nearbyPages: [Int] {
        SearchPaginationBar.nearbyPageWindow(around: draftPage, totalPages: totalPages)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(themeManager.appTheme.glassStroke(0.10))

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    fieldSection
                    nearbySection
                    endsRow
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
        }
        #if os(iOS)
        .presentationDetents([.height(430), .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private var header: some View {
        HStack(spacing: 9) {
            GlassCircleButton(accessibilityName: "Cancel", action: { dismiss() }) {
                Image(systemName: "xmark")
            }

            Text("Go to page")
                .font(.system(size: headerTitleSize, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)

            GlassCircleButton(
                isAccented: true,
                accessibilityName: "Go to page \(draftPage)",
                action: {
                    if draftPage != currentPage { onSelect(draftPage) }
                    dismiss()
                }
            ) {
                Image(systemName: "checkmark")
            }
            .disabled(draftPage == currentPage)
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .bold))
            .tracking(1.26)
            .foregroundStyle(.secondaryInk)
    }

    private var fieldSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Page Number")
            HStack(spacing: 8) {
                TextField("Page", text: $draftText)
                    .font(.system(size: fieldInputSize))
                    .monospacedDigit()
                    .focused($fieldFocused)
                    .textFieldStyle(.plain)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    // Digits only, filtered on the way in rather than validated on
                    // the way out: a paste of "page 12" should become 12, not an
                    // error, and a non-ASCII digit should not survive either.
                    .onChange(of: draftText) { _, typed in
                        let digits = typed.filter { $0.isASCII && $0.isNumber }
                        if digits != typed { draftText = digits }
                    }

                Text("of \(totalPages.formatted())")
                    .font(.system(size: totalPagesSize, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondaryInk)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .background(fieldBackground)
        }
    }

    private var fieldBackground: some View {
        let shape = RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        return shape
            .fill(themeManager.appTheme.glassFill(0.08))
            .overlay(shape.strokeBorder(themeManager.appTheme.glassStroke(0.14), lineWidth: 0.5))
    }

    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Nearby")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(nearbyPages, id: \.self) { page in
                    Button { draftText = String(page) } label: {
                        Text(page.formatted())
                            .font(.system(size: tileNumberSize, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(tileBackground(isSelected: page == draftPage))
                            .foregroundStyle(page == draftPage ? themeManager.accentInk : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Page \(page)")
                    .accessibilityAddTraits(page == draftPage ? .isSelected : [])
                }
            }
        }
    }

    private func tileBackground(isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        let isDark = themeManager.appTheme.isDarkFamily
        return shape
            .fill(isSelected ? selectedFill(isDark ? 0.24 : 0.16) : themeManager.appTheme.glassFill(0.08))
            .overlay(
                shape.strokeBorder(
                    isSelected ? selectedFill(isDark ? 0.50 : 0.40) : themeManager.appTheme.glassStroke(0.13),
                    lineWidth: 0.5
                )
            )
    }

    /// The two pages a long list makes unreachable by stepping. Last states its
    /// number, because "how many pages are there" is the other thing you came to
    /// this sheet to find out.
    private var endsRow: some View {
        HStack(spacing: 8) {
            endButton("First Page") { draftText = "1" }
                .disabled(draftPage <= 1)
            endButton("Last (\(totalPages.formatted()))") { draftText = String(max(totalPages, 1)) }
                .disabled(draftPage >= totalPages)
        }
    }

    private func endButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: endButtonSize, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(tileBackground(isSelected: false))
                .foregroundStyle(Color.primary)
        }
        .buttonStyle(.plain)
    }
}

#Preview("Middle of a long list") {
    SearchPaginationBar(currentPage: 3, totalPages: 5000) { _ in }
        .padding()
}

#Preview("First page") {
    SearchPaginationBar(currentPage: 1, totalPages: 12) { _ in }
        .padding()
}

#Preview("Single page") {
    SearchPaginationBar(currentPage: 1, totalPages: 1) { _ in }
        .padding()
}

extension SearchPaginationBar {
    /// A second pager above a list only helps when the page is long enough to push the bottom
    /// one off screen; above a short page it floats mid-screen as clutter.
    nonisolated static func showsTopPager(rowCount: Int) -> Bool { rowCount > 8 }
}
