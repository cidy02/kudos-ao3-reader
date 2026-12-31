import Foundation
import Testing
@testable import Kudos

/// `PrivacyInfo.xcprivacy`, for the app and for its widgets. The App Store turns down an upload that uses one of
/// Apple's "required reason" calls without a declared reason, and only at upload time.
///
/// The reasons, from Apple's page on `NSPrivacyAccessedAPITypeReasons`:
/// - Disk space, E174.1: is there room for a voice before it downloads; the reader sees the refusal.
/// - File dates, C617.1: files in the app's own containers (caches, voices, recovered text, exports).
/// - File dates, 3B52.1: files and folders the reader picked (an import, a backup, the Sync Folder).
/// - Settings, CA92.1: the app's own `UserDefaults`; the widgets' App Group holds a file, no settings.
struct PrivacyManifestTests {
    private struct Manifest: Decodable, Equatable {
        struct Access: Decodable, Equatable {
            var category: String
            var reasons: [String]

            enum CodingKeys: String, CodingKey {
                case category = "NSPrivacyAccessedAPIType"
                case reasons = "NSPrivacyAccessedAPITypeReasons"
            }
        }

        var accessed: [Access]
        var collected: [[String: String]]
        var tracks: Bool
        var trackingDomains: [String]

        enum CodingKeys: String, CodingKey {
            case accessed = "NSPrivacyAccessedAPITypes"
            case collected = "NSPrivacyCollectedDataTypes"
            case tracks = "NSPrivacyTracking"
            case trackingDomains = "NSPrivacyTrackingDomains"
        }
    }

    /// Every call Apple lists, by category. `stat` only with its C signature: AO3's stats use the word too.
    private static let calls = [
        "ActiveKeyboards": #"\bactiveInputModes\b"#,
        "DiskSpace": #"\b(volumeAvailableCapacity\w*|volumeTotalCapacity\w*|systemFreeSize|systemSize|f?statv?fs)\b"#,
        "FileTimestamp": #"\b(\w*[mM]odificationDate(Key)?|creationDate(Key)?|f?getattrlist\w*)\b"#
            + #"|\b(stat\(\)|(fstat|lstat|fstatat)\()"#,
        "SystemBootTime": #"\b(systemUptime|mach_absolute_time)\b"#,
        "UserDefaults": #"\b(UserDefaults|AppStorage|SceneStorage)\b"#
    ]

    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func manifest(at url: URL) throws -> Manifest {
        try PropertyListDecoder().decode(Manifest.self, from: Data(contentsOf: url))
    }

    private func declared(in folder: String) throws -> Set<String> {
        let url = Self.repository.appending(path: "\(folder)/PrivacyInfo.xcprivacy")
        let categories = try manifest(at: url).accessed.map(\.category)
        return Set(categories.map { $0.replacing("NSPrivacyAccessedAPICategory", with: "") })
    }

    private func used(in folders: [String]) throws -> Set<String> {
        var found: Set<String> = []
        for folder in folders {
            let files = FileManager.default.enumerator(
                at: Self.repository.appending(path: folder), includingPropertiesForKeys: nil
            )
            for case let url as URL in try #require(files) where url.pathExtension == "swift" {
                let source = try String(contentsOf: url, encoding: .utf8)
                for (category, call) in Self.calls where !found.contains(category) {
                    if source.range(of: call, options: .regularExpression) != nil { found.insert(category) }
                }
            }
        }
        return found
    }

    @Test func theBuiltAppCarriesItsManifest() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let manifest = try manifest(at: url)
        #expect(manifest.accessed == [
            .init(category: "NSPrivacyAccessedAPICategoryDiskSpace", reasons: ["E174.1"]),
            .init(category: "NSPrivacyAccessedAPICategoryFileTimestamp", reasons: ["3B52.1", "C617.1"]),
            .init(category: "NSPrivacyAccessedAPICategoryUserDefaults", reasons: ["CA92.1"])
        ])
        #expect(!manifest.tracks)
        #expect(manifest.trackingDomains.isEmpty)
        #expect(manifest.collected.isEmpty)
    }

    #if os(iOS)
    @Test func theBuiltWidgetsCarryTheirs() throws {
        let plugIns = try #require(Bundle.main.builtInPlugInsURL)
        let manifest = try manifest(at: plugIns.appending(path: "KudosWidgets.appex/PrivacyInfo.xcprivacy"))
        #expect(manifest == .init(accessed: [], collected: [], tracks: false, trackingDomains: []))
    }
    #endif

    /// A new kind of call needs its reason in the manifest first.
    @Test func everyKindOfCallInTheCodeIsDeclared() throws {
        #expect(try used(in: ["kudos-ao3-reader", "KudosShared"]) == declared(in: "kudos-ao3-reader"))
        #expect(try used(in: ["KudosWidgets", "KudosShared"]) == declared(in: "KudosWidgets"))
    }
}
