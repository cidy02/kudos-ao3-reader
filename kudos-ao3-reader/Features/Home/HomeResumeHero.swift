import SwiftData
import SwiftUI

enum ResumeCardVariant: Equatable {
    case home
    case next
    case detail

    var barsHeight: CGFloat { self == .detail ? 34 : 52 }
    var primaryHeight: CGFloat { 44 }
}

struct ResumeCardModel {
    let coverRecipe: GeneratedCoverRecipe
    let title: String
    let authors: [String]
    let authorIdentities: [AO3AuthorIdentity]
    let fandoms: [String]
    let rating: String
    let categories: [String]
    let warnings: [String]
    let completion: WorkCompletionStatus
    let words: Int?
    let kudos: Int?
    let chapters: String
    let progress: Double?
    let chapterProgress: Double?
    let chapterName: String?
    let published: String
    let updated: String
    let newChapterCount: Int
    /// Plain summary. The queue's Up next row used to print it; the next variant keeps it.
    let summary: String
    let language: String
    let commentCount: Int
    let bookmarkCount: Int
    let hitCount: Int
    let statKudos: Int
    let isFavorite: Bool
    /// Relative last-opened label the previous hero and detail card printed.
    let lastReadLabel: String?
    let extraFandomCount: Int
    /// Raw primary fandom, for the search the ledger row's kicker performed.
    let primaryFandomFull: String?
    /// Readium positions per chapter from the downloaded file, so the chapter number
    /// agrees with the bars (`ChapterLengthCache`). Nil counts chapters as equal.
    var chapterPositions: [Int]?
    var isFinished = false

    @MainActor init(work: SavedWork) {
        coverRecipe = work.generatedCoverRecipe
        title = work.title
        authors = work.verifiedAuthorIdentities.isEmpty
            ? (work.author.isEmpty ? [] : [work.author])
            : work.verifiedAuthorIdentities.map(\.displayName)
        authorIdentities = work.verifiedAuthorIdentities
        fandoms = work.workFandoms
        rating = work.rating
        categories = work.workCategories
        warnings = work.workWarnings
        completion = work.completionStatus
        words = work.wordCount > 0 ? work.wordCount : nil
        kudos = work.kudos > 0 ? work.kudos : nil
        chapters = work.chapters
        // Not `readingProgress` alone: it guesses 1/N for a work never opened, so an
        // Up next card said "Start" beside a filled Chapter 1 and "33 percent read".
        progress = work.startedReadingProgress.map { min(max($0, 0), 1) }
        isFinished = work.isFinished
        chapterProgress = WorkReadingPosition.chapterProgress(from: work.readiumLocator)
        chapterName = WorkReadingPosition.title(from: work.readiumLocator)
        published = work.datePublished
        updated = work.dateUpdated
        newChapterCount = max(0, work.postedChapterCount - work.knownChapterCount)
        summary = work.summary.strippingHTML()
        language = work.language
        commentCount = work.comments
        bookmarkCount = work.bookmarks
        hitCount = work.hits
        statKudos = work.kudos
        isFavorite = work.isFavorite
        lastReadLabel = work.lastReadDate?.formatted(.relative(presentation: .named))
        let named = work.workFandoms.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        extraFandomCount = max(0, named.count - 1)
        primaryFandomFull = named.first
    }

    init(
        coverRecipe: GeneratedCoverRecipe,
        title: String,
        authors: [String],
        authorIdentities: [AO3AuthorIdentity],
        fandoms: [String],
        rating: String,
        categories: [String],
        warnings: [String],
        completion: WorkCompletionStatus,
        words: Int?,
        kudos: Int?,
        chapters: String,
        progress: Double?,
        chapterProgress: Double?,
        chapterName: String?,
        published: String,
        updated: String,
        newChapterCount: Int,
        summary: String = "",
        language: String = "",
        commentCount: Int = 0,
        bookmarkCount: Int = 0,
        hitCount: Int = 0,
        statKudos: Int = 0,
        isFavorite: Bool = false,
        lastReadLabel: String? = nil,
        extraFandomCount: Int = 0,
        primaryFandomFull: String? = nil
    ) {
        self.coverRecipe = coverRecipe
        self.title = title
        self.authors = authors
        self.authorIdentities = authorIdentities
        self.fandoms = fandoms
        self.rating = rating
        self.categories = categories
        self.warnings = warnings
        self.completion = completion
        self.words = words
        self.kudos = kudos
        self.chapters = chapters
        self.progress = progress.map { min(max($0, 0), 1) }
        self.chapterProgress = chapterProgress.map { min(max($0, 0), 1) }
        self.chapterName = chapterName
        self.published = published
        self.updated = updated
        self.newChapterCount = max(0, newChapterCount)
        self.summary = summary
        self.language = language
        self.commentCount = commentCount
        self.bookmarkCount = bookmarkCount
        self.hitCount = hitCount
        self.statKudos = statKudos
        self.isFavorite = isFavorite
        self.lastReadLabel = lastReadLabel
        self.extraFandomCount = max(0, extraFandomCount)
        self.primaryFandomFull = primaryFandomFull
    }

    var primaryFandom: String? {
        fandoms.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(FandomDisplayName.bareTitle)
    }

