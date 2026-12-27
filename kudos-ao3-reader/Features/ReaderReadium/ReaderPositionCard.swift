#if os(iOS)
import SwiftUI

/// The bottom floating card: page-within-chapter, a slider that seeks within the
/// chapter, and a summary line across the whole work.
///
/// While scrubbing, `pageLabel` should be the live preview from the thumb, and
/// `scrubOrigin` marks where the drag started (a `|` on the track) so the user
/// can return to that point to cancel. The thumb magnets to the origin when
/// nearby; the page digit and chapter duration ("8 min") use `tint` when the
/// preview page differs from the scrub origin.
/// The compact position bar of the Duo boards and, since T-627, the iPhone's: the work's
/// title and "Ch 7 of 20" in one row, the slider, then "Page 4 of 18 · 21 min left" (T-562a).
struct ReaderPositionCardCompact: Equatable {
    let title: String
    let chapter: String
}

struct ReaderPositionCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accentInk) private var ink
    /// Current page (1-based) shown in "Page **N** of M".
    let page: Int
    /// Total pages in the chapter.
    let pageCount: Int
    /// Minutes left in chapter for " **N min** left in chapter"; nil hides the line.
    let chapterRemainingMinutes: Int?
    let workLine: String
    let tint: Color
    @Binding var sliderValue: Double
    /// Disabled (and drawn without a thumb-drag affordance) when the chapter has
    /// only one position — nothing to seek within.
    let sliderEnabled: Bool
    /// 0…1 thumb position when the scrub began; `nil` when not editing.
    let scrubOrigin: Double?
    /// When true, page **number** and chapter duration use theme tint (not suffixes).
    let scrubValuesEmphasized: Bool
    let onEditingChanged: (Bool) -> Void
    /// Non-nil draws the compact bar instead of the three-line card.
    let compact: ReaderPositionCardCompact?
    enum Display: Equatable {
        case bar
        case merged(ReaderEndState.Kind)
        case speech
    }

    let display: Display
    /// The compact bar's buttons below the slider (iPhone only).
    let actions: ReaderPositionCardActions?
    /// Disabled on a committed turn that will hide the controls, so the page digit
    /// and remaining time update in lockstep with the slider before the fade.
    let animatesNumericChanges: Bool

    init(
        page: Int,
        pageCount: Int,
        chapterRemainingMinutes: Int?,
        workLine: String,
        tint: Color,
        sliderValue: Binding<Double>,
        sliderEnabled: Bool,
        scrubOrigin: Double? = nil,
        scrubValuesEmphasized: Bool = false,
        compact: ReaderPositionCardCompact? = nil,
        actions: ReaderPositionCardActions,
        display: Display = .bar,
        animatesNumericChanges: Bool = true,
        onEditingChanged: @escaping (Bool) -> Void
    ) {
        self.page = page
        self.pageCount = pageCount
        self.chapterRemainingMinutes = chapterRemainingMinutes
        self.workLine = workLine
        self.tint = tint
        self._sliderValue = sliderValue
        self.sliderEnabled = sliderEnabled
        self.scrubOrigin = scrubOrigin
        self.scrubValuesEmphasized = scrubValuesEmphasized
        self.onEditingChanged = onEditingChanged
        self.compact = compact
        self.display = display
        self.actions = actions.isEmpty || display == .speech ? nil : actions
        self.animatesNumericChanges = animatesNumericChanges
    }

    /// Full string for accessibility / value readout, from the slider: VoiceOver reads it right
    /// after its own swipe, before the page has turned. Mirrors `pageTitleLabel`'s
    /// own "not ready yet" guard — without it VoiceOver announced the nonsense
    /// "Page 0 of 1" during the swipe-scale measuring window instead of a
    /// sentence that matches what's visually shown ("Page …").
    private var pageAccessibilityLabel: String {
        guard page >= 1, pageCount >= 1 else { return "Measuring pages" }
        return "Page \(ReaderChapterScrub.page(sliderValue: sliderValue, pageCount: pageCount)) of \(pageCount)"
    }

    /// Slider binding that snaps onto the origin `|` as soon as the preview page matches the
    /// origin page (not a tight track-distance threshold), and onto the chapter's start and end.
    private var snappingSliderValue: Binding<Double> {
        Binding(
            get: { sliderValue },
            set: { newValue in
                sliderValue = ReaderChapterScrub.settled(
                    value: newValue,
                    origin: scrubOrigin,
                    pageCount: pageCount
                )
            }
        )
    }

    /// A VoiceOver swipe: a whole drag in one step, without the snapping.
    private func adjust(forward: Bool) {
        let target = ReaderChapterScrub.adjusted(value: sliderValue, forward: forward, pageCount: pageCount)
        guard sliderEnabled, target != sliderValue else { return }
        onEditingChanged(true)
        sliderValue = target
        onEditingChanged(false)
    }

    /// The slider as VoiceOver meets it. Its own steps ran through the snapping, which in a
    /// short chapter put every step back on the page it started from.
    private var accessibleSlider: some View {
        scrubSlider
            .animation(nil, value: sliderValue)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Seek within chapter")
            .accessibilityValue(pageAccessibilityLabel)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(forward: true)
                case .decrement: adjust(forward: false)
                @unknown default: break
                }
            }
            // Outside the element, so VoiceOver calls it dimmed too.
            .disabled(!sliderEnabled)
    }

    var body: some View {
        if display == .bar {
            contents.glassEffect(
                .regular,
                in: RoundedRectangle(
                    cornerRadius: compact == nil ? SubjectMetrics.cornerRadius : Self.compactCornerRadius,
                    style: .continuous
                )
            )
        } else {
            contents
        }
    }

    private var contents: some View {
        VStack(spacing: 0) {
            Group {
                if let compact {
                    compactBody(compact)
                } else {
                    standardBody
                }
            }
            // Keep the card's page digit, slider thumb and work line in lockstep
            // when a committed turn hides chrome: do not inherit the chrome fade
            // transaction onto the card's content (the card's outer opacity still fades).
            .transaction { transaction in
                if !animatesNumericChanges {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
        }
    }

    static var compactCornerRadius: CGFloat { 32 }

    private var standardBody: some View {
        VStack(spacing: 8) {
            if dynamicTypeSize.isAccessibilitySize {
                // At the accessibility sizes the row broke every piece apart ("Pa / ge",
                // "98 / 0", "chap- / ter", seen at AX5): the page, then the time, each one
                // string that wraps between words.
                VStack(alignment: .leading, spacing: 2) {
                    pageTitleLabel
                    chapterTimeLabel
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    // Page digit + duration tint when scrubbing away from origin;
                    // "Page" / "of M" / "left in chapter" stay unemphasized.
                    pageTitleLabel
                    Spacer(minLength: 8)
                    chapterTimeLabel
                }
            }

            accessibleSlider

            Text(workLine)
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                // Shrink a little before truncating, so the longest reading stays
                // legible at large Dynamic Type sizes. Carried over from the
                // progress pill this card replaced (HIG wave, A-F: position
                // readout must not clip or truncate as text scales).
                .minimumScaleFactor(0.75)
                .animation(nil, value: workLine)
        }
        .padding(.horizontal, SubjectMetrics.gutter)
        .padding(.top, 13)
        .padding(.bottom, 15)
    }

    private func compactBody(_ compact: ReaderPositionCardCompact) -> some View {
        VStack(spacing: 2) {
            if display == .bar {
                compactTitleRow(compact)
                    .padding(.horizontal, 10)
            }
            accessibleSlider
                .padding(.horizontal, display == .speech ? 0 : 10)

            if let actions, !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(actions.leading) { actionButton($0) }
                    }
                    .frame(width: CGFloat(actions.leading.count) * 44, alignment: .leading)
                    compactPositionLine
                    HStack(spacing: 0) {
                        ForEach(actions.trailing) { actionButton($0) }
                    }
                    // Balance the two leading buttons so the page text stays on the card's axis.
                    .frame(width: CGFloat(actions.leading.count) * 44, alignment: .trailing)
                }
            } else {
                compactPositionLine
                if let actions {
                    // At the accessibility sizes three 44 pt buttons left the slider a sliver
                    // and wrapped its page line word by word: the buttons get their own row.
                    HStack(spacing: 0) {
                        ForEach(actions.leading + actions.trailing) { item in
                            actionButton(item).frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.top, 6)
                }
            }
        }
        .padding(.horizontal, display == .speech ? 0 : 8)
        .padding(.top, display == .bar ? 10 : 0)
        .padding(.bottom, display == .bar ? 8 : 0)
    }

    /// One of the reader's own buttons, drawn as the Duo group draws it but without its glass:
    /// the card is the glass here.
    private func actionButton(_ item: ReaderDuoGroupItem) -> some View {
        Button(action: item.action) {
            Image(systemName: item.systemImage)
                .font(.system(size: 20, weight: .regular))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(ink)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!item.isEnabled)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityAddTraits(item.isOn ? [.isSelected] : [])
        // Fixed-size glyphs, as in the Duo group: the large content viewer stands in for Dynamic Type.
        .accessibilityShowsLargeContentViewer()
        .readerSheetControl(ReaderSheetOrigin(itemID: item.id))
    }

    @ViewBuilder
    private func compactTitleRow(_ compact: ReaderPositionCardCompact) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            // Same reason as the card: at AX sizes a one-line row cuts the title to a word.
            VStack(alignment: .leading, spacing: 2) {
                Text(compact.title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(compact.chapter)
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(compact.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Text(compact.chapter)
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }

    /// "Page 4 of 18 · 21 min left": the digit and duration tint while scrubbing,
    /// as on the card.
    private var compactPositionLine: some View {
        let pageReady = page >= 1 && pageCount >= 1
        let digit = Text(pageReady ? "\(page)" : "…")
            .foregroundStyle(scrubValuesEmphasized ? AnyShapeStyle(ink) : AnyShapeStyle(.secondaryInk))
        let page = pageReady ? Text("Page \(digit) of \(pageCount)") : Text("Page \(digit)")
        let line: Text
        if case let .merged(kind) = display, !scrubValuesEmphasized {
            if case .chapter = kind {
                line = Text("\(page) · \(kind.heading)")
            } else {
                line = Text("Last page · \(kind.heading)")
            }
        } else if let minutes = chapterRemainingMinutes {
            let duration = Text(ReaderTimeEstimate.durationLabel(minutes: minutes))
                .foregroundStyle(scrubValuesEmphasized ? AnyShapeStyle(ink) : AnyShapeStyle(.secondaryInk))
            line = Text("\(page) · \(duration) left")
        } else {
            line = page
        }
        return line
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondaryInk)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .fixedSize(horizontal: false, vertical: true)
            .animation(nil, value: pageReady)
    }

    @ViewBuilder
    private var pageTitleLabel: some View {
        // page/pageCount <= 0 → measure not ready (never show fake "1 of 1").
        if page < 1 || pageCount < 1 {
            Text("Page …")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondaryInk)
                .monospacedDigit()
        } else if dynamicTypeSize.isAccessibilitySize {
            // One string, so it wraps between words. The digit keeps its tint; it gives up
            // the rolling-number transition a separate `Text` has at the ordinary sizes.
            (Text("Page ").foregroundStyle(.primary)
                + Text("\(page)").foregroundStyle(scrubValuesEmphasized ? ink : Color.primary)
                + Text(" of \(pageCount)").foregroundStyle(.primary))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("Page ")
                    .foregroundStyle(.primary)
                Text("\(page)")
                    .foregroundStyle(scrubValuesEmphasized ? ink : Color.primary)
                    .contentTransition(animatesNumericChanges ? .numericText() : .identity)
                    .animation(animatesNumericChanges ? .default : nil, value: page)
                    .animation(.easeInOut(duration: 0.15), value: scrubValuesEmphasized)
                Text(" of \(pageCount)")
                    .foregroundStyle(.primary)
            }
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
        }
    }

    /// "8 min left in chapter" — only the duration ("8 min") takes theme tint.
    @ViewBuilder
    private var chapterTimeLabel: some View {
        if let minutes = chapterRemainingMinutes, dynamicTypeSize.isAccessibilitySize {
            (Text(ReaderTimeEstimate.durationLabel(minutes: minutes))
                .foregroundStyle(scrubValuesEmphasized ? AnyShapeStyle(ink) : AnyShapeStyle(.secondaryInk))
                + Text(" left in chapter").foregroundStyle(.secondaryInk))
                .font(.footnote)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        } else if let minutes = chapterRemainingMinutes {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(ReaderTimeEstimate.durationLabel(minutes: minutes))
                    .foregroundStyle(scrubValuesEmphasized ? AnyShapeStyle(ink) : AnyShapeStyle(.secondaryInk))
                    .contentTransition(animatesNumericChanges ? .numericText() : .identity)
                    .animation(animatesNumericChanges ? .default : nil, value: minutes)
                    .animation(.easeInOut(duration: 0.15), value: scrubValuesEmphasized)
                Text(" left in chapter")
                    .foregroundStyle(.secondaryInk)
            }
            .font(.footnote)
            .monospacedDigit()
        }
    }

    /// System slider with an optional origin tick (`|`) at the scrub start.
    private var scrubSlider: some View {
        Slider(value: snappingSliderValue, in: 0 ... 1, onEditingChanged: onEditingChanged)
            .tint(tint)
            .background {
                GeometryReader { geo in
                    if let origin = scrubOrigin, sliderEnabled {
                        // Thumb centers travel inset from the view edges; match that
                        // so the tick lines up with value 0…1.
                        // Approximate UISlider horizontal inset to thumb center.
                        let inset: CGFloat = 15
                        let usable = max(0, geo.size.width - inset * 2)
                        let x = inset + CGFloat(origin.clamped01) * usable
                        // Thin vertical bar — “where you started,” not a second thumb.
                        Capsule()
                            .fill(Color.secondary.opacity(0.85))
                            .frame(width: 2, height: 14)
                            .position(x: x, y: geo.size.height / 2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
    }
}

/// The bottom pill while the book opens (`States-Loading`): the work's title over an empty
/// track in the compact bar's glass, so the chrome is real from the first frame. The reader
/// sits inside the privacy boundary, so a covered work never gets this far.
struct ReaderPositionCardOpening: View {
    let title: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            Capsule()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 4)
                .padding(.horizontal, 36)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .glassEffect(
            .regular,
            in: RoundedRectangle(cornerRadius: ReaderPositionCard.compactCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityValue("Opening")
    }
}

private extension Double {
    var clamped01: Double { min(1, max(0, self)) }
}
#endif
