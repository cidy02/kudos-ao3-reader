import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Reader for a saved HTML download (T-678, PHONE TEST BUILD). The text is drawn by
/// a read-only `UITextView` from `HTMLReaderDocument` blocks: no web view, no
/// script, no network, and links are only coloured, never tappable. One chapter at a
/// time, with Contents, previous and next, and text size. The reading place is
/// kept on this device (`AO3HTMLLibraryStore`).
struct HTMLReaderView: View {
    let work: SavedWork
    var remote: AO3WorkSummary?
    /// Read Aloud was asked for (Home's speaker, Work Details). This reader has none
    /// yet, so it says so instead of opening silently.
    var requestedReadAloud = false

    @Environment(ThemeManager.self) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    /// Part of the text's cache key, so a system text size change applies at once.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var sections: [HTMLReaderDocument.Section]?
    @State private var loadError: String?
    @State private var index = 0
    /// The scroll place. A plain reference, not observed state: a scroll changes it
    /// many times a second and must not redraw the toolbar and its Contents menu.
    @State private var place = HTMLReadingPlace()
    private var fraction: Double {
        get { place.fraction }
        nonmutating set { place.fraction = newValue }
    }
    @State private var restoreFraction: Double?
    @State private var fontScale: Double = HTMLReaderView.storedFontScale()
    #if canImport(UIKit)
    @State private var textCache = HTMLReaderTextCache()
    #endif
    private var privacy = WorkPresentationPrivacy()

    init(work: SavedWork, remote: AO3WorkSummary? = nil, requestedReadAloud: Bool = false) {
        self.work = work
        self.remote = remote
        self.requestedReadAloud = requestedReadAloud
    }

    private var privacyTarget: WorkPrivacyTarget { .work(CanonicalWork(local: work, remote: remote)) }
    private var isRevealed: Bool { privacy.allows(privacyTarget) }

    var body: some View {
        content
            .background(theme.readerPage.background.ignoresSafeArea())
            .navigationTitle(navigationTitle)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { if isRevealed, let sections { toolbarItems(sections) } }
            #if os(iOS)
            // Same as the EPUB reader: the tab bar would take a third of a small screen.
            .toolbar(.hidden, for: .tabBar)
            #endif
            .task(id: work.id) { await load() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { saveProgress() } }
            .onDisappear { saveProgress() }
            .keepScreenAwakeWhileReading()
            .workPrivacyBoundary(privacyTarget)
            // As the EPUB reader: bars, title, status bar and scroll indicator follow
            // the page colour, not the app theme.
            .accentTint(theme.effectiveTint, on: theme.readerChromeTheme)
            .preferredColorScheme(theme.readerPage.colorScheme)
    }

    @ViewBuilder private var content: some View {
        if let sections, sections.indices.contains(index) {
            #if canImport(UIKit)
            let page = theme.readerPage
            let identity = "\(index)|\(fontScale)|\(dynamicTypeSize)|\(page.backgroundHex)|\(page.textHex)"
            HTMLChapterTextView(
                text: textCache.text(for: identity) {
                    HTMLReaderTextBuilder.attributedText(for: sections[index], scale: fontScale, page: page)
                },
                identity: identity,
                currentFraction: fraction,
                restoreFraction: restoreFraction,
                onScroll: { fraction = $0 },
                onRestored: { restoreFraction = nil }
            )
            #else
            ScrollView {
                Text(sections[index].blocks.map { $0.prefix + $0.runs.map(\.text).joined() }.joined(separator: "\n\n"))
                    .padding()
            }
            #endif
        } else if let loadError {
            ContentUnavailableView {
                Label("Couldn't Open Reader", systemImage: "exclamationmark.triangle")
            } description: {
                Text(loadError)
            }
        } else {
            ReaderOpeningSkeleton(accessibilityLabel: "Opening")
        }
    }

