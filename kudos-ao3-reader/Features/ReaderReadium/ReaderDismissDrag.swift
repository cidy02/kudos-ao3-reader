import OSLog
import SwiftData
import SwiftUI
#if os(iOS)
import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit
#endif

/// The reader's interactive dismiss peel: the drag surface plus the UIKit
/// representables that host its snapshot animation and dim anchor.
///
/// Split out of `ReadiumReaderView.swift` (see `ReadiumBook.swift` for why).
/// One non-movement change was unavoidable: `ReaderDismissPeelHost` and
/// `ReaderDismissDimAnchor` were `private`, and `ReadiumReaderView` builds both,
/// so they are now internal. `ReaderDismissPeelContainerController` had to follow:
/// it is `ReaderDismissPeelHost`'s `UIViewControllerType`, and Swift requires an
/// associated type to be at least as visible as the protocol method returning it.
/// These three visibility widenings were the only non-movement changes in the split.

#if os(iOS)

/// Owns the interactive dismiss peel. Once latched, peels a **bitmap snapshot**
/// of the whole card in the key window — never the live SwiftUI/WebKit tree —
/// so host updates cannot bounce or fight the gesture.
@MainActor
final class ReaderDismissDragSurface {
    weak var cardView: UIView?
    weak var dimView: UIView?
    /// Full-card still used for the peel; strongly retained while installed.
    private var peelSnapshot: UIImageView?
    private(set) var offset: CGFloat = 0
    private(set) var isAnimating = false

    /// The view that actually moves (snapshot if peeling, else live card).
    private var transformTarget: UIView? { peelSnapshot ?? cardView }

    func lockTransformForExit() {
        isAnimating = true
    }

    /// Capture the full reader card and peel that bitmap. Call once on latch.
    func beginCardSnapshotIfNeeded() {
        guard peelSnapshot == nil, let card = cardView, card.bounds.width > 1,
              let window = card.window
        else { return }
        card.layoutIfNeeded()
        let frameInWindow = card.convert(card.bounds, to: window)
        guard frameInWindow.width > 1, frameInWindow.height > 1 else { return }

        let format = UIGraphicsImageRendererFormat()
        format.scale = card.traitCollection.displayScale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: card.bounds, format: format)
        let image = renderer.image { _ in
            card.drawHierarchy(in: card.bounds, afterScreenUpdates: false)
        }
        guard image.size.width > 1 else { return }

        let snap = UIImageView(image: image)
        snap.frame = frameInWindow
        snap.contentMode = .scaleToFill
        snap.clipsToBounds = true
        snap.isUserInteractionEnabled = false
        window.addSubview(snap)
        peelSnapshot = snap
        // Live tree stays for hit-testing freeze only — not visible under the peel.
        card.isHidden = true
        // Carry any in-progress offset onto the snapshot.
        applyTransformOnly(y: offset, reduceMotion: false)
    }

    func endCardSnapshot() {
        peelSnapshot?.removeFromSuperview()
        peelSnapshot = nil
        if let card = cardView {
            card.isHidden = false
            card.transform = .identity
            card.layer.cornerRadius = 0
            card.layer.masksToBounds = false
        }
    }

    func applyInteractiveOffset(_ raw: CGFloat, reduceMotion: Bool) {
        let y = max(0, raw)
        offset = y
        applyTransformOnly(y: y, reduceMotion: reduceMotion)
    }

    func reassertTransform(reduceMotion: Bool) {
        applyTransformOnly(y: offset, reduceMotion: reduceMotion)
    }

    private func applyTransformOnly(y: CGFloat, reduceMotion: Bool) {
        guard let target = transformTarget else { return }
        target.transform = CGAffineTransform(translationX: 0, y: y)
        if reduceMotion {
            target.layer.cornerRadius = 0
            target.layer.masksToBounds = false
        } else {
            let peeling = y > 0.5
            target.layer.cornerRadius = peeling ? 14 : 0
            target.layer.cornerCurve = .continuous
            target.layer.masksToBounds = peeling
        }
        dimView?.alpha = CGFloat(min(y / 280, 1) * 0.35)
    }

    func animate(
        to raw: CGFloat,
        reduceMotion: Bool,
        duration: TimeInterval,
        spring: Bool,
        completion: (() -> Void)? = nil
    ) {
        isAnimating = true
        let target = max(0, raw)
        let finish: () -> Void = {
            self.isAnimating = false
            self.applyInteractiveOffset(target, reduceMotion: reduceMotion)
            completion?()
        }
        if reduceMotion || duration <= 0 {
            applyInteractiveOffset(target, reduceMotion: reduceMotion)
            finish()
            return
        }
        reassertTransform(reduceMotion: reduceMotion)
        if spring {
            UIView.animate(
                withDuration: duration,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0.2,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.applyInteractiveOffset(target, reduceMotion: reduceMotion)
            } completion: { _ in finish() }
        } else {
            UIView.animate(
                withDuration: duration,
                delay: 0,
                options: [.curveEaseIn, .beginFromCurrentState]
            ) {
                self.applyInteractiveOffset(target, reduceMotion: reduceMotion)
            } completion: { _ in finish() }
        }
    }

    func reset(reduceMotion: Bool) {
        isAnimating = false
        applyInteractiveOffset(0, reduceMotion: reduceMotion)
        endCardSnapshot()
    }
}

