import Foundation

/// Where an HTML download lives and how far it has been read (T-677, PHONE TEST
/// BUILD). No SwiftData schema change: the file is `Works/<work uuid>.html`, beside
/// the EPUBs, and the reading place is kept in `UserDefaults` by work id, so this
/// build can be installed over a normal one and back again. Backup, Folder Sync and
/// the footprint sweep only touch `.epub` names, so they leave these files alone;
/// the copy and its place stay on this device.
enum AO3HTMLLibraryStore {
    struct Progress: Codable, Equatable, Sendable {
        var chapter: Int
        var fraction: Double
    }

    enum InstallError: LocalizedError, Equatable {
        case noReadableChapters

        var errorDescription: String? {
            "AO3's download had no chapter text this app can show, so nothing was saved."
        }
    }

    nonisolated static func htmlURL(forWorkID id: UUID) -> URL {
        Storage.worksDirectory.appendingPathComponent("\(id.uuidString).html")
    }

    static func htmlURL(for work: SavedWork) -> URL {
        htmlURL(forWorkID: work.id)
    }

    static func hasReadableHTML(for work: SavedWork) -> Bool {
        AO3HTMLLibraryGate.isEnabled && FileManager.default.fileExists(atPath: htmlURL(for: work).path)
    }

    // MARK: Install

    /// Sanitises and atomically installs `data` as this work's copy. The sanitiser
    /// and the readable-chapter check run off the main actor. A download with no
    /// readable chapter writes nothing and keeps any earlier copy.
    static func install(_ data: Data, updatedAt: Int64, for work: SavedWork) async throws {
        let destination = htmlURL(for: work)
        let sibling = work.fileURL
        let outcome = try await Task.detached(priority: .userInitiated) {
            try AO3HTMLDownloadCommit.commit(
                rawHTMLData: data, destinationURL: destination, updatedAt: updatedAt, attributeSibling: sibling
            )
        }.value
        if case .rejected = outcome { throw InstallError.noReadableChapters }
        setProgress(nil, forWorkID: work.id)
    }

    // MARK: Remove

    /// Delete and permanent removal call this with the work's id. Safe to call when
    /// there is no copy.
    nonisolated static func removeCopy(forWorkID id: UUID) {
        try? FileManager.default.removeItem(at: htmlURL(forWorkID: id))
        UserDefaults.standard.removeObject(forKey: progressKey(id))
    }

    // MARK: Reading place

    nonisolated private static func progressKey(_ id: UUID) -> String { "htmlReader.progress.\(id.uuidString)" }
    static let fontScaleKey = "htmlReader.fontScale"

    static func progress(forWorkID id: UUID) -> Progress? {
        guard let data = UserDefaults.standard.data(forKey: progressKey(id)) else { return nil }
        return try? JSONDecoder().decode(Progress.self, from: data)
    }

    static func setProgress(_ progress: Progress?, forWorkID id: UUID) {
        guard let progress, let data = try? JSONEncoder().encode(progress) else {
            UserDefaults.standard.removeObject(forKey: progressKey(id))
            return
        }
        UserDefaults.standard.set(data, forKey: progressKey(id))
    }
}
