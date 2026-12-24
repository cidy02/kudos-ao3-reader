#if os(iOS)
import SwiftUI

/// Only the note is specific to chapter ends. It expands inside the same scrolling panel.
struct ReaderChapterEndNote: View {
    let note: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var noteExpanded = false
    @State private var noteIsTruncated = false
    @State private var clampedNoteHeight: CGFloat = 0
    @State private var fullNoteHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ReaderEndCopy.authorNoteHeading)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondaryInk)
            Text(note)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(noteExpanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { clampedNoteHeight = $0 }
                // An unclamped twin, never drawn, tells whether three lines cut the note short.
                .background(
                    Text(note)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { fullNoteHeight = $0 }
                )
                .onChange(of: clampedNoteHeight) { updateTruncation() }
                .onChange(of: fullNoteHeight) { updateTruncation() }
            if noteIsTruncated {
                moreButton
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func updateTruncation() {
        // Judged only while collapsed; once expanded the button stays so Less is reachable.
        if !noteExpanded { noteIsTruncated = fullNoteHeight > clampedNoteHeight + 1 }
    }

    private var moreButton: some View {
        VStack {
            Button(noteExpanded ? "Less" : "More") {
                withAnimation(reduceMotion ? nil : .snappy) { noteExpanded.toggle() }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.accentInk)
            .buttonStyle(.plain)
            .frame(minHeight: 28, alignment: .leading)
            .minimumHitTarget()
            .accessibilityLabel(noteExpanded ? "Show less of the author's note" : "Show all of the author's note")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ReaderEndTab: View {
    let heading: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Text(heading)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.up")
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.accentInk)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(heading)
        .accessibilityHint("Opens the end card")
        .simultaneousGesture(DragGesture().onEnded { value in
            if -value.translation.height > max(20, abs(value.translation.width)) { open() }
        })
    }
}

/// The bottom strip shares both the glass and the scroll view with the end card.
/// Only drags starting at the top can dismiss, so scrolling back up from More is safe.
struct ReaderEndPanel<Controls: View>: View {
    let card: ReaderEndCard
    let showsControls: Bool
    let maxHeight: CGFloat
    let rightToLeft: Bool
    let scrolling: Bool
    let close: () -> Void
    let toggleControls: () -> Void
    let forward: () -> Void
    @ViewBuilder let controls: () -> Controls

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var atTop = true
    @State private var panelDragSession = ReaderEndPanelDrag()
    /// True once a drag sample has been rendered. False on the first sample, so that sample latches the top.
    @GestureState private var panelDragLive = false
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(.secondaryInk)
                .frame(width: 38, height: 5)
                .frame(maxWidth: .infinity, minHeight: 26)
                .contentShape(Rectangle())
                .gesture(DragGesture().onEnded { drag in
                    if drag.translation.height > 24 { close() }
                })
                .accessibilityHidden(true)

            if dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact {
                scroll.frame(height: maxHeight - 26)
            } else {
                // An expanded note or long queue title can exceed even a portrait phone.
                scroll.frame(height: min(maxHeight - 26, contentHeight > 0 ? contentHeight : maxHeight - 26))
            }
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: ReaderPositionCard.compactCornerRadius))
        .contentShape(Rectangle())
        .background { Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, close)
        .accessibilityAction(named: showsControls ? "Hide reader controls" : "Show reader controls", toggleControls)
        .accessibilityAction(named: "Close end card", close)
        .animation(reduceMotion ? nil : .snappy, value: showsControls)
    }

    private var scroll: some View {
        ScrollView {
            VStack(spacing: 12) {
                card
                    .padding(.horizontal, 18)
                    .accessibilityElement(children: .contain)
                    .contentShape(Rectangle())
                    .simultaneousGesture(panelDrag)
                if showsControls {
                    VStack(spacing: 4) {
                        Divider()
                        controls()
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(1)
                    .transition(.opacity)
                }
            }
            .padding(.bottom, showsControls ? 8 : 18)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y <= -geometry.contentInsets.top + 1
        } action: { _, new in atTop = new }
        .animation(reduceMotion ? nil : ReaderChromeAutoHide.fade, value: showsControls)
    }

    private var panelDrag: some Gesture {
        DragGesture()
            .onChanged { _ in
                // Before updating, so this sample sees the last rendered drag.
                panelDragSession.changed(atTop: atTop, continuing: panelDragLive)
            }
            .updating($panelDragLive) { _, live, _ in live = true }
            .onEnded { drag in
                switch panelDragSession.stopped(
                    translation: drag.translation,
                    rightToLeft: rightToLeft,
                    scrolling: scrolling && contentHeight <= maxHeight - 26
                ) {
                case .close: close()
                case .forward: forward()
                case nil: break
                }
            }
    }
}

/// Downward dismiss only counts when the drag began at the top of the panel.
/// A scroll cancel skips `onEnded`. The next drag is not continuing, so its first sample latches the top again.
struct ReaderEndPanelDrag: Equatable {
    private(set) var startedAtTop: Bool?

    enum Action: Equatable {
        case close
        case forward
    }

    /// `continuing` is the last rendered drag state. A new drag, including one
    /// after a cancel that never updated the view, has it false.
    mutating func changed(atTop: Bool, continuing: Bool) {
        if !continuing || startedAtTop == nil { startedAtTop = atTop }
    }

    /// The drag ended. The next drag samples the top again even without this.
    mutating func stopped() {
        startedAtTop = nil
    }

    mutating func stopped(
        translation: CGSize, rightToLeft: Bool, scrolling: Bool
    ) -> Action? {
        let started = startedAtTop == true
        stopped()
        if started, translation.height > max(40, abs(translation.width)) {
            return .close
        }
        if ReaderEndState.isForward(translation, rightToLeft: rightToLeft, scrolling: scrolling) {
            return .forward
        }
        return nil
    }
}
#endif