/// Outer UIKit container whose **own** view is transformed for the peel.
/// The SwiftUI tree lives in a child `UIHostingController` so `rootView =`
/// never zeros the peel transform (that was the bounce-up / wrong dismiss).
final class ReaderDismissPeelContainerController<Content: View>: UIViewController {
    let host: UIHostingController<Content>
    let surface: ReaderDismissDragSurface
    var reduceMotion: Bool
    var onGeometryChange: (CGSize, UIEdgeInsets, ReaderHostRegions) -> Void
    private var geometryReportPending = false
    private var portraitCutoutTop: CGFloat = 0
    /// Raw `UIHinge.Status` stored as `Int?` so it does not require `@available` on the property.
    private var lastHingeStatusRaw: Int?

    init(
        content: Content, surface: ReaderDismissDragSurface, reduceMotion: Bool,
        onGeometryChange: @escaping (CGSize, UIEdgeInsets, ReaderHostRegions) -> Void
    ) {
        self.host = UIHostingController(rootView: content)
        self.surface = surface
        self.reduceMotion = reduceMotion
        self.onGeometryChange = onGeometryChange
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        // Transform the container, never the hosting child.
        surface.cardView = view
        if #available(iOS 27.1, *) {
            // The bar can move edge without a bounds or safe-area change.
            let barTraits = UITraitCollection.systemTraitsAffectingVerticalBarEdge
            registerForTraitChanges(barTraits) { (controller: Self, _: UITraitCollection) in
                controller.reportGeometryAfterLayout()
            }
            // Re-read division regions when hinge status flips (e.g. flat ↔ Book)
            // without a bounds change. Angle-only updates with the same status skip.
            let hingeInteraction = UIHingeInteraction { [weak self] _, update in
                guard let self else { return }
                let statusRaw = update.hinge?.status.rawValue
                guard statusRaw != self.lastHingeStatusRaw else { return }
                self.lastHingeStatusRaw = statusRaw
                self.reportGeometryAfterLayout()
            }
            view.addInteraction(hingeInteraction)
        }
    }

    /// The system vertical bar's physical edge, from this view's traits.
    private var verticalBar: ReaderVerticalBar {
        guard #available(iOS 27.1, *) else { return .none }
        let leftToRight = view.effectiveUserInterfaceLayoutDirection == .leftToRight
        switch view.traitCollection.verticalBarEdge {
        case .leading: return leftToRight ? .left : .right
        case .trailing: return leftToRight ? .right : .left
        default: return .none
        }
    }

    /// The bar edge, its status block, and the fold, in this view's points.
    private var hostRegions: ReaderHostRegions {
        var regions = ReaderHostRegions(verticalBar: verticalBar)
        guard #available(iOS 27.1, *) else { return regions }
        let bounds = view.bounds
        let activeOcclusions = view.reservedRegions(kind: .occlusion)
            .filter(\.isActive)
            .map(\.frame)
        regions.barStatusBottom = ReaderHostRegions.statusBottom(
            from: activeOcclusions, in: bounds, verticalBar: regions.verticalBar
        )
        let divisionFrames = view.reservedRegions(kind: .division, options: .includeInactive)
            .map(\.frame)
        regions.fold = ReaderHostRegions.foldFrame(from: divisionFrames, in: bounds)
        return regions
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        reportGeometryAfterLayout()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        reportGeometryAfterLayout()
    }

    private func phoneCutoutTop(in window: UIWindow, regions: ReaderHostRegions) -> CGFloat? {
        guard window.traitCollection.userInterfaceIdiom == .phone,
              ReaderChromeLayout.resolve(regions) == .standard else { return nil }
        let insets = window.safeAreaInsets
        if window.bounds.width > window.bounds.height {
            // A reader first opened in landscape can learn the cutout from its side inset.
            if portraitCutoutTop == 0 { portraitCutoutTop = max(insets.left, insets.right) }
            return 0
        }
        // A home-button phone can have a status bar but has no home-indicator inset.
        // Sample before hiding the bar, then retain the hardware clearance on hidden reports.
        if insets.bottom > 0, insets.top > 20 { portraitCutoutTop = max(portraitCutoutTop, insets.top) }
        guard portraitCutoutTop > 0 else { return 0 }
        let cutoutBottom = CGPoint(x: window.bounds.midX, y: window.bounds.minY + portraitCutoutTop)
        return max(0, view.convert(cutoutBottom, from: window).y - view.bounds.minY)
    }

    private func reportGeometryAfterLayout() {
        guard !geometryReportPending else { return }
        geometryReportPending = true
        // Avoid publishing observable geometry inside SwiftUI's layout/update.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.geometryReportPending = false
            guard let window = self.view.window else { return }
            // Convert this window's safe frame into this host, avoiding both a
            // global key-window lookup and the hosting child's suppressed insets.
            let safeFrame = self.view.convert(window.safeAreaLayoutGuide.layoutFrame, from: window)
            let bounds = self.view.bounds
            let safe = UIEdgeInsets(
                top: max(0, safeFrame.minY - bounds.minY),
                left: max(0, safeFrame.minX - bounds.minX),
                bottom: max(0, bounds.maxY - safeFrame.maxY),
                right: max(0, bounds.maxX - safeFrame.maxX)
            )
            var regions = self.hostRegions
            regions.phoneCutoutTop = self.phoneCutoutTop(in: window, regions: regions)
            self.onGeometryChange(bounds.size, safe, regions)
        }
    }

    /// SwiftUI has dismantled the reader: take the SwiftUI child out of the window now, not when
    /// the container's view leaves it a frame later. Left in, its graph went on laying out after a
    /// privacy relock, rebuilt the navigator's host twice and drew a stale one back in (T-627).
    func detachHost() {
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
    }

    func update(content: Content) {
        // During an interactive peel / fly-off, skip rootView churn so chrome
        // doesn't rebuild mid-gesture (transform still lives on `view`).
        if surface.isAnimating || surface.offset > 0.5 {
            surface.cardView = view
            return
        }
        host.rootView = content
        surface.cardView = view
        surface.reassertTransform(reduceMotion: reduceMotion)
    }
}

