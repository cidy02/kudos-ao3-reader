import SwiftData
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// App-scoped host for transient bottom Undo toasts (board `States-Feedback`).
/// Lives at the app root so toasts survive view dismissal (for example, deleting
/// a work from Work Detail and popping back to the list).
@MainActor
@Observable
final class ActionToastCenter {
    struct ActiveToast: Identifiable {
        let id = UUID()
        let message: String
        let allowsUndo: () -> Bool
        let undoAction: () -> Void
        /// False for a notice with nothing to undo, such as a failed download.
        var offersUndo = true
    }

    private var active: ActiveToast?
    var current: ActiveToast? {
        active.flatMap { $0.allowsUndo() ? $0 : nil }
    }
    private var dismissTask: Task<Void, Never>?
    /// Notices that came while Undo was on offer: shown in turn when that toast is gone.
    private var waitingNotices: [String] = []

    let defaultDuration: Duration
    let voiceOverDuration: Duration
    private let isVoiceOverRunning: () -> Bool
    private let announce: (String) -> Void

    init(
        defaultDuration: Duration = .seconds(5),
        voiceOverDuration: Duration = .seconds(12),
        isVoiceOverRunning: @escaping () -> Bool = ActionToastCenter.systemVoiceOverRunning,
        announce: @escaping (String) -> Void = ActionToastCenter.postAnnouncement
    ) {
        self.defaultDuration = defaultDuration
        self.voiceOverDuration = voiceOverDuration
        self.isVoiceOverRunning = isVoiceOverRunning
        self.announce = announce
    }

    func showUndo(message: String, allowsUndo: @escaping () -> Bool = { true }, undo: @escaping () -> Void) {
        guard allowsUndo() else { return }
        let toast = ActiveToast(message: message, allowsUndo: allowsUndo, undoAction: undo)
        active = toast
        dismissTask?.cancel()
        let timeout = isVoiceOverRunning() ? voiceOverDuration : defaultDuration
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, self?.active?.id == toast.id else { return }
            self?.active = nil
            self?.showWaitingNotice()
        }
        announce("\(message) Undo available.")
    }

    /// A message with no Undo, shown where a control that started work is gone by
    /// the time it fails (a menu or swipe action). It never takes an Undo away: the reader
    /// has only that toast to take a removal back.
    func showNotice(_ message: String) {
        if current?.offersUndo == true {
            if !waitingNotices.contains(message) { waitingNotices.append(message) }
            return
        }
        let toast = ActiveToast(message: message, allowsUndo: { true }, undoAction: {}, offersUndo: false)
        active = toast
        dismissTask?.cancel()
        let timeout = isVoiceOverRunning() ? voiceOverDuration : defaultDuration
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, self?.active?.id == toast.id else { return }
            self?.active = nil
            self?.showWaitingNotice()
        }
        announce(message)
    }

    private func showWaitingNotice() {
        guard !waitingNotices.isEmpty else { return }
        showNotice(waitingNotices.removeFirst())
    }

    func show(
        _ outcome: WorkUndoOutcome?,
        in context: ModelContext,
        allowsUndo: @escaping () -> Bool = { true },
        afterUndo: (() -> Void)? = nil
    ) {
        guard let outcome else { return }
        showUndo(message: outcome.message, allowsUndo: allowsUndo) {
            if WorkActionUndo.undo(outcome.record, in: context) {
                afterUndo?()
            }
        }
    }

    func performUndo() {
        guard let toast = current, toast.offersUndo else { return }
        dismissTask?.cancel()
        dismissTask = nil
        active = nil
        toast.undoAction()
        announce("Undone.")
        showWaitingNotice()
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        active = nil
        showWaitingNotice()
    }

    func dismissIfUnavailable() {
        if active?.allowsUndo() == false { dismiss() }
    }

    private static func systemVoiceOverRunning() -> Bool {
        #if os(iOS)
        UIAccessibility.isVoiceOverRunning
        #else
        false
        #endif
    }

    private static func postAnnouncement(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

/// Renders the active `ActionToastCenter` toast above the bottom safe area (just
/// above the system tab bar on iOS tabs, or at the bottom of sheets/macOS panes).
struct UndoToastOverlay: View {
    @Environment(ActionToastCenter.self) private var center: ActionToastCenter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let toast = center?.current {
                ActionToast(
                    message: toast.message,
                    buttons: toast.offersUndo
                        ? [ActionToast.ButtonItem(id: "undo", title: "Undo") { center?.performUndo() }]
                        : [ActionToast.ButtonItem(id: "ok", title: "OK") { center?.dismiss() }]
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .move(edge: .bottom).combined(with: .opacity)
                )
                .accessibilitySortPriority(1)
                .accessibilityAction(named: "Dismiss") {
                    center?.dismiss()
                }
            }
        }
        .animation(
            reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.25),
            value: center?.current?.id
        )
        .onChange(of: center?.current?.id) { _, _ in center?.dismissIfUnavailable() }
    }
}
