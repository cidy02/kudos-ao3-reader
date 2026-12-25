import SwiftData
import SwiftUI

/// One native card for all three stops. The iOS reader supplies the surrounding glass
/// and controls. The legacy Mac reader keeps its standalone presentation.
struct ReaderEndCard: View {
    let title: String
    var isComplete: Bool = true
    /// Logged reading time and the days it spans, read once by the reader on arrival (never
    /// fetched in `body`). No default: a reader that forgot it would silently lose the subtitle.
    let log: ReaderEndOfWorkFacts.ReadingLog
    var isFinished: Bool = false
    /// Kudos and Comment exist only for a work that has an AO3 page.
    var showsAO3Actions: Bool = true
    var kudos: KudosPhase = .notGiven
    var kudosEnabled: Bool = true
    var isBookmarked: Bool = false
    var bookmarkEnabled: Bool = true
    var upNext: (queueName: String, nextWork: SavedWork)? = nil
    /// "Chapter 15 of 30 is the latest · updated Nov 3, 2026": WIP only (Reader-CaughtUp).
    var latestChapterLine: String? = nil
    /// The downloaded EPUB holds fewer chapters than AO3 has posted: its end is not "caught up".
    var copyBehind: Bool = false
    /// Cap on the card's height (the reader passes what the screen can spare). Past it the content
    /// scrolls inside the card, so no action is ever off-screen at a large text size.
    var maxHeight: CGFloat? = nil
    /// Offers Subscribe on a WIP with an AO3 page.
    var offersSubscribe: Bool = false
    var isSubscribed: Bool = false
    var subscribeEnabled: Bool = true
    var onSubscribe: () -> Void = {}
    var onKudos: () -> Void = {}
    var onComment: () -> Void = {}
    var onBookmark: (() -> Void)?
    var onStartNextWork: ((SavedWork) -> Void)? = nil

