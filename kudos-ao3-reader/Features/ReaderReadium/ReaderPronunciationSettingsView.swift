#if os(iOS)
import FluidAudio
import SwiftUI

/// Edit the pronunciation overrides Read Aloud applies before anything else.
///
/// `KokoroPronunciationStore` has always been tier 1 of the phonemizer's
/// resolution order — ahead of the Misaki lexicon and the neural fallback —
/// but nothing could write to it, so a mispronounced name was permanent.
/// This is the surface that fixes that.
///
/// Global layer only, deliberately. The store also carries fandom and work
/// layers, but a reader correcting a name almost always wants it to hold
/// everywhere, and a layer picker on an empty list is a worse first
/// impression than a list that just works.
struct ReaderPronunciationSettingsView: View {
    /// The work's AO3 character tags, when opened from the reader.
    ///
    /// Empty from global Settings, which has no work in hand — and the ranking
    /// degrades to plain guess-count order there, exactly as it behaved
    /// before. Tags are a *prior*, never evidence: a name the lexicon already
    /// knows is never listed however prominent it is. All they do is move
    /// something the engine actually guessed at further up.
    var characterTags: [String] = []

    /// Phonemises the open chapter without speaking it, so this list can be
    /// filled in *before* a name is heard mangled. `nil` from global Settings,
    /// which has no chapter, and on any device where the Core ML frontend is
    /// not the engine.
    var onScanChapter: (() async -> Result<KokoroCastPreflight.ScanResult, Error>)?

    /// The open work's metadata banner (`Reader-Pronunciation`). Nil from global Settings.
    var workContext: ReaderPronunciationCopy.WorkContext?

    /// Starts the chapter pre-flight scan once on appear when launched from
    /// Read Aloud's "Scan this chapter" row.
    var autoStartScan = false

    @Environment(ThemeManager.self) private var themeManager: ThemeManager?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let store = KokoroPronunciationStore()

    private let guesses = KokoroGuessedWordStore()

    @State private var entries: [Entry] = []
    @State private var guessed: [KokoroGuessedWordStore.Entry] = []
    @State private var editing: Entry?
    @State private var isAdding = false
    @State private var showingImportResult = false
    @State private var importMessage = ""
    @State private var alertTitle = "Pasted Corrections"
    @State private var isScanning = false
    @State private var scanMessage: String?
    @State private var didAutoScan = false
    /// Only a scan can produce these — nothing else here has the chapter text.
    @State private var recognisedNames: Set<String> = []

    private struct Entry: Identifiable, Equatable {
        var word: String
        var ipa: String
        var id: String { word }
    }

