import SwiftData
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
    /// Work Details' Contents button: open on the chapter list.
    var opensContents = false

    @Environment(ThemeManager.self) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    /// Part of the text's cache key, so a system text size change applies at once.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var sections: [HTMLReaderDocument.Section]?
    /// Each section's parts (`HTMLReaderDocument.parts(of:)`), made with the sections.
    @State private var sectionParts: [HTMLReaderDocument.Parts] = []
    @State private var loadError: String?
    /// Download Again on a copy that couldn't be read is under way.
    @State private var redownloading = false
    @State private var reloadToken = 0
    @State private var index = 0
    /// The part of a long section on screen. `fraction` is the place in this part.
    @State private var part = 0
    @State private var showingContents = false
    /// The scroll place. A plain reference, not observed state: a scroll changes it
    /// many times a second and must not redraw the toolbar and its Contents menu.
    @State private var place = HTMLReadingPlace()
    private var fraction: Double {
        get { place.fraction }
        nonmutating set { place.fraction = newValue }
    }
    @State private var restoreFraction: Double?
    /// Opened at a chapter link: the saved place stays until the reader moves, as the
    /// EPUB reader keeps it, so a glance at a linked chapter doesn't replace it.
    @State private var holdsSavedPlace = false
    /// Where the linked chapter opened: moving away from it releases the hold.
    @State private var heldFrom = 0.0
    @State private var fontScale: Double = HTMLReaderView.storedFontScale()
    // The app's Reading settings, as the EPUB reader uses them.
    @AppStorage("readerFontPt") private var fontSizePt: Double = ReaderTextStyle.defaultFontSizePt
    @AppStorage("readerLineHeight") private var lineHeight: Double = ReaderTextStyle.defaultLineHeight
    @AppStorage("readerMargin") private var pageMargin: Double = ReaderTextStyle.defaultMargin
    @AppStorage("readerJustify") private var justifyText = false
    @AppStorage("readerCustomize") private var customizeTheme = false
    // The app's Bold Text, as the EPUB reader applies it. iOS's own Bold Text
    // already thickens the system font this reader draws with.
    @AppStorage("readerBoldText") private var boldText = false
    #if canImport(UIKit)
    @State private var textCache = HTMLReaderTextCache()
    #endif
    private var privacy = WorkPresentationPrivacy()

    /// A chapter link's chapter (its number on AO3), opened at its top instead of the saved place.
    let startChapter: Int?

    init(
        work: SavedWork, remote: AO3WorkSummary? = nil, requestedReadAloud: Bool = false, opensContents: Bool = false,
        startChapter: Int? = nil
    ) {
        self.work = work
        self.remote = remote
        self.requestedReadAloud = requestedReadAloud
        self.opensContents = opensContents
        self.startChapter = startChapter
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
            // `reloadToken`: Download Again's new copy loads here, only while the reader is shown.
            .task(id: "\(work.id)|\(reloadToken)") { await load() }
            .sheet(isPresented: $showingContents) {
                if let sections {
                    contentsSheet(sections).workPrivacyBoundary(privacyTarget, close: { showingContents = false })
                }
            }
            .onChange(of: scenePhase) { _, phase in
                // The reading log counts this sitting as the EPUB reader's (DESIGN.md).
                if phase == .active {
                    if sections != nil { ReadingLogService.resumeSession(for: work) }
                } else {
                    saveProgress()
                    if let sections { noteEndIfReached(sections) }
                    ReadingLogService.pauseSession(for: work)
                }
            }
            .onDisappear {
                saveProgress()
                if let sections { noteEndIfReached(sections) }
                ReadingLogService.handleReaderClose(
                    for: work, detachListening: false, isSpeechPlaying: false, playbackRate: 1
                )
                // Shelves catch up with the last place once the reader closes.
                AO3HTMLLibraryActivity.shared.noteChange()
            }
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
            let look = textLook
            let blocks = blockRange(in: sections)
            let identity = "\(index)|\(part)|\(look.identity)|\(dynamicTypeSize)|\(page.backgroundHex)|\(page.textHex)"
            HTMLChapterTextView(
                text: textCache.text(for: identity) {
                    HTMLReaderTextBuilder.attributedText(for: sections[index], blocks: blocks, look: look, page: page)
                },
                identity: identity,
                margin: look.margin,
                currentFraction: fraction,
                restoreFraction: restoreFraction,
                onScroll: { value, byUser in
                    // Only the reader's own scrolling: a restore (after a rotation or a
                    // text change too) reports the place it set.
                    if holdsSavedPlace, byUser, abs(value - heldFrom) > 0.02 {
                        holdsSavedPlace = false
                    }
                    fraction = value
                    noteReading()
                },
                onRestored: { restoreFraction = nil }
            )
            #else
            ScrollView {
                Text(sections[index].blocks[blockRange(in: sections)]
                    .map { $0.prefix + $0.runs.map(\.text).joined() }.joined(separator: "\n\n"))
                    .padding()
            }
            #endif
        } else if let loadError {
            ContentUnavailableView {
                Label("Couldn't Open Reader", systemImage: "exclamationmark.triangle")
            } description: {
                Text(loadError)
            } actions: {
                if work.ao3WorkID != nil || WorkTags.ao3WorkID(from: work.sourceURL) != nil {
                    if redownloading {
                        ProgressView("Downloading")
                    } else {
                        Button("Download Again") { Task { await downloadAgain() } }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        } else {
            ReaderOpeningSkeleton(accessibilityLabel: "Opening")
        }
    }

    #if canImport(UIKit)
    private var textLook: HTMLReaderTextBuilder.Look {
        // As the EPUB reader: size always applies; spacing, margin and justify only
        // while Customize is on.
        let style = ReaderTextStyle(
            customize: customizeTheme, bold: boldText, fontSizePt: fontSizePt, lineHeight: lineHeight,
            margin: pageMargin, justify: justifyText
        ).resolved
        func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
            min(max(value, range.lowerBound), range.upperBound)
        }
        return HTMLReaderTextBuilder.Look(
            fontSize: clamp(style.fontSizePt, ReaderTextStyle.fontSizeRange),
            scale: fontScale,
            lineHeight: clamp(style.lineHeight, ReaderTextStyle.lineHeightRange),
            margin: clamp(style.margin, ReaderTextStyle.marginRange),
            justify: style.justify,
            heavier: style.bold
        )
    }
    #endif

    private var partCount: Int {
        sectionParts.indices.contains(index) ? sectionParts[index].ranges.count : 1
    }

    private func blockRange(in sections: [HTMLReaderDocument.Section]) -> Range<Int> {
        guard sectionParts.indices.contains(index), sectionParts[index].ranges.indices.contains(part) else {
            return 0..<sections[index].blocks.count
        }
        return sectionParts[index].ranges[part]
    }

    /// The place in the whole section, which is what is saved.
    private var sectionFraction: Double {
        guard sectionParts.indices.contains(index) else { return min(max(fraction, 0), 1) }
        return sectionParts[index].sectionFraction(part: part, fraction: fraction)
    }

    private var navigationTitle: String {
        guard isRevealed, let sections, sections.indices.contains(index) else { return "" }
        let parts = partCount > 1 ? "Section \(part + 1) of \(partCount)" : ""
        let base: String
        if !sections[index].isChapter {
            base = sections[index].title
        } else {
            let chapterCount = sections.count(where: \.isChapter)
            let number = sections[...index].count(where: \.isChapter)
            // Shorter beside a part, so the inline title fits a small phone.
            let word = parts.isEmpty ? "Chapter" : "Ch"
            base = chapterCount > 1 ? "\(word) \(number) of \(chapterCount)" : ""
        }
        if base.isEmpty { return parts }
        return parts.isEmpty ? base : "\(base) \u{00B7} \(parts)"
    }

    private var hasPrevious: Bool { part > 0 || index > 0 }

    /// What Previous or Next goes to: a part, a chapter, or a section by name
    /// (About This Work, Afterword).
    private func stepLabel(forward: Bool, in sections: [HTMLReaderDocument.Section]) -> String {
        if forward ? part < partCount - 1 : part > 0 { return forward ? "Next Section" : "Previous Section" }
        let target = index + (forward ? 1 : -1)
        guard sections.indices.contains(target), !sections[target].isChapter else {
            return forward ? "Next Chapter" : "Previous Chapter"
        }
        return (forward ? "Next: " : "Previous: ") + sections[target].title
    }
    private var hasNext: Bool {
        part < partCount - 1 || index < (sections?.count ?? 0) - 1
    }

    @ToolbarContentBuilder
    private func toolbarItems(_ sections: [HTMLReaderDocument.Section]) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("Contents", systemImage: "list.bullet") { showingContents = true }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Larger Text", systemImage: "textformat.size.larger") { setScale(fontScale + 0.1) }
                    .disabled(fontScale >= Self.maxScale - 0.01)
                Button("Smaller Text", systemImage: "textformat.size.smaller") { setScale(fontScale - 0.1) }
                    .disabled(fontScale <= Self.minScale + 0.01)
            } label: {
                Label("Text Size", systemImage: "textformat.size")
            }
            .accessibilityValue("\(Int((fontScale * 100).rounded())) percent")
        }
        ToolbarItemGroup(placement: Self.chapterButtonsPlacement) {
            Button(stepLabel(forward: false, in: sections), systemImage: "chevron.backward") {
                goBack()
            }
            .disabled(!hasPrevious)
            Spacer()
            Button(stepLabel(forward: true, in: sections), systemImage: "chevron.forward") {
                goForward()
            }
            .disabled(!hasNext)
        }
    }

    /// Every section, opened scrolled to the one being read: a long work can have
    /// hundreds of chapters.
    private func contentsSheet(_ sections: [HTMLReaderDocument.Section]) -> some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(sections.indices, id: \.self) { position in
                    Button {
                        showingContents = false
                        go(to: position)
                    } label: {
                        HStack {
                            Text(sections[position].title)
                                .foregroundStyle(.primary)
                            Spacer()
                            if position == index {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .accessibilityLabel("Reading now")
                            }
                        }
                    }
                    .id(position)
                }
                .onAppear { proxy.scrollTo(index, anchor: .center) }
            }
            .navigationTitle("Contents")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { showingContents = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: Actions

    private func go(to position: Int) {
        // Contents on the current chapter goes to its top, wherever the reader is in it.
        guard let sections, sections.indices.contains(position) else { return }
        saveProgress()
        holdsSavedPlace = false
        index = position
        part = 0
        fraction = 0
        restoreFraction = 0
        saveProgress()
        noteReading(force: true)
        announcePlace()
    }

    private func goForward() {
        if part < partCount - 1 {
            showPart(part + 1, at: 0)
        } else {
            // Next from the last chapter's end (into the Afterword) is reaching the end.
            // Armed (not a reread) and read to near its end: a tap past an unread last
            // chapter doesn't finish the work.
            if let sections, isOnLastPart(sections), place.endArmed, fraction >= 0.9 {
                noteEndIfReached(sections, movingPastEnd: true)
            }
            go(to: index + 1)
        }
    }

    /// Back a part lands at its end, where the reader left it; back a chapter at its top.
    private func goBack() {
        if part > 0 {
            showPart(part - 1, at: 1)
        } else {
            go(to: index - 1)
        }
    }

    /// Activity for the reading log (time, streaks), at most every few seconds, and
    /// the end of the work once it is reached.
    private func noteReading(force: Bool = false) {
        guard let sections, sections.indices.contains(index), work.modelContext != nil,
              !work.isPendingDeletion else { return }
        // Every scroll: the end check is cheap and must not miss the scroll that gets there.
        noteEndIfReached(sections)
        let now = Date()
        guard force || now.timeIntervalSince(place.lastActivityNote) >= 5 else { return }
        place.lastActivityNote = now
        let chapterNumber = sections[index].isChapter ? sections[...index].count(where: \.isChapter) : nil
        ReadingLogService.noteActivity(
            for: work, chapter: .init(spineIndex: index, storyChapter: chapterNumber), now: now
        )
    }

    /// Whether the reader is on the last part of the last chapter.
    private func isOnLastPart(_ sections: [HTMLReaderDocument.Section]) -> Bool {
        guard let lastChapter = sections.lastIndex(where: \.isChapter) else { return false }
        return index == lastChapter && part >= partCount - 1
    }

    /// Arms the end of the work once the reader is on its last part and short of the
    /// end, so a place saved at the end doesn't finish the work again on opening
    /// (a reread). Called on each scroll and when a part or chapter is shown.
    private func armEndIfShort(_ sections: [HTMLReaderDocument.Section]) {
        if isOnLastPart(sections), fraction < 0.98 { place.endArmed = true }
    }

    /// The last line of the last chapter finishes a completed work, as the EPUB
    /// reader's end of work does, without stamping the synced reading date. Only
    /// reading there in this sitting counts, not a place restored at the end.
    private func noteEndIfReached(_ sections: [HTMLReaderDocument.Section], movingPastEnd: Bool = false) {
        guard !place.reachedEnd, work.modelContext != nil, !work.isPendingDeletion else { return }
        // A glance at a linked chapter changes nothing, finishing included, until the
        // reader moves.
        guard !holdsSavedPlace || movingPastEnd else { return }
        armEndIfShort(sections)
        let atEnd = movingPastEnd || (place.endArmed && isOnLastPart(sections) && fraction >= 0.98)
        guard atEnd else { return }
        place.reachedEnd = true
        // Update brought a longer copy while this one was open: the end on screen is the old one's.
        let shown = sections.count(where: \.isChapter)
        if let saved = AO3HTMLLibraryStore.copyChapters(forWorkID: work.id)?.count, saved > shown {
            toastCenter?.showNotice("Your copy was updated while you read. Open the work again for the new "
                + (saved - shown == 1 ? "chapter." : "chapters."))
            return
        }
        // AO3 has chapters this copy lacks: its end isn't the end of the work.
        let missing = work.opensHTMLCopy ? work.newChapterCount : 0
        if missing > 0 {
            toastCenter?.showNotice(
                "This copy ends here. AO3 has \(missing) more \(missing == 1 ? "chapter" : "chapters"). "
                    + "Tap Update in Work Details."
            )
            return
        }
        guard ReaderEndOfWorkFacts.shouldAutoFinish(isComplete: work.isComplete, isFinished: work.isFinished) else {
            // A work in progress stays Reading; a never-seen chapter count is learned.
            // The copy's own count: AO3's may already hold a chapter this copy lacks.
            let copyChapters = sections.count(where: \.isChapter)
            if !work.isComplete, work.knownChapterCount == 0, copyChapters > 0 {
                work.knownChapterCount = copyChapters
                work.markModified()
            }
            return
        }
        work.isFinished = true
        work.markModified()
        work.modelContext?.saveBestEffort(reason: "Finishing an HTML work failed")
        toastCenter?.showNotice("Moved to Finished.")
    }

    private func showPart(_ newPart: Int, at place: Double) {
        guard newPart >= 0, newPart < partCount else { return }
        holdsSavedPlace = false
        part = newPart
        fraction = place
        restoreFraction = place
        saveProgress()
        noteReading(force: true)
        announcePlace()
    }

    /// VoiceOver hears where a chapter or part button went.
    private func announcePlace() {
        #if canImport(UIKit)
        guard isRevealed, let sections, sections.indices.contains(index) else { return }
        let title = sections[index].title
        let parts = partCount > 1 ? ", section \(part + 1) of \(partCount)" : ""
        // An announcement, not a screen change: VoiceOver's focus stays on the button.
        UIAccessibility.post(notification: .announcement, argument: title + parts)
        #endif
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
        // The new text keeps the coordinator's place (its identity changes); asking for
        // the reported one would send a short chapter to its end.
        fontScale = clamped
        UserDefaults.standard.set(clamped, forKey: AO3HTMLLibraryStore.fontScaleKey)
    }

    /// The section a saved place names: its chapter number, else the first section
    /// that isn't a chapter after that many chapters (notes, the Afterword).
    static func sectionIndex(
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

    /// The chapter after the ones a saved place counted, when that place is gone.
    private static func nextChapterIndex(
        after place: AO3HTMLLibraryStore.Progress, in sections: [HTMLReaderDocument.Section]
    ) -> (index: Int, pastLast: Bool)? {
        // Clamped: a damaged saved place must not overflow.
        let wanted = min(max(place.chaptersBefore ?? place.chapterNumber ?? 0, 0), 1_000_000) + 1
        var chapters = 0
        var lastChapter: Int?
        for (offset, section) in sections.enumerated() where section.isChapter {
            chapters += 1
            lastChapter = offset
            if chapters == wanted { return (offset, false) }
        }
        return lastChapter.map { ($0, true) }
    }

    /// The place stays on this device. It never touches `lastReadDate` or
    /// `progressModifiedAt`: sync uses those to pick whose EPUB place wins, and an
    /// HTML stamp would replace the other device's EPUB place with an empty one.
    /// Reading Now still lists the work, because `hasStartedReading` counts an HTML
    /// place.
    private func saveProgress() {
        guard let sections, !holdsSavedPlace else { return }
        // A deleted work keeps no place.
        guard work.modelContext != nil, !work.isPendingDeletion else { return }
        // The saved copy's count: Update can have replaced the one on screen.
        let chapterCount = AO3HTMLLibraryStore.copyChapters(forWorkID: work.id)?.count
            ?? sections.count(where: \.isChapter)
        let inRange = sections.indices.contains(index)
        let chaptersSoFar = inRange ? sections[...index].count(where: \.isChapter) : 0
        let chapterNumber = inRange && sections[index].isChapter ? chaptersSoFar : nil
        AO3HTMLLibraryStore.setProgress(
            .init(
                chapter: index, fraction: sectionFraction, readAt: Date(),
                chapterNumber: chapterNumber, chapterCount: chapterCount,
                chaptersBefore: chapterNumber == nil && inRange ? chaptersSoFar : nil,
                part: part, partCount: partCount, partFraction: min(max(fraction, 0), 1)
            ),
            forWorkID: work.id
        )
    }

    /// A sitting for the reading log, paused at once if the app has already left the
    /// foreground (a slow parse), so background time doesn't count.
    private func openReadingSession() {
        guard work.modelContext != nil, !work.isPendingDeletion else { return }
        // Reading a copy held for freeing takes it out of Recently Deleted's list, as
        // the EPUB reader does.
        WorkLifecycle.releaseHeldCopy(work)
        ReadingLogService.handleReaderOpen(
            for: work, isSpeechPlaying: false, isSpeechStopped: true, playbackRate: 1
        )
        if scenePhase != .active { ReadingLogService.pauseSession(for: work) }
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

    /// Replaces a copy that couldn't be read with a new download of the work, which
    /// keeps the saved place, then opens it.
    private func downloadAgain() async {
        guard !redownloading, let context = work.modelContext, !work.isPendingDeletion, isRevealed else { return }
        redownloading = true
        defer { redownloading = false }
        let url = AO3HTMLLibraryStore.htmlURL(for: work)
        func copyDate() -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        let before = copyDate()
        do {
            try await WorkReaderPreparation.restoreReadableEPUB(
                for: work, in: context, forReading: false, replacesHTMLCopy: true
            )
        } catch is CancellationError {
            // Not the reader leaving (this runs on): a sign-out, or the work was removed.
            if work.modelContext != nil, !work.isPendingDeletion {
                toastCenter?.showNotice("The download stopped before it finished. Try again.")
            }
            return
        } catch {
            // AO3's network errors read better through the app's own wording.
            let message = error is AO3Error ? UserFacingError.message(for: error)
                : (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
            toastCenter?.showNotice(message)
            return
        }
        guard work.modelContext != nil, !work.isPendingDeletion else { return }
        guard copyDate() != before else {
            // AO3 sent an EPUB instead: Read opens that from now on.
            if work.hasEPUB, FileManager.default.fileExists(atPath: work.fileURL.path) {
                AO3HTMLLibraryStore.setOpensHTML(false, forWorkID: work.id)
                AO3HTMLLibraryActivity.shared.noteChange()
                toastCenter?.showNotice("AO3 sent an EPUB this time. Close the reader and tap Read to open it.")
            }
            return
        }
        loadError = nil
        reloadToken &+= 1
    }

    private func load() async {
        // Shown again after a privacy relock: the view kept its text, but the sitting
        // ended when it was hidden, so a new one starts.
        guard sections == nil else {
            openReadingSession()
            return
        }
        // Read before the wait: the work can be deleted while the file loads.
        let workUUID = work.id
        let url = AO3HTMLLibraryStore.htmlURL(for: work)
        let parse = Task.detached(priority: .userInitiated) {
            Result { () throws -> ([HTMLReaderDocument.Section], [HTMLReaderDocument.Parts]) in
                let loaded = try HTMLReaderDocument.load(url)
                return (loaded, loaded.map { HTMLReaderDocument.parts(of: $0) })
            }
        }
        // Leaving the reader stops the parse, so reopening doesn't run two at once.
        let result = await withTaskCancellationHandler {
            await parse.value
        } onCancel: {
            parse.cancel()
        }
        guard !Task.isCancelled, work.modelContext != nil, !work.isPendingDeletion else { return }
        switch result {
        case let .success((loaded, loadedParts)):
            // A place that Clear Reading Positions emptied (chapter 0, top) opens at the
            // first chapter, not the front matter.
            let linked = startChapter.flatMap {
                Self.sectionIndex(for: .init(chapter: 0, fraction: 0, readAt: nil, chapterNumber: $0), in: loaded)
            }
            let saved = linked != nil ? nil : AO3HTMLLibraryStore.progress(forWorkID: workUUID).flatMap { place in
                // The top of About This Work is a place too (it counts no chapters before it).
                place.chapter > 0 || place.fraction > 0 || place.chaptersBefore != nil ? place : nil
            }
            let firstChapter = loaded.firstIndex(where: \.isChapter) ?? 0
            // A re-download can add chapters, which moves the Afterword's index: find the
            // place by its chapter number, or by how many chapters came before it.
            let located = saved.flatMap { Self.sectionIndex(for: $0, in: loaded) }
            // A place that names its chapters but isn't in this copy any more (an
            // Afterword place after new chapters were added) opens at the top of the
            // next chapter. Only a place from an earlier build, with no chapter numbers,
            // goes by its raw index.
            let namesChapters = saved.map { $0.chapterNumber != nil || $0.chaptersBefore != nil } ?? false
            let next = located == nil && namesChapters
                ? saved.flatMap { Self.nextChapterIndex(after: $0, in: loaded) } : nil
            let moved = next?.index
            let start = linked ?? located ?? moved
                ?? (namesChapters ? nil : saved.map(\.chapter).flatMap { loaded.indices.contains($0) ? $0 : nil })
                ?? firstChapter
            index = start
            let keepsFraction = located != nil || (!namesChapters && saved?.chapter == start)
            // Past the last chapter (end notes gone from the new copy): the end of it.
            let savedFraction = keepsFraction ? (saved?.fraction ?? 0) : (next?.pastLast == true ? 1 : 0)
            var place = loadedParts.indices.contains(start)
                ? loadedParts[start].place(forSectionFraction: savedFraction) : (part: 0, fraction: savedFraction)
            // The part itself, when the copy still splits the same way: a place at the
            // very end of a part is also the start of the next one.
            if keepsFraction, let saved, let savedPart = saved.part, let partFraction = saved.partFraction,
               loadedParts.indices.contains(start), loadedParts[start].ranges.count == saved.partCount,
               loadedParts[start].ranges.indices.contains(savedPart) {
                place = (savedPart, min(max(partFraction, 0), 1))
            }
            part = place.part
            fraction = place.fraction
            restoreFraction = fraction
            holdsSavedPlace = linked != nil
            heldFrom = fraction
            sectionParts = loadedParts
            sections = loaded
            if opensContents { showingContents = true }
            saveProgress()
            returnToHistory()
            openReadingSession()
            // Settings' "Keep works you read", as the EPUB reader applies it.
            if let context = work.modelContext { WorkLifecycle.keepIfKeepingWorksYouRead(work, in: context) }
            // One notice: a second would replace the first at once.
            if startChapter != nil, linked == nil {
                toastCenter?.showNotice("That chapter isn't in your downloaded copy yet.")
            } else if requestedReadAloud {
                toastCenter?.showNotice(
                    "Read Aloud isn't available for this work yet. AO3 sent it in a format Kudos can't read aloud."
                )
            }
        case let .failure(error):
            loadError = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
        }
    }
}

/// `HTMLReaderView`'s scroll place; see its `place`.
final class HTMLReadingPlace {
    var fraction: Double = 0
    /// When the reading log last heard of activity, so a scroll doesn't tell it
    /// many times a second.
    var lastActivityNote: Date = .distantPast
    /// The end of the work was reached in this sitting.
    var reachedEnd = false
    /// The reader was on the last part short of its end in this sitting, so reaching
    /// the end now counts.
    var endArmed = false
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
    /// The app's Reading settings (size, line height, margin, justify) and this
    /// reader's own Larger/Smaller Text step.
    struct Look: Equatable {
        var fontSize: Double
        var scale: Double
        var lineHeight: Double
        var margin: Double
        var justify: Bool
        /// The app's Bold Text is on: plain text is drawn heavier.
        var heavier = false

        var identity: String { "\(fontSize)|\(scale)|\(lineHeight)|\(margin)|\(justify)|\(heavier)" }
    }

    static func attributedText(
        for section: HTMLReaderDocument.Section, blocks: Range<Int>, look: Look, page: ReaderPageColors
    ) -> NSAttributedString {
        // The Reading setting's size, following Dynamic Type as body text does.
        // Capped, since this multiplies the reader's own scale too.
        let baseSize = min(
            UIFontMetrics(forTextStyle: .body).scaledValue(for: CGFloat(look.fontSize)) * look.scale, 64
        )
        let textColor = UIColor(page.text)
        let linkColor = Color(hex: page.linkHex).map { UIColor($0) } ?? textColor
        let fonts = FontCache(heavier: look.heavier)
        let output = NSMutableAttributedString()
        let range = blocks.clamped(to: section.blocks.indices)
        for position in range {
            if position > range.lowerBound { output.append(NSAttributedString(string: "\n")) }
            output.append(attributedBlock(
                section.blocks[position], baseSize: baseSize, look: look,
                textColor: textColor, linkColor: linkColor, fonts: fonts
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
        private let heavier: Bool

        init(heavier: Bool) { self.heavier = heavier }

        func font(size: CGFloat, run: HTMLReaderDocument.Run?) -> UIFont {
            let key = Key(
                size: size, bold: run?.bold == true, italic: run?.italic == true, monospace: run?.monospace == true
            )
            if let cached = fonts[key] { return cached }
            let made = HTMLReaderTextBuilder.makeFont(
                size: size, bold: key.bold, italic: key.italic, monospace: key.monospace, heavier: heavier
            )
            fonts[key] = made
            return made
        }
    }

    private static func attributedBlock(
        _ block: HTMLReaderDocument.Block, baseSize: CGFloat, look: Look, textColor: UIColor, linkColor: UIColor,
        fonts: FontCache
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        // A capped step and depth: at the largest text sizes a nested quote or list
        // still leaves most of the line for text.
        let step = min(baseSize * 1.2, 22)
        let indent = CGFloat(min(block.indent, 3)) * step
        let hangs = !block.prefix.isEmpty || block.continuesListItem
        paragraph.firstLineHeadIndent = indent + (block.continuesListItem ? step : 0)
        paragraph.headIndent = indent + (hangs ? step : 0)
        // The font's own line is about 1.2 times its size; the setting adds the rest.
        paragraph.lineSpacing = baseSize * max(CGFloat(look.lineHeight) - 1.2, 0.1)
        paragraph.paragraphSpacing = baseSize * 0.7
        paragraph.baseWritingDirection = switch block.rightToLeft {
        case true?: .rightToLeft
        case false?: .leftToRight
        case nil: .natural
        }
        paragraph.alignment = switch block.alignment {
        case .natural: look.justify && block.kind == .paragraph ? .justified : .natural
        case .left: .left
        case .center: .center
        case .right: .right
        case .justified: .justified
        }

        var size = baseSize
        var headingLevel: Int?
        switch block.kind {
        case let .heading(level):
            size = baseSize * (level <= 1 ? 1.5 : level == 2 ? 1.3 : 1.12)
            paragraph.paragraphSpacingBefore = baseSize * 0.6
            headingLevel = level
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
        // VoiceOver's Headings rotor moves between chapter and note headings.
        if let headingLevel, result.length > 0 {
            result.addAttribute(
                .accessibilityTextHeadingLevel, value: headingLevel, range: NSRange(location: 0, length: result.length)
            )
        }
        return result
    }

    fileprivate static func makeFont(
        size: CGFloat, bold: Bool, italic: Bool, monospace: Bool, heavier: Bool = false
    ) -> UIFont {
        if monospace {
            return UIFont.monospacedSystemFont(
                ofSize: size * 0.92, weight: bold ? .bold : (heavier ? .semibold : .regular)
            )
        }
        // Bold Text draws plain text semibold, so bold runs still stand out.
        var descriptor = UIFont.systemFont(ofSize: size, weight: heavier && !bold ? .semibold : .regular)
            .fontDescriptor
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
    /// The Reading setting's page margin, left and right.
    let margin: Double
    /// The place the reader is at now. Seeds a new coordinator, so a view SwiftUI
    /// rebuilds (after an app switch, say) does not jump to the top.
    let currentFraction: Double
    let restoreFraction: Double?
    /// The place, and whether the reader's own scrolling moved it (not a restore).
    let onScroll: (Double, Bool) -> Void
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
        view.textContainerInset = UIEdgeInsets(top: 20, left: margin, bottom: 40, right: margin)
        view.alwaysBounceVertical = true
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onScroll = onScroll
        let isNewText = coordinator.identity != identity
        if view.textContainerInset.left != margin {
            view.textContainerInset = UIEdgeInsets(top: 20, left: margin, bottom: 40, right: margin)
        }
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
        var onScroll: (Double, Bool) -> Void = { _, _ in }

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
                // The place is where the restore put it, even if a scroll from the old
                // text (momentum, say) reported another one in between. Text that fits
                // on the screen is all in view: its top, then its end, so a last part
                // that short still counts as read to the end.
                if Self.scrollRange(view) <= 0 {
                    // The place asked for first, so a place saved at the end stays a
                    // reread and only a short last part reached now counts.
                    onScroll(min(max(lastFraction, 0), 1), false)
                    onScroll(1, false)
                } else {
                    onScroll(min(max(lastFraction, 0), 1), false)
                }
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isRestoring else { return }
            let range = Self.scrollRange(scrollView)
            guard range > 0 else { return }
            let offset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            let fraction = min(max(offset / range, 0), 1)
            lastFraction = fraction
            onScroll(fraction, true)
        }
    }
}
#endif
