#if os(iOS)
import ReadiumNavigator
import ReadiumShared
import SwiftUI
import UIKit

/// Read-aloud controls for the shared `ReaderOptionsForm` (reader Display sheet
/// and Settings). Preferences persist via `@AppStorage` / UserDefaults and are
/// picked up by `ReaderSpeechController` on the next utterance.
struct ReaderSpeechSettingsSection: View {
    /// Passed through to the pronunciation list so it can rank the work's own
    /// cast first. Empty from global Settings.
    var characterTags: [String] = []

    /// Pre-flight scan of the open chapter. `nil` from global Settings.
    var onScanChapter: (() async -> Result<KokoroCastPreflight.ScanResult, Error>)?

    /// Open work metadata forwarded to Pronunciations. `nil` from global Settings.
    var workContext: ReaderPronunciationCopy.WorkContext?

    @AppStorage(ReaderSpeechPreferences.engineKey) private var engineID = ""
    @AppStorage(ReaderSpeechPreferences.voiceIDKey) private var voiceID = ""
    @AppStorage(ReaderSpeechPreferences.voiceNameKey) private var voiceName = ""
    @AppStorage(ReaderSpeechPreferences.readAuthorNotesKey) private var readAuthorNotes = true
    @AppStorage(ReaderSpeechPreferences.rateKey)
    private var rate = ReaderSpeechPreferences.defaultRate
    @AppStorage(ReaderSpeechPreferences.pitchKey)
    private var pitch = ReaderSpeechPreferences.defaultPitch
    @AppStorage(ReaderSpeechPreferences.kokoroModelPackKey)
    private var kokoroModelPackID = KokoroModelPack.defaultPack.rawValue
    @AppStorage(ReaderSpeechPreferences.kokoroExecutionProviderKey)
    private var kokoroExecutionProviderID = KokoroExecutionProvider.defaultProvider.rawValue
    /// Set by the launch cleanup after it deletes an old sherpa-onnx pack;
    /// observed here so the note appears as soon as the cleanup finishes.
    @AppStorage(TTSDownloadManager.removedLegacyPackDefaultsKey)
    private var removedLegacySherpaPack = false

    @State private var auditionController = ReaderSpeechController()
    @State private var selectedSample: AuditionSample = .narration

