import Testing
@testable import Kudos

struct SuggestedLanguagesTests {
    private func ids(_ preferred: [String], recent: String = "") -> [String] {
        SuggestedLanguages.rows(preferred: preferred, recent: recent).map(\.id)
    }

    @Test func deviceLanguagesComeFirstThenEnglish() {
        #expect(ids(["fr-CA", "de-DE"]) == ["fr", "de", "en"])
        #expect(ids(["en-US"]) == ["en"])
        #expect(ids(["xx-XX"]) == ["en"])
    }

    @Test func deviceCodesReachAO3sOwnIds() {
        #expect(ids(["pt-BR", "pt-PT", "zh-Hans-CN", "nb-NO"]) == ["ptBR", "ptPT", "zh", "no", "en"])
    }

    @Test func thePicksAlwaysFitInSixRows() {
        let device = ["fr", "de", "es", "it", "nl", "pl", "sv"]
        let rows = ids(device, recent: "ja,ko,ru")
        #expect(rows == ["fr", "de", "en", "ja", "ko", "ru"])
    }

    @Test func theStoredPicksAreNewestFirstThreeAtMost() {
        var stored = ""
        for id in ["fr", "ja", "ko", "fr", "ru"] {
            stored = SuggestedLanguages.recording(.init(id: id), in: stored)
        }
        #expect(stored == "ru,fr,ko")
        #expect(SuggestedLanguages.recording(.any, in: stored) == stored)
    }
}
