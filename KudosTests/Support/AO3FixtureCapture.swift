import CryptoKit
import Foundation
@testable import Kudos

// T-686: the writers' fixture capture. Fetches up to 10 AO3 pages signed out through
// `AO3Client.fixtureCapturePage` and saves each one byte for byte, outside every repository,
// with a provenance sidecar beside it. Run only by `AO3LiveCaptureTests` (skipped unless asked
// for) through `Scripts/ao3-capture.sh`; every other test here drives it with a fake transport.
// Captures are reference material: never edited, never committed (owner, 2026-12-12).

/// The capture's environment variables. xcodebuild hands `TEST_RUNNER_<NAME>` to the test
/// process as `<NAME>`; both spellings are read, as `KokoroCorpusHarvestTests` does.
nonisolated enum AO3FixtureCaptureEnvironment {
    /// Whitespace-separated `name=url` entries, at most `AO3FixtureCapturePlan.maxURLs`.
    static let pagesKey = "KUDOS_AO3_CAPTURE"
    /// Set (to anything but `0`) to replace a capture already saved today.
    static let forceKey = "KUDOS_AO3_CAPTURE_FORCE"
    /// Absolute destination folder. Default: `~/Kudos_App/ao3-captures` on the Mac.
    static let directoryKey = "KUDOS_AO3_CAPTURE_DIR"

    static func value(_ key: String, in environment: [String: String]) -> String? {
        let value = environment[key] ?? environment["TEST_RUNNER_" + key]
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}

nonisolated enum AO3FixtureCapturePlanError: Error, Equatable, Sendable {
    case malformedEntry(String)
    case invalidName(String)
    case duplicateName(String)
    case invalidURL(String)
    case tooManyURLs(Int)
    case destinationNotAbsolute(String)
    case destinationInsideRepository(String)
    case alreadyCapturedToday(String)
}

/// One page to capture: the file name it is saved under and the URL it is read from.
nonisolated struct AO3FixtureCaptureEntry: Equatable, Sendable {
    let name: String
    let url: URL
    var method = "GET"
}

/// What a run was asked to do, read from the environment. nil when the capture was not asked
/// for, which is what makes `AO3LiveCaptureTests` skip.
nonisolated struct AO3FixtureCaptureRequest: Equatable, Sendable {
    let entries: [AO3FixtureCaptureEntry]
    let force: Bool
    let destination: URL

    init(entries: [AO3FixtureCaptureEntry], force: Bool, destination: URL) {
        self.entries = entries
        self.force = force
        self.destination = destination
    }

    init?(environment: [String: String]) throws {
        guard let pages = AO3FixtureCaptureEnvironment.value(AO3FixtureCaptureEnvironment.pagesKey, in: environment)
        else { return nil }
        var entries: [AO3FixtureCaptureEntry] = []
        for token in pages.split(whereSeparator: { $0.isWhitespace }) {
            // Split on the first `=` only: a query string carries its own.
            guard let equals = token.firstIndex(of: "="), equals != token.startIndex else {
                throw AO3FixtureCapturePlanError.malformedEntry(String(token))
            }
            let name = String(token[..<equals])
            let address = String(token[token.index(after: equals)...])
            guard let url = URL(string: address), url.scheme != nil else {
                throw AO3FixtureCapturePlanError.invalidURL(address)
            }
            entries.append(AO3FixtureCaptureEntry(name: name, url: url))
        }
        let forceValue = AO3FixtureCaptureEnvironment.value(AO3FixtureCaptureEnvironment.forceKey, in: environment)
        let destination: URL
        if let path = AO3FixtureCaptureEnvironment.value(AO3FixtureCaptureEnvironment.directoryKey, in: environment) {
            destination = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            // Tests run in the iOS Simulator, whose own home is the app's container.
            let home = environment["SIMULATOR_HOST_HOME"] ?? NSHomeDirectory()
            destination = URL(fileURLWithPath: home, isDirectory: true)
                .appendingPathComponent("Kudos_App/ao3-captures", isDirectory: true)
        }
        self.init(entries: entries, force: forceValue != nil && forceValue != "0", destination: destination)
    }
}

/// A request checked in full before any page is fetched: the count, every name and URL, the
/// destination, and today's earlier captures.
nonisolated struct AO3FixtureCapturePlan: Equatable, Sendable {
    static let maxURLs = 10

    let entries: [AO3FixtureCaptureEntry]
    let destination: URL

    /// This checkout's root, from this file's own path (`KudosTests/Support/…`).
    static let repositoryRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Support
        .deletingLastPathComponent() // KudosTests
        .deletingLastPathComponent()

    init(
        request: AO3FixtureCaptureRequest,
        repositoryRoot: URL?,
        now: Date,
        fileManager: FileManager = .default
    ) throws {
        guard request.entries.count <= Self.maxURLs else {
            throw AO3FixtureCapturePlanError.tooManyURLs(request.entries.count)
        }
        var names: Set<String> = []
        for entry in request.entries {
            guard Self.isValidName(entry.name) else { throw AO3FixtureCapturePlanError.invalidName(entry.name) }
            guard names.insert(entry.name.lowercased()).inserted else {
                throw AO3FixtureCapturePlanError.duplicateName(entry.name)
            }
            try AO3FixtureCapturePolicy.check(method: entry.method, url: entry.url)
        }
        try Self.checkDestination(request.destination, repositoryRoot: repositoryRoot, fileManager: fileManager)
        if !request.force {
            for entry in request.entries {
                let html = request.destination.appendingPathComponent(entry.name + ".html")
                if Self.wasSavedOnSameDay(html, as: now, fileManager: fileManager) {
                    throw AO3FixtureCapturePlanError.alreadyCapturedToday(entry.name)
                }
            }
        }
        self.entries = request.entries
        self.destination = request.destination
    }

    /// A plain file name: letters, digits, `.`, `_` and `-`, starting with a letter or digit.
    static func isValidName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, name.count <= 100 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let alphanumeric = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return alphanumeric.contains(first) && name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Captures never go into a repository: not this checkout, and not any folder that sits inside
    /// a git work tree (a `.git` folder or worktree file in it or any folder above it).
    static func checkDestination(_ destination: URL, repositoryRoot: URL?, fileManager: FileManager) throws {
        guard destination.isFileURL, destination.path.hasPrefix("/") else {
            throw AO3FixtureCapturePlanError.destinationNotAbsolute(destination.path)
        }
        let target = destination.standardizedFileURL.resolvingSymlinksInPath().path
        if let repositoryRoot {
            let root = repositoryRoot.standardizedFileURL.resolvingSymlinksInPath().path
            if target == root || target.hasPrefix(root.hasSuffix("/") ? root : root + "/") {
                throw AO3FixtureCapturePlanError.destinationInsideRepository(target)
            }
        }
        var folder = URL(fileURLWithPath: target, isDirectory: true)
        while true {
            if fileManager.fileExists(atPath: folder.appendingPathComponent(".git").path) {
                throw AO3FixtureCapturePlanError.destinationInsideRepository(target)
            }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path { break }
            folder = parent
        }
    }

    /// Whether `file` exists and was last written on `now`'s UTC calendar day.
    static func wasSavedOnSameDay(_ file: URL, as now: Date, fileManager: FileManager) -> Bool {
        guard let attributes = try? fileManager.attributesOfItem(atPath: file.path),
              let modified = attributes[.modificationDate] as? Date
        else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return calendar.isDate(modified, inSameDayAs: now)
    }
}

/// `docs/OTWARCHIVE_PINS.tsv`: the otwarchive commit each parser area was last checked against.
nonisolated struct AO3OtwarchivePins: Equatable, Sendable {
    let commits: [String: String]

    init(tsv: String) {
        var commits: [String: String] = [:]
        for line in tsv.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count >= 4, columns[0] != "area" else { continue }
            commits[columns[0]] = columns[3]
        }
        self.commits = commits
    }

    static func load(repositoryRoot: URL) -> AO3OtwarchivePins? {
        let file = repositoryRoot.appendingPathComponent("docs/OTWARCHIVE_PINS.tsv")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return AO3OtwarchivePins(tsv: text)
    }

    /// The parser area whose templates render `url`, or nil when no pinned area covers it.
    static func area(for url: URL) -> String? {
        let segments = url.path.split(separator: "/").map { $0.lowercased() }
        guard let first = segments.first else { return nil }
        if segments.last == "works" || segments == ["works", "search"] { return "work-blurbs" }
        switch first {
        case "works" where segments.count >= 3 && segments[2] == "navigate": return "chapters-navigate"
        case "works", "chapters": return "work-page"
        case "series": return "series"
        case "users": return "author-profile"
        case "collections": return "collections"
        case "tags": return "tag-feeds"
        case "downloads": return "downloads"
        case "media", "fandoms": return "search-form"
        default: return nil
        }
    }

    func pin(for url: URL) -> AO3FixtureCaptureSidecar.Pin? {
        guard let area = Self.area(for: url), let commit = commits[area] else { return nil }
        return AO3FixtureCaptureSidecar.Pin(area: area, commit: commit)
    }
}

