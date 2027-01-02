import Testing
@testable import Kudos

/// Settings search finds controls, not only pages: every typed word must be found, and a
/// page found through one of its rows names that row.
@MainActor
struct SettingsControlSearchTests {
    private func hits(_ query: String) -> [SettingsRoute: String] {
        var result: [SettingsRoute: String] = [:]
        for section in SettingsHubFilter.sections(matching: query, valueFor: { _ in "" }) {
            for route in section.routes {
                result[route] = section.matchedRows[route] ?? ""
            }
        }
        return result
    }

    @Test func plainWordsFindAControlSomewhere() {
        let words = [
            "log out", "sign out", "cache", "clear", "history", "spacing", "margins", "bold",
            "text size", "pictures", "new phone", "restore"
        ]
        for word in words {
            #expect(!hits(word).isEmpty, "nothing found for \(word)")
        }
    }

    @Test func aHitNamesTheRowThatMatched() {
        #expect(hits("log out")[.account] == "Log Out")
        #expect(hits("sign out")[.account] == "Log Out")
        #expect(hits("cache")[.privacySettings] == "Browse cache")
        #expect(hits("text size")[.appearance] == "Reader Text Size")
        #expect(hits("new phone")[.backup] == "Export Backup…")
        #expect(hits("restore")[.backup] == "Import Backup…")
        #expect(hits("zero counts")[.library] == "Show zero counts")
        #if os(iOS)
        #expect(hits("bold text")[.appearance] == "Customize Theme")
        #endif
    }

    @Test func everyWordHasToBeFound() {
        #expect(hits("confirm deleting")[.library] == "Confirm before deleting")
        #expect(hits("confirm xylophone").isEmpty)
    }

    @Test func aPageFoundByItsOwnNameNamesNoRow() {
        #expect(hits("appearance")[.appearance] == "")
        #expect(hits("font")[.font] == "")
    }
}