    private var navigationTitle: String {
        guard isRevealed, let sections, sections.indices.contains(index) else { return "" }
        guard sections[index].isChapter else { return sections[index].title }
        let chapterCount = sections.count(where: \.isChapter)
        guard chapterCount > 1 else { return "" }
        let number = sections[...index].count(where: \.isChapter)
        return "Chapter \(number) of \(chapterCount)"
    }

    @ToolbarContentBuilder
    private func toolbarItems(_ sections: [HTMLReaderDocument.Section]) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Section("Contents") {
                    ForEach(sections.indices, id: \.self) { position in
                        Button {
                            go(to: position)
                        } label: {
                            if position == index {
                                Label(sections[position].title, systemImage: "checkmark")
                            } else {
                                Text(sections[position].title)
                            }
                        }
                    }
                }
                Section("Text Size") {
                    Button("Larger Text", systemImage: "textformat.size.larger") { setScale(fontScale + 0.1) }
                        .disabled(fontScale >= Self.maxScale - 0.01)
                    Button("Smaller Text", systemImage: "textformat.size.smaller") { setScale(fontScale - 0.1) }
                        .disabled(fontScale <= Self.minScale + 0.01)
                }
            } label: {
                Label("Reader Menu", systemImage: "ellipsis")
            }
        }
        ToolbarItemGroup(placement: Self.chapterButtonsPlacement) {
            Button("Previous Chapter", systemImage: "chevron.backward") { go(to: index - 1) }
                .disabled(index <= 0)
            Spacer()
            Button("Next Chapter", systemImage: "chevron.forward") { go(to: index + 1) }
                .disabled(index >= sections.count - 1)
        }
    }

    // MARK: Actions

    private func go(to position: Int) {
        guard let sections, sections.indices.contains(position), position != index else { return }
        saveProgress()
        index = position
        fraction = 0
        restoreFraction = 0
        saveProgress()
    }

    #if os(macOS)
    private static let chapterButtonsPlacement = ToolbarItemPlacement.automatic
    #else
    private static let chapterButtonsPlacement = ToolbarItemPlacement.bottomBar
    #endif

    private static let minScale = 0.8
    private static let maxScale = 2.0

    private static func storedFontScale() -> Double {
        let stored = UserDefaults.standard.double(forKey: AO3HTMLLibraryStore.fontScaleKey)
        return stored == 0 ? 1 : min(max(stored, minScale), maxScale)
    }

    private func setScale(_ value: Double) {
        let clamped = (min(max(value, Self.minScale), Self.maxScale) * 10).rounded() / 10
        restoreFraction = fraction
        fontScale = clamped
        UserDefaults.standard.set(clamped, forKey: AO3HTMLLibraryStore.fontScaleKey)
    }

    /// The section a saved place names: its chapter number, else the first section
    /// that isn't a chapter after that many chapters (notes, the Afterword).
    private static func sectionIndex(
        for place: AO3HTMLLibraryStore.Progress, in sections: [HTMLReaderDocument.Section]
    ) -> Int? {
        var chapters = 0
        for (offset, section) in sections.enumerated() {
            if section.isChapter {
                chapters += 1
                if chapters == place.chapterNumber { return offset }
            } else if place.chapterNumber == nil, let before = place.chaptersBefore, chapters == before {
                return offset
            }
        }
        return nil
    }

    /// The place stays on this device. It never touches `lastReadDate` or
    /// `progressModifiedAt`: sync uses those to pick whose EPUB place wins, and an
    /// HTML stamp would replace the other device's EPUB place with an empty one.
    /// Reading Now still lists the work, because `hasStartedReading` counts an HTML
    /// place.
    private func saveProgress() {
        guard let sections else { return }
        // A deleted work keeps no place.
        guard work.modelContext != nil, !work.isPendingDeletion else { return }
        let chapterCount = sections.count(where: \.isChapter)
        let inRange = sections.indices.contains(index)
        let chaptersSoFar = inRange ? sections[...index].count(where: \.isChapter) : 0
        let chapterNumber = inRange && sections[index].isChapter ? chaptersSoFar : nil
        AO3HTMLLibraryStore.setProgress(
            .init(
                chapter: index, fraction: min(max(fraction, 0), 1), readAt: Date(),
                chapterNumber: chapterNumber, chapterCount: chapterCount,
                chaptersBefore: chapterNumber == nil && inRange ? chaptersSoFar : nil
            ),
            forWorkID: work.id
        )
    }

    /// Opening a work again brings it back to History if the reader hid it (1ah),
    /// as the EPUB reader does, without a progress stamp.
    private func returnToHistory() {
        guard work.hiddenFromHistoryAt != nil,
              let context = work.modelContext, !work.isPendingDeletion else { return }
        work.hiddenFromHistoryAt = nil
        work.markModified()
        context.saveBestEffort(reason: "Returning an HTML work to History failed")
    }

    private func load() async {
        guard sections == nil else { return }
        // Read before the wait: the work can be deleted while the file loads.
        let workUUID = work.id
        let url = AO3HTMLLibraryStore.htmlURL(for: work)
        let result = await Task.detached(priority: .userInitiated) {
            Result { try HTMLReaderDocument.load(url) }
        }.value
        guard !Task.isCancelled, work.modelContext != nil, !work.isPendingDeletion else { return }
        switch result {
        case let .success(loaded):
            // A place that Clear Reading Positions emptied (chapter 0, top) opens at the
            // first chapter, not the front matter.
            let saved = AO3HTMLLibraryStore.progress(forWorkID: workUUID).flatMap { place in
                place.chapter > 0 || place.fraction > 0 ? place : nil
            }
            let firstChapter = loaded.firstIndex(where: \.isChapter) ?? 0
            // A re-download can add chapters, which moves the Afterword's index: find the
            // place by its chapter number, or by how many chapters came before it.
            let located = saved.flatMap { Self.sectionIndex(for: $0, in: loaded) }
            let start = located
                ?? saved.map(\.chapter).flatMap { loaded.indices.contains($0) ? $0 : nil }
                ?? firstChapter
            index = start
            fraction = located != nil || saved?.chapter == start ? (saved?.fraction ?? 0) : 0
            restoreFraction = fraction
            sections = loaded
            saveProgress()
            returnToHistory()
            if requestedReadAloud {
                toastCenter?.showNotice("Read Aloud isn't available for downloaded HTML copies yet.")
            }
        case let .failure(error):
            loadError = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
        }
    }
}

