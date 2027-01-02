import Foundation
import SwiftUI

/// Pushable destinations owned by the Settings surface: the pages the hub
/// (`SettingsHubView`, artboard 1ab) pushes, plus Privacy and local data (1ac).
/// Registered by whichever host pushes Settings as a screen (currently
/// `AccountView`, through `SettingsDestination`) — the reader's quick Display
/// sheet constructs `ReaderOptionsForm` and never links here.
enum SettingsRoute: Hashable, CaseIterable {
    // Reading
    case appearance, font, reader, listening
    // Downloads & Storage
    case downloads, preservation, readingQueues
    // Library & Sync
    case library, backup, syncFolder, importFiles
    // Account & Privacy
    case account, privacySettings
    // About
    case about
    /// Privacy and local data (1ac). The one route that predates the hub; it is
    /// pushed from the Privacy page rather than from a hub row.
    case privacy

    /// The hub row's label (board `Settings`).
    var title: String {
        switch self {
        case .appearance: "Appearance"
        case .font: "Font"
        case .reader: "Reader"
        case .listening: "Listening"
        case .downloads: "Downloads"
        case .preservation: "Preservation"
        case .readingQueues: "Reading Queues"
        case .library: "Library"
        case .backup: "Backup"
        case .syncFolder: "Sync Folder"
        case .importFiles: "Import"
        case .account: "AO3 Account"
        case .privacySettings: "Privacy"
        case .about: "About Kudos"
        case .privacy: "Privacy and Local Data"
        }
    }

    /// The pushed page's navigation title (e.g. `Downloads` hub row pushes `Storage`).
    var pageTitle: String {
        switch self {
        case .downloads: "Storage"
        case .about: "About"
        default: title
        }
    }

    /// Coloured icon tile SF Symbol name (board `Settings`, rule I-7).
    var iconTileSystemImage: String {
        switch self {
        case .appearance: "circle.lefthalf.filled"
        case .font: "textformat"
        case .reader: "book"
        case .listening: "speaker.wave.2.fill"
        case .downloads: "arrow.down.to.line"
        case .preservation: "shield"
        case .readingQueues: "list.bullet"
        case .library: "books.vertical"
        case .backup: "arrow.up.to.line"
        case .syncFolder: "cloud"
        case .importFiles: "arrow.down.doc"
        case .account: "person"
        case .privacySettings: "eye"
        case .about: "info.circle"
        case .privacy: "shield"
        }
    }

    /// Background colour hex for the 29 pt Settings tile (spec board 47).
    var iconTileHex: String {
        switch self {
        case .appearance: "#5856D6"
        case .font: "#8E8E93"
        case .reader: "#FF9500"
        case .listening: "#FF2D55"
        case .downloads: "#821019"
        case .preservation: "#30B0C7"
        case .readingQueues: "#007AFF"
        case .library: "#A2845E"
        case .backup: "#64D2FF"
        case .syncFolder: "#007AFF"
        case .importFiles: "#AF52DE"
        case .account: "#821019"
        case .privacySettings: "#3A3A3C"
        case .about: "#8E8E93"
        case .privacy: "#3A3A3C"
        }
    }

    /// Resolves the tile color, taking dynamic app red accent for account and downloads.
    func iconTileColor(accent: Color? = nil) -> Color {
        if (self == .downloads || self == .account), let accent {
            return accent
        }
        return Color(hex: iconTileHex) ?? .gray
    }

    /// Checks if this route matches a search query against its title, page title, current
    /// value, keywords or the rows on its page.
    func matches(query: String, currentValue: String) -> Bool {
        searchMatch(query: query, currentValue: currentValue) != nil
    }

    /// What `query` found on this page, or nil. Every typed word must be found; a page
    /// found only through one of its rows names that row.
    func searchMatch(query: String, currentValue: String) -> SettingsSearchMatch? {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return SettingsSearchMatch() }
        let page = "\(title) \(pageTitle)"
        if words.allSatisfy({ page.localizedStandardContains($0) }) { return SettingsSearchMatch() }
        let row = searchRows.first { row in
            let own = row.searchText
            return words.contains { own.localizedStandardContains($0) }
                && words.allSatisfy { own.localizedStandardContains($0) || page.localizedStandardContains($0) }
        }
        if let row { return SettingsSearchMatch(row: row.label) }
        return matchesPage(query: query, currentValue: currentValue) ? SettingsSearchMatch() : nil
    }

    private func matchesPage(query: String, currentValue: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.localizedCaseInsensitiveContains(trimmed)
            || pageTitle.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        if !currentValue.isEmpty && currentValue.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        return searchKeywords.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    private var searchKeywords: [String] {
        switch self {
        case .appearance: ["theme", "dark", "light", "sepia", "oled", "accent", "color", "colour", "mode",
                           "symbols", "rating", "warnings", "list", "cover", "covers", "art"]
        case .font: ["typeface", "serif", "sans", "size", "custom font", "text", "reading fonts"]
        case .reader: ["paged", "scrolled", "spread", "awake", "page jump", "reading"]
        case .listening: ["tts", "speech", "voice", "kokoro", "audio", "read aloud", "speed", "pitch", "pronunciation"]
        case .downloads: ["downloads", "offline", "storage", "keep", "subscribe", "space", "disk",
                          "epubs", "preserve series", "availability"]
        case .preservation: ["availability", "archive", "check", "missing", "works", "still on ao3"]
        case .readingQueues: ["queue", "order", "auto-preserve", "series"]
        case .library: ["delete", "confirm", "zero counts", "stats", "shelves", "edit shelves",
                        "symbols", "recently deleted", "90 days", "series", "weekly", "check"]
        case .backup: ["export", "import", "archive", "kudosbackup", "restore"]
        case .syncFolder: ["sync", "icloud", "folder", "devices", "tombstone", "pair"]
        case .importFiles: ["epub", "files", "document", "html", "txt", "import"]
        case .account: ["ao3", "login", "sign in", "username", "session", "password", "preferences", "logged in"]
        case .privacySettings: ["mature", "explicit", "blur", "hide", "face id", "biometric", "lock"]
        case .about: ["version", "kudos", "bug", "report", "feedback", "license", "source", "github"]
        case .privacy: ["local data", "clear cache", "history", "positions"]
        }
    }

    /// The hub's groups in board `Settings` order.
    /// The hub draws from this table, so a test that reads it reads the page.
    ///
    /// Listening is iOS only — its section is the Readium read-aloud player's,
    /// which macOS does not have.
    static let hubGroups: [SettingsHubGroup] = {
        var reading: [SettingsRoute] = [.appearance, .font, .reader]
        #if os(iOS)
        reading.append(.listening)
        #endif
        return [
            SettingsHubGroup(title: "Reading", routes: reading),
            SettingsHubGroup(title: "Downloads & storage", routes: [.downloads, .preservation, .readingQueues]),
            SettingsHubGroup(title: "Library & sync", routes: [.library, .backup, .syncFolder, .importFiles]),
            SettingsHubGroup(title: "Account & privacy", routes: [.account, .privacySettings]),
            SettingsHubGroup(title: "About", routes: [.about])
        ]
    }()
}