/// `<name>.json`, beside `<name>.html`. Provenance only: never a cookie, never the User-Agent
/// (it carries the app's contact address), and nothing is ever added to the HTML itself.
nonisolated struct AO3FixtureCaptureSidecar: Codable, Equatable, Sendable {
    nonisolated struct Pin: Codable, Equatable, Sendable {
        let area: String
        let commit: String
    }

    let name: String
    let requestedURL: String
    let finalURL: String?
    let capturedAt: String
    let httpStatus: Int
    let contentType: String?
    let retryAfter: String?
    let feature: String
    /// From `docs/OTWARCHIVE_PINS.tsv`; nil when no pinned parser area covers the page.
    let otwarchivePin: Pin?
    let bodyBytes: Int
    let bodySHA256: String

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Where a run stopped, and why. Nothing is written for the page it stopped on.
nonisolated struct AO3FixtureCaptureStop: Sendable {
    let name: String
    let url: URL
    let error: any Error

    var message: String {
        if case let AO3FixtureCaptureError.throttled(status, retryAfter) = error {
            return "AO3 answered \(status) for \(name); stopped. Retry-After: \(retryAfter ?? "not given")."
        }
        return "Capture stopped at \(name): \(error)"
    }
}

nonisolated struct AO3FixtureCaptureSaved: Equatable, Sendable {
    let name: String
    let htmlURL: URL
    let sidecarURL: URL
}

nonisolated struct AO3FixtureCaptureReport: Sendable {
    var saved: [AO3FixtureCaptureSaved] = []
    var stop: AO3FixtureCaptureStop?
}

/// Fetches a plan's pages one after another and saves each as it arrives. The first failure
/// stops the run; pages already saved stay.
nonisolated struct AO3FixtureCaptureRunner: Sendable {
    let client: AO3Client
    let pins: AO3OtwarchivePins?
    var now: @Sendable () -> Date = { Date() }

    func run(_ plan: AO3FixtureCapturePlan, fileManager: FileManager = .default) async -> AO3FixtureCaptureReport {
        var report = AO3FixtureCaptureReport()
        for entry in plan.entries {
            do {
                let response = try await client.fixtureCapturePage(entry.url, method: entry.method)
                report.saved.append(try save(response, for: entry, in: plan.destination, fileManager: fileManager))
            } catch {
                report.stop = AO3FixtureCaptureStop(name: entry.name, url: entry.url, error: error)
                break
            }
        }
        return report
    }

    func save(
        _ response: AO3FixtureCaptureResponse,
        for entry: AO3FixtureCaptureEntry,
        in destination: URL,
        fileManager: FileManager
    ) throws -> AO3FixtureCaptureSaved {
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        let html = destination.appendingPathComponent(entry.name + ".html")
        let sidecar = destination.appendingPathComponent(entry.name + ".json")
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        let record = AO3FixtureCaptureSidecar(
            name: entry.name,
            requestedURL: entry.url.absoluteString,
            finalURL: response.finalURL?.absoluteString,
            capturedAt: formatter.string(from: now()),
            httpStatus: response.statusCode,
            contentType: response.contentType,
            retryAfter: response.retryAfter,
            feature: AO3AutomatedFeature.fixtureCapture.token,
            otwarchivePin: pins?.pin(for: response.finalURL ?? entry.url),
            bodyBytes: response.body.count,
            bodySHA256: SHA256.hash(data: response.body).map { String(format: "%02x", $0) }.joined()
        )
        // The body exactly as received: no redaction, rewriting or added comments.
        try response.body.write(to: html, options: .atomic)
        try record.encoded().write(to: sidecar, options: .atomic)
        return AO3FixtureCaptureSaved(name: entry.name, htmlURL: html, sidecarURL: sidecar)
    }
}
