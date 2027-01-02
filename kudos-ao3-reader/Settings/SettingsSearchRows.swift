import Foundation

/// A row on a Settings page, by the label written on screen, with the plain words a
/// reader might type instead.
struct SettingsSearchRow: Equatable {
    let label: String
    var synonyms: [String] = []

    var searchText: String {
        ([label] + synonyms).joined(separator: " ")
    }
}

extension SettingsRoute {
    /// Every control on the page, in page order, so the search can find a switch and
    /// not only the page that holds it.
    var searchRows: [SettingsSearchRow] {
        switch self {
        case .appearance: Self.appearanceRows
        case .font: [
            SettingsSearchRow(label: "Reading fonts", synonyms: ["typeface"]),
            SettingsSearchRow(label: "Add Font…", synonyms: ["custom font", "import font"])
        ]
        case .reader: Self.readerRows
        case .listening: Self.listeningRows
        case .downloads: [
            SettingsSearchRow(label: "Download on subscribe", synonyms: ["offline"]),
            SettingsSearchRow(label: "Keep works you read", synonyms: ["offline", "space"]),
            SettingsSearchRow(label: "Preserve series"),
            SettingsSearchRow(label: "Show zero counts", synonyms: ["stats"]),
            SettingsSearchRow(label: "Confirm before deleting", synonyms: ["delete"]),
            SettingsSearchRow(label: "Check Availability")
        ]
        case .preservation: [
            SettingsSearchRow(label: "Check what’s still on AO3", synonyms: ["availability", "missing"])
        ]
        case .readingQueues: [
            SettingsSearchRow(label: "Queue Storage", synonyms: ["space"]),
            SettingsSearchRow(label: "Auto-preserve small series", synonyms: ["download"]),
            SettingsSearchRow(label: "Series limit"),
            SettingsSearchRow(label: "Add Saved Works to Want to Read")
        ]
        case .library: [
            SettingsSearchRow(label: "Edit Shelves", synonyms: ["reorder", "arrange"]),
            SettingsSearchRow(label: "Work Symbols", synonyms: ["rating", "warnings"]),
            SettingsSearchRow(label: "Keep deleted works for", synonyms: ["recently deleted", "restore", "trash"]),
            SettingsSearchRow(label: "Confirm before deleting", synonyms: ["delete"]),
            SettingsSearchRow(label: "Show zero counts", synonyms: ["stats"]),
            SettingsSearchRow(label: "Check saved series weekly", synonyms: ["updates"])
        ]
        case .backup: [
            SettingsSearchRow(label: "Export Backup…", synonyms: ["new phone", "move", "save"]),
            SettingsSearchRow(label: "Import Backup…", synonyms: ["new phone", "restore"])
        ]
        case .syncFolder: [
            SettingsSearchRow(label: "Choose Sync Folder", synonyms: ["icloud", "new phone"]),
            SettingsSearchRow(label: "Auto Sync", synonyms: ["icloud"]),
            SettingsSearchRow(label: "Sync Now"),
            SettingsSearchRow(label: "Sync Details"),
            SettingsSearchRow(label: "Change Folder"),
            SettingsSearchRow(label: "Add a Device…", synonyms: ["pair", "new phone"])
        ]
        case .importFiles: [
            SettingsSearchRow(label: "Import Files…", synonyms: ["epub", "html", "document"])
        ]
        case .account: [
            SettingsSearchRow(label: "Log In to AO3…", synonyms: ["sign in", "login"]),
            SettingsSearchRow(label: "Log Out", synonyms: ["sign out", "logout", "log out"]),
            SettingsSearchRow(label: "AO3 Preferences")
        ]
        case .privacySettings: Self.privacyRows
        case .about: [
            SettingsSearchRow(label: "What's New", synonyms: ["version", "changes"]),
            SettingsSearchRow(label: "Help & Feedback", synonyms: ["support"]),
            SettingsSearchRow(label: "Source on GitHub", synonyms: ["code"]),
            SettingsSearchRow(label: "Licence", synonyms: ["license"]),
            SettingsSearchRow(label: "Open-Source Components"),
            SettingsSearchRow(label: "Legal Notices")
        ]
        case .privacy: []
        }
    }