    @Environment(\.accentFill) private var fill
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title) private var headingSize: CGFloat = 30

    /// "Read in 1 h 20 min over 3 evenings · moved to Finished", or nil when there is nothing to say.
    var subtitle: String? {
        ReaderEndOfWorkFacts.subtitle(
            durationSeconds: log.durationSeconds, isFinished: isFinished, readingDays: log.readingDays
        )
    }

    /// Button title and VoiceOver label for macOS's Up next badge: "Start" before
    /// the work is opened and "Resume" once reading has started.
    static func upNextButtonCopy(for nextWork: SavedWork) -> (title: String, accessibilityLabel: String) {
        let title = QueueUpNextAction.title(for: nextWork)
        return (title, "\(title) reading \(nextWork.title)")
    }

    /// Why the kudos did not go through, beside its Try Again rather than in an alert.
    @ViewBuilder
    private var kudosFailure: some View {
        if showsAO3Actions, let message = kudos.failureMessage {
            Text("Kudos not sent. " + message)
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        }
    }

    #if os(iOS)
    var chapter: Chapter?
    var onNextChapter: (Int) -> Void = { _ in }

    struct Chapter {
        let end: ReaderChapterEndFacts.ChapterEnd
        let facts: String
        let nextTitle: String
        let nextTime: String?
        let note: String?
    }

    private var kind: ReaderEndState.Kind {
        let boundary = chapter.map { ReaderEndState.Boundary.chapter($0.end) } ?? .publication
        return boundary.kind(isComplete: isComplete, copyBehind: copyBehind)
    }

    private var facts: String? {
        if let chapter { return chapter.facts }
        return latestChapterLine ?? subtitle
    }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                if chapter == nil {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondaryInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                }
                Text(kind.heading)
                    .font(.system(size: headingSize, weight: .semibold, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                if let facts {
                    Text(facts)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)

            if let note = chapter?.note {
                ReaderChapterEndNote(note: note)
            }
            reactions
            kudosFailure
            continuation
        }
    }

    private var reactions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if showsAO3Actions {
                ReaderEndSecondaryButton(
                    title: kudos.title,
                    systemImage: "heart",
                    label: kudos.actionLabel,
                    isEnabled: kudosEnabled,
                    isSelected: kudos == .given,
                    kudos: kudos,
                    action: onKudos
                )
                ReaderEndSecondaryButton(
                    title: "Comment", systemImage: "bubble.left",
                    label: chapter.map { "Comment on chapter \($0.end.storyChapter)" } ?? "Comment",
                    action: onComment
                )
            }
            if let onBookmark {
                ReaderEndSecondaryButton(
                    title: ReaderEndCopy.bookmarkButtonTitle(isAO3: showsAO3Actions, isBookmarked: isBookmarked),
                    systemImage: isBookmarked ? "bookmark.fill" : "bookmark",
                    label: ReaderEndCopy.bookmarkAccessibilityLabel(
                        isAO3: showsAO3Actions, isBookmarked: isBookmarked
                    ),
                    isEnabled: bookmarkEnabled, isSelected: isBookmarked, action: onBookmark
                )
            }
        }
    }

    @ViewBuilder
    private var continuation: some View {
        switch kind.target(
            hasQueue: upNext != nil, canSubscribe: offersSubscribe && showsAO3Actions, subscribed: isSubscribed
        ) {
        case let .nextChapter(index):
            if let chapter {
                goOn(title: chapter.nextTitle, detail: chapter.nextTime ?? "Next chapter") {
                    onNextChapter(index)
                }
                .accessibilityHint("Goes to the next chapter")
            }
        case .subscribe:
            goOn(title: "Subscribe", detail: "New chapters appear on Home.", action: onSubscribe)
                .disabled(!subscribeEnabled)
        case .queue:
            if let upNext, let onStartNextWork {
                let next = upNext.nextWork
                let meta = ReaderEndOfWorkFacts.nextWorkMeta(author: next.author, wordCount: next.wordCount)
                goOn(
                    title: next.title, detail: meta, queue: upNext.queueName, work: next
                ) { onStartNextWork(next) }
                .accessibilityHint("Starts the next work")
            }
        case nil:
            EmptyView()
        }
    }

    private func goOn(
        title: String, detail: String, queue: String? = nil, work: SavedWork? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let work {
                    WorkStatusIconGrid(
                        rating: work.rating.isEmpty ? nil : work.rating,
                        categories: work.workCategories, warnings: work.workWarnings,
                        completion: work.completionStatus, tileSize: 17,
                        announcesToVoiceOver: true, backed: true
                    )
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let queue { Text("Up next in \(queue)").font(.caption.weight(.semibold)) }
                    Text(title)
                        .font(.headline)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                    if !detail.isEmpty { Text(detail).font(.footnote) }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.subheadline.bold())
                    .accessibilityHidden(true)
            }
            .foregroundStyle(ThemeManager.label(on: fill))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 56)
            .background(fill, in: RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    #else
    private var content: some View {
        VStack(spacing: 14) {
            headerBlock

            actionsBlock

            if let upNext {
                Divider()
                    .padding(.vertical, 2)

                upNextBlock(upNext)
            }
        }
    }

    var body: some View {
        Group {
            if let maxHeight {
                // Content that fits shows as is; anything taller scrolls inside the card.
                ReaderContentCappedScroll(maxHeight: maxHeight) { content }
            } else {
                content
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 18, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ReaderEndOfWorkFacts.heading(isComplete: isComplete, copyBehind: copyBehind))
    }

    // MARK: - Header

    private var headerBlock: some View {
        VStack(alignment: .center, spacing: 4) {
            Text(ReaderEndOfWorkFacts.heading(isComplete: isComplete, copyBehind: copyBehind))
                .font(.system(size: headingSize, weight: .semibold, design: .serif))
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)

            if let latestChapterLine {
                Text(latestChapterLine)
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .multilineTextAlignment(.center)
            }

            if let subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Actions

    /// Subscribe is the one filled button until it is done; then Give Kudos takes its place.
    private var showsSubscribeButton: Bool { offersSubscribe && showsAO3Actions && !isSubscribed }

    private var actionsBlock: some View {
        VStack(spacing: 10) {
            if showsSubscribeButton {
                subscribeButton
            } else if showsAO3Actions {
                kudosButton
            }

            if showsAO3Actions || onBookmark != nil {
                secondaryActions
            }

            kudosFailure

            if showsSubscribeButton {
                Text("Subscribed works show new chapters on Home.")
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var subscribeButton: some View {
        Button(action: onSubscribe) {
            HStack(spacing: 8) {
                Image(systemName: "bell")
                    .font(.system(size: 18, weight: .semibold))
                Text("Subscribe")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
        }
        .buttonStyle(.plain)
        .foregroundStyle(ThemeManager.label(on: fill))
        .background(fill, in: SubjectMetrics.controlShape(dynamicTypeSize))
        .disabled(!subscribeEnabled)
        .minimumHitTarget()
        .accessibilityLabel("Subscribe")
    }

    private var kudosButton: some View {
        Button(action: onKudos) {
            HStack(spacing: 8) {
                KudosHeart(phase: kudos)
                    .font(.system(size: 18, weight: .semibold))
                Text(kudos.failureMessage == nil
                    ? ReaderEndCopy.kudosButtonTitle(given: kudos == .given) : kudos.title)
                    .font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
        }
        .buttonStyle(.plain)
        .foregroundStyle(ThemeManager.label(on: fill))
        .background(fill, in: SubjectMetrics.controlShape(dynamicTypeSize))
        .disabled(!kudosEnabled)
        .minimumHitTarget()
        .accessibilityLabel(kudos.actionLabel)
    }

    @ViewBuilder
    private var secondaryActions: some View {
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        // Three across (Kudos, Comment, Bookmark / Subscribed, Comment, Bookmark) is tighter:
        // the board drops those labels a step.
        let threeAcross = offersSubscribe && showsAO3Actions
        let laidOut = isAccessibility
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: threeAcross ? 8 : 10))
        let font: Font = threeAcross ? .footnote.weight(.semibold) : .callout.weight(.semibold)

        laidOut {
            if showsSubscribeButton {
                ReaderEndSecondaryButton(
                    title: kudos.failureMessage == nil ? "Kudos" : kudos.title,
                    systemImage: "heart",
                    label: kudos.actionLabel,
                    font: font,
                    isEnabled: kudosEnabled,
                    isSelected: kudos == .given,
                    isCompact: threeAcross,
                    kudos: kudos,
                    action: onKudos
                )
            } else if offersSubscribe && showsAO3Actions && isSubscribed {
                ReaderEndSecondaryButton(
                    title: "Subscribed",
                    systemImage: "bell.fill",
                    label: "Subscribed. Double tap to unsubscribe",
                    font: font,
                    isEnabled: subscribeEnabled,
                    isSelected: true,
                    isCompact: threeAcross,
                    action: onSubscribe
                )
            }
            if showsAO3Actions {
                ReaderEndSecondaryButton(
                    title: "Comment",
                    systemImage: "bubble.left",
                    label: "Comment",
                    font: font,
                    isCompact: threeAcross,
                    action: onComment
                )
            }
            if let onBookmark {
                ReaderEndSecondaryButton(
                    title: ReaderEndCopy.bookmarkButtonTitle(isAO3: showsAO3Actions, isBookmarked: isBookmarked),
                    systemImage: isBookmarked ? "bookmark.fill" : "bookmark",
                    label: ReaderEndCopy.bookmarkAccessibilityLabel(
                        isAO3: showsAO3Actions, isBookmarked: isBookmarked
                    ),
                    font: font,
                    isEnabled: bookmarkEnabled,
                    isSelected: isBookmarked,
                    isCompact: threeAcross,
                    action: onBookmark
                )
            }
        }
    }

    // MARK: - Up next in queue

    private func upNextBlock(_ upNext: (queueName: String, nextWork: SavedWork)) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Up next in \(upNext.queueName)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondaryInk)

            // One row at every size so the card stays compact at accessibility sizes.
            HStack(spacing: 10) {
                WorkStatusIconGrid(
                    rating: upNext.nextWork.rating.isEmpty ? nil : upNext.nextWork.rating,
                    categories: upNext.nextWork.workCategories,
                    warnings: upNext.nextWork.workWarnings,
                    completion: upNext.nextWork.completionStatus,
                    tileSize: 17,
                    announcesToVoiceOver: true,
                    backed: true
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(upNext.nextWork.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    let meta = ReaderEndOfWorkFacts.nextWorkMeta(
                        author: upNext.nextWork.author,
                        wordCount: upNext.nextWork.wordCount
                    )
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.caption)
                            .foregroundStyle(.secondaryInk)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                startNextWorkButton(for: upNext.nextWork)
            }
        }
    }

    @ViewBuilder
    private func startNextWorkButton(for nextWork: SavedWork) -> some View {
        if let onStartNextWork {
            let copy = Self.upNextButtonCopy(for: nextWork)
            Button(action: { onStartNextWork(nextWork) }) {
                startBadge(title: copy.title)
            }
            .buttonStyle(.plain)
            .minimumHitTarget()
            .accessibilityLabel(copy.accessibilityLabel)
        }
    }

    private func startBadge(title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.accentInk)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 36)
            .background(Color.primary.opacity(0.07), in: SubjectMetrics.controlShape(dynamicTypeSize))
    }
    #endif
}

/// Equal reaction tiles on iPhone, full-width rows at accessibility sizes.
struct ReaderEndSecondaryButton: View {
    let title: String
    let systemImage: String
    let label: String
    var font: Font = .callout.weight(.semibold)
    var isEnabled: Bool = true
    var isSelected: Bool = false
    var isCompact: Bool = false
    /// Set on the kudos button: its heart is `KudosHeart`, not `systemImage`.
    var kudos: KudosPhase?
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var acted = false

    var body: some View {
        Button {
            acted = true
            action()
        } label: {
            #if os(iOS)
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(HStackLayout(spacing: 10))
                : AnyLayout(VStackLayout(spacing: 5))
            layout {
                glyph.font(.body.weight(.semibold))
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: 44)
            .foregroundStyle(.accentInk)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
            #else
            HStack(spacing: isCompact ? 5 : 7) {
                glyph.font(.system(size: isCompact ? 17 : 18, weight: .semibold))
                Text(title)
                    .font(font)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            #endif
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .foregroundStyle(isSelected ? AnyShapeStyle(.accentInk) : AnyShapeStyle(.primary))
        .background(Color.primary.opacity(0.07), in: SubjectMetrics.controlShape(dynamicTypeSize))
        #endif
        .disabled(!isEnabled)
        .minimumHitTarget()
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var glyph: some View {
        if let kudos {
            KudosHeart(phase: kudos)
        } else {
            Image(systemName: systemImage)
                .contentTransition(.symbolEffect(.replace))
                .modifier(ReaderEndActionBounce(isOn: isSelected, acted: acted))
                .animation(unlessReduced: .snappy, value: systemImage)
        }
    }
}

/// Bounces when the reader's own tap changes the state. A sync that changes it, or Reduce Motion
/// being switched, is no tap (`.bounce` fires on any change of its value, either way).
private struct ReaderEndActionBounce: ViewModifier {
    let isOn: Bool
    let acted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounces = 0

    func body(content: Content) -> some View {
        content
            .symbolEffect(.bounce, value: bounces)
            .onChange(of: isOn) { _, isOn in
                if isOn, acted, !reduceMotion { bounces += 1 }
            }
    }
}

/// Plain content at ordinary sizes; at accessibility text sizes or a short (compact-height)
/// screen the content scrolls inside a card capped at `maxHeight`, so no action is ever
/// off-screen. (Measured-height and `ViewThatFits` variants both misrendered, so the plain
/// path is untouched at ordinary sizes.)
struct ReaderContentCappedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact {
            ScrollView { content }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: maxHeight)
        } else {
            content
        }
    }
}