    var workPercent: Int { Int(((progress ?? 0) * 100).rounded()) }
    var chapterPercent: Int { Int(((chapterProgress ?? 0) * 100).rounded()) }

    /// Nil when nothing has been read. A locator with no in-chapter fraction
    /// keeps the work half and drops the chapter half, instead of printing 0%.
    var detailProgressLine: String? {
        guard progress != nil else { return nil }
        let work = "\(workPercent)% of the work"
        guard chapterProgress != nil else { return work }
        return "\(chapterPercent)% of the chapter · \(work)"
    }

    /// "Continue Reading" becomes "Resume Chapter N" once there is a position
    /// ("Resume" for a 1/1 work). "Read" and "Opening…" stay literal: a finished
    /// work opens again, and a fetch in flight is not a resume. `short` is "Ch N"
    /// for the pill that will not fit "Chapter" on one line.
    func detailPrimaryTitle(fallback: String, short: Bool = false) -> String {
        guard progress != nil, fallback != "Read", fallback != "Opening…" else { return fallback }
        if isOneChapter { return "Resume" }
        return short ? "Resume Ch \(chapterNumber)" : "Resume Chapter \(chapterNumber)"
    }

    /// Shortest one-line fallback for a `"Resume Chapter N"` pill beside three
    /// circle buttons on narrow widths (375 pt iPhone, 320 pt upright Duo), where
    /// the chapter label is already printed directly above.
    func detailCompactPrimaryTitle(fallback: String) -> String? {
        detailPrimaryTitle(fallback: fallback) == detailPrimaryTitle(fallback: fallback, short: true)
            ? nil
            : "Resume"
    }
    var postedChapters: Int { SavedWork.postedChapterCount(from: chapters) }

    /// "About 11 h to read" on the page of a work never opened. A one-shot
    /// already says its time.
    var unopenedLine: String? {
        guard progress == nil, lastReadLabel == nil, !isFinished, oneShotLine == nil,
              let time = ReadingQueueFacts.readingTimeEstimate(wordCount: words ?? 0) else { return nil }
        return "\(time.prefix(1).uppercased())\(time.dropFirst()) to read"
    }

    /// "One-shot · about 40 min left" for a work AO3 marks 1/1, else nil.
    var oneShotLine: String? {
        guard postedChapters == 1, SavedWork.totalChapterCount(from: chapters) == 1 else { return nil }
        let read = isFinished ? 1 : min(max(progress ?? 0, 0), 1)
        guard read < 1 else { return "One-shot · finished" }
        let minutes = ReadingQueueFacts.estimatedMinutes(wordCount: words ?? 0).map { $0 * (1 - read) }
        guard let time = minutes.flatMap({ ReadingQueueFacts.readingTimeEstimate(minutes: $0) }) else {
            return "One-shot"
        }
        return "One-shot · \(time) left"
    }
    var totalChapters: Int? {
        guard let total = SavedWork.totalChapterCount(from: chapters),
              total >= postedChapters,
              total > 0 else {
            return nil
        }
        return total
    }
    var plannedChapters: Int {
        totalChapters ?? postedChapters
    }
    var isOneChapter: Bool {
        postedChapters == 1 && totalChapters == 1
    }

    var chapterNumber: Int {
        if let chapterName,
           let match = chapterName.range(
               of: #"(?i)\bch(?:apter)?\s*(\d+)"#,
               options: .regularExpression
           ),
           let number = Int(chapterName[match].filter(\.isNumber)) {
            return postedChapters > 0 ? min(number, postedChapters) : number
        }
        return ChapterBarGeometry.readingChapter(
            posted: postedChapters,
            progress: progress ?? 0,
            weights: chapterPositions?.map(Double.init)
        )
    }

    var displayedChapterName: String {
        if let chapterName { return chapterName }
        if progress == nil || progress == 0 {
            // Never opened. The board names this from the first chapter; without
            // that title, say the work has not been started. "Ready to resume"
            // sat over a Read button.
            return lastReadLabel == nil ? "Not started" : "Last opened"
        }
        return "Chapter \(chapterNumber)"
    }

    /// Version E's compact reading-card title: `Ch 7, The Salt Road`.
    var detailChapterName: String {
        guard progress != nil else { return displayedChapterName }
        guard let chapterName else { return "Ch \(chapterNumber)" }
        if ["preface", "summary", "afterword"].contains(chapterName.lowercased()) {
            return chapterName
        }
        let name = chapterName.replacingOccurrences(
            of: #"(?i)^ch(?:apter)?\s*\d+\s*[:.,\-]?\s*"#,
            with: "",
            options: .regularExpression
        )
        return name.isEmpty ? "Ch \(chapterNumber)" : "Ch \(chapterNumber), \(name)"
    }

    var postedLabel: String {
        guard postedChapters > 0 else { return chapters }
        guard let total = totalChapters else { return "\(postedChapters) posted" }
        let unread = (progress ?? 0) <= 0
        if total == postedChapters && unread {
            return "\(postedChapters) chapter\(postedChapters == 1 ? "" : "s")"
        }
        if isOneChapter {
            return "One chapter"
        }
        return "\(postedChapters) of \(total) posted"
    }

    var postedShortLabel: String {
        guard postedChapters > 0 else { return chapters }
        return "\(postedChapters) of \(totalChapters.map(String.init) ?? "?")"
    }

