#if os(iOS)
import SwiftUI
import UIKit

/// Places the cover directly on the scene's window, above UIKit presentations
/// as well as the SwiftUI root. UIKit snapshots that window after backgrounding.
struct MatureContentSnapshotCover: UIViewRepresentable {
    let gate: PrivacyGate
    let hasActiveReveals: Bool

    func makeUIView(context: Context) -> SceneObserver {
        SceneObserver(gate: gate)
    }

    func updateUIView(_ view: SceneObserver, context: Context) {
        if hasActiveReveals {
            view.coverIfInactive()
        }
    }

    static func dismantleUIView(_ view: SceneObserver, coordinator: ()) {
        view.removeCover()
    }

    final class SceneObserver: UIView {
        private let gate: PrivacyGate
        private weak var hostWindow: UIWindow?
        private var cover: UIView?

        init(gate: PrivacyGate) {
            self.gate = gate
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(willDeactivate), name: UIScene.willDeactivateNotification,
                               object: nil)
            center.addObserver(
                self, selector: #selector(didEnterBackground), name: UIScene.didEnterBackgroundNotification, object: nil
            )
            center.addObserver(
                self, selector: #selector(didActivate), name: UIScene.didActivateNotification, object: nil
            )
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // A fullscreen presentation can detach the presenting view.
            // Keep observing the same window while that presentation is up.
            guard let window else { return }
            if window !== hostWindow { removeCover() }
            hostWindow = window
            if gate.hasActiveReveals { coverIfInactive() }
        }

        func coverIfInactive() {
            guard let hostWindow, hostWindow.windowScene?.activationState == .foregroundInactive else { return }
            installCover(on: hostWindow)
        }

        @objc private func willDeactivate(_ notification: Notification) {
            guard let window = observedWindow(for: notification), gate.hasActiveReveals else { return }
            installCover(on: window)
        }

        @objc private func didEnterBackground(_ notification: Notification) {
            guard let window = observedWindow(for: notification) else { return }
            if gate.hasActiveReveals { installCover(on: window) }
            gate.handleScenePhase(.background)
        }

        @objc private func didActivate(_ notification: Notification) {
            guard observedWindow(for: notification) != nil else { return }
            removeCover()
        }

        private func observedWindow(for notification: Notification) -> UIWindow? {
            guard let hostWindow, let scene = hostWindow.windowScene,
                  (notification.object as? UIWindowScene) === scene else {
                return nil
            }
            return hostWindow
        }

        private func installCover(on window: UIWindow) {
            guard cover == nil else { return }
            let view = UIView(frame: window.bounds)
            view.backgroundColor = .black
            view.isOpaque = true
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.layer.zPosition = 1000
            window.addSubview(view)
            cover = view
        }

        func removeCover() {
            cover?.removeFromSuperview()
            cover = nil
        }
    }
}
#endif
