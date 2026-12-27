#if os(iOS)
import Foundation
import ReadiumNavigator
import ReadiumShared
import Testing
@testable import Kudos

@Suite("Reader speech preferences")
struct ReaderSpeechPreferencesTests {
    @Test func cleanUtteranceTextCollapsesWhitespaceAndSoftHyphens() {
        let raw = "Hello\u{00A0}world.\n\nNext\u{00AD}line   here."
        let cleaned = ReaderSpeechPreferences.cleanUtteranceText(raw)
        #expect(cleaned == "Hello world. Nextline here.")
    }

    @Test func cleanUtteranceTextTrimsEdges() {
        #expect(ReaderSpeechPreferences.cleanUtteranceText("  hi  ") == "hi")
    }

    @Test func resolvedVoiceIdentifierKeepsStoredPreferenceWhenPresent() {
        let voices = [
            makeVoice(id: "a", name: "A", language: "en-US", quality: .medium),
            makeVoice(id: "b", name: "B", language: "en-US", quality: .higher),
        ]
        let resolved = ReaderSpeechPreferences.resolvedVoiceIdentifier(
            preferredID: "a",
            language: Language(code: .bcp47("en")),
            voices: voices
        )
        #expect(resolved == "a")
    }

    /// An HTML copy knows its language. An English voice would only spell French out.
    @Test func aWorkInAKnownLanguageGetsAVoiceThatSpeaksIt() {
        let english = makeVoice(id: "en", name: "E", language: "en-GB", quality: .higher)
        let french = makeVoice(id: "fr", name: "F", language: "fr-CA", quality: .low)
        func voice(_ language: String, _ voices: [TTSVoice]) -> String? {
            ReaderSpeechPreferences.resolvedVoiceIdentifier(
                preferredID: "en", language: Language(code: .bcp47(language)), voices: voices, onlyInLanguage: true
            )
        }
        #expect(voice("fr", [english, french]) == "fr")
        #expect(voice("en-US", [english, french]) == "en")
        // Nothing on the phone speaks it: the one that was picked is better than silence.
        #expect(voice("fr", [english]) == "en")
    }

    @Test func resolvedVoiceIdentifierPicksBestWhenPreferenceMissing() {
        let voices = [
            makeVoice(id: "compact", name: "Compact", language: "en-US", quality: .low),
            makeVoice(id: "premium", name: "Premium", language: "en-US", quality: .higher),
            makeVoice(id: "fr", name: "French", language: "fr-FR", quality: .higher),
        ]
        let resolved = ReaderSpeechPreferences.resolvedVoiceIdentifier(
            preferredID: "",
            language: Language(code: .bcp47("en")),
            voices: voices
        )
        #expect(resolved == "premium")
    }

    @Test func resolvedVoiceIdentifierFallsBackWhenStoredVoiceGone() {
        let voices = [
            makeVoice(id: "only", name: "Only", language: "en-GB", quality: .high),
        ]
        let resolved = ReaderSpeechPreferences.resolvedVoiceIdentifier(
            preferredID: "deleted-voice",
            language: Language(code: .bcp47("en")),
            voices: voices
        )
        #expect(resolved == "only")
    }

    @Test func bestVoicePrefersMatchingLanguage() {
        let voices = [
            makeVoice(id: "en", name: "English", language: "en-US", quality: .medium),
            makeVoice(id: "de", name: "German", language: "de-DE", quality: .higher),
        ]
        let best = ReaderSpeechPreferences.bestVoice(
            for: Language(code: .bcp47("de")),
            from: voices
        )
        #expect(best?.identifier == "de")
    }

    private func makeVoice(
        id: String,
        name: String,
        language: String,
        quality: TTSVoice.Quality
    ) -> TTSVoice {
        TTSVoice(
            identifier: id,
            language: Language(code: .bcp47(language)),
            name: name,
            gender: .unspecified,
            quality: quality
        )
    }
}
#endif
