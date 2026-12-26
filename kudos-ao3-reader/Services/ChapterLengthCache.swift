import Foundation
import SwiftData

/// Per-chapter lengths for the chapter bars, kept off SwiftData and out of
/// backups. The Caches directory is not in a device backup and is not part of
/// `.kudosbackup` or folder sync. A record is the work's id plus the file's
/// size and modification date; either change drops it, and the next read
/// measures the file again. The EPUB is measured when there is one, otherwise the
/// HTML download. Missing lengths mean equal bars.
nonisolated enum ChapterLengthCache {
    struct Record: Codable, Equatable {
        var byteCount: Int64
        var modifiedAt: TimeInterval
        /// Readium positions per chapter.
        var weights: [Int]
        /// Words per chapter. Missing in records written before word counts: those measure again.
        var words: [Int]?
    }

    private struct Store: Codable {
        var works: [String: Record]
    }

    private static let lock = NSLock()

    /// Weights still true for this file, or nil when there is no record or the
    /// file has changed. An empty list is a real measurement (no story chapters
    /// were kept); a mismatch is not.
    static func keptWeights(_ record: Record?, byteCount: Int64, modifiedAt: TimeInterval) -> [Int]? {
        guard let record, record.byteCount == byteCount, record.modifiedAt == modifiedAt else { return nil }
        return record.weights
    }

    /// The cached lengths when the file still matches, otherwise a fresh
    /// measurement stored under the file's current stamp. A file that cannot
    /// be measured returns nil and leaves the old record in place, so a
    /// transient read error does not freeze a wrong answer and a changed file
    /// does not keep the previous lengths.
    static func weights(workID: UUID, fileURL: URL, directory: URL = defaultDirectory) -> [Int]? {
        guard let fileStamp = stamp(of: fileURL) else { return nil }
        lock.lock()
        let record = load(directory).works[workID.uuidString]
        lock.unlock()
        if let kept = keptWeights(record, byteCount: fileStamp.bytes, modifiedAt: fileStamp.modified) {
            return kept
        }
        return lengths(workID: workID, fileURL: fileURL, directory: directory)?.positions
    }

    /// Positions and word counts still true for this file, otherwise a fresh measurement
    /// stored under the file's current stamp. A record without word counts measures again.
    static func lengths(workID: UUID, fileURL: URL, directory: URL = defaultDirectory) -> ChapterLengths? {
        lengths(key: workID.uuidString, fileURL: fileURL, directory: directory) {
            try EPUBDocument.storyChapterLengths(ofEPUBAt: $0)
        }
    }

    /// An HTML download's lengths, kept under its own key so a work with both files
    /// never reads one file's record against the other's stamp. Same rules as the
    /// EPUB: cached until the file changes, nil when it can't be measured.
    /// The key carries a version, so records from an earlier way of counting are not reused.
    static func htmlLengths(workID: UUID, fileURL: URL, directory: URL = defaultDirectory) -> ChapterLengths? {
        lengths(key: workID.uuidString + ".html.v2", fileURL: fileURL, directory: directory) {
            try htmlChapterLengths(ofHTMLAt: $0)
        }
    }

    /// Words per chapter of an HTML download, counted from the chapter text the
    /// download parser already separates. Local only: no request. The words draw the
    /// bars' heights only: an HTML work's reading progress counts each chapter as an
    /// equal share (`SavedWork.readingProgress`), so its progress weights stay equal,
    /// or the read and current bars would disagree with the reader.
    static func htmlChapterLengths(ofHTMLAt url: URL) throws -> ChapterLengths {
        let chapters = try AO3HTMLDownloadParser.chapters(in: Data(contentsOf: url))
        // The heading counts too, as it does for an EPUB chapter, so a chapter that is
        // only art still has a length; one zero would leave every bar one height.
        let words = chapters.map { "\($0.title) \($0.proseText)".split(whereSeparator: \.isWhitespace).count }
        guard !words.isEmpty else { throw EPUBError.noReadableContent }
        return ChapterLengths(positions: words.map { _ in 1 }, words: words)
    }

    private static func lengths(
        key: String, fileURL: URL, directory: URL, measure: (URL) throws -> ChapterLengths
    ) -> ChapterLengths? {
        guard let fileStamp = stamp(of: fileURL) else { return nil }
        lock.lock()
        let record = load(directory).works[key]
        lock.unlock()
        if let positions = keptWeights(record, byteCount: fileStamp.bytes, modifiedAt: fileStamp.modified),
           let words = record?.words {
            return ChapterLengths(positions: positions, words: words)
        }

        guard let measured = try? measure(fileURL) else { return nil }

        lock.lock()
        defer { lock.unlock() }
        guard let current = stamp(of: fileURL) else { return nil }
        var fresh = load(directory)
        fresh.works[key] = Record(
            byteCount: current.bytes, modifiedAt: current.modified,
            weights: measured.positions, words: measured.words
        )
        save(fresh, directory: directory)
        // The file moved while it was being read. Don't hand back a measurement
        // that no longer belongs to it.
        guard current.bytes == fileStamp.bytes, current.modified == fileStamp.modified else { return nil }
        return measured
    }

    /// The `.task(id:)` key for a work's lengths: changes when its file is replaced.
    /// "none" without a download (EPUB or HTML), whose bars stay equal.
    @MainActor static func taskKey(for work: SavedWork?) -> String {
        guard let work, let file = measuredFile(for: work) else { return "none" }
        let values = try? file.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values?.fileSize ?? -1
        let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? -1
        return "\(work.id.uuidString)-\(size)-\(modified)"
    }

    /// A downloaded work's lengths, measured off the main thread (cached after the first
    /// time). Nil without a file, or when the work was deleted while it was measured.
    @MainActor static func lengths(for work: SavedWork) async -> ChapterLengths? {
        guard let file = measuredFile(for: work) else { return nil }
        let id = work.id
        let measured = await Task.detached(priority: .utility) {
            file.isHTML
                ? ChapterLengthCache.htmlLengths(workID: id, fileURL: file.url)
                : ChapterLengthCache.lengths(workID: id, fileURL: file.url)
        }.value
        return work.modelContext == nil ? nil : measured
    }

    /// The file the bars measure: the EPUB when there is one, otherwise the HTML
    /// download. Since AO3 stopped serving EPUBs (T-684), most new downloads are
    /// HTML only, and before this their bars were always one height.
    @MainActor static func measuredFile(for work: SavedWork) -> (url: URL, isHTML: Bool)? {
        if WorkReaderPreparation.hasReadableEPUB(for: work) { return (work.fileURL, false) }
        guard AO3HTMLLibraryStore.hasCopy(forWorkID: work.id) else { return nil }
        return (AO3HTMLLibraryStore.htmlURL(forWorkID: work.id), true)
    }

    /// Writes a record for the file's stamp as it is now. Tests use this to
    /// plant a cache entry without building an EPUB.
    static func store(
        workID: UUID, fileURL: URL, weights: [Int], words: [Int]? = nil, directory: URL = defaultDirectory
    ) {
        guard let stamp = stamp(of: fileURL) else { return }
        lock.lock()
        defer { lock.unlock() }
        var store = load(directory)
        store.works[workID.uuidString] = Record(
            byteCount: stamp.bytes, modifiedAt: stamp.modified, weights: weights, words: words
        )
        save(store, directory: directory)
    }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ChapterLengths", isDirectory: true)
    }

    /// Read from the file system each time: `URL.resourceValues` caches size and
    /// date on the URL instance, so a caller holding one URL across a rewrite of
    /// the file would see the old stamp and get the old lengths back.
    private static func stamp(of url: URL) -> (bytes: Int64, modified: TimeInterval)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = (attributes[.size] as? NSNumber)?.int64Value,
              let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return (bytes, modified.timeIntervalSince1970)
    }

    private static func file(in directory: URL) -> URL {
        directory.appendingPathComponent("lengths.json")
    }

    private static func load(_ directory: URL) -> Store {
        guard let data = try? Data(contentsOf: file(in: directory)),
              let store = try? JSONDecoder().decode(Store.self, from: data)
        else { return Store(works: [:]) }
        return store
    }

    private static func save(_ store: Store, directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: file(in: directory), options: .atomic)
    }
}

/// One downloaded work's chapter lengths, story chapters only, in reading order.
/// `positions` are Readium position weights (reading progress is measured in them);
/// `words` are word counts (the chapter bars' heights).
nonisolated struct ChapterLengths: Equatable, Sendable {
    var positions: [Int]
    var words: [Int]
}
