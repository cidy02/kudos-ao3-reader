#if os(iOS)
import Foundation
import ReadiumNavigator
import ReadiumShared

/// The Kokoro voices actually present in the installed pack.
///
/// A voice pack is a flat `[510, 256]` fp32 style-vector blob and is **not**
/// precision-dependent — fp16 vs int8 describes the model weights, not these
/// vectors. The fp16 Core ML pack and the ONNX Runtime pack carry the very
/// same Kokoro v1.0 `.bin` files (see `Scripts/pack-kokoro-ane-github-release.sh`
/// and `Scripts/pack-kokoro-onnx-github-release.sh`).
///
/// Reading the directory rather than hard-coding a list means republishing the
/// pack with more voices needs no app change.
nonisolated enum KokoroVoiceCatalog: Sendable {
    /// Kokoro encodes locale and gender in the identifier: first letter is the
    /// language (`a` American, `b` British), second is the gender.
    static func voice(forIdentifier id: String) -> TTSVoice? {
        let parts = id.split(separator: "_", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].count == 2, !parts[1].isEmpty else { return nil }
        let prefix = Array(parts[0])
        let region: String
        switch prefix[0] {
        case "a": region = "en-US"
        case "b": region = "en-GB"
        default: return nil
        }
        let gender: TTSVoice.Gender
        switch prefix[1] {
        case "f": gender = .female
        case "m": gender = .male
        default: return nil
        }
        return TTSVoice(
            identifier: id,
            language: Language(code: .bcp47(region)),
            name: parts[1].prefix(1).uppercased() + parts[1].dropFirst(),
            gender: gender,
            quality: .higher
        )
    }

    /// Voices found in the installed pack, sorted by identifier so the picker
    /// groups American before British and female before male.
    static func installedVoices(
        in directory: URL = KokoroAneAvailability.packVoicesDirectory
    ) -> [TTSVoice] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { $0.hasSuffix(".bin") }
            .map { String($0.dropLast(".bin".count)) }
            .sorted()
            .compactMap(voice(forIdentifier:))
    }

    /// Kokoro v0.19 speaker numbers the removed sherpa-onnx engine stored as
    /// the voice preference, in speaker order, mapped to the v1.0 voice of the
    /// same name. Speaker 0 ("Default", a v0.19 blend) maps to the v1.0 default.
    static let legacySherpaSpeakerIdentifiers = [
        "af_heart", "af_bella", "af_nicole", "af_sarah", "af_sky",
        "am_adam", "am_michael", "bf_emma", "bf_isabella", "bm_george", "bm_lewis"
    ]

    /// The v1.0 identifier for a stored sherpa-onnx speaker number, or nil when
    /// `id` is not one (an Apple voice, a Kokoro name, empty).
    static func identifier(forLegacySherpaSpeakerID id: String) -> String? {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }),
              let index = Int(id),
              legacySherpaSpeakerIdentifiers.indices.contains(index)
        else {
            return nil
        }
        return legacySherpaSpeakerIdentifiers[index]
    }

    /// Preferred default when the pack has it, else the first voice present.
    static func defaultIdentifier(among voices: [TTSVoice]) -> String {
        voices.contains { $0.identifier == "af_heart" }
            ? "af_heart"
            : voices.first?.identifier ?? "af_heart"
    }
}
#endif
