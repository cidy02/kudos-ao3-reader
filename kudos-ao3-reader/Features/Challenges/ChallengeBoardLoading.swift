import SwiftUI

// How `ChallengeBoardLoadingSkeleton` arrives and leaves, once for every challenge
// screen. The timing is `LoadingHandoff`'s. A challenge screen keeps its real header in
// the list while the rest loads, and what lands is rows of every shape, so the skeleton
// is one row on the way in and a copy lying over the list, where that row was, on the
// way out.

/// What `ChallengeBoardLoadSections` puts under the header.
enum ChallengeBoardPresentation: Equatable {
    /// Nothing loaded yet, including the moment before the skeleton appears.
    case skeleton
    /// The first read failed, so there are no rows to keep.
    case failure(String)
    /// Rows, or this screen's empty state, are on screen. A failed refresh names itself.
    case content(refreshFailure: String?)
}

/// How far a challenge screen's AO3 read has got.
enum ChallengeBoardPhase: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
}

/// One challenge screen's load: its phase, whether it has something to show, and its
/// skeleton. The screen keeps one in `@State` and sets `phase` as it reads AO3.
@MainActor
@Observable
final class ChallengeBoardLoad {
    /// "Assignments": what VoiceOver hears is loading.
    let sectionName: String
    let style: ChallengeBoardLoadingSkeleton.Style
    let pacingWait = AO3PacingWaitToken()

    var phase: ChallengeBoardPhase = .idle {
        didSet { if phase == .loaded { hasContent = true } }
    }

    /// Something loaded and is on screen. A refresh keeps it there, failed or not.
    private(set) var hasContent = false
    private(set) var handoff = LoadingHandoffModel()
    /// Where the skeleton row is, in the list. The copy that fades out lies there.
    fileprivate var skeletonFrame: CGRect?

    init(_ sectionName: String, style: ChallengeBoardLoadingSkeleton.Style) {
        self.sectionName = sectionName
        self.style = style
    }

    /// Idle is a load that is about to start, not an empty page.
    var handoffPhase: LoadingHandoffPhase {
        if hasContent { return .loaded }
        if case .failed = phase { return .failed }
        return .loading
    }

    /// The message when nothing could be shown.
    var failure: String? {
        guard !hasContent, case let .failed(message) = phase else { return nil }
        return message
    }

    /// The message when what is on screen could not be refreshed.
    var refreshFailure: String? {
        guard hasContent, case let .failed(message) = phase else { return nil }
        return message
    }

    /// What the list shows under the header. A refresh of rows already on screen
    /// stays `.content`: the skeleton is only for a screen with nothing yet.
    var presentation: ChallengeBoardPresentation {
        if handoffPhase == .loading { return .skeleton }
        if let message = failure { return .failure(message) }
        return .content(refreshFailure: refreshFailure)
    }

    /// For another account: nothing on screen is this one's, and what the last load's
    /// skeleton did must not make the next one fade or speak.
    func forget() {
        hasContent = false
        phase = .idle
        handoff = handoff.fresh()
    }

    /// Reads AO3 as this screen's own request, for "Waiting on AO3…".
    func paced(_ load: () async -> Void) async {
        await pacingWait.scoped { await load() }
    }
}

/// Everything under a challenge screen's header: its skeleton, its failure card, or its
/// sections. The list it is in takes `challengeBoardLoading(_:)`.
struct ChallengeBoardLoadSections<Content: View, Failure: View>: View {
    let load: ChallengeBoardLoad
    var gutter: CGFloat = SubjectMetrics.accountGutter
    var refreshFailedTitle = "Couldn't refresh"
    let retry: () async -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let failure: (String) -> Failure

