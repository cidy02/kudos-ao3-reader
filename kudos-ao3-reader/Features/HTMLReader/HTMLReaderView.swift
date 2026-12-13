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

    @Environment(ThemeManager.self) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @State private var sections: [HTMLReaderDocument.Section]?
    @State private var loadError: String?
    @State private var index = 0
    @State private var fraction: Double = 0
    @State private var restoreFraction: Double?
    @State private var fontScale: Double = HTMLReaderView.storedFontScale()
    #if canImport(UIKit)
    @State private var textCache = HTMLReaderTextCache()
    #endif
    private var privacy = WorkPresentationPrivacy()

    init(work: SavedWork, remote: AO3WorkSummary? = nil) {
        self.work = work
        self.remote = remote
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
            .task(id: work.id) { await load() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { saveProgress() } }
            .onDisappear { saveProgress() }
            .keepScreenAwakeWhileReading()
            .workPrivacyBoundary(privacyTarget)
    }

    @ViewBuilder private var content: some View {
        if let sections, sections.indices.contains(index) {
            #if canImport(UIKit)
            let page = theme.readerPage
            let identity = "\(index)|\(fontScale)|\(page.backgroundHex)|\(page.textHex)"
            HTMLChapterTextView(
                text: textCache.text(for: identity) {
                    HTMLReaderTextBuilder.attributedText(for: sections[index], scale: fontScale, page: page)
                },
                identity: identity,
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

    private func saveProgress() {
        guard sections != nil else { return }
        AO3HTMLLibraryStore.setProgress(
            .init(chapter: index, fraction: min(max(fraction, 0), 1)), forWorkID: work.id
        )
    }

    private func load() async {
        guard sections == nil else { return }
        let url = AO3HTMLLibraryStore.htmlURL(for: work)
        let result = await Task.detached(priority: .userInitiated) {
            Result { try HTMLReaderDocument.load(url) }
        }.value
        switch result {
        case let .success(loaded):
            let saved = AO3HTMLLibraryStore.progress(forWorkID: work.id)
            let firstChapter = loaded.firstIndex(where: \.isChapter) ?? 0
            let start = saved.map(\.chapter).flatMap { loaded.indices.contains($0) ? $0 : nil } ?? firstChapter
            index = start
            fraction = saved?.chapter == start ? (saved?.fraction ?? 0) : 0
            restoreFraction = fraction
            sections = loaded
        case let .failure(error):
            loadError = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
        }
    }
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
        let output = NSMutableAttributedString()
        for (position, block) in section.blocks.enumerated() {
            if position > 0 { output.append(NSAttributedString(string: "\n")) }
            output.append(attributedBlock(block, baseSize: baseSize, textColor: textColor, linkColor: linkColor))
        }
        return output
    }

    private static func attributedBlock(
        _ block: HTMLReaderDocument.Block, baseSize: CGFloat, textColor: UIColor, linkColor: UIColor
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        let indent = CGFloat(min(block.indent, 6)) * baseSize * 1.2
        paragraph.firstLineHeadIndent = indent
        paragraph.headIndent = indent + (block.prefix.isEmpty ? 0 : baseSize * 1.2)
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
                .font: font(size: baseSize, run: nil), .foregroundColor: textColor, .paragraphStyle: paragraph
            ])
        case .preformatted, .paragraph:
            break
        }

        let result = NSMutableAttributedString()
        if !block.prefix.isEmpty {
            result.append(NSAttributedString(string: block.prefix, attributes: [
                .font: font(size: size, run: nil), .foregroundColor: textColor, .paragraphStyle: paragraph
            ]))
        }
        for run in block.runs {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(size: run.superscript || run.subscriptText ? size * 0.75 : size, run: run),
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

    private static func font(size: CGFloat, run: HTMLReaderDocument.Run?) -> UIFont {
        if run?.monospace == true {
            return UIFont.monospacedSystemFont(ofSize: size * 0.92, weight: run?.bold == true ? .bold : .regular)
        }
        var descriptor = UIFont.systemFont(ofSize: size).fontDescriptor
        descriptor = descriptor.withDesign(.serif) ?? descriptor
        var traits: UIFontDescriptor.SymbolicTraits = []
        if run?.bold == true { traits.insert(.traitBold) }
        if run?.italic == true { traits.insert(.traitItalic) }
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
    let restoreFraction: Double?
    let onScroll: (Double) -> Void
    let onRestored: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.dataDetectorTypes = []
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 20, left: 18, bottom: 40, right: 18)
        view.alwaysBounceVertical = true
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onScroll = onScroll
        if context.coordinator.identity != identity {
            context.coordinator.identity = identity
            context.coordinator.isRestoring = true
            view.attributedText = text
        }
        if let restoreFraction {
            context.coordinator.isRestoring = true
            context.coordinator.restore(view, to: restoreFraction, attemptsLeft: 10, then: onRestored)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var identity = ""
        var isRestoring = false
        var onScroll: (Double) -> Void = { _ in }

        /// Scroll range from the top inset to the bottom inset.
        static func scrollRange(_ view: UIScrollView) -> CGFloat {
            let inset = view.adjustedContentInset
            return view.contentSize.height + inset.top + inset.bottom - view.bounds.height
        }

        /// Waits for a first layout (bounds are zero until the view is on screen),
        /// then scrolls to the fraction, clamped to the content.
        func restore(_ view: UITextView, to fraction: Double, attemptsLeft: Int, then done: @escaping () -> Void) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                view.layoutIfNeeded()
                if view.bounds.height == 0, attemptsLeft > 0 {
                    restore(view, to: fraction, attemptsLeft: attemptsLeft - 1, then: done)
                    return
                }
                let range = max(Self.scrollRange(view), 0)
                let target = -view.adjustedContentInset.top + range * min(max(fraction, 0), 1)
                view.setContentOffset(CGPoint(x: 0, y: target), animated: false)
                isRestoring = false
                done()
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isRestoring else { return }
            let range = Self.scrollRange(scrollView)
            guard range > 0 else { return }
            let offset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            onScroll(min(max(offset / range, 0), 1))
        }
    }
}
#endif