/// `HTMLReaderView`'s scroll place; see its `place`.
final class HTMLReadingPlace {
    var fraction: Double = 0
}

#if canImport(UIKit)
/// Keeps the last chapter's attributed text so a redraw that changes nothing (a
/// restored scroll, a privacy check) does not rebuild a long chapter.
final class HTMLReaderTextCache {
    private var identity: String?
    private var cached: NSAttributedString?

    func text(for identity: String, build: () -> NSAttributedString) -> NSAttributedString {
        if identity == self.identity, let cached { return cached }
        let built = build()
        self.identity = identity
        cached = built
        return built
    }
}

/// Builds the attributed text for one section on the main actor, from blocks that
/// were made off it. Only fonts, colours and paragraph styles: no `.link`, no
/// attachments, so nothing in the text can be tapped or loaded.
enum HTMLReaderTextBuilder {
    static func attributedText(
        for section: HTMLReaderDocument.Section, scale: Double, page: ReaderPageColors
    ) -> NSAttributedString {
        let baseSize = UIFont.preferredFont(forTextStyle: .body).pointSize * scale
        let textColor = UIColor(page.text)
        let linkColor = Color(hex: page.linkHex).map { UIColor($0) } ?? textColor
        let fonts = FontCache()
        let output = NSMutableAttributedString()
        for (position, block) in section.blocks.enumerated() {
            if position > 0 { output.append(NSAttributedString(string: "\n")) }
            output.append(attributedBlock(
                block, baseSize: baseSize, textColor: textColor, linkColor: linkColor, fonts: fonts
            ))
        }
        return output
    }

