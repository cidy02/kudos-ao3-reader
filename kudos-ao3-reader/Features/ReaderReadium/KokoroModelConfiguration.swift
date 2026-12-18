#if os(iOS)
import Foundation

/// The two Kokoro-82M **v1.0** ONNX models `OnnxKokoroTTSService` can run.
///
/// Both are fed Misaki IPA from FluidAudio's English frontend (Misaki lexicon
/// plus a BART G2P model) — no eSpeak anywhere. Int8 is one zip that also
/// carries the voices, the token table, the lexicon and the G2P model; FP32
/// downloads only the official `kokoro-v1.0.onnx` and copies those support
/// files from the installed Int8 pack.
nonisolated enum KokoroModelPack: String, CaseIterable, Sendable {
    case int8V10 = "int8-v1.0"
    case fp32V10 = "fp32-v1.0"

    static let defaultPack: Self = .int8V10

    /// Top-level folder inside the Int8 zip (`Scripts/pack-kokoro-onnx-github-release.sh`).
    static let archiveRootDirectoryName = "kokoro-onnx-v1_0"

    /// Directories the removed sherpa-onnx (Kokoro v0.19 + eSpeak) packs
    /// unpacked into under `TTS_Models`. Deleted on launch; see
    /// `TTSDownloadManager.removeLegacySherpaPacks(in:)`.
    static let legacySherpaDirectoryNames = ["kokoro-int8-en-v0_19", "kokoro-en-v0_19"]

    var displayName: String {
        switch self {
        case .int8V10: "Efficient (Int8)"
        case .fp32V10: "Full precision (FP32)"
        }
    }

    var modelDirectoryName: String {
        switch self {
        case .int8V10: Self.archiveRootDirectoryName
        case .fp32V10: "kokoro-onnx-v1_0-fp32"
        }
    }

    var modelFileName: String {
        switch self {
        case .int8V10: "kokoro-v1.0.int8.onnx"
        case .fp32V10: "kokoro-v1.0.onnx"
        }
    }

    var requiredFileNames: [String] {
        KokoroRuntimeFingerprint.rootFileNames(modelFileName: modelFileName)
    }

    /// FP32 reuses the Int8 pack's voices, token table, lexicon and G2P
    /// model rather than shipping them twice.
    var requiresInt8SupportFiles: Bool {
        self == .fp32V10
    }

    /// Int8: this repo's GitHub release, built by
    /// `Scripts/pack-kokoro-onnx-github-release.sh` (deterministic, so the
    /// script reproduces `expectedArchiveSHA256` byte for byte). FP32: the
    /// official export in thewh1teagle/kokoro-onnx's `model-files-v1.0`
    /// GitHub release. Neither is Hugging Face.
    var downloadURL: URL {
        switch self {
        case .int8V10:
            URL(string: "https://github.com/cidy02/kudos-ao3-reader/releases/download/"
                + "kokoro-onnx-v1_0-1/kokoro-onnx-v1_0-int8.zip")!
        case .fp32V10:
            URL(string: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/"
                + "model-files-v1.0/kokoro-v1.0.onnx")!
        }
    }

    /// Download size shown before the user agrees to it.
    var downloadByteCount: Int64 {
        switch self {
        case .int8V10:
            119_019_524
        case .fp32V10:
            expectedModelByteCount
        }
    }

    var expectedModelByteCount: Int64 {
        switch self {
        case .int8V10:
            0
        case .fp32V10:
            325_532_387
        }
    }

    var expectedModelSHA256: String {
        switch self {
        case .int8V10:
            ""
        case .fp32V10:
            "7d5df8ecf7d4b1878015a32686053fd0eebe2bc377234608764cc0ef3636a6c5"
        }
    }

    /// The Int8 zip is verified before extraction. FP32 verifies the
    /// single model file with `expectedModelSHA256` instead.
    var expectedArchiveSHA256: String? {
        switch self {
        case .int8V10:
            "537b8151af354dce25fc17dbace1f101e33c58f8a588128877ff4740dd6b6b93"
        case .fp32V10:
            nil
        }
    }

    var reservedInstallBytes: Int64 {
        switch self {
        case .int8V10:
            // The zip, its mapped extraction staged beside it, and slack.
            300_000_000
        case .fp32V10:
            KokoroFP32Installer.reservedInstallBytes(modelByteCount: expectedModelByteCount)
        }
    }

    /// FP32 remains ineligible for playback until the assembled runtime has
    /// been fingerprinted and this marker written locally.
    var validationMarkerFileName: String? {
        switch self {
        case .int8V10:
            nil
        case .fp32V10:
            ".kudos-kokoro-fp32-v1_0-verified"
        }
    }

    /// SHA-256 of the assembled runtime: `kokoro-v1.0.onnx`, the root
    /// support files in `KokoroRuntimeFingerprint.rootSupportFileNames`
    /// order, then every regular file of the support directories in sorted
    /// relative-path order. NOTICE/LICENSE are excluded.
    var expectedRuntimeContentSHA256: String? {
        switch self {
        case .int8V10:
            nil
        case .fp32V10:
            "8253e9be78fd0f8b5cdf361321ad588093d18768f8e7c6268e850f801f5223c0"
        }
    }

    var validationMarkerContents: String? {
        guard let expectedRuntimeContentSHA256 else { return nil }
        return """
        kudos-kokoro-pack=fp32-v1.0
        model-sha256=\(expectedModelSHA256)
        runtime-content-sha256=\(expectedRuntimeContentSHA256)
        source=github:thewh1teagle/kokoro-onnx@model-files-v1.0
        """
    }

    /// Unknown values use the default. The removed sherpa-onnx v0.19 values
    /// map to the same precision on v1.0, so an FP32 choice survives the
    /// engine change.
    static func resolving(_ rawValue: String?) -> Self {
        if rawValue == "fp32-v0.19" { return .fp32V10 }
        if rawValue == "int8-v0.19" { return .int8V10 }
        guard let rawValue, let pack = Self(rawValue: rawValue) else {
            return defaultPack
        }
        return pack
    }
}

