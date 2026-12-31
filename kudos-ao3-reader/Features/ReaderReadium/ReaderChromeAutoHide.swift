#if os(iOS)
import Foundation
import SwiftUI

/// How the reader's controls come and go (T-562b, owner 2026-11-20, after Apple Books):
/// every show and hide fades, and turning a page hides them.
///
/// A turn hides the controls only when the reader's own input commits it, reported
/// once at that moment by the input path (T-562f): an accepted edge tap, key,
/// page-turner or `goForward`/`goBackward` (`ReadiumPageTurnController`), and a Slide
/// or Curl drag or a trackpad Slide turn, which Readium itself reports once it has
/// landed (`didCommitUserPageTurn`, T-562g). Nothing is inferred from a locator or viewport
/// change, so a reflow, a link, a jump, a scrub or Read Aloud can never hide them.
/// The view decides whether a reported turn may hide the controls (`hidesControls`)
/// and hides them through `ReadiumBook.setChromeHidden`, the one place the
/// show/hide state changes.
nonisolated enum ReaderChromeAutoHide {
    /// The fade every show and hide uses: the bars, the position bar and the status
    /// bar. Kept under Reduce Motion (a fade has no movement); it used to be dropped
    /// there, and the bars inside the peel host never had it at all, so they snapped.
    static let fadeDuration: TimeInterval = 0.25
    static var fade: Animation { .easeInOut(duration: fadeDuration) }

    /// Whether a turn hides the controls: only while they show, never while a
    /// panel, sheet or Contents is open over the page, and never while VoiceOver
    /// runs (the controls stay where VoiceOver found them).
    static func hidesControls(controlsShowing: Bool, overlayOpen: Bool, voiceOverRunning: Bool) -> Bool {
        controlsShowing && !overlayOpen && !voiceOverRunning
    }

    /// Grace margin past `fadeDuration` before unmounting hidden chrome, so Core Animation
    /// finishes the opacity fade to 0 before the glass view leaves the tree (T-640).
    static let unmountGraceDuration: TimeInterval = 0.05

    /// One-frame delay after mounting hidden chrome at opacity 0 before starting the fade-in,
    /// so SwiftUI commits an invisible frame and `.glassEffect` fades 0 -> 1 instead of snapping.
    static let mountFadeInDelay: Duration = .milliseconds(16)
}

/// Keeps a reader chrome surface mounted while visible and across its fade-out, then unmounts it
/// once opacity reaches 0 so hidden controls leave the system accessibility tree (`describe-ui` /
/// VoiceOver) without snapping Liquid Glass on show or hide (T-562b, T-640).
struct ReaderChromeFadePresence<Content: View>: View {
    let isVisible: Bool
    var fadeDuration: TimeInterval = ReaderChromeAutoHide.fadeDuration
    /// The fade's curve, `fadeDuration` long. Nil uses the chrome's own ease-in-out.
    var animation: Animation?
    @ViewBuilder var content: () -> Content

    @State private var isMounted: Bool
    @State private var isOpaque: Bool
    @State private var transitionTask: Task<Void, Never>?

    init(
        isVisible: Bool,
        fadeDuration: TimeInterval = ReaderChromeAutoHide.fadeDuration,
        animation: Animation? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isVisible = isVisible
        self.fadeDuration = fadeDuration
        self.animation = animation
        self.content = content
        _isMounted = State(initialValue: isVisible)
        _isOpaque = State(initialValue: isVisible)
    }

    var body: some View {
        ZStack {
            if isMounted {
                content()
                    .opacity(isOpaque ? 1 : 0)
                    .animation(animation ?? .easeInOut(duration: fadeDuration), value: isOpaque)
            } else {
                // Keep a zero-size node in the graph so `.onChange(of:)` stays attached while unmounted.
                Color.clear
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: isVisible, initial: true) { _, visible in
            if visible != isMounted || visible != isOpaque {
                updateVisibility(visible)
            }
        }
        .onDisappear {
            transitionTask?.cancel()
            transitionTask = nil
        }
    }

    private func updateVisibility(_ visible: Bool) {
        transitionTask?.cancel()
        transitionTask = nil
        if visible {
            if isMounted {
                isOpaque = true
            } else {
                isOpaque = false
                isMounted = true
                transitionTask = Task { @MainActor in
                    try? await Task.sleep(for: ReaderChromeAutoHide.mountFadeInDelay)
                    guard !Task.isCancelled, isVisible else { return }
                    isOpaque = true
                }
            }
        } else {
            guard isMounted else { return }
            guard isOpaque else {
                isMounted = false
                return
            }
            isOpaque = false
            let unmountDelay = fadeDuration + ReaderChromeAutoHide.unmountGraceDuration
            transitionTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(unmountDelay))
                guard !Task.isCancelled, !isVisible else { return }
                isMounted = false
            }
        }
    }
}
#endif