    /// One font per size and style for the whole chapter, not one per run: a long
    /// chapter has tens of thousands of runs and only a handful of distinct fonts.
    private final class FontCache {
        private struct Key: Hashable {
            let size: CGFloat
            let bold: Bool
            let italic: Bool
            let monospace: Bool
        }
        private var fonts: [Key: UIFont] = [:]

        func font(size: CGFloat, run: HTMLReaderDocument.Run?) -> UIFont {
            let key = Key(
                size: size, bold: run?.bold == true, italic: run?.italic == true, monospace: run?.monospace == true
            )
            if let cached = fonts[key] { return cached }
            let made = HTMLReaderTextBuilder.makeFont(
                size: size, bold: key.bold, italic: key.italic, monospace: key.monospace
            )
            fonts[key] = made
            return made
        }
    }

    private static func attributedBlock(
        _ block: HTMLReaderDocument.Block, baseSize: CGFloat, textColor: UIColor, linkColor: UIColor,
        fonts: FontCache
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        // A capped step and depth: at the largest text sizes a nested quote or list
        // still leaves most of the line for text.
        let step = min(baseSize * 1.2, 22)
        let indent = CGFloat(min(block.indent, 3)) * step
        paragraph.firstLineHeadIndent = indent
        paragraph.headIndent = indent + (block.prefix.isEmpty ? 0 : step)
        paragraph.lineSpacing = baseSize * 0.25
        paragraph.paragraphSpacing = baseSize * 0.7

        var size = baseSize
        switch block.kind {
        case let .heading(level):
            size = baseSize * (level <= 1 ? 1.5 : level == 2 ? 1.3 : 1.12)
            paragraph.paragraphSpacingBefore = baseSize * 0.6
        case .rule:
            paragraph.alignment = .center
            return NSAttributedString(string: "\u{2022} \u{2022} \u{2022}", attributes: [
                .font: fonts.font(size: baseSize, run: nil), .foregroundColor: textColor, .paragraphStyle: paragraph
            ])
        case .preformatted, .paragraph:
            break
        }

        let result = NSMutableAttributedString()
        if !block.prefix.isEmpty {
            result.append(NSAttributedString(string: block.prefix, attributes: [
                .font: fonts.font(size: size, run: nil), .foregroundColor: textColor, .paragraphStyle: paragraph
            ]))
        }
        for run in block.runs {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: fonts.font(size: run.superscript || run.subscriptText ? size * 0.75 : size, run: run),
                .foregroundColor: run.link ? linkColor : textColor,
                .paragraphStyle: paragraph
            ]
            if run.underline || run.link { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if run.strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if run.superscript { attributes[.baselineOffset] = size * 0.35 }
            if run.subscriptText { attributes[.baselineOffset] = -size * 0.15 }
            result.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return result
    }

    fileprivate static func makeFont(size: CGFloat, bold: Bool, italic: Bool, monospace: Bool) -> UIFont {
        if monospace {
            return UIFont.monospacedSystemFont(ofSize: size * 0.92, weight: bold ? .bold : .regular)
        }
        var descriptor = UIFont.systemFont(ofSize: size).fontDescriptor
        descriptor = descriptor.withDesign(.serif) ?? descriptor
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if !traits.isEmpty { descriptor = descriptor.withSymbolicTraits(traits) ?? descriptor }
        return UIFont(descriptor: descriptor, size: size)
    }
}

/// Read-only text. Selectable for copying; not editable; no data detectors, so a
/// phone number or address in a story is not turned into a link.
struct HTMLChapterTextView: UIViewRepresentable {
    let text: NSAttributedString
    /// Changes when the chapter, text size or page colour changes.
    let identity: String
    /// The place the reader is at now. Seeds a new coordinator, so a view SwiftUI
    /// rebuilds (after an app switch, say) does not jump to the top.
    let currentFraction: Double
    let restoreFraction: Double?
    let onScroll: (Double) -> Void
    let onRestored: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.lastFraction = currentFraction
        return coordinator
    }