/// Requests the ONNX Runtime execution provider for `OnnxKokoroTTSService`.
/// Core ML is an experiment: ORT may still use CPU/GPU for unsupported graph
/// segments, so it must not be represented as a guaranteed Neural Engine mode.
nonisolated enum KokoroExecutionProvider: String, CaseIterable, Sendable {
    case cpu
    case coreML = "coreml"

    static let defaultProvider: Self = .cpu

    var displayName: String {
        switch self {
        case .cpu: "CPU"
        case .coreML: "Core ML (Experimental)"
        }
    }

    /// Asks ONNX Runtime for its Core ML execution provider.
    var usesCoreML: Bool { self == .coreML }

    static func resolving(_ rawValue: String?) -> Self {
        guard let rawValue, let provider = Self(rawValue: rawValue) else {
            return defaultProvider
        }
        return provider
    }
}

/// The complete choice that determines how a Kokoro service is constructed.
/// It is Equatable so a changed model or provider replaces a retained service
/// before the next utterance.
nonisolated struct KokoroRuntimeConfiguration: Equatable, Sendable {
    let modelPack: KokoroModelPack
    let executionProvider: KokoroExecutionProvider

    /// FP32 keeps its selected preference while unavailable, but the reader
    /// only constructs a Kokoro service for a verified FP32 pack or a usable
    /// Int8 fallback. `nil` leaves engine selection on Apple TTS.
    static func resolved(
        requested: Self,
        isModelDownloaded: (KokoroModelPack) -> Bool
    ) -> Self? {
        if isModelDownloaded(requested.modelPack) {
            return requested
        }

        let int8Fallback = Self(
            modelPack: .int8V10,
            executionProvider: requested.executionProvider
        )
        return isModelDownloaded(int8Fallback.modelPack) ? int8Fallback : nil
    }

    static func needsEngineReplacement(
        currentKind: ReaderTTSEngineKind?,
        currentConfiguration: Self?,
        requestedKind: ReaderTTSEngineKind,
        requestedConfiguration: Self?
    ) -> Bool {
        currentKind != requestedKind || currentConfiguration != requestedConfiguration
    }
}

/// Which Kokoro engine runs, decided in one place for playback
/// (`ReaderSpeechController`) and Settings (`ReaderSpeechSettingsSection`), so
/// the two can never disagree.
///
/// Core ML runs only on its OS line (iOS 27+) with its pack installed and not
/// abandoned after repeated crashes. Otherwise an installed ONNX Runtime pack
/// runs, on any OS line. Settings offers the ONNX packs (Int8, FP32, the
/// compute choice and the ONNX voice list) whenever Core ML is not the line
/// this device uses, which includes iOS 27+ once Core ML is abandoned, so a
/// device that cannot run Core ML always has a neural download to choose.
nonisolated enum KokoroEngineChoice: Equatable, Sendable {
    case coreML
    case onnx(KokoroRuntimeConfiguration)
    case unavailable

    /// Core ML is the engine family for this device: its OS line, not abandoned.
    /// Settings shows the Core ML pack when true and the ONNX packs when false.
    static func usesCoreMLLine(supportsCoreML: Bool, hasAbandonedCoreML: Bool) -> Bool {
        supportsCoreML && !hasAbandonedCoreML
    }

    static func resolve(
        supportsCoreML: Bool,
        hasAbandonedCoreML: Bool,
        isCoreMLPackInstalled: Bool,
        onnxConfiguration: KokoroRuntimeConfiguration?
    ) -> Self {
        if usesCoreMLLine(supportsCoreML: supportsCoreML, hasAbandonedCoreML: hasAbandonedCoreML),
           isCoreMLPackInstalled {
            return .coreML
        }
        if let onnxConfiguration { return .onnx(onnxConfiguration) }
        return .unavailable
    }

    /// The live inputs: this OS, the Core ML pack marker and crash record, and
    /// the requested ONNX configuration resolved against what is installed.
    static func current(
        requested: KokoroRuntimeConfiguration,
        isModelDownloaded: (KokoroModelPack) -> Bool
    ) -> Self {
        resolve(
            supportsCoreML: KokoroAnePlayback.supportsCoreML(),
            hasAbandonedCoreML: KokoroAneHealth.hasAbandonedCoreML,
            isCoreMLPackInstalled: KokoroAneAvailability.isUsableForPlayback,
            onnxConfiguration: KokoroRuntimeConfiguration.resolved(
                requested: requested,
                isModelDownloaded: isModelDownloaded
            )
        )
    }

    static var currentUsesCoreMLLine: Bool {
        usesCoreMLLine(
            supportsCoreML: KokoroAnePlayback.supportsCoreML(),
            hasAbandonedCoreML: KokoroAneHealth.hasAbandonedCoreML
        )
    }

    var isAvailable: Bool { self != .unavailable }

    var onnxConfiguration: KokoroRuntimeConfiguration? {
        if case .onnx(let configuration) = self { return configuration }
        return nil
    }
}
#endif
