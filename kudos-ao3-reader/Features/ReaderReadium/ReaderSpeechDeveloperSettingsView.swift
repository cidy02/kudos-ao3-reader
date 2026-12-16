#if os(iOS)
import SwiftUI

/// The knobs that measurement could not settle, exposed so they can be settled
/// by ear.
///
/// Everything here changes **real playback**, not the audition sample — a
/// control that only moved the preview would answer a question nobody asked.
///
/// When a change lands differs by control, and each section says so. Pauses
/// are read as a clip is assembled, so they reach the next clip not already
/// prefetched. Chunk sizes and the boundary toggles are consumed when the
/// chapter's utterance plan is built — once, before playback — so they apply
/// from the next chapter or after restarting Read Aloud.
///
/// Every default is the shipped constant, and the header says plainly when
/// anything has been moved — a listening report is worthless if it is unclear
/// which build it describes.
struct ReaderSpeechDeveloperSettingsView: View {
    @AppStorage(ReaderSpeechTuning.continuationPauseKey)
    private var continuationPause = ReaderSpeechTuning.defaultContinuationPause
    @AppStorage(ReaderSpeechTuning.linePauseKey)
    private var linePause = ReaderSpeechTuning.defaultLinePause
    @AppStorage(ReaderSpeechTuning.paragraphPauseKey)
    private var paragraphPause = ReaderSpeechTuning.defaultParagraphPause
    @AppStorage(ReaderSpeechTuning.scenePauseKey)
    private var scenePause = ReaderSpeechTuning.defaultScenePause
    @AppStorage(ReaderSpeechTuning.chapterPauseKey)
    private var chapterPause = ReaderSpeechTuning.defaultChapterPause

    @AppStorage(ReaderSpeechTuning.packMinKey)
    private var packMin = ReaderSpeechTuning.defaultPackMin
    @AppStorage(ReaderSpeechTuning.packMaxKey)
    private var packMax = ReaderSpeechTuning.defaultPackMax
    @AppStorage(ReaderSpeechTuning.splitThresholdKey)
    private var splitThreshold = ReaderSpeechTuning.defaultSplitThreshold

    @AppStorage(ReaderSpeechTuning.dialogueBarrierKey) private var dialogueBarrier = true
    @AppStorage(ReaderSpeechTuning.lineBreakPausesKey) private var lineBreakPauses = true

    /// Crashed launches inside Kokoro (ONNX)'s neural G2P under this app and
    /// iOS build; read on appear and after a reset.
    @State private var g2pStrikes = 0