    @State private var voices: [TTSVoice] = []
    @State private var downloadManager = TTSDownloadManager.shared
    @State private var kokoroInstaller = CoreMLKokoroPackInstaller.shared
    @State private var kokoroService: OnnxKokoroTTSService?
    @State private var coreMLKokoroService: CoreMLKokoroTTSService?
    @State private var isShowingCoreMLDownloadConfirmation = false
    @State private var cachedKokoroRuntimeConfiguration: KokoroRuntimeConfiguration?
    @State private var isShowingKokoroDownloadConfirmation = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accentFill) private var accentFill
    @Environment(\.accentInk) private var accentInk
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?
    /// Optional: previews and tests can host Settings without the app's controller.
    @Environment(ReaderSpeechController.self) private var appSpeech: ReaderSpeechController?

    private var errorColor: SwiftUI.Color {
        themeManager?.appTheme.errorColor ?? .red
    }

    private var successColor: SwiftUI.Color {
        themeManager?.appTheme.statusSuccessColor ?? .green
    }

    private var sortedVoices: [TTSVoice] {
        voices.sorted()
    }

    /// Count of global overrides, so the row shows whether anything is set
    /// without opening it. Read on each render rather than cached: the list
    /// behind it writes to disk, and a stale count is worse than a cheap read
    /// of a file that is empty for most readers.
    private var pronunciationCorrectionsCount: Int {
        KokoroPronunciationStore().overrides().count
    }

    private var pronunciationGuessedCount: Int {
        let corrected = Set(KokoroPronunciationStore().overrides().keys)
        return KokoroGuessedWordStore().ranked().filter { !corrected.contains($0.word) }.count
    }

    private var selectedVoiceLabel: String {
        ReaderSpeechSettingsCopy.voiceRowValue(activeVoiceName: activeVoice?.name, voiceID: voiceID)
    }

    private var activeVoice: TTSVoice? {
        let language = Language(code: .bcp47(Locale.current.identifier))
        if voiceID.isEmpty {
            return ReaderSpeechPreferences.bestVoice(for: language, from: voices)
        }
        return voices.first(where: { $0.identifier == voiceID })
    }

    /// Board 33's card names the voice alone ("Bella"); its quality and language go on
    /// the line under it. The full "Samantha · Super Compact · US" wrapped to three lines.
    private var currentVoiceDisplayName: String {
        if let voice = activeVoice {
            return voice.name
        }
        if voiceID.isEmpty {
            return "Automatic"
        }
        return voiceID
    }

    private var currentVoiceSubtitle: String {
        let engineName: String
        switch effectiveEngineKind {
        case .kokoro:
            engineName = "Kokoro"
        case .system:
            engineName = "System"
        }
        let langCode = activeVoice?.language.code.bcp47 ?? Locale.current.identifier
        let langName = Locale.current.localizedString(forIdentifier: langCode) ?? langCode
        // Every Kokoro voice is the same quality, so only a system voice says which it is.
        if effectiveEngineKind == .system, let voice = activeVoice {
            let quality = ReaderSpeechPreferences.qualityLabel(for: voice.quality)
            return "\(engineName) · \(quality) · \(langName) · on this \(ThisDevice.name)"
        }
        return "\(engineName) · \(langName) · on this \(ThisDevice.name)"
    }

    var body: some View {
        Group {
            voiceCardSection

            voiceSection

            deliverySection

            downloadSection

            pronunciationSection

            developerAndResetSection
        }
        .onAppear {
            normalizeEngineID()
            normalizeKokoroConfiguration()
            downloadManager.refreshStatus(for: selectedKokoroModelPack)
            updateVoices()
        }
        .onDisappear {
            auditionController.stop()
        }
        .onChange(of: downloadManager.status) { _, _ in
            if downloadManager.statusPack != selectedKokoroModelPack {
                downloadManager.refreshStatus(for: selectedKokoroModelPack)
            }
            updateVoices()
        }
        .onChange(of: engineID) { _, _ in
            if auditionController.isPlaying {
                audition(selectedSample.text)
            }
            updateVoices()
        }
        .onChange(of: kokoroInstaller.status) { _, _ in updateVoices() }
        .onChange(of: kokoroModelPackID) { _, _ in
            normalizeKokoroConfiguration()
            downloadManager.refreshStatus(for: selectedKokoroModelPack)
            updateVoices()
        }
        .onChange(of: kokoroExecutionProviderID) { _, _ in
            normalizeKokoroConfiguration()
            updateVoices()
        }
        .onChange(of: voiceID) { _, _ in
            if auditionController.isPlaying {
                audition(selectedSample.text)
            }
        }
        .onChange(of: rate) { _, _ in
            if auditionController.isPlaying {
                audition(selectedSample.text)
            }
        }
    }

    private var voiceCardSection: some View {
        Section {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        voiceIconTile
                        Text(currentVoiceDisplayName)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(currentVoiceSubtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                    sampleButton
                }
                .padding(.vertical, 6)
            } else {
                HStack(spacing: 14) {
                    voiceIconTile

                    VStack(alignment: .leading, spacing: 2) {
                        Text(currentVoiceDisplayName)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(currentVoiceSubtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                            .lineLimit(3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    sampleButton
                }
                .padding(.vertical, 4)
            }
            // The sample text stays a visible control (it was the audition's own picker),
            // not only the Sample button's long-press menu.
            Picker("Sample text", selection: $selectedSample) {
                ForEach(AuditionSample.allCases) { sample in
                    Text(sample.rawValue).tag(sample)
                }
            }
            .onChange(of: selectedSample) { _, sample in
                if auditionController.isPlaying { audition(sample.text) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ReaderSpeechSettingsCopy.currentVoiceAccessibilityLabel)
    }

    private var voiceIconTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: "#B3127A") ?? .pink, Color(hex: "#7B3FA0") ?? .purple],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "waveform")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.white)
        }
        .frame(width: 52, height: 52)
        .accessibilityHidden(true)
    }

    private var sampleButton: some View {
        Button {
            if auditionController.isPlaying {
                auditionController.stop()
            } else {
                audition(selectedSample.text)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: auditionController.isPlaying ? "stop.fill" : "play.fill")
                    .font(.system(size: 11, weight: .bold))
                Text(auditionController.isPlaying ? "Stop" : "Sample")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .foregroundStyle(accentInk)
            .background(accentFill.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(auditionController.isPlaying ? "Stop sample" : "Play a sample")
        .contextMenu {
            Section("Sample Text") {
                ForEach(AuditionSample.allCases) { sample in
                    Button {
                        selectedSample = sample  // the picker's onChange restarts a playing sample
                    } label: {
                        if selectedSample == sample {
                            Label(sample.rawValue, systemImage: "checkmark")
                        } else {
                            Text(sample.rawValue)
                        }
                    }
                }
            }
        }
    }

    private func audition(_ text: String) {
        if let appSpeech, appSpeech.isPlaying { appSpeech.pause() }
        auditionController.audition(text: text)
    }

    private var voiceSection: some View {
        Section {
            Picker("Engine", selection: $engineID) {
                Text("Automatic").tag("")
                ForEach(ReaderTTSEngineKind.allCases, id: \.rawValue) { engine in
                    // Board 33's short name; "Kokoro (Neural Engine)" truncated in a segment.
                    Text(engine == .kokoro ? "Kokoro" : engine.displayName).tag(engine.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            // Model-pack and execution-provider choices are ONNX Runtime
            // concepts. On the Core ML line the stage placement is decided by
            // measurement inside FluidAudio, so there is nothing to pick. Once
            // Core ML is abandoned after repeated crashes, iOS 27+ shows these
            // too (`KokoroEngineChoice`).
            if !usesCoreMLLine {
                Picker("Kokoro model", selection: $kokoroModelPackID) {
                    ForEach(KokoroModelPack.allCases, id: \.rawValue) { pack in
                        Text(pack.displayName).tag(pack.rawValue)
                    }
                }

                Picker("Kokoro compute", selection: $kokoroExecutionProviderID) {
                    ForEach(KokoroExecutionProvider.allCases, id: \.rawValue) { provider in
                        Text(provider.displayName).tag(provider.rawValue)
                    }
                }

                if selectedKokoroExecutionProvider == .coreML {
                    Label(
                        "Choosing Core ML asks your device to use it, but the Neural Engine may not be used.",
                        systemImage: "info.circle"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                }

                if selectedKokoroModelPack.requiresInt8SupportFiles &&
                    !isSelectedKokoroModelPackDownloaded {
                    Label(
                        "FP32 downloads the official full-precision model from GitHub and reuses "
                            + "the Int8 Voice Pack's voices and other speech files. "
                            + "Until it finishes, you hear Int8 or an Apple voice.",
                        systemImage: "externaldrive"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                }
            }

            if isKokoroAwaitingVoicePack {
                Label(
                    usesCoreMLLine
                        ? "Download the Kokoro Neural Engine pack to use Kokoro. "
                            + "Until then, you hear an Apple voice."
                        : "Download the Kokoro Voice Pack to use Kokoro. "
                            + "Until then, you hear an Apple voice.",
                    systemImage: "info.circle"
                )
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
            }

            NavigationLink {
                voicePicker
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(color: Color(hex: "#7B3FA0") ?? .purple, systemImage: "person.wave.2")
                    LabeledContent("Voice", value: selectedVoiceLabel)
                }
            }

            NavigationLink {
                voicePicker
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(color: Color(hex: "#6C6C70") ?? .gray, systemImage: "list.bullet")
                    LabeledContent("Installed voices", value: "\(sortedVoices.count)")
                }
            }
        } header: {
            Text("Voice")
        }
    }

    private var deliverySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    SettingsIconTile(color: Color(hex: "#2F8F3A") ?? .green, systemImage: "gauge.with.needle")
                    Text("Speed")
                    Spacer()
                    Text(rateLabel)
                        .foregroundStyle(.secondaryInk)
                        .monospacedDigit()
                }
                HStack(spacing: 12) {
                    Text(ReaderSpeechSettingsCopy.speedMinLabel)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize()
                        .accessibilityHidden(true)
                    Slider(value: $rate, in: ReaderSpeechPreferences.rateRange, step: 0.05)
                        .accessibilityLabel("Speed")
                        .accessibilityValue(rateLabel)
                    Text(ReaderSpeechSettingsCopy.speedMaxLabel)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize()
                        .accessibilityHidden(true)
                }

                FlowLayout(spacing: 8, rowSpacing: 8) {
                    ForEach(ReaderSpeechAuditionHarness.comparisonRates, id: \.self) { candidate in
                        let isSelected = abs(rate - candidate) < 0.001
                        Button {
                            rate = candidate
                        } label: {
                            Text(ReaderSpeechAuditionHarness.speedChipTitle(for: candidate))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(RatePillStyle(isSelected: isSelected))
                        .accessibilityLabel(ReaderSpeechAuditionHarness.speedChipTitle(for: candidate))
                        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    }
                }
            }
            .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    SettingsIconTile(color: Color(hex: "#B3127A") ?? .pink, systemImage: "waveform.path")
                    Text("Pitch")
                    Spacer()
                    Text(pitchLabel)
                        .foregroundStyle(.secondaryInk)
                        .monospacedDigit()
                }
                HStack(spacing: 12) {
                    Text(ReaderSpeechSettingsCopy.pitchMinLabel)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize()
                        .accessibilityHidden(true)
                    Slider(value: $pitch, in: ReaderSpeechPreferences.pitchRange, step: 0.05)
                        .accessibilityLabel("Pitch")
                        .accessibilityValue(pitchLabel)
                    Text(ReaderSpeechSettingsCopy.pitchMaxLabel)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 4)

            Toggle(isOn: $readAuthorNotes) {
                HStack(spacing: 12) {
                    SettingsIconTile(color: Color(hex: "#C25E00") ?? .orange, systemImage: "doc.text")
                    Text("Read author's notes")
                }
            }
            .accessibilityHint(
                "Author's notes often carry content warnings. "
                    + "Turn this off to hear only the story."
            )
            .accentFill()
        } header: {
            Text("Delivery")
        } footer: {
            Text(readAloudFooter)
        }
    }

    private var pronunciationSection: some View {
        Section {
            NavigationLink {
                ReaderPronunciationSettingsView(
                    characterTags: characterTags,
                    onScanChapter: onScanChapter,
                    workContext: workContext
                )
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(color: Color(hex: "#2F8F3A") ?? .green, systemImage: "pencil")
                    LabeledContent(
                        ReaderSpeechSettingsCopy.correctionsRowTitle,
                        value: ReaderSpeechSettingsCopy.countLabel(pronunciationCorrectionsCount)
                    )
                }
            }

            NavigationLink {
                ReaderPronunciationSettingsView(
                    characterTags: characterTags,
                    onScanChapter: onScanChapter,
                    workContext: workContext
                )
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(
                        color: Color(hex: "#E07000") ?? .orange,
                        systemImage: "questionmark.circle"
                    )
                    LabeledContent(
                        ReaderSpeechSettingsCopy.guessedWordsRowTitle,
                        value: ReaderSpeechSettingsCopy.countLabel(pronunciationGuessedCount)
                    )
                }
            }

            if onScanChapter != nil {
                NavigationLink {
                    ReaderPronunciationSettingsView(
                        characterTags: characterTags,
                        onScanChapter: onScanChapter,
                        workContext: workContext,
                        autoStartScan: true
                    )
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(color: Color(hex: "#1E63C8") ?? .blue, systemImage: "magnifyingglass")
                        Text(ReaderSpeechSettingsCopy.scanChapterRowTitle)
                            .foregroundStyle(accentInk)
                    }
                }
            }
        } header: {
            Text("Pronunciation")
        }
    }

    @ViewBuilder
    private var developerAndResetSection: some View {
        Section {
            NavigationLink {
                ReaderSpeechDeveloperSettingsView()
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(color: Color(hex: "#6C6C70") ?? .gray, systemImage: "gearshape")
                    LabeledContent(
                        "Developer Settings",
                        value: ReaderSpeechTuning.isModified ? "Modified" : "Default"
                    )
                }
            }
        }

        Section {
            Button(role: .destructive) {
                engineID = ""
                voiceID = ""
                voiceName = ""
                rate = ReaderSpeechPreferences.defaultRate
                pitch = ReaderSpeechPreferences.defaultPitch
                kokoroModelPackID = KokoroModelPack.defaultPack.rawValue
                kokoroExecutionProviderID = KokoroExecutionProvider.defaultProvider.rawValue
            } label: {
                Text("Reset Read Aloud")
                    .foregroundStyle(errorColor)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    /// iOS 27+ runs Kokoro on Core ML; iOS 26.x runs it on ONNX Runtime because
    /// of the libBNNS `SIGSEGV` (see `KokoroAnePlayback`), and so does iOS 27+
    /// once Core ML has been abandoned after repeated crashes
    /// (`KokoroAneHealth`). Only the packs the device can actually use are
    /// offered (`KokoroEngineChoice.usesCoreMLLine`) — showing both would
    /// invite the user to download ~180 MB that will never be loaded.
    @ViewBuilder
    private var downloadSection: some View {
        if usesCoreMLLine {
            coreMLDownloadSection
        } else {
            onnxDownloadSection
        }
    }

    @ViewBuilder
    private var coreMLDownloadSection: some View {
        Section {
            if removedLegacySherpaPack,
               !KokoroAneAvailability.isPackInstalled,
               !isCoreMLInstallerBusy {
                legacyPackRemovedNote
            }
            coreMLPackStatusViews
        } header: {
            Text("Kokoro voice pack")
        } footer: {
            Text(
                "Kokoro runs on whichever part of your device is fastest at it: the Neural "
                    + "Engine, the graphics chip or the main processor. The first install downloads "
                    + "the voice pack from this project's GitHub Releases. Kudos sends none of your "
                    + "book text, audio or library, but GitHub sees your IP address and basic "
                    + "connection details."
            )
        }
        .confirmationDialog(
            "Download Kokoro for the Neural Engine?",
            isPresented: $isShowingCoreMLDownloadConfirmation,
            titleVisibility: .visible
        ) {
            Button("Download") { kokoroInstaller.install() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Kudos downloads the Core ML Kokoro voice pack from this project's GitHub Releases "
                    + "(cidy02/kudos-ao3-reader). Nothing about your reading or library is sent, "
                    + "but GitHub receives your IP address and basic connection details."
            )
        }
    }

    @ViewBuilder
    private var coreMLPackStatusViews: some View {
        switch kokoroInstaller.status {
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    SettingsIconTile(color: Color(hex: "#1E63C8") ?? .blue, systemImage: "arrow.down")
                    Text(ReaderSpeechSettingsCopy.downloadingStatusLabel(progress: progress))
                    Spacer()
                    Text("Core ML pack")
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                }
                ProgressView(value: progress)
                    .accentFill()
                    .accessibilityLabel(ReaderSpeechSettingsCopy.downloadProgressAccessibilityLabel)
                HStack {
                    Text("Runs on the Neural Engine, fully offline.")
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                    Spacer()
                    Button("Cancel Download", role: .cancel) { kokoroInstaller.cancel() }
                        .font(.subheadline)
                        .foregroundStyle(errorColor)
                }
            }
        case .installing:
            busyRow("Installing Core ML Kokoro…")
        case .completed:
            HStack(spacing: 12) {
                SettingsIconTile(color: Color(hex: "#2F8F3A") ?? .green, systemImage: "checkmark")
                Text("Neural Engine pack ready")
                Spacer()
                Image(systemName: "checkmark")
                    .foregroundStyle(successColor)
            }
        case .failed(let error):
            VStack(alignment: .leading, spacing: 8) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(errorColor)
                Button {
                    isShowingCoreMLDownloadConfirmation = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(color: Color(hex: "#1E63C8") ?? .blue, systemImage: "arrow.clockwise")
                        Text("Retry Download")
                    }
                }
            }
        case .idle:
            Button {
                isShowingCoreMLDownloadConfirmation = true
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(color: Color(hex: "#1E63C8") ?? .blue, systemImage: "arrow.down")
                    Text("Download Kokoro (Neural Engine)")
                }
            }
        }
    }

    @ViewBuilder
    private var onnxDownloadSection: some View {
        Section {
            // Hidden only while an Int8 download or install is actually
            // running; a settled status for the pack does not hide it.
            if removedLegacySherpaPack,
               !downloadManager.isModelDownloaded(for: .int8V10),
               !downloadManager.isOperationActive(for: .int8V10) {
                legacyPackRemovedNote
            }
            if selectedKokoroModelPack.requiresInt8SupportFiles,
               !downloadManager.isModelDownloaded(for: .int8V10),
               !downloadManager.isOperationActive(for: selectedKokoroModelPack) {
                Label(
                    "Download the Int8 Voice Pack first. FP32 reuses its voices and other speech "
                        + "files, so it only downloads the larger model.",
                    systemImage: "info.circle"
                )
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
            }
            packStatusViews
        } header: {
            Text("Kokoro voice pack")
        } footer: {
            Text(downloadDisclosure)
        }
        .confirmationDialog(
            "Download \(selectedKokoroModelPack.displayName) Voice Pack?",
            isPresented: $isShowingKokoroDownloadConfirmation,
            titleVisibility: .visible
        ) {
            Button("Download \(selectedPackSizeLabel)") {
                startSelectedPackDownload()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Kudos downloads this public Voice Pack from \(selectedPackHostName). Nothing "
                    + "about your reading or library is sent, but the provider or its delivery "
                    + "service can receive your IP address and basic connection details."
            )
        }
    }

    private var legacyPackRemovedNote: some View {
        Label(
            "Kokoro has a new voice engine. Your old Voice Pack no longer works and was "
                + "removed to free space. Download the new one to keep listening with Kokoro.",
            systemImage: "arrow.triangle.2.circlepath"
        )
        .font(.footnote)
        .foregroundStyle(.secondaryInk)
    }

    @ViewBuilder
    private var packStatusViews: some View {
        switch downloadManager.status {
        case .downloading(let progress) where isBusyWithSelectedPack:
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: progress)
                    .accentFill()
                    .accessibilityLabel(ReaderSpeechSettingsCopy.downloadProgressAccessibilityLabel)
                Text(selectedKokoroModelPack.requiresInt8SupportFiles
                     ? "Downloading official FP32 model from GitHub… \(Int(progress * 100))%"
                     : "Downloading... \(Int(progress * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondaryInk)
                Button("Cancel Download", role: .cancel) {
                    downloadManager.cancel()
                }
                .foregroundStyle(errorColor)
            }
        case .extracting where isBusyWithSelectedPack:
            busyRow("Extracting...")
        case .installing where isBusyWithSelectedPack:
            busyRow("Installing official FP32 model…")
        case .verifying where isBusyWithSelectedPack:
            busyRow(
                selectedKokoroModelPack.requiresInt8SupportFiles
                    ? "Verifying official FP32 runtime…"
                    : "Verifying side-loaded pack..."
            )
        case .cancelling where isBusyWithSelectedPack:
            HStack {
                ProgressView()
                    .padding(.trailing, 8)
                    .accentFill()
                Text("Cancelling…")
                Spacer()
            }
        case .completed where isSelectedKokoroModelPackDownloaded:
            HStack {
                Text(selectedKokoroModelPack.requiresInt8SupportFiles
                     ? "FP32 Pack Installed"
                     : "Voice Pack Downloaded")
                Spacer()
                Image(systemName: "checkmark")
                    .foregroundStyle(successColor)
            }
        case .failed(let error) where downloadManager.statusPack == selectedKokoroModelPack:
            VStack(alignment: .leading, spacing: 8) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(errorColor)
                downloadOrRetryButton(title: "Retry Download")
            }
        case .idle, .completed, .failed, .downloading, .extracting, .installing, .verifying,
             .cancelling:
            downloadOrRetryButton(
                title: selectedKokoroModelPack.requiresInt8SupportFiles
                    ? "Download Official FP32 Model"
                    : "Download Voice Pack"
            )
        }
    }

    private func busyRow(_ title: String) -> some View {
        HStack {
            ProgressView()
                .padding(.trailing, 8)
                .accentFill()
            Text(title)
            Spacer()
            Button("Cancel", role: .cancel) {
                downloadManager.cancel()
            }
        }
    }

    private func downloadOrRetryButton(title: String) -> some View {
        Button {
            isShowingKokoroDownloadConfirmation = true
        } label: {
            HStack(spacing: 12) {
                SettingsIconTile(color: Color(hex: "#1E63C8") ?? .blue, systemImage: "arrow.down")
                Text(title)
            }
        }
        .disabled(
            selectedKokoroModelPack.requiresInt8SupportFiles
                && !downloadManager.isModelDownloaded(for: .int8V10)
        )
    }

    private func startSelectedPackDownload() {
        let pack = selectedKokoroModelPack
        Task {
            try? await downloadManager.downloadModel(for: pack)
        }
    }

    private func updateVoices() {
        switch effectiveEngineKind {
        case .kokoro:
            // The same decision playback makes (`KokoroEngineChoice`).
            switch kokoroEngineChoice {
            case .coreML:
                if coreMLKokoroService == nil {
                    coreMLKokoroService = CoreMLKokoroTTSService()
                }
                voices = coreMLKokoroService?.availableVoices ?? []
            case .onnx(let runtimeConfiguration):
                if cachedKokoroRuntimeConfiguration != runtimeConfiguration {
                    kokoroService = OnnxKokoroTTSService(
                        modelDirectory: downloadManager.modelDirectory(for: runtimeConfiguration.modelPack),
                        modelPack: runtimeConfiguration.modelPack,
                        executionProvider: runtimeConfiguration.executionProvider
                    )
                    cachedKokoroRuntimeConfiguration = runtimeConfiguration
                }
                voices = kokoroService?.availableVoices ?? []
            case .unavailable:
                voices = []
            }
        case .system:
            kokoroService = nil
            coreMLKokoroService = nil
            cachedKokoroRuntimeConfiguration = nil
            voices = ReaderSpeechPreferences.catalogVoices()
        }
        syncStoredVoiceName()
    }

    private func syncStoredVoiceName() {
        let updated = ReaderSpeechPreferences.reconciledVoiceName(
            voiceID: voiceID,
            currentVoiceName: voiceName,
            voices: voices
        )
        if voiceName != updated {
            voiceName = updated
        }
    }

    /// Whether *any* Kokoro engine can run, by the same decision
    /// `ReaderSpeechController` makes.
    private var isAnyKokoroAvailable: Bool {
        kokoroEngineChoice.isAvailable
    }

    private var isCoreMLInstallerBusy: Bool {
        switch kokoroInstaller.status {
        case .downloading, .installing: true
        case .idle, .completed, .failed: false
        }
    }

    /// Core ML is this device's Kokoro line: iOS 27+ and not abandoned.
    private var usesCoreMLLine: Bool {
        KokoroEngineChoice.currentUsesCoreMLLine
    }

    private var readAloudFooter: String {
        if usesCoreMLLine {
            return "Automatic starts with an Apple voice, then uses Kokoro on the Neural Engine "
                + "after you install its optional voice pack. Kudos doesn't send your reading, "
                + "your library or any usage data."
        }
        return "Automatic starts with an Apple voice, then uses Kokoro after you download its "
            + "optional Int8 Voice Pack. Full precision (FP32) is a separate, larger download. "
            + "Kudos doesn't send your reading, your library or any usage data."
    }

    private func normalizeEngineID() {
        guard !engineID.isEmpty,
              ReaderTTSEngineKind(rawValue: engineID) == nil
        else { return }
        engineID = ""
    }

    private func normalizeKokoroConfiguration() {
        let modelPack = KokoroModelPack.resolving(kokoroModelPackID)
        if kokoroModelPackID != modelPack.rawValue {
            kokoroModelPackID = modelPack.rawValue
        }
        let provider = KokoroExecutionProvider.resolving(kokoroExecutionProviderID)
        if kokoroExecutionProviderID != provider.rawValue {
            kokoroExecutionProviderID = provider.rawValue
        }
    }

    private var effectiveEngineKind: ReaderTTSEngineKind {
        ReaderTTSEngineKind.effective(
            requestedRawValue: engineID,
            modelDownloaded: isAnyKokoroAvailable
        )
    }

    private var isKokoroAwaitingVoicePack: Bool {
        engineID == ReaderTTSEngineKind.kokoro.rawValue && !isAnyKokoroAvailable
    }

    private var selectedKokoroModelPack: KokoroModelPack {
        KokoroModelPack.resolving(kokoroModelPackID)
    }

    private var selectedKokoroExecutionProvider: KokoroExecutionProvider {
        KokoroExecutionProvider.resolving(kokoroExecutionProviderID)
    }

    private var isSelectedKokoroModelPackDownloaded: Bool {
        downloadManager.isModelDownloaded(for: selectedKokoroModelPack)
    }

    private var isBusyWithSelectedPack: Bool {
        downloadManager.statusPack == selectedKokoroModelPack
    }

    private var selectedPackSizeLabel: String {
        "\(selectedKokoroModelPack.downloadByteCount / 1_000_000) MB"
    }

    private var selectedPackHostName: String {
        "GitHub"
    }

    private var downloadDisclosure: String {
        let prefix: String
        if selectedKokoroModelPack.requiresInt8SupportFiles {
            let freeMegabytes = selectedKokoroModelPack.reservedInstallBytes / 1_000_000
            prefix = "FP32 downloads the \(selectedPackSizeLabel) official model, pinned to one "
                + "version, from GitHub. You need up to \(freeMegabytes) MB free while it installs."
        } else {
            prefix = "The Int8 Voice Pack downloads its public files from GitHub."
        }
        return prefix + " Kudos sends no book text, audio, AO3 login details, library, reading "
            + "history, usage data, or anything that identifies your account. The provider or its delivery service "
            + "can receive your IP address and basic connection details under its privacy policy."
    }

    private var kokoroEngineChoice: KokoroEngineChoice {
        KokoroEngineChoice.current(
            requested: KokoroRuntimeConfiguration(
                modelPack: selectedKokoroModelPack,
                executionProvider: selectedKokoroExecutionProvider
            ),
            isModelDownloaded: { pack in
                downloadManager.isModelDownloaded(for: pack)
            }
        )
    }
}