    var body: some View {
        List {
            if let workContext {
                workContextSection(workContext)
            }

            if onScanChapter != nil {
                Section {
                    Button {
                        runScan()
                    } label: {
                        HStack {
                            Label("Scan this chapter", systemImage: "text.magnifyingglass")
                            Spacer()
                            if isScanning { ProgressView().accentFill() }
                        }
                    }
                    .disabled(isScanning)
                } footer: {
                    Text(scanMessage
                        ?? "Checks the rest of this chapter without playing audio. "
                            + "It lists names Read Aloud would guess so you can correct them first.")
                }
                .appThemedRows()
            }

            if entries.isEmpty && guessed.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(ReaderPronunciationCopy.emptyTitle, systemImage: "character.bubble")
                    } description: {
                        Text(
                            "Add a word here to fix how Read Aloud says it. "
                                + "Corrections apply to every work."
                        )
                    }
                }
                .appThemedRows()
            } else if !entries.isEmpty {
                Section {
                    ForEach(entries) { entry in
                        Button {
                            editing = entry
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconTile(
                                    color: Color(hex: "#5856D6") ?? .indigo,
                                    systemImage: "waveform"
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.word)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Text(ReaderPronunciationCopy.saidAsSubtitle(for: entry.ipa))
                                        .font(
                                            KokoroRespelling.looksLikeIPA(entry.ipa)
                                                ? Font.footnote.monospaced()
                                                : Font.footnote
                                        )
                                        .foregroundStyle(.secondaryInk)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(
                                ReaderPronunciationCopy.rowAccessibilityLabel(word: entry.word, ipa: entry.ipa)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete(perform: delete)
                } header: {
                    Text(ReaderPronunciationCopy.allWorksSectionTitle)
                } footer: {
                    Text(
                        "Read Aloud checks these before its own dictionary, "
                            + "so a correction here always wins."
                    )
                }
                .appThemedRows()
            }

            if !guessed.isEmpty {
                Section {
                    ForEach(guessed, id: \.word) { guess in
                        Button {
                            editing = Entry(word: guess.word, ipa: "")
                        } label: {
                            LabeledContent(guess.word) {
                                Text("\(guess.count)")
                                    .foregroundStyle(.secondaryInk)
                                    .monospacedDigit()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete(perform: dismissGuesses)
                } header: {
                    Text(ReaderPronunciationCopy.guessedWordsSectionTitle)
                } footer: {
                    // Say plainly what the number is, or it reads as a score.
                    Text(
                        "These words weren't in the dictionary, so Read Aloud guessed how to say "
                            + "them. The number shows how often each appeared. Tap one to correct it."
                    )
                }
                .appThemedRows()
            }

            Section {
                Button {
                    isAdding = true
                } label: {
                    Text(ReaderPronunciationCopy.addButtonTitle)
                        .foregroundStyle(.accentInk)
                }
            }
            .appThemedRows()
        }
        .appThemedScroll()
        .navigationTitle("Pronunciations")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !entries.isEmpty || !guessed.isEmpty {
                    EditButton()
                }
                Menu {
                    Button { isAdding = true } label: {
                        Label("Add Pronunciation", systemImage: "plus")
                    }
                    Divider()
                    // The `[word](/phonemes/)` notation is shared with
                    // Kokoro-FastAPI and MisakiSwift, so a list kept for
                    // another frontend pastes straight in, and one built here
                    // is worth sharing with someone in the same fandom.
                    Button { importFromClipboard() } label: {
                        Label("Paste Corrections", systemImage: "doc.on.clipboard")
                    }
                    Button { copyAll() } label: {
                        Label("Copy All", systemImage: "square.and.arrow.up")
                    }
                    .disabled(entries.isEmpty)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .alert(alertTitle, isPresented: $showingImportResult) {
            Button("OK") {}
        } message: {
            Text(importMessage)
        }
        .sheet(isPresented: $isAdding) {
            ReaderPronunciationEditor(word: "", ipa: "") { word, ipa in
                save(word: word, ipa: ipa)
            }
        }
        .sheet(item: $editing) { entry in
            ReaderPronunciationEditor(word: entry.word, ipa: entry.ipa) { word, ipa in
                save(word: word, ipa: ipa, replacing: entry.word)
            }
        }
        #if DEBUG
        .task { if DebugLaunchRoute.takeSheet("pronunciationedit") { isAdding = true } }
        #endif
        .onAppear {
            reload()
            if autoStartScan, !didAutoScan, onScanChapter != nil {
                didAutoScan = true
                runScan()
            }
        }
    }

    private func workContextSection(_ context: ReaderPronunciationCopy.WorkContext) -> some View {
        let palette = SubjectPalette(hue: context.tintHue, theme: themeManager?.appTheme ?? .light)
        return Section {
            HStack(alignment: .center, spacing: 12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.cardWash)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.rowBorder, lineWidth: 0.5)
                        }
                        .frame(width: 40, height: 52)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.kicker)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    Text(context.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !context.meta.isEmpty {
                        Text(context.meta)
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
        .appThemedRows()
    }

    private func reload() {
        do {
            entries = try store.loadForEditing().global
                .map { Entry(word: $0.key, ipa: $0.value) }
                .sorted { $0.word.localizedStandardCompare($1.word) == .orderedAscending }
        } catch {
            showStorageError("Could not read corrections. Your saved file has been kept.")
            return
        }
        // Anything already corrected is no longer a guess — it resolves from
        // tier 1 now — so keep it out of the list even if the store still has
        // it from before the correction.
        let corrected = Set(entries.map(\.word))
        // Ranked through `KokoroCastDiscovery` rather than by raw count: a
        // work produces ~1,700 distinct fallbacks, of which the top ten cover
        // a median 46% of occurrences, so the ordering is what makes the list
        // worth showing at all.
        let remaining = guesses.ranked().filter { !corrected.contains($0.word) }
        // Reorders the real entries rather than rebuilding them: `Entry` also
        // carries `lastSeen`, and reconstructing it from a candidate would be
        // inventing a date.
        let order = KokoroCastDiscovery
            .rank(
                guessed: remaining,
                characterTags: characterTags,
                recognisedNames: recognisedNames
            )
            .enumerated()
            .reduce(into: [String: Int]()) { $0[$1.element.word] = $1.offset }
        guessed = remaining.sorted {
            (order[$0.word] ?? .max) < (order[$1.word] ?? .max)
        }
    }

    /// False when the correction was not written (the editor then stays open and says so).
    private func save(word: String, ipa: String, replacing oldWord: String? = nil) -> Bool {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let ipa = ipa.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !ipa.isEmpty else { return false }
        do {
            try store.updateGlobal([word: ipa], removing: oldWord.map { [$0] } ?? [])
        } catch {
            return false
        }
        // A corrected word stops being a guess, so drop it rather than
        // leaving it to be re-offered.
        forgetGuesses([word])
        reload()
        return true
    }

    /// Read `[word](/phonemes/)` entries from the clipboard.
    ///
    /// Reports what happened either way: a silent no-op on a paste that did
    /// not parse leaves the reader with no idea whether the app or their text
    /// was at fault.
    private func importFromClipboard() {
        alertTitle = "Pasted Corrections"
        let text = UIPasteboard.general.string ?? ""
        let parsed = KokoroInlinePronunciation.entries(in: text)
        guard !parsed.isEmpty else {
            importMessage = text.isEmpty
                ? "The clipboard is empty."
                : "No corrections found. The format is [word](/phonemes/)."
            showingImportResult = true
            return
        }
        do {
            // Last wins on duplicates; one atomic write avoids a partial import.
            let overrides = Dictionary(parsed.map { ($0.word, $0.phonemes) }) { _, new in new }
            try store.updateGlobal(overrides)
        } catch {
            showStorageError("Could not save corrections. Try again.")
            return
        }
        importMessage = parsed.count == 1
            ? "Added 1 correction."
            : "Added \(parsed.count) corrections."
        showingImportResult = true
        forgetGuesses(parsed.map(\.word))
        reload()
    }

    /// Put every correction on the clipboard in the shared notation.
    private func copyAll() {
        alertTitle = "Pasted Corrections"
        let rendered = KokoroInlinePronunciation.text(
            for: entries.map { .init(word: $0.word, phonemes: $0.ipa) }
        )
        UIPasteboard.general.string = rendered
        importMessage = entries.count == 1
            ? "Copied 1 correction."
            : "Copied \(entries.count) corrections."
        showingImportResult = true
    }

    /// Swiping a guess away means "stop offering me this one".
    private func dismissGuesses(at offsets: IndexSet) {
        forgetGuesses(offsets.map { guessed[$0].word })
        reload()
    }

    private func forgetGuesses(_ words: [String]) {
        // Best-effort: guessed words are derived (at worst one is offered again). A failure here
        // must not replace the result the reader was just shown, or fire under the editor (A91).
        for word in words { try? guesses.forget(word) }
    }

    private func showStorageError(_ message: String) {
        alertTitle = "Could not update pronunciations"
        importMessage = message
        showingImportResult = true
    }

    private func runScan() {
        isScanning = true
        scanMessage = nil
        Task {
            guard let outcome = await onScanChapter?() else {
                isScanning = false
                return
            }
            isScanning = false
            switch outcome {
            case let .success(result):
                if result.newWords == 0 {
                    // Says "from here" because the walk starts at the reading
                    // position, not the top of the chapter.
                    scanMessage = "Nothing to fix — every word from here on is "
                        + "already in the dictionary or corrected."
                } else {
                    // "guessed at", not "new": a rescan finds the same words
                    // again, and the count does not claim they are discoveries.
                    scanMessage = result.newWords == 1
                        ? "1 word would be guessed at."
                        : "\(result.newWords) words would be guessed at."
                }
                recognisedNames = result.recognisedNames
            case let .failure(error):
                scanMessage = Self.message(for: error)
            }
            reload()
        }
    }

    /// Every one of these used to read "Could not scan this chapter", which
    /// told the reader nothing — two of them are things they can fix in a
    /// second, and one is a real engine failure worth reporting.
    private static func message(for error: Error) -> String {
        switch error as? KokoroCastPreflight.ScanError {
        case .playbackActive:
            return "Stop Read Aloud first — pausing is not enough, it keeps "
                + "using the pronunciation engine."
        case .unavailable:
            return "Needs the Kokoro voice as the active engine. Check Voice "
                + "in Read Aloud settings."
        case .noText:
            return "No readable text from here to the end of the chapter. "
                + "Try from the start of a chapter."
        case let .engineFailed(reason):
            return "The voice engine would not start: \(reason)"
        case .none:
            return "Could not scan: \(error.localizedDescription)"
        }
    }

    private func delete(at offsets: IndexSet) {
        do {
            try store.updateGlobal(removing: offsets.map { entries[$0].word })
            reload()
        } catch {
            showStorageError("Could not delete correction. Try again.")
        }
    }
}

/// Add or edit a single override.
///
/// Shared by the settings list and the reader's "Fix Pronunciation" selection
/// action, so a correction made mid-chapter and one made in settings write the
/// same entry through the same path.
struct ReaderPronunciationEditor: View {
    @Environment(\.dismiss) private var dismiss

    @State var word: String
    @State var ipa: String
    /// Returns whether the correction was saved: false keeps the editor open and says so.
    let onSave: (String, String) -> Bool

    /// The phonemes a respelling resolves to, shown live so the reader can see
    /// what will actually be stored before committing to it.
    @State private var preview: String?
    @State private var saveFailed = false

    /// Respelling needs the real G2P, which lives behind a voice pack: the Core ML pack, or on a device that reads
    /// with the ONNX engine, an installed ONNX pack (it carries the same lexicon and G2P model). Ask the
    /// availability flag rather than the installer: `readyManager()` seeds the cache from GitHub, and a settings text
    /// field must never start a 180MB download as a side effect of typing.
    private var respellingSource: KokoroRespellingSource? {
        KokoroRespellingSource.current(
            isCoreMLPackInstalled: KokoroAneAvailability.isPackInstalled,
            installedOnnxDirectory: { pack in
                let manager = TTSDownloadManager.shared
                return manager.isModelDownloaded(for: pack) ? manager.modelDirectory(for: pack) : nil
            }
        )
    }

    private var canRespell: Bool { respellingSource != nil }

    /// What gets stored: pasted phonemes as-is, otherwise the respelling's
    /// conversion, otherwise the raw text so nothing is silently discarded.
    private var resolvedIPA: String {
        let trimmed = ipa.trimmingCharacters(in: .whitespacesAndNewlines)
        if KokoroRespelling.looksLikeIPA(trimmed) { return trimmed }
        return preview ?? trimmed
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Word") {
                    TextField("Word", text: $word)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .appThemedRows()
                Section {
                    TextField("her-MY-oh-nee", text: $ipa)
                        .monospaced()
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if let preview, preview != ipa {
                        LabeledContent("Phonemes") {
                            Text(preview).monospaced().foregroundStyle(.secondaryInk)
                        }
                    }
                } header: {
                    Text("Pronunciation")
                } footer: {
                    // Say what the notation is. A reader who types a respelling
                    // and hears nothing has no way to work out why.
                    Text(
                        canRespell
                            ? "Type it in syllables and capitalise the stressed one, as in "
                                + "her-MY-oh-nee. You can also enter phonemes directly."
                            : "Enter phonemes such as hɜɹmˈIəni. Download the Kokoro Voice Pack "
                                + "if you want to type pronunciations as syllables instead."
                    )
                }
                .appThemedRows()
            }
            .appThemedScroll()
            .navigationTitle(word.isEmpty ? "Add Pronunciation" : word)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if onSave(word, resolvedIPA) { dismiss() } else { saveFailed = true }
                    }
                    .disabled(
                        word.trimmingCharacters(in: .whitespaces).isEmpty
                            || ipa.trimmingCharacters(in: .whitespaces).isEmpty
                    )
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .task(id: ipa) { await updatePreview() }
        // Android's words; the editor keeps the word and pronunciation for another try.
        .alert("Could not save", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Could not save correction. Try again.")
        }
    }

    /// Convert the respelling on each edit. Cheap enough to run per keystroke:
    /// it is a handful of lexicon lookups, and the model is never invoked.
    private func updatePreview() async {
        let trimmed = ipa.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let source = respellingSource, !trimmed.isEmpty, !KokoroRespelling.looksLikeIPA(trimmed) else {
            preview = nil
            return
        }
        switch source {
        case .coreML:
            guard let manager = try? await CoreMLKokoroPackInstaller.shared.readyManager() else {
                preview = nil
                return
            }
            preview = try? await KokoroRespelling.ipa(forRespelling: trimmed) { syllable in
                try? await manager.phonemes(for: syllable)
            }
        case .onnx(let directory):
            preview = try? await KokoroRespelling.ipa(forRespelling: trimmed) { syllable in
                await KokoroOnnxRespeller.shared.phonemes(for: syllable, modelDirectory: directory)
            }
        }
    }
}

/// Which installed pack turns respellings into phonemes: the Core ML pack when it is installed, otherwise an
/// installed ONNX pack (Int8 first, then FP32), otherwise none, and the editor asks for phonemes instead.
nonisolated enum KokoroRespellingSource: Equatable, Sendable {
    case coreML
    case onnx(URL)

    static func current(
        isCoreMLPackInstalled: Bool,
        installedOnnxDirectory: (KokoroModelPack) -> URL?
    ) -> Self? {
        if isCoreMLPackInstalled { return .coreML }
        for pack in [KokoroModelPack.int8V10, .fp32V10] {
            if let directory = installedOnnxDirectory(pack) { return .onnx(directory) }
        }
        return nil
    }
}
#endif