/// Hosts the full dismissable card (page + chrome) so the peel transform applies
/// to one real UIView — not a SwiftUI `.background` sibling (which would leave
/// chrome behind) and not per-sample `@State` (which rebuilt the reader tree).
struct ReaderDismissPeelHost<Content: View>: UIViewControllerRepresentable {
    let surface: ReaderDismissDragSurface
    let reduceMotion: Bool
    let onGeometryChange: (CGSize, UIEdgeInsets, ReaderHostRegions) -> Void
    let content: Content

    init(
        surface: ReaderDismissDragSurface,
        reduceMotion: Bool,
        onGeometryChange: @escaping (CGSize, UIEdgeInsets, ReaderHostRegions) -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.surface = surface
        self.reduceMotion = reduceMotion
        self.onGeometryChange = onGeometryChange
        self.content = content()
    }

    func makeUIViewController(context: Context) -> ReaderDismissPeelContainerController<Content> {
        ReaderDismissPeelContainerController(
            content: content,
            surface: surface,
            reduceMotion: reduceMotion,
            onGeometryChange: onGeometryChange
        )
    }

    static func dismantleUIViewController(
        _ container: ReaderDismissPeelContainerController<Content>, coordinator: Void
    ) {
        container.detachHost()
    }

    func updateUIViewController(
        _ container: ReaderDismissPeelContainerController<Content>,
        context: Context
    ) {
        container.reduceMotion = reduceMotion
        container.onGeometryChange = onGeometryChange
        container.update(content: content)
    }
}

/// Registers a full-screen dim layer updated only from UIKit during the peel.
struct ReaderDismissDimAnchor: UIViewRepresentable {
    let surface: ReaderDismissDragSurface

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .black
        view.alpha = 0
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surface.dimView = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        surface.dimView = uiView
    }
}

#endif
