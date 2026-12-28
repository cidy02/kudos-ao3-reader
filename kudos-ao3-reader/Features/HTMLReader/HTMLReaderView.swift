#if os(macOS)
import SwiftData
import SwiftUI

/// The Mac's reader for a saved HTML download; iPhone and iPad open one in the reader
/// EPUBs use (`BookReaderView`). (T-678, PHONE TEST BUILD.) `HTMLReaderDocument` blocks
/// drawn as text (`HTMLReaderBlocksView`): no web view, no script, no network. One chapter
/// at a time, with Contents, previous and next, and text size. The reading place is kept on
/// this Mac (`AO3HTMLLibraryStore`).
struct HTMLReaderView: View {
    let work: SavedWork
    var remote: AO3WorkSummary?
    /// Work Details' Contents button: open on the chapter list.
    var opensContents = false

    @Environment(ThemeManager.self) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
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
    /// Contents on the chapter on screen goes to its top, which takes a new scroll view.
    @State private var jumps = 0
    @State private var showingContents = false
    /// The scroll place. A plain reference, not observed state: a scroll changes it
    /// many times a second and must not redraw the toolbar and its Contents menu.
    @State private var place = HTMLReadingPlace()
    private var fraction: Double {
        get { place.fraction }
        nonmutating set { place.fraction = newValue }
    }
    /// Opened at a chapter link: the saved place stays until the reader moves, as the
    /// EPUB reader keeps it, so a glance at a linked chapter doesn't replace it.
    @State private var holdsSavedPlace = false
    /// Where the linked chapter opened: moving away from it releases the hold.
    @State private var heldFrom = 0.0
    @State private var fontScale: Double = HTMLReaderView.storedFontScale()
    // The app's Reading setting, as the EPUB reader uses it.
    @AppStorage("readerFontPt") private var fontSizePt: Double = ReaderTextStyle.defaultFontSizePt
    private var privacy = WorkPresentationPrivacy()

    /// A chapter link's chapter (its number on AO3), opened at its top instead of the saved place.
    let startChapter: Int?

    init(work: SavedWork, remote: AO3WorkSummary? = nil, opensContents: Bool = false, startChapter: Int? = nil) {
        self.work = work
        self.remote = remote
        self.opensContents = opensContents
        self.startChapter = startChapter
    }

    private var privacyTarget: WorkPrivacyTarget { .work(CanonicalWork(local: work, remote: remote)) }
    private var isRevealed: Bool { privacy.allows(privacyTarget) }

    var body: some View {
        content
            .background(theme.readerPage.background.ignoresSafeArea())
            .navigationTitle(navigationTitle)
            .toolbar { if isRevealed, let sections { toolbarItems(sections) } }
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
            // `onDisappear` doesn't run when the whole app quits with the reader open, as in
            // the EPUB reader.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                guard let sections else { return }
                saveProgress()
                noteEndIfReached(sections)
                ReadingLogService.endSession(for: work, now: Date())
                work.modelContext?.saveBestEffort(reason: "Saving on quit failed")
                // Quitting can beat the sync observer's own notice of this save.
                FolderSyncService.markDirty()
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
            HTMLReaderBlocksView(
                blocks: sections[index].blocks[blockRange(in: sections)],
                size: fontSizePt * fontScale,
                start: fraction,
                onScroll: scrolled(to:)
            )
            // A new text size opens a new view at the same place: in the old one the text
            // would move under the reader.
            .id("\(index)|\(part)|\(jumps)|\(fontSizePt * fontScale)")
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

    private func scrolled(to value: Double) {
        if holdsSavedPlace, abs(value - heldFrom) > 0.02 { holdsSavedPlace = false }
        fraction = value
        place.canScroll = true
        noteReading()
    }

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
        ToolbarItemGroup(placement: .automatic) {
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
        place.canScroll = false
        jumps += 1
        saveProgress()
        noteReading(force: true)
    }

    private func goForward() {
        if part < partCount - 1 {
            showPart(part + 1, at: 0)
        } else {
            // Next from the last chapter's end (into the Afterword) is reaching the end.
            // Armed: not a reread. A chapter that fits the window has no end to scroll to.
            if let sections, isOnLastPart(sections), place.endArmed, fraction >= 0.9 || !place.canScroll {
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
        // A crash or a forced quit loses a few seconds, not the chapter.
        saveProgress()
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
        self.place.canScroll = false
        saveProgress()
        noteReading(force: true)
    }

    private static let minScale = 0.8
    private static let maxScale = 2.0

    private static func storedFontScale() -> Double {
        let stored = UserDefaults.standard.double(forKey: AO3HTMLLibraryStore.fontScaleKey)
        return stored == 0 ? 1 : min(max(stored, minScale), maxScale)
    }

    private func setScale(_ value: Double) {
        let clamped = (min(max(value, Self.minScale), Self.maxScale) * 10).rounded() / 10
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
        // With the chapter's name, which finds it again when an Update moves it.
        let locator = chapterNumber.map {
            AO3HTMLBook.locator(
                href: AO3HTMLBook.href(ofChapter: $0), title: sections[index].title, progression: sectionFraction
            )
        }
        AO3HTMLLibraryStore.setProgress(
            .init(
                chapter: index, fraction: sectionFraction, readAt: Date(),
                chapterNumber: chapterNumber, chapterCount: chapterCount,
                chaptersBefore: chapterNumber == nil && inRange ? chaptersSoFar : nil,
                part: part, partCount: partCount, partFraction: min(max(fraction, 0), 1), locator: locator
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
            // Until this copy has been read, that is where the EPUB is.
            let titles = loaded.filter(\.isChapter).map(\.title)
            let stored = AO3HTMLLibraryStore.placeToOpen(for: work, chapterTitles: titles)?.moved(toChapters: titles)
            let saved = linked != nil ? nil : stored.flatMap { place in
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
            holdsSavedPlace = linked != nil
            heldFrom = fraction
            sectionParts = loadedParts
            sections = loaded
            // A chapter that fits the window never scrolls, so nothing else arms its end.
            if linked == nil { armEndIfShort(loaded) }
            if opensContents { showingContents = true }
            saveProgress()
            returnToHistory()
            openReadingSession()
            // Settings' "Keep works you read", as the EPUB reader applies it.
            if let context = work.modelContext { WorkLifecycle.keepIfKeepingWorksYouRead(work, in: context) }
            if startChapter != nil, linked == nil {
                toastCenter?.showNotice("That chapter isn't in your downloaded copy yet.")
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
    /// The text on screen is longer than the window, so `fraction` says how far it was read.
    var canScroll = false
}
#endif