    var body: some View {
        if case let .content(message?) = load.presentation {
            Section {
                RefreshFailedNotice(title: refreshFailedTitle, message: message) { Task { await retry() } }
                    .pageBodyRow(top: 8, gutter: gutter)
            }
        }
        switch load.presentation {
        case .skeleton:
            Section {
                LoadingHandoffSkeletonRows(
                    load.handoff, phase: .loading, sectionName: load.sectionName, count: 1
                ) { _ in
                    ChallengeBoardLoadingSkeleton(style: load.style)
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named(ChallengeBoardListSpace.name))
                        } action: { load.skeletonFrame = $0 }
                }
                .pageBodyRow(top: 20, gutter: gutter)
            }
        case let .failure(message):
            Section {
                failure(message)
                    .handoffRow(load.handoff, phase: .failed, index: 0, count: 0) { EmptyView() }
                    .pageBodyRow(top: 14, gutter: gutter)
            }
        case .content:
            // Built here, so a frame of the fade does not build the sections again.
            ChallengeBoardArriving(load: load, content: content())
        }
    }
}

/// Fades in while the skeleton fades out. Also for a header row that needs the load,
/// such as the figures strip.
struct ChallengeBoardArriving<Content: View>: View {
    let load: ChallengeBoardLoad
    let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // `opacity` on a group in a list applies to each of its rows. At 0 a row is out of
    // VoiceOver's reach too.
    var body: some View {
        content.opacity(opacity)
    }

    private var opacity: Double {
        // Asked for only while fading: settled rows do not follow the clock.
        guard load.handoff.stage(for: load.handoffPhase) == .fading else { return 1 }
        return load.handoff.visual(phase: load.handoffPhase, reduceMotion: reduceMotion).contentOpacity
    }
}

private enum ChallengeBoardListSpace {
    static let name = "ChallengeBoardList"
}

/// The skeleton on its way out, where its row was.
private struct ChallengeBoardLeavingSkeleton: View {
    let load: ChallengeBoardLoad

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let handoff = load.handoff
        if handoff.stage(for: load.handoffPhase) == .fading, handoff.skeletonDidShow,
           let frame = load.skeletonFrame {
            ChallengeBoardLoadingSkeleton(style: load.style)
                .environment(\.skeletonPulseSource, handoff)
                .environment(\.skeletonWaitingLine, LoadingHandoffModel.waitingLine(
                    opacity: handoff.waitingAtResolution == true ? 1 : 0,
                    isLeaving: true, reduceMotion: reduceMotion
                ))
                .frame(width: frame.width, height: frame.height, alignment: .top)
                .offset(x: frame.minX, y: frame.minY)
                .opacity(handoff.visual(phase: load.handoffPhase, reduceMotion: reduceMotion).skeletonOpacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct ChallengeBoardLoadingList: ViewModifier {
    let load: ChallengeBoardLoad

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.loadingHandoffAnnouncer) private var announcer

    func body(content: Content) -> some View {
        content
            .coordinateSpace(.named(ChallengeBoardListSpace.name))
            .overlay(alignment: .topLeading) { ChallengeBoardLeavingSkeleton(load: load) }
            .loadingHandoff(
                load.handoff, phase: load.handoffPhase, sectionName: load.sectionName,
                waitingOnAO3: load.pacingWait.isWaiting, refreshWaiting: { load.pacingWait.refresh() }
            )
            // VoiceOver was on the skeleton. The sections that land have no one first
            // row to send it to, so they are announced instead. A failure card takes it.
            .onChange(of: load.handoff.contentFocused) { _, wantsFocus in
                guard wantsFocus, load.handoffPhase != .failed else { return }
                let text = LoadingHandoffState.loadedAnnouncement(
                    sectionName: load.sectionName, resultCount: nil
                )
                if let announcer {
                    announcer(text)
                } else if voiceOver {
                    AccessibilityNotification.Announcement(text).post()
                }
            }
    }
}

extension View {
    /// Runs a challenge screen's skeleton. On the `List`, before its background.
    func challengeBoardLoading(_ load: ChallengeBoardLoad) -> some View {
        modifier(ChallengeBoardLoadingList(load: load))
    }
}