private extension ReaderSpeechSettingsSection {
    var voicePicker: some View {
        List {
            Section {
                voiceRow(
                    id: "",
                    storedName: "",
                    title: "Automatic (best available)",
                    subtitle: automaticSubtitle
                )
            }

            Section {
                ForEach(sortedVoices, id: \.identifier) { voice in
                    voiceRow(
                        id: voice.identifier,
                        storedName: voice.name,
                        title: voice.name,
                        subtitle: voiceSubtitle(voice)
                    )
                }
            } header: {
                Text("Installed Voices")
            }
        }
        .formStyle(.grouped)
        .appThemedScroll()
        .appThemedRows()
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: updateVoices)
    }

    func voiceRow(id: String, storedName: String, title: String, subtitle: String) -> some View {
        Button {
            voiceID = id
            voiceName = storedName
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                }
                Spacer(minLength: 8)
                if voiceID == id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var automaticSubtitle: String {
        let language = Language(code: .bcp47(Locale.current.identifier))
        if let best = ReaderSpeechPreferences.bestVoice(for: language, from: voices) {
            return "Currently \(ReaderSpeechPreferences.displayName(for: best))"
        }
        return "Chooses the best installed voice for this work’s language"
    }

    func voiceSubtitle(_ voice: TTSVoice) -> String {
        let quality = ReaderSpeechPreferences.qualityLabel(for: voice.quality)
        let lang = voice.language.code.bcp47
        return "\(quality) · \(lang)"
    }

    var rateLabel: String {
        ReaderSpeechSettingsCopy.speedValueLabel(rate: rate)
    }

    var pitchLabel: String {
        ReaderSpeechSettingsCopy.pitchValueLabel(pitch: pitch)
    }
}

#endif