/// A page found by the Settings search. `row` is the control that matched, shown in grey
/// under the page's name; nil when the page itself matched.
struct SettingsSearchMatch: Equatable {
    var row: String?
}

struct SettingsHubGroup: Identifiable {
    let title: String
    let routes: [SettingsRoute]

    var id: String { title }
}

/// Everything the hub's value column reads. The hub fills it from its stored
/// settings; `SettingsHubValue.row` picks each row's input from it, so which row
/// reads what is pure and pinned by the tests.
struct SettingsHubInputs {
    var appTheme: ReaderTheme
    var readerTheme: ReaderTheme
    var themesMatched: Bool
    var fontName: String
    var readingMode: ReadingMode
    var downloadOnSubscribe: Bool
    var keepsWorksYouRead = false
    var autoPreserveSeries: Bool
    var seriesLimit: Int
    var hidesMature: Bool
    var matureMode: MaturePrivacyMode
    var folderSync: FolderSyncSnapshot
    var auth: AO3AuthStatus
    var speechEngineID: String = ""
    var speechVoiceID: String = ""
    var speechVoiceName: String = ""
}

/// The value each hub row shows on its right ("Appearance · Dark"). One rule per
/// row family, pure so the tests can pin them.
enum SettingsHubValue {
    static func row(_ route: SettingsRoute, _ inputs: SettingsHubInputs) -> String {
        switch route {
        case .appearance: theme(app: inputs.appTheme, reader: inputs.readerTheme, matched: inputs.themesMatched)
        case .font: inputs.fontName
        case .reader: inputs.readingMode.title
        case .listening:
            listening(
                engineID: inputs.speechEngineID,
                voiceID: inputs.speechVoiceID,
                voiceName: inputs.speechVoiceName
            )
        case .downloads: downloads(onSubscribe: inputs.downloadOnSubscribe, keepsWorksYouRead: inputs.keepsWorksYouRead)
        case .readingQueues: readingQueues(autoPreserve: inputs.autoPreserveSeries, seriesLimit: inputs.seriesLimit)
        case .syncFolder: syncFolder(inputs.folderSync)
        case .account: account(inputs.auth)
        case .privacySettings: privacy(hidesMature: inputs.hidesMature, mode: inputs.matureMode)
        case .about: aboutVersion(Changelog.currentVersion)
        case .preservation, .library, .backup, .importFiles, .privacy: ""
        }
    }

    static func aboutVersion(_ version: String) -> String {
        "Version \(version)"
    }

    static func listening(engineID: String, voiceID: String, voiceName: String) -> String {
        ReaderSpeechPreferences.listeningSummary(
            engineID: engineID,
            voiceID: voiceID,
            voiceName: voiceName
        )
    }

    static func theme(app: ReaderTheme, reader: ReaderTheme, matched: Bool) -> String {
        matched || app == reader ? app.title : "\(app.title), \(reader.title) reader"
    }

    /// "Keep downloads for" is not shown: no retention sweep exists (see
    /// `StorageSummaryRow`), so the one download setting there is to state is this.
    /// Keeping what you read covers more than a subscribe does, so it names the row.
    static func downloads(onSubscribe: Bool, keepsWorksYouRead: Bool = false) -> String {
        keepsWorksYouRead ? "Keep what you read" : onSubscribe ? "On subscribe" : "Manual"
    }

    static func readingQueues(autoPreserve: Bool, seriesLimit: Int) -> String {
        autoPreserve ? "Auto up to \(seriesLimit) works" : "Ask first"
    }

    /// "On" only while a folder is connected AND syncing on its own: a Replace
    /// import pauses auto sync, and a failed sync leaves `lastError` set — the
    /// old single page showed both, so the hub must not hide them behind "On".
    static func syncFolder(_ sync: FolderSyncSnapshot) -> String {
        if !sync.isConnected { return "Off" }
        if !sync.lastError.isEmpty { return "Error" }
        return sync.autoSyncEnabled ? "On" : "Paused"
    }

    static func account(_ status: AO3AuthStatus) -> String {
        switch status {
        case let .signedIn(username): username
        case .restoring: "Checking…"
        case .signedOut, .signingIn, .usingFallback: "Not signed in"
        }
    }

    static func privacy(hidesMature: Bool, mode: MaturePrivacyMode) -> String {
        hidesMature ? "\(mode.title) mature works" : "Off"
    }
}