    var figureLine: String? {
        var parts: [String] = []
        if let words { parts.append("\(words.formatted()) words") }
        if let kudos { parts.append("♥ \(kudos.formatted())") }
        let text = parts.joined(separator: " · ")
        return text.isEmpty ? nil : text
    }

    /// Formats raw AO3 ISO dates ("2026-10-21") via `WorkStat.displayDate`,
    /// leaving pre-formatted short dates ("Oct 21") unchanged.
    var updatedCaption: String? {
        let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return "Updated \(WorkStat.displayDate(trimmed))"
    }

    func chapterBarLayout(lengths: ChapterLengths?) -> ChapterBarLayout {
        ChapterBarModel.layout(
            chapters: chapters,
            progress: progress,
            isFinished: progress == 1,
            weights: lengths?.positions,
            heights: lengths?.words,
            scale: .card
        )
    }

    /// Bar heights from word counts; read / current / unread from positions.
    func chapterItems(lengths: ChapterLengths?) -> [ChapterBarItem] {
        chapterBarLayout(lengths: lengths).bars
    }
}

struct HomeResumeHero: View {
    let work: SavedWork
    var variant: ResumeCardVariant = .home
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelection: (() -> Void)?
    var onSelect: (() -> Void)?
    var onPrimary: (() -> Void)?
    var onReadAloud: (() -> Void)?
    var scopedRemoval: ScopedRemoval? = nil
    var queueMenu: QueueItemMenuActions? = nil
    var showsVariantLabel = true

    @Environment(PrivacyGate.self) private var gate
    @Environment(\.workCardTransitionNamespace) private var zoomNamespace
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var mode: MaturePrivacyMode = .obscure

    private var blurred: Bool {
        gate.isBlurred(work, enabled: hideMature, mode: mode)
    }

    var body: some View {
        if blurred {
            resumeCard(interactive: false, showsContent: false)
                .environment(\.ao3AuthorNavigationEnabled, false)
                .concealedForPrivacy(true) { gate.reveal(work) }
        } else if isSelecting {
            ZStack {
                resumeCard(interactive: false)
                    .environment(\.ao3AuthorNavigationEnabled, false)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .overlay(alignment: .topTrailing) {
                WorkSelectionBubble(isSelected: isSelected).padding(8)
            }
            .overlay {
                RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear),
                        lineWidth: 2
                    )
                    .allowsHitTesting(false)
            }
            .onTapGesture { onToggleSelection?() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(work.title)
            .accessibilityValue(isSelected ? "Selected" : "Not selected")
            .accessibilityHint("Double-tap to \(isSelected ? "deselect" : "select") this work.")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .localWorkContextMenu(
                work: work, onSelect: onSelect, scopedRemoval: scopedRemoval, queueMenu: queueMenu,
                shelf: zoomShelf
            )
        } else {
            // Home is a ScrollView. A background `cardNavigation` link never
            // receives the tap there — the card's own background sits in front
            // of it — so the hero is a `NavigationLink`, as it was before.
            // Up next is a List row or a compact scroll, so its caller attaches
            // the link. Detail opens through `read()`, not this destination.
            readerLinkedCard
                .localWorkContextMenu(
                    work: work, onSelect: onSelect, scopedRemoval: scopedRemoval, queueMenu: queueMenu,
                    shelf: zoomShelf
                )
        }
    }

    /// Home can show the same work again further down: see `WorkZoomShelf`.
    private var zoomShelf: WorkZoomShelf? { variant == .home ? .homeReading : nil }

    @ViewBuilder
    private var readerLinkedCard: some View {
        if variant == .home {
            NavigationLink(value: LocalWorkDestination.reader(work).from(.homeReading)) {
                resumeCard(interactive: true)
            }
            .buttonStyle(.cardPress)
        } else {
            resumeCard(interactive: true)
        }
    }

    private func resumeCard(interactive: Bool, showsContent: Bool = true) -> some View {
        WorkResumeCard(
            model: ResumeCardModel(work: work),
            localWork: work,
            variant: variant,
            primaryLabel: variant == .next ? QueueUpNextAction.title(for: work) : "Resume",
            isBusy: false,
            isInteractive: interactive,
            showsContent: showsContent,
            showsVariantLabel: showsVariantLabel,
            onPrimary: {
                guard LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature) else { return }
                onPrimary?()
            },
            onReadAloud: {
                guard LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature) else { return }
                onReadAloud?()
            }
        )
        .workCardZoomSource(work.zoomKey(on: zoomShelf), in: zoomNamespace)
    }
}

struct WorkCoverCardBackground: View {
    let recipe: GeneratedCoverRecipe
    var epubURL: URL?
    var epubWorkID: UUID?
    var coverArtPreference: String?
    var showsArt = true
    /// The shade over a drawn cover. Embedded art and hidden works always take
    /// `scrimOpacity`.
    var drawnScrim = WorkCoverCardBackground.scrimOpacity