    var body: some View {
        List {
            Section {
                Label(
                    "Kokoro uses all of these. Apple and Kokoro (ONNX) chunk by "
                        + "length, so they only ever produce the first three "
                        + "gaps — scene and chapter are Kokoro-only, as are "
                        + "chunk sizes and the boundary toggles.",
                    systemImage: "info.circle"
                )
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
                pause("Between chunks", $continuationPause,
                      note: "Mid-sentence split. Shipped 0.14s.")
                pause("Line break", $linePause,
                      note: "A <br> inside one paragraph. Shipped 0.22s — chosen "
                          + "only because it sits between the two around it.")
                pause("Paragraph", $paragraphPause, note: "Shipped 0.32s.")
                pause("Scene break", $scenePause, note: "Shipped 0.85s. Kokoro only.")
                pause("Chapter", $chapterPause, note: "Shipped 1.25s. Kokoro only.")
            } header: {
                Text("Pauses")
            } footer: {
                // Corrected after review: the original claim was wrong.
                Text("Pauses reach the next clip that has not been prepared "
                    + "yet — playback prefetches one ahead, so expect a "
                    + "sentence or two of delay.")
            }
            .appThemedRows()

            Section {
                // No "Target" control. `KokoroPhonemeBudget.preferredTarget`
                // exists but production packing never reads it — grouping is
                // driven by `preferredMax` and the orphan-tail merge by
                // `preferredMin`. A slider for it would move a number nothing
                // consults, which is worse than not offering it.
                phonemes("Minimum", $packMin, range: ReaderSpeechTuning.packRange)
                phonemes("Maximum", $packMax, range: ReaderSpeechTuning.packRange)
                phonemes("Split above", $splitThreshold, range: ReaderSpeechTuning.splitRange)
            } header: {
                Text("Chunk size")
            } footer: {
                // The reason this is a knob at all.
                Text("The voice pack is indexed by phoneme count, so chunk "
                    + "length selects the voice's prosodic character. Upstream "
                    + "calls 100–200 the sweet spot; Kokoro-FastAPI ships "
                    + "175–250. Estimates run about 15% high, so a target of "
                    + "175 lands near 152 real phonemes.")
            }
            .appThemedRows()

            Section {
                Toggle("Break at dialogue", isOn: $dialogueBarrier).accentFill()
                Toggle("Pause at line breaks", isOn: $lineBreakPauses).accentFill()
            } header: {
                Text("Boundaries")
            } footer: {
                Text("Kokoro only. Off restores the older behaviour of "
                    + "merging these into the surrounding prose. Chunking is "
                    + "decided for the whole chapter before playback starts, "
                    + "so these and the sizes above apply from the next "
                    + "chapter or after restarting Read Aloud — not "
                    + "mid-chapter.")
            }
            .appThemedRows()

            Section {
                Button("Re-enable neural G2P") {
                    KokoroOnnxG2PHealth.reset()
                    g2pStrikes = KokoroOnnxG2PHealth.strikes
                }
                .disabled(g2pStrikes == 0)
            } header: {
                Text("Kokoro (ONNX) word guessing")
            } footer: {
                Text(g2pFooter)
            }
            .appThemedRows()

            Section {
                Button("Reset to shipped defaults", role: .destructive) {
                    ReaderSpeechTuning.resetAll()
                }
            } footer: {
                Text(ReaderSpeechTuning.isModified
                    ? "Some values differ from the shipped defaults."
                    : "Everything matches the shipped defaults.")
            }
            .appThemedRows()
        }
        .appThemedScroll()
        .navigationTitle("Developer Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { g2pStrikes = KokoroOnnxG2PHealth.strikes }
        // Any write invalidates the cached snapshot the playback path reads.
        .onChange(of: continuationPause) { ReaderSpeechTuning.invalidate() }
        .onChange(of: linePause) { ReaderSpeechTuning.invalidate() }
        .onChange(of: paragraphPause) { ReaderSpeechTuning.invalidate() }
        .onChange(of: scenePause) { ReaderSpeechTuning.invalidate() }
        .onChange(of: chapterPause) { ReaderSpeechTuning.invalidate() }
        .onChange(of: packMin) { ReaderSpeechTuning.invalidate() }
        .onChange(of: packMax) { ReaderSpeechTuning.invalidate() }
        .onChange(of: splitThreshold) { ReaderSpeechTuning.invalidate() }
        .onChange(of: dialogueBarrier) { ReaderSpeechTuning.invalidate() }
        .onChange(of: lineBreakPauses) { ReaderSpeechTuning.invalidate() }
    }

    /// Kokoro (ONNX) guesses words no lexicon knows with a Core ML model and
    /// switches that off after two crashed launches inside it.
    private var g2pFooter: String {
        switch g2pStrikes {
        case 0:
            return "Neural G2P is on. It switches itself off after "
                + "\(KokoroOnnxG2PHealth.disableThreshold) crashes inside it "
                + "under the same app and iOS build."
        case ..<KokoroOnnxG2PHealth.disableThreshold:
            return "Neural G2P is on, with 1 crash recorded under this app "
                + "and iOS build. Re-enabling clears it."
        default:
            return "Neural G2P is off after \(g2pStrikes) crashes under this "
                + "app and iOS build, so words no lexicon knows are skipped. "
                + "Re-enabling applies the next time Read Aloud loads "
                + "Kokoro (ONNX); an app or iOS update also re-enables it."
        }
    }

    private func pause(
        _ title: String, _ value: Binding<Double>, note: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2fs", value.wrappedValue))
                    .foregroundStyle(.secondaryInk)
                    .monospacedDigit()
            }
            Slider(value: value, in: ReaderSpeechTuning.pauseRange, step: 0.01)
                .accessibilityLabel(title)
                .accessibilityValue(String(format: "%.2f seconds", value.wrappedValue))
                .accentFill()
            Text(note).font(.footnote).foregroundStyle(.secondaryInk)
        }
    }

    private func phonemes(
        _ title: String, _ value: Binding<Int>, range: ClosedRange<Double>
    ) -> some View {
        let proxy = Binding(
            get: { Double(value.wrappedValue) },
            set: { value.wrappedValue = Int($0.rounded()) }
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value.wrappedValue)")
                    .foregroundStyle(.secondaryInk)
                    .monospacedDigit()
            }
            Slider(value: proxy, in: range, step: 5)
                .accessibilityLabel(title)
                .accessibilityValue("\(value.wrappedValue) phonemes")
                .accentFill()
        }
    }
}
#endif