    func makeUIView(context: Context) -> UITextView {
        // TextKit 1, so `ensureLayout` gives the whole chapter's height before a
        // restore; TextKit 2 estimates it and a long chapter lands in the wrong place.
        let view = HTMLReaderTextView(usingTextLayoutManager: false)
        let coordinator = context.coordinator
        // Rotation or a resized window lays the text out again at the same offset,
        // which is another passage. Hold the place across the change and go back to it.
        view.onWidthWillChange = { [weak coordinator] in coordinator?.isRestoring = true }
        view.onWidthDidChange = { [weak coordinator] view in
            guard let coordinator, !coordinator.restorePending else { return }
            coordinator.restore(view, then: {})
        }
        view.isEditable = false
        view.isSelectable = true
        view.dataDetectorTypes = []
        #if !os(visionOS)
        view.writingToolsBehavior = .none
        #endif
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 20, left: 18, bottom: 40, right: 18)
        view.alwaysBounceVertical = true
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onScroll = onScroll
        let isNewText = coordinator.identity != identity
        if isNewText {
            coordinator.identity = identity
            coordinator.isRestoring = true
            view.attributedText = text
        }
        if let restoreFraction {
            coordinator.lastFraction = restoreFraction
            if !coordinator.restorePending {
                coordinator.restore(view, then: onRestored)
            }
        } else if isNewText, !coordinator.restorePending {
            // New text with no place asked for (a page colour change): keep the
            // place the reader was at, and stop ignoring scrolls once it is set.
            coordinator.restore(view, then: {})
        }
    }

    /// Tells the coordinator when the text's width is about to change and once the
    /// new layout is done.
    final class HTMLReaderTextView: UITextView {
        var onWidthWillChange: () -> Void = {}
        var onWidthDidChange: (UITextView) -> Void = { _ in }
        private var widthChangePending = false

        override var frame: CGRect {
            willSet { noteWidth(from: frame.width, to: newValue.width) }
        }

        override var bounds: CGRect {
            willSet { noteWidth(from: bounds.width, to: newValue.width) }
        }

        private func noteWidth(from old: CGFloat, to new: CGFloat) {
            guard old > 0, new > 0, abs(old - new) > 0.5, !widthChangePending else { return }
            widthChangePending = true
            onWidthWillChange()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard widthChangePending else { return }
            widthChangePending = false
            onWidthDidChange(self)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var identity = ""
        var isRestoring = false
        var restorePending = false
        /// The last place read or asked for; a pending restore goes to this.
        var lastFraction: Double = 0
        var onScroll: (Double) -> Void = { _ in }

        /// Scroll range from the top inset to the bottom inset.
        static func scrollRange(_ view: UIScrollView) -> CGFloat {
            let inset = view.adjustedContentInset
            return view.contentSize.height + inset.top + inset.bottom - view.bounds.height
        }

        /// Waits for a first layout (bounds are zero until the view is on screen),
        /// then scrolls to the fraction, clamped to the content.
        func restore(_ view: UITextView, then done: @escaping @MainActor () -> Void) {
            isRestoring = true
            restorePending = true
            Task { @MainActor [weak self, weak view] in
                var attemptsLeft = 10
                while let view, view.bounds.height == 0, attemptsLeft > 0 {
                    attemptsLeft -= 1
                    try? await Task.sleep(for: .milliseconds(30))
                }
                guard let self else { return }
                defer {
                    isRestoring = false
                    restorePending = false
                    done()
                }
                guard let view else { return }
                view.layoutManager.ensureLayout(for: view.textContainer)
                view.layoutIfNeeded()
                let range = max(Self.scrollRange(view), 0)
                let target = -view.adjustedContentInset.top + range * min(max(lastFraction, 0), 1)
                view.setContentOffset(CGPoint(x: 0, y: target), animated: false)
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isRestoring else { return }
            let range = Self.scrollRange(scrollView)
            guard range > 0 else { return }
            let offset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            let fraction = min(max(offset / range, 0), 1)
            lastFraction = fraction
            onScroll(fraction)
        }
    }
}
#endif