    static let ink = 0.4
    static let scrimOpacity = 0.6
    /// Lets a drawn cover's colour show. White words, the buttons' pale fill and
    /// the motif behind them still clear 4.5:1 on the lightest colour.
    static let resumeScrimOpacity = 0.4

    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        GeometryReader { geometry in
            GeneratedCoverView(recipe: recipe, width: geometry.size.width,
                               epubURL: showsArt ? epubURL : nil,
                               epubWorkID: showsArt ? epubWorkID : nil,
                               height: geometry.size.height, showsWords: false,
                               showsArt: showsArt, ink: Self.ink, cornerRadius: 0,
                               coverArtPreference: coverArtPreference,
                               scrim: CoverScrim(drawn: showsArt ? drawnScrim : Self.scrimOpacity,
                                                 art: Self.scrimOpacity))
            }
            .clipShape(RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            )
            .shadow(
                color: themeManager.appTheme.carouselCardShadow.color,
                radius: themeManager.appTheme.carouselCardShadow.radius + 6,
                x: 0,
                y: themeManager.appTheme.carouselCardShadow.y + 2
            )
    }
}

struct WorkResumeCard: View {
    let model: ResumeCardModel
    var localWork: SavedWork?
    let variant: ResumeCardVariant
    let primaryLabel: String
    var isBusy = false
    var isInteractive = true
    /// Hidden mature works draw only the cover ground beneath the blur.
    var showsContent = true
    var showsVariantLabel = true
    let onPrimary: () -> Void
    let onReadAloud: () -> Void
    var onContents: (() -> Void)?
    var onUpdate: (() -> Void)?

    @Environment(AppRouter.self) private var router
    @Environment(DownloadQueue.self) private var downloads
    @Environment(\.accentFill) private var accentFill
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("showsZeroStats") private var showsZeroStats = true
    @State private var chapterLengths: ChapterLengths?

    /// The model with the measured lengths, so "Chapter N" matches the bars.
    private var shown: ResumeCardModel {
        var copy = model
        copy.chapterPositions = chapterLengths?.positions
        return copy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: variant == .detail ? 10 : 12) {
            switch variant {
            case .home: homeHeader
            case .next: nextHeader
            case .detail: detailHeader
            }
            chapterSection
            actions
        }
        .padding(variant == .detail ? 14 : 16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .foregroundStyle(.white)
        .opacity(showsContent ? 1 : 0)
        .background(cardBackground)
        .contentShape(RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous))
        .environment(\.colorScheme, .dark)
        .environment(\.secondaryInk, nil)
        .task(id: ChapterLengthCache.taskKey(for: localWork)) {
            guard let localWork else { chapterLengths = nil; return }
            chapterLengths = await ChapterLengthCache.lengths(for: localWork)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHidden(!showsContent)
    }

    /// The queue's fraction while a download or restore is in flight
    /// (`DownloadQueue.liveDownloadFraction`), otherwise the reading fraction.
    @ViewBuilder
    private func progressDial(diameter: CGFloat, showsLabel: Bool) -> some View {
        if let localWork, downloads.liveDownloadFraction(for: localWork, at: .now) != nil {
            TimelineView(.animation) { context in
                progressRing(
                    fraction: downloads.liveDownloadFraction(for: localWork, at: context.date) ?? 1,
                    diameter: diameter,
                    showsLabel: showsLabel,
                    accessibilityLabel: "Download progress"
                )
            }
        } else if variant == .detail, model.progress == nil {
            EmptyView()
        } else {
            progressRing(
                fraction: model.progress ?? 0,
                diameter: diameter,
                showsLabel: showsLabel,
                accessibilityLabel: "Reading progress"
            )
        }
    }