    private static var appearanceRows: [SettingsSearchRow] {
        var rows = [
            SettingsSearchRow(label: "Theme", synonyms: ["dark", "light", "sepia", "oled"]),
            SettingsSearchRow(label: "Match app and reader theme")
        ]
        #if os(iOS)
        rows.append(SettingsSearchRow(label: "Reader Text Size", synonyms: ["text size", "font size", "bigger text"]))
        rows.append(SettingsSearchRow(
            label: "Customize Theme",
            synonyms: ["spacing", "line spacing", "margins", "bold text", "justify text", "background"]
        ))
        #endif
        rows += [
            SettingsSearchRow(label: "Accent colour", synonyms: ["accent color"]),
            SettingsSearchRow(label: "Work Symbols", synonyms: ["rating", "warnings"]),
            SettingsSearchRow(
                label: "Use art from the work when there is some", synonyms: ["pictures", "images", "covers"]
            ),
            SettingsSearchRow(label: "Update Covers", synonyms: ["pictures", "images", "art"])
        ]
        return rows
    }

    private static var readerRows: [SettingsSearchRow] {
        var rows = [
            SettingsSearchRow(label: "Layout", synonyms: ["paged", "scrolled", "reading mode"])
        ]
        #if os(iOS)
        rows += [
            SettingsSearchRow(label: "Page Turn", synonyms: ["animation"]),
            SettingsSearchRow(label: "Card at chapter ends")
        ]
        #endif
        rows.append(SettingsSearchRow(label: "Two-page spread"))
        #if os(iOS)
        rows += [
            SettingsSearchRow(label: "Spacing · Margins", synonyms: ["spacing", "margins", "line spacing"]),
            SettingsSearchRow(label: "Justify text"),
            SettingsSearchRow(label: "Bold text"),
            SettingsSearchRow(label: "Keep screen awake", synonyms: ["sleep"])
        ]
        #endif
        return rows
    }

    private static var listeningRows: [SettingsSearchRow] {
        #if os(iOS)
        [
            SettingsSearchRow(label: "Voice", synonyms: ["read aloud"]),
            SettingsSearchRow(label: "Installed voices"),
            SettingsSearchRow(label: "Speed"),
            SettingsSearchRow(label: "Pitch"),
            SettingsSearchRow(label: "Read author's notes"),
            SettingsSearchRow(label: "Corrections", synonyms: ["pronunciation"]),
            SettingsSearchRow(label: "Words it guessed at", synonyms: ["pronunciation"]),
            SettingsSearchRow(label: "Kokoro voice pack", synonyms: ["download voice"]),
            SettingsSearchRow(label: "Reset Read Aloud")
        ]
        #else
        []
        #endif
    }

    private static var privacyRows: [SettingsSearchRow] {
        [
            SettingsSearchRow(label: "Hide mature content", synonyms: ["explicit", "adult"]),
            SettingsSearchRow(label: "How to hide", synonyms: ["blur"]),
            SettingsSearchRow(
                label: SystemPrivacyBoardCopy.authenticationTitle, synonyms: ["lock", "password", "biometric"]
            ),
            SettingsSearchRow(label: "Browse cache", synonyms: ["clear cache"]),
            SettingsSearchRow(label: "Reading history", synonyms: ["clear history"]),
            SettingsSearchRow(label: "Reading positions", synonyms: ["clear"]),
            SettingsSearchRow(label: "Downloads of finished works", synonyms: ["clear", "free up space"]),
            SettingsSearchRow(label: "Privacy and Local Data", synonyms: ["storage"])
        ]
    }
}