    private func progressRing(
        fraction: Double,
        diameter: CGFloat,
        showsLabel: Bool,
        accessibilityLabel: String
    ) -> some View {
        let clamped = min(max(fraction, 0), 1)
        let percent = Int((clamped * 100).rounded())
        let size = dynamicTypeSize.isAccessibilitySize ? diameter * 1.35 : diameter
        return ZStack {
            Circle().stroke(Color.white.opacity(0.24), lineWidth: showsLabel ? 10 : 6)
            ResumeRingArc(fraction: clamped, lineWidth: showsLabel ? 10 : 6,
                          isReading: accessibilityLabel == "Reading progress")
            if showsLabel {
                VStack(spacing: 0) {
                    Text("\(percent)%")
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text(accessibilityLabel == "Download progress" ? "Download" : "Read")
                        .font(.caption2.weight(.semibold))
                        .textCase(.uppercase)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                .padding(showsLabel ? 12 : 6)
            }
        }
        .frame(minWidth: diameter, minHeight: diameter)
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue("\(percent) percent")
    }

    private var cardBackground: some View {
        WorkCoverCardBackground(
            recipe: model.coverRecipe,
            epubURL: localWork?.hasEPUB == true ? localWork?.fileURL : nil,
            epubWorkID: localWork?.id,
            coverArtPreference: localWork?.coverArtPreferenceRaw,
            showsArt: showsContent,
            drawnScrim: WorkCoverCardBackground.resumeScrimOpacity
        )
    }

    private var accessibilityLabel: String {
        let prefix = variant == .next
            ? "Up next"
            : variant == .detail ? "Your reading" : "Continue reading"
        return "\(prefix): \(model.title), \(model.workPercent) percent read"
    }
}

// Variant headers, the chapter block and the action row live here so
// `WorkResumeCard`'s own body stays under SwiftLint's type_body_length
// warning (450). The members are unchanged.
extension WorkResumeCard {
    private var homeHeader: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // AX5 board: drop the ring; the plain progress bar lives in `chapterSection`.
                VStack(alignment: .leading, spacing: 12) {
                    identity
                }
            } else {
                HStack(spacing: 14) {
                    progressDial(diameter: 96, showsLabel: true)
                    identity
                }
            }
        }
    }

    private var nextHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsVariantLabel {
                Text("Up next")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
            }
            identity
        }
    }

    private var detailHeader: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // AX5 board: drop the ring; the plain progress bar lives in `chapterSection`.
                detailChapterLabels
            } else {
                HStack(spacing: 12) {
                    progressDial(diameter: 40, showsLabel: false)
                    detailChapterLabels
                }
            }
        }
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let fandom = model.primaryFandom {
                fandomRow(fandom)
                Capsule().fill(Color.white.opacity(0.9)).frame(width: 14, height: 2)
                    .padding(.top, 2)
                    .padding(.bottom, 3)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if dynamicTypeSize.isAccessibilitySize {
                    Text(AccessibilitySoftBreak.opportunities(in: model.title))
                        .font(.system(.title2, design: .serif, weight: .semibold))
                        .lineLimit(nil)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(model.title)
                        .font(.system(.title2, design: .serif, weight: .semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if variant == .next, model.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .accessibilityLabel("Favorite")
                }
            }
            AO3AuthorBylineView(
                names: model.authors,
                identities: model.authorIdentities,
                fallbackText: "Anonymous",
                includesBy: false,
                font: .subheadline,
                tinted: true,
                expandsHitTarget: false
            )
            .tint(.white)
            if let line = metadataLine {
                Text(dynamicTypeSize.isAccessibilitySize
                    ? AccessibilitySoftBreak.opportunities(in: line)
                    : line)
                    .font(.footnote)
                    .foregroundStyle(Color.white.opacity(0.85))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if variant == .next {
                let summary = model.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                if !summary.isEmpty {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(Color.white.opacity(0.85))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func fandomRow(_ fandom: String) -> some View {
        let extra = model.extraFandomCount
        if dynamicTypeSize.isAccessibilitySize {
            // The name and "+N" in one row are wider than the card at AX5.
            VStack(alignment: .leading, spacing: 2) {
                fandomLabel(fandom)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if extra > 0 { fandomExtra(extra) }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                fandomLabel(fandom)
                if extra > 0 { fandomExtra(extra) }
            }
        }
    }

    private func fandomExtra(_ count: Int) -> some View {
        Text("+\(count)")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.white.opacity(0.9))
            .accessibilityLabel("plus \(count) more")
    }

    @ViewBuilder
    private func fandomLabel(_ fandom: String) -> some View {
        let name = dynamicTypeSize.isAccessibilitySize
            ? AccessibilitySoftBreak.opportunities(in: fandom.uppercased())
            : fandom.uppercased()
        let label = Text(name)
            .font(.caption.weight(.semibold))
            .tracking(0.8)
            .foregroundStyle(Color.white.opacity(0.9))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            .multilineTextAlignment(.leading)
        if variant == .next, let full = model.primaryFandomFull, isInteractive {
            Button { router.searchAO3(.fandom, full) } label: { label }
                .buttonStyle(.plain)
                .accessibilityHint("Search this fandom")
        } else {
            label
        }
    }

    /// Home keeps the spec's words and kudos. Up next replaces a ledger row, so
    /// it keeps that row's language, chapters, comments, bookmarks and hits too.
    private var metadataLine: String? {
        if variant == .next {
            // The chapter caption already prints the posted count and
            // "Updated …". Passing them here showed each fact twice.
            let figures = WorkStat.ledgerFigures(
                language: model.language,
                wordCount: model.words,
                chapters: "",
                comments: model.commentCount,
                kudos: model.statKudos,
                bookmarks: model.bookmarkCount,
                hits: model.hitCount,
                dateUpdated: "",
                showsZeroStats: showsZeroStats,
                zeroCountsRequireWords: true
            )
            let text = figures.visible.joined(separator: " · ")
            if !text.isEmpty { return text }
        }
        return model.figureLine
    }

    private var detailChapterLabels: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(shown.detailChapterName)
                .font(.headline)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            if let line = model.detailProgressLine {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(Color.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var contentsButton: some View {
        Button { if isInteractive { onContents?() } } label: {
            Image(systemName: "list.bullet")
                .font(.body.weight(.medium))
                .foregroundStyle(.white)
                .frame(width: updateCircleSide, height: updateCircleSide)
                .background(Color.white.opacity(0.18), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isInteractive || onContents == nil)
        .accessibilityLabel("Contents")
        .accessibilityValue(model.postedShortLabel + " chapters")
    }

    private var chapterSection: some View {
        VStack(alignment: .leading, spacing: dynamicTypeSize.isAccessibilitySize ? 10 : 6) {
            if HomeResumeLayout.usesPlainProgressBar(dynamicTypeSize) {
                accessibilityProgressSection
                if variant != .detail {
                    homeChapterCaptions
                }
            } else if let line = model.oneShotLine {
                // One chapter: a bar of one says nothing, so the time left does.
                if variant == .detail {
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.85))
                } else {
                    homeChapterCaptions
                }
            } else {
                ChapterBars(
                    layout: model.chapterBarLayout(lengths: chapterLengths),
                    scale: .card,
                    onGradient: true,
                    height: variant.barsHeight
                )
                if variant == .detail {
                    chapterLegend
                } else {
                    homeChapterCaptions
                }
            }
            if variant == .detail, let line = model.unopenedLine {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Plain progress bar replacing the ring and chapter bars at accessibility sizes (AX5 board).
    @ViewBuilder
    private var accessibilityProgressSection: some View {
        if let localWork, downloads.liveDownloadFraction(for: localWork, at: .now) != nil {
            TimelineView(.animation) { context in
                let fraction = downloads.liveDownloadFraction(for: localWork, at: context.date) ?? 1
                let percent = Int((min(max(fraction, 0), 1) * 100).rounded())
                VStack(alignment: .leading, spacing: 6) {
                    Text("Downloading · \(percent)%")
                        .font(.footnote)
                        .foregroundStyle(Color.white.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true) // the track below speaks the percent
                    accessibilityProgressTrack(fraction: fraction, accessibilityLabel: "Download progress")
                }
            }
        } else if variant != .home, model.progress == nil {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if variant != .detail {
                    Text("\(model.workPercent)% of the work")
                        .font(.footnote)
                        .foregroundStyle(Color.white.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true) // the track below speaks the percent
                }
                accessibilityProgressTrack(fraction: model.progress ?? 0, accessibilityLabel: "Reading progress")
            }
        }
    }

    private func accessibilityProgressTrack(fraction: Double, accessibilityLabel: String) -> some View {
        let clamped = min(max(fraction, 0), 1)
        let percent = Int((clamped * 100).rounded())
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.28))
                Capsule()
                    .fill(Color.white)
                    .frame(width: max(clamped > 0 ? 4 : 0, geo.size.width * clamped))
            }
        }
        .frame(height: 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue("\(percent) percent")
    }

    private var leadCaption: String {
        model.oneShotLine ?? shown.displayedChapterName + " · " + model.postedLabel
    }

    @ViewBuilder
    private var homeChapterCaptions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(wrappingCaption(leadCaption))
                Spacer(minLength: 4)
                if let updatedCaption = model.updatedCaption {
                    Text(wrappingCaption(updatedCaption))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(wrappingCaption(leadCaption))
                if let updatedCaption = model.updatedCaption {
                    Text(wrappingCaption(updatedCaption))
                }
            }
        }
        .font(.caption)
        .foregroundStyle(Color.white.opacity(0.85))
        .multilineTextAlignment(.leading)
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
        if let lastReadLabel = model.lastReadLabel {
            Text(wrappingCaption(lastReadLabel))
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.85))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The default size keeps the string it already drew. Accessibility sizes
    /// gain break opportunities so a chapter title can wrap inside the card.
    private func wrappingCaption(_ text: String) -> String {
        dynamicTypeSize.isAccessibilitySize ? AccessibilitySoftBreak.opportunities(in: text) : text
    }

    private var chapterLegend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { chapterLegendItems }
            VStack(alignment: .leading, spacing: 5) { chapterLegendItems }
        }
        .font(.caption)
        .foregroundStyle(Color.white.opacity(0.9))
    }

    @ViewBuilder
    private var chapterLegendItems: some View {
        let key = model.chapterBarLayout(lengths: chapterLengths).keyParts
        if key.contains(.read) { legendItem("Read", fill: .white) }
        if key.contains(.posted) { legendItem("Posted", fill: Color.white.opacity(0.3)) }
        if key.contains(.moreToCome) {
            HStack(spacing: 5) {
                HStack(spacing: 2) {
                    Circle().fill(Color.white).frame(width: 4, height: 4)
                    Circle().fill(Color.white.opacity(0.7)).frame(width: 4, height: 4)
                    Circle().fill(Color.white.opacity(0.4)).frame(width: 4, height: 4)
                }
                Text("More to come, total not set")
            }
        }
        if key.contains(.notPosted) {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2)
                    .stroke(style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
                    .frame(width: 10, height: 10)
                Text("Not posted yet")
            }
        }
    }

    private var actions: some View {
        Group {
            if variant == .detail, dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    primaryButton
                    #if os(iOS)
                    readAloudFullWidthButton
                    #endif
                    HStack(spacing: 10) {
                        detailSecondaryAccessibilityActions
                    }
                }
            } else if HomeResumeLayout.stacksActions(dynamicTypeSize) {
                // The strip is a fixed width and Resume does not wrap. In one
                // row they are wider than a 320 pt phone, which widens the card.
                // AX5 board: Resume and Read Aloud stack full width.
                VStack(alignment: .leading, spacing: 10) {
                    statusStrip
                    primaryButton
                    #if os(iOS)
                    readAloudFullWidthButton
                    #endif
                }
            } else {
                HStack(spacing: 10) { actionContents }
            }
        }
    }

    private func legendItem(_ title: String, fill: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(fill).frame(width: 10, height: 10)
            Text(title)
        }
    }

    /// Tight tiles as the boards draw them, not spread over the free width.
    private var statusStrip: some View {
        WorkStatusIconGrid(
            rating: model.rating.isEmpty ? nil : model.rating,
            categories: model.categories,
            warnings: model.warnings,
            completion: model.completion,
            tileSize: 22,
            announcesToVoiceOver: true,
            arrangement: .strip
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var actionContents: some View {
        if variant == .detail {
            primaryButton
            detailCircleActions
        } else {
            statusStrip
            Spacer(minLength: 0)
            #if os(iOS)
            readAloudCircle
            #endif
            primaryButton
        }
    }

    @ViewBuilder
    private var detailCircleActions: some View {
        contentsButton
        #if os(iOS)
        readAloudCircle
        #endif
        if model.newChapterCount > 0, let onUpdate {
            updateCircle(onUpdate)
        }
    }

    @ViewBuilder
    private var detailSecondaryAccessibilityActions: some View {
        contentsButton
        if model.newChapterCount > 0, let onUpdate {
            updateCircle(onUpdate)
        }
    }

    /// While the new file is arriving, the arrow gives way to
    /// `DownloadQueue.liveDownloadFraction` — the same fill the cover bar and
    /// the reading ring use.
    private func updateCircle(_ onUpdate: @escaping () -> Void) -> some View {
        let chapterValue = updateChapterValue
        let showsDownload = localWork.map {
            downloads.liveDownloadFraction(for: $0, at: .now) != nil
        } ?? false
        // The count sits on the circle. An overlay keeps it there: as a sibling
        // its minimum frame grows with the row and the badge leaves the circle.
        return Group {
            if showsDownload, let localWork {
                TimelineView(.animation) { context in
                    updateCircleButton(
                        onUpdate,
                        fraction: downloads.liveDownloadFraction(for: localWork, at: context.date),
                        chapterValue: chapterValue
                    )
                }
            } else {
                updateCircleButton(onUpdate, fraction: nil, chapterValue: chapterValue)
            }
        }
        .frame(width: updateCircleSide, height: updateCircleSide)
        .overlay(alignment: .topTrailing) {
            Text("\(model.newChapterCount)")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(minWidth: 18, minHeight: 18)
                .fixedSize()
                .background(accentFill, in: Circle())
                .overlay(Circle().stroke(Color.white, lineWidth: 2))
                .offset(x: 2, y: -2)
                .accessibilityHidden(true)
        }
    }

    /// "2 new chapters" while idle. While the file is arriving the circle's
    /// value is "Downloading, 40 percent". The label stays "Update download".
    private var updateChapterValue: String {
        let count = model.newChapterCount
        if count == 1 { return "1 new chapter" }
        return "\(count) new chapters"
    }

    private var updateCircleSide: CGFloat {
        let base = variant.primaryHeight
        return dynamicTypeSize.isAccessibilitySize ? base * 1.35 : base
    }

    private func updateCircleButton(
        _ onUpdate: @escaping () -> Void,
        fraction: Double?,
        chapterValue: String
    ) -> some View {
        let clamped = fraction.map { min(max($0, 0), 1) }
        let percent = clamped.map { Int(($0 * 100).rounded()) }
        return Button {
            // The detail card is already `.disabled(isBusy)`.
            if isInteractive { onUpdate() }
        } label: {
            ZStack {
                Circle().fill(Color.white.opacity(0.18))
                if let clamped, let percent {
                    Circle()
                        .trim(from: 0, to: clamped)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(3)
                    Text("\(percent)%")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(6)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "arrow.down.to.line")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.white)
                }
            }
            // Exact side, as progressRing does. A minimum grows beside the
            // flexible Resume button and takes half the row.
            .frame(width: updateCircleSide, height: updateCircleSide)
        }
        .buttonStyle(.plain)
        .disabled(!isInteractive)
        .accessibilityLabel("Update download")
        .accessibilityValue(percent.map { "Downloading, \($0) percent" } ?? chapterValue)
    }

    #if os(iOS)
    /// Opens the work and starts Read Aloud (the caller routes to
    /// `LocalWorkDestination.readerReadAloud`). Same size and fill as the update circle.
    private var readAloudCircle: some View {
        Button { if isInteractive { onReadAloud() } } label: {
            ZStack {
                Circle().fill(Color.white.opacity(0.18))
                Image(systemName: "speaker.wave.2.fill")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
            }
            .frame(width: updateCircleSide, height: updateCircleSide)
        }
        .buttonStyle(.plain)
        .disabled(!isInteractive)
        .accessibilityLabel("Read Aloud")
    }
    /// Full-width Read Aloud button stacked beneath Resume at accessibility sizes (AX5 board).
    private var readAloudFullWidthButton: some View {
        let shape = SubjectMetrics.controlShape(dynamicTypeSize)
        return Button { if isInteractive { onReadAloud() } } label: {
            Text("Read Aloud")
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: KudosButtonStyle.Size.confirm.minHeight)
                .background(Color.white.opacity(0.18), in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!isInteractive)
    }
    #endif

    private var primaryTitleText: String {
        variant == .detail ? shown.detailPrimaryTitle(fallback: primaryLabel) : primaryLabel
    }

    private var primaryButton: some View {
        let fullWidth = variant == .detail || HomeResumeLayout.stacksFullWidthButtons(dynamicTypeSize)
        return Button { if isInteractive { onPrimary() } } label: {
            primaryLabelContent
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(.kudos(variant: .onGradient, size: fullWidth ? .confirm : .regular))
        .disabled(!isInteractive || isBusy)
        .accessibilityLabel(primaryTitleText)
    }

    /// Icon beside the word, except on the home and up-next cards at an
    /// accessibility size, where the icon sits above the word. Headline
    /// "Resume" plus the icon and the button's padding is wider than the
    /// card on a 320 pt phone.
    @ViewBuilder
    private var primaryLabelContent: some View {
        let title = Text(primaryTitleText)
        if HomeResumeLayout.stacksActions(dynamicTypeSize), variant != .detail {
            VStack(spacing: 2) {
                primaryIcon
                title.multilineTextAlignment(.center)
            }
        } else {
            // One line, never broken inside the word: when a pane is too narrow the
            // layout above is what gives, not the label (T-562c N8).
            // Work Detail's "Resume Chapter 123" is long: beside two or three circle buttons
            // it falls back to "Resume Ch 123", then "Resume", and wraps only if even that
            // will not fit. VoiceOver still speaks the full title via `primaryButton`.
            HStack(spacing: 8) {
                primaryIcon
                if variant == .detail {
                    let oneLine = title.lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    if let compact = shown.detailCompactPrimaryTitle(fallback: primaryLabel) {
                        let shortTitle = Text(shown.detailPrimaryTitle(fallback: primaryLabel, short: true))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        let compactTitle = Text(compact)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        ViewThatFits(in: .horizontal) {
                            oneLine
                            shortTitle
                            compactTitle
                            title
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            oneLine
                            title
                        }
                    }
                } else {
                    title.lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    @ViewBuilder
    private var primaryIcon: some View {
        if isBusy {
            ProgressView().controlSize(.small).tint(accentFill)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "play.fill").font(.caption)
                .accessibilityHidden(true)
        }
    }
}

/// The same hero and following works, composed only when their measured region
/// fits. A compact Home may give the following cards their own titled shelf;
/// privacy, navigation and selection remain with the original card views.
struct HomeResumeComposition<Hero: View, Next: View>: View {
    let hasNext: Bool
    var nextSectionTitle: String? = nil
    var nextSectionCount: Int? = nil
    var nextSectionVisibleCount: Int? = nil
    var onSeeAll: (() -> Void)? = nil
    var onOpen: (() -> Void)? = nil
    @ViewBuilder var hero: () -> Hero
    @ViewBuilder var next: () -> Next
    @Environment(\.dashboardContentRegions) private var regions
    @Environment(\.layoutDirection) private var direction
    /// The Duo held upright stacks the card full width, like `Duo-Portrait-Home`: the
    /// dashboard's own region host does not see the fold from inside the scroll view,
    /// so this reads the app-level signal (T-562c N8).
    @Environment(\.duoLayout) private var duoLayout
    private var cardSize = ScaledCarouselCardSize()

    var body: some View {
        #if os(iOS)
        if !duoLayout.isUprightFold, let regions, let panes = regions.resumePanes(
            hasNext: hasNext,
            cardWidth: cardSize.width(in: nil),
            rightToLeft: direction == .rightToLeft
        ) {
            DashboardRegionRow(panes: panes, width: regions.viewport.width) {
                hero().padding(.horizontal, 16)
                if hasNext, panes.count > 1 {
                    VStack(alignment: .leading, spacing: 5) {
                        if let title = nextSectionTitle, let count = nextSectionCount {
                            SectionRuleHeader(
                                title: title,
                                count: count,
                                actionTitle: nextSectionDecision?.headerLinkLabel,
                                onSeeAll: nextSectionDecision?.headerLinkLabel != nil ? onSeeAll : nil,
                                onOpen: onOpen
                            )
                        }
                        DashboardCardShelf(groupsInSinglePane: true) {
                            next()
                            if let decision = nextSectionDecision,
                               decision.showsCarouselMoreTile,
                               let title = nextSectionTitle,
                               let onSeeAll {
                                CarouselMoreTile(
                                    count: decision.hiddenCount,
                                    sectionTitle: title,
                                    action: onSeeAll
                                )
                            }
                        }
                    }
                    .environment(\.dashboardContentRegions, AdaptiveContentRegions(
                        bounds: CGRect(origin: .zero, size: panes[1].size)
                    ))
                }
            }
        } else {
            compactContent
        }
        #else
        compactContent
        #endif
    }

    private var nextSectionDecision: SectionSeeAllDecision? {
        guard nextSectionTitle != nil, let nextSectionCount else { return nil }
        return SectionSeeAllDecision(
            totalCount: nextSectionCount,
            visibleCount: nextSectionVisibleCount ?? nextSectionCount
        )
    }

    private var compactContent: some View {
        VStack(
            alignment: .leading,
            spacing: nextSectionTitle == nil ? 11 : 18
        ) {
            hero().padding(.horizontal, 16)
            if hasNext {
                if let title = nextSectionTitle, let count = nextSectionCount {
                    WorkCarouselSection(
                        title: title,
                        hasItems: true,
                        itemCount: count,
                        visibleCount: nextSectionVisibleCount,
                        onSeeAll: onSeeAll,
                        onOpen: onOpen
                    ) {
                        next()
                    } emptyState: {
                        EmptyView()
                    }
                } else {
                    DashboardCardShelf { next() }
                        .padding(.top, -8)
                }
            }
        }
    }
}
