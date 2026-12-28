import CoreGraphics
import Foundation
import OSLog
import SwiftData
import UniformTypeIdentifiers

// Backup archive schema/restore logic is cohesive; avoid behavior refactors for lint.
// swiftlint:disable file_length

extension UTType {
    /// A single ZIP archive (with the `.kudosbackup` extension) containing a
    /// JSON manifest and assets.
    ///
    /// Resolved by the identifier the app *declares* in its Info.plist (see the
    /// `UTExportedTypeDeclarations` injection in the "Inject Info.plist keys"
    /// build phase), not derived from the extension at runtime. That matters:
    /// `UTType(filenameExtension:conformingTo:)` on an undeclared extension
    /// mints a synthetic `dyn.…` identifier encoding the conformance you asked
    /// for, while the system independently types a real file on disk from the
    /// extension alone — a *different* synthetic identifier. The two never
    /// compare or conform equal, which greyed out every backup in the import
    /// picker. A declared type gives both sides one stable identifier.
    ///
    /// The lookup is deliberately non-trapping (unlike `UTType(exportedAs:)`,
    /// which requires the declaration and aborts without it): if the injection
    /// phase is ever skipped, falling back to the extension-derived type keeps
    /// the app running with the old behaviour instead of crashing on launch.
    nonisolated static let kudosBackup = UTType("com.cidy02.Kudos.backup")
        ?? UTType(filenameExtension: "kudosbackup")!
}

nonisolated struct KudosBackupContents {
    static let maxFontEntryBytes = 4 * 1024 * 1024
    static let maxTotalFontBytes = 32 * 1024 * 1024

    /// Every condition a restore enforces on one custom font, in the one place
    /// installation and export can ask before creating a font that cannot come
    /// back.
    ///
    /// Restore treats a font it will not accept as grounds to reject the
    /// **whole** backup, deliberately — a payload that fails these checks is
    /// not distinguishable from a hostile one, and
    /// `KudosBackupFontRestoreTests` pins that. The consequence is that an
    /// unvalidated install is a way to make an entire library unrestorable:
    /// the font is accepted here, written into the backup, and then the reader
    /// finds out only on the new phone, when the one thing they needed back
    /// refuses to open. Fonts are decoration; the library is the point, so the
    /// rules run when the font arrives instead.
    ///
    /// Returns nil when the font is fine, or a reader-facing reason when it is
    /// not. The aggregate cap belongs to the caller — it needs a running total.
    nonisolated static func fontRejectionReason(fileName: String, data: Data) -> String? {
        guard isSafeFileName(fileName),
              URL(fileURLWithPath: fileName).lastPathComponent == fileName
        else { return "Its file name can't be stored in a backup." }

        let ext = (fileName as NSString).pathExtension.lowercased()
        guard ["ttf", "otf"].contains(ext) else {
            return "Only TrueType (.ttf) and OpenType (.otf) fonts can be backed up."
        }
        guard data.count <= maxFontEntryBytes else {
            return "It's bigger than the \(maxFontEntryBytes / (1024 * 1024)) MB "
                + "a backup can carry for one font."
        }
        guard let provider = CGDataProvider(data: data as CFData), CGFont(provider) != nil else {
            return "The system can't read it as a font."
        }
        return nil
    }

    let manifest: KudosBackupManifest
    let epubFiles: [UUID: Data]
    let fontFiles: [String: Data]
    /// Imported originals, keyed by their on-disk file name (`<workID>.<ext>`,
    /// and `<workID>.conversion.json` for the record beside it). Named rather
    /// than keyed by UUID because each work has two of them and the extension
    /// is the only thing that says what the original actually is.
    let originalFiles: [String: Data]
    let omittedOriginalTitles: [String]
    let zip: MiniZip?
    /// Set on the Settings directory-import path so `epubData`/`fontData`
    /// can pull one file at a time. Nil for ZIP and in-memory contents.
    let directoryURL: URL?

    /// Counts ZIP entry names this contents object has actually extracted.
    /// `manifest.json` is pulled at decode; `Works/` and `Fonts/` names appear
    /// only when the matching accessor runs. Empty for directory / in-memory.
    var extractedZipEntryNames: [String] { zipSource?.extractedNames ?? [] }

    private let zipSource: ZipSource?

    /// File identity captured at pre-confirm so execute can refuse a swap.
    ///
    /// Residual (accepted): a replacement with the same size and the same
    /// `contentModificationDate` is indistinguishable. Directory imports
    /// additionally snapshot listed asset sizes, not bytes, so an equal-size
    /// swap of one EPUB still lands. Closing that fully would mean hashing
    /// every payload at confirm time, which is the M4 bomb again.
    struct SourceIdentity: Equatable, Sendable {
        let isDirectory: Bool
        let rootFileSize: Int?
        let rootModificationDate: Date?
        let listedAssetSizes: [String: Int]
    }

    private final class ZipSource: @unchecked Sendable {
        let zip: MiniZip
        private let lock = NSLock()
        private var names: [String] = []

        init(_ zip: MiniZip) {
            self.zip = zip
        }

        var extractedNames: [String] {
            lock.lock()
            defer { lock.unlock() }
            return names
        }

        /// Every manifest, work and font byte a ZIP-backed restore reads comes
        /// through here, which makes it the one place worth checking the CRC-32
        /// the export already computed for each entry. `MiniZip.extract` does
        /// not check it — it is shared with reader-supplied EPUBs, where a bad
        /// checksum should not stop a book opening — so until now a flipped
        /// byte anywhere in a `.kudosbackup` restored silently.
        ///
        /// A failure reads as absent rather than throwing, which is the safe
        /// direction for every caller: `epubData` returning nil leaves the
        /// work's existing local file alone instead of overwriting a good copy
        /// with a damaged one, and a corrupt `manifest.json` still fails the
        /// import outright because its callers require it.
        func data(named name: String) -> Data? {
            lock.lock()
            names.append(name)
            lock.unlock()
            guard let payload = zip.data(named: name) else { return nil }
            guard let declared = zip.declaredCRC32(named: name) else { return payload }
            guard MiniZip.crc32(payload) == declared else {
                Log.library.error(
                    """
                    Backup entry \(name, privacy: .private) failed its CRC-32 check; \
                    treating it as missing rather than restoring damaged bytes.
                    """
                )
                return nil
            }
            return payload
        }
    }

    nonisolated init(
        manifest: KudosBackupManifest,
        epubFiles: [UUID: Data] = [:],
        fontFiles: [String: Data] = [:],
        originalFiles: [String: Data] = [:],
        omittedOriginalTitles: [String] = [],
        zip: MiniZip? = nil,
        directoryURL: URL? = nil
    ) {
        self.manifest = manifest
        self.epubFiles = epubFiles
        self.fontFiles = fontFiles
        self.originalFiles = originalFiles
        self.omittedOriginalTitles = omittedOriginalTitles
        self.zip = zip
        self.directoryURL = directoryURL
        self.zipSource = zip.map(ZipSource.init)
    }

    /// Legacy read path for the pre-archive directory-package format. Kept so
    /// old exported backups and not-yet-migrated sync folders stay readable;
    /// nothing writes this format anymore.
    nonisolated init(fileWrapper root: FileWrapper) throws {
        guard root.isDirectory, let rootFiles = root.fileWrappers,
              let manifestData = rootFiles["manifest.json"]?.regularFileContents
        else {
            throw KudosBackupError.invalidPackage
        }

        manifest = try Self.makeDecoder().decode(KudosBackupManifest.self, from: manifestData)
        guard KudosBackupManifest.supportedVersions.contains(manifest.version) else {
            throw KudosBackupError.unsupportedVersion(manifest.version)
        }

        let workWrappers = rootFiles["Works"]?.fileWrappers ?? [:]
        var epubs: [UUID: Data] = [:]
        for work in manifest.works {
            guard let data = workWrappers["\(work.id.uuidString).epub"]?.regularFileContents else {
                continue
            }
            epubs[work.id] = data
        }
        epubFiles = epubs

        let fontWrappers = rootFiles["Fonts"]?.fileWrappers ?? [:]
        var fonts: [String: Data] = [:]
        var aggregateFontBytes = 0
        for font in manifest.fonts {
            guard Self.isSafeFileName(font.fileName),
                  let data = fontWrappers[font.fileName]?.regularFileContents
            else { continue }
            guard data.count <= Self.maxFontEntryBytes,
                  aggregateFontBytes <= Self.maxTotalFontBytes - data.count
            else {
                throw KudosBackupError.invalidPackage
            }
            aggregateFontBytes += data.count
            fonts[font.fileName] = data
        }
        fontFiles = fonts
        // Read lazily from the archive/directory, not held here.
        originalFiles = [:]
        omittedOriginalTitles = []
        zip = nil
        directoryURL = nil
        zipSource = nil
    }

    /// Reads a backup from either physical format: a single `.kudosbackup` ZIP
    /// archive (current) or a legacy directory package (read-only support).
    nonisolated static func read(from url: URL) throws -> Self {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if isDirectory {
            return try readLegacyDirectory(from: url)
        }
        // M17 RESIDUAL: .mappedIfSafe can cause SIGBUS if the underlying file is truncated by another process while mapped.
        return try Self(zipData: Data(contentsOf: url, options: .mappedIfSafe))
    }

    /// Reads the legacy directory package without materializing EPUBs or fonts.
    /// Font limits are checked from metadata (or a discarded bounded read when
    /// size is unavailable) so a hostile tree still fails before confirm/restore
    /// holds the bytes. `epubData`/`fontData` pull one file later.
    nonisolated static func readLegacyDirectory(from rootURL: URL) throws -> Self {
        let manifestURL = rootURL.appendingPathComponent("manifest.json")
        let manifest = try decodeManifest(Data(contentsOf: manifestURL, options: .mappedIfSafe))

        let fontsDirectory = rootURL.appendingPathComponent("Fonts", isDirectory: true)
        var aggregateFontBytes = 0
        for font in manifest.fonts where isSafeFileName(font.fileName) {
            let url = fontsDirectory.appendingPathComponent(font.fileName)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let remainingBytes = maxTotalFontBytes - aggregateFontBytes
            guard remainingBytes > 0 else { throw KudosBackupError.invalidPackage }
            let cap = min(maxFontEntryBytes, remainingBytes)
            if let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                guard fileSize <= cap else { throw KudosBackupError.invalidPackage }
                aggregateFontBytes += fileSize
                continue
            }
            // No size metadata: bound-read and discard so the cap still holds.
            let data = try readBoundedData(from: url, maxBytes: cap)
            aggregateFontBytes += data.count
        }
        return Self(
            manifest: manifest,
            epubFiles: [:],
            fontFiles: [:],
            directoryURL: rootURL
        )
    }

    nonisolated private static func readBoundedData(from url: URL, maxBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw KudosBackupError.invalidPackage }
        return data
    }

    /// Snapshot used between Settings pre-confirm and execute. Stats only —
    /// does not read EPUB or font payloads. Uses `attributesOfItem` rather
    /// than `URL.resourceValues`, which can return a cached size after the
    /// file has already been replaced.
    nonisolated static func sourceIdentity(
        of url: URL,
        manifest: KudosBackupManifest? = nil
    ) throws -> SourceIdentity {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw KudosBackupError.sourceChanged
        }
        let root = fileAttributes(at: url)
        var listed: [String: Int] = [:]
        if isDirectory.boolValue, let manifest {
            let manifestURL = url.appendingPathComponent("manifest.json")
            if let size = fileAttributes(at: manifestURL).size {
                listed["manifest.json"] = size
            }
            let worksDirectory = url.appendingPathComponent("Works", isDirectory: true)
            for work in manifest.works {
                let name = "Works/\(work.id.uuidString).epub"
                let file = worksDirectory.appendingPathComponent("\(work.id.uuidString).epub")
                if let size = fileAttributes(at: file).size {
                    listed[name] = size
                }
            }
            let fontsDirectory = url.appendingPathComponent("Fonts", isDirectory: true)
            for font in manifest.fonts where isSafeFileName(font.fileName) {
                let name = "Fonts/\(font.fileName)"
                let file = fontsDirectory.appendingPathComponent(font.fileName)
                if let size = fileAttributes(at: file).size {
                    listed[name] = size
                }
            }
        }
        return SourceIdentity(
            isDirectory: isDirectory.boolValue,
            rootFileSize: root.size,
            rootModificationDate: root.modified,
            listedAssetSizes: listed
        )
    }

    nonisolated private static func fileAttributes(
        at url: URL
    ) -> (size: Int?, modified: Date?) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.intValue
        let modified = attrs?[.modificationDate] as? Date
        return (size, modified)
    }

    nonisolated static func assertSourceUnchanged(
        _ url: URL,
        since expected: SourceIdentity,
        manifest: KudosBackupManifest? = nil
    ) throws {
        let current = try sourceIdentity(of: url, manifest: manifest)
        guard current == expected else { throw KudosBackupError.sourceChanged }
    }

    /// Settings execute path: refuse a swapped file, then read lazily.
    nonisolated static func readForConfirmedImport(
        from url: URL,
        expectedIdentity: SourceIdentity,
        manifest: KudosBackupManifest? = nil
    ) throws -> Self {
        try assertSourceUnchanged(url, since: expectedIdentity, manifest: manifest)
        return try read(from: url)
    }

    /// Reads just the manifest for the pre-confirmation UI without materializing
    /// EPUBs or fonts into memory.
    nonisolated static func preConfirmManifest(from url: URL) throws -> KudosBackupManifest {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if isDirectory {
            // M4: Defer reading EPUBs into memory. We only read manifest.json.
            let manifestURL = url.appendingPathComponent("manifest.json")
            // M17 RESIDUAL: .mappedIfSafe can cause SIGBUS if the underlying file is truncated by another process while mapped.
            let manifestData = try Data(contentsOf: manifestURL, options: .mappedIfSafe)
            return try decodeManifest(manifestData)
        } else {
            // M17 RESIDUAL: .mappedIfSafe can cause SIGBUS if the underlying file is truncated by another process while mapped.
            let zipData = try Data(contentsOf: url, options: .mappedIfSafe)
            let zip = try MiniZip(data: zipData, limits: .backup)
            guard let manifestData = zip.data(named: "manifest.json") else {
                throw KudosBackupError.invalidPackage
            }
            return try decodeManifest(manifestData)
        }
    }

    nonisolated init(zipData: Data) throws {
        let parsed: MiniZip
        do {
            parsed = try MiniZip(data: zipData, limits: .backup)
        } catch {
            throw KudosBackupError.invalidPackage
        }
        // Extract only through ZipSource so unread-until-access stays observable.
        let source = ZipSource(parsed)
        guard let manifestData = source.data(named: "manifest.json") else {
            throw KudosBackupError.invalidPackage
        }

        manifest = try Self.makeDecoder().decode(KudosBackupManifest.self, from: manifestData)
        guard KudosBackupManifest.supportedVersions.contains(manifest.version) else {
            throw KudosBackupError.unsupportedVersion(manifest.version)
        }

        // M4: Defer EPUBs *and* fonts. Size-check fonts from the central
        // directory so a decompression bomb still fails here, but do not
        // inflate the payloads until `fontData(for:)` / restore asks.
        epubFiles = [:]
        fontFiles = [:]
        // Read lazily from the archive/directory, not held here.
        originalFiles = [:]
        omittedOriginalTitles = []
        zip = parsed
        zipSource = source
        directoryURL = nil

        var aggregateFontBytes = 0
        for font in manifest.fonts {
            guard Self.isSafeFileName(font.fileName) else { continue }
            let entryName = "Fonts/\(font.fileName)"
            guard let size = parsed.uncompressedSize(named: entryName) else { continue }
            guard size <= Self.maxFontEntryBytes,
                  aggregateFontBytes <= Self.maxTotalFontBytes - size
            else {
                throw KudosBackupError.invalidPackage
            }
            aggregateFontBytes += size
        }
    }

    nonisolated func epubData(for id: UUID) -> Data? {
        if let data = epubFiles[id] { return data }
        let names = [id.uuidString, id.uuidString.lowercased()]
        for name in names {
            if let data = zipSource?.data(named: "Works/\(name).epub") {
                return data
            }
        }
        if let dir = directoryURL {
            for name in names {
                let file = dir.appendingPathComponent("Works/\(name).epub")
                if let data = try? Data(contentsOf: file, options: .mappedIfSafe) {
                    return data
                }
            }
        }
        return nil
    }

    /// File names under `Originals/`, without the prefix.
    ///
    /// Discovered from the entry names rather than the manifest: the name is
    /// `<workID>.<ext>`, which already says which work it belongs to and what
    /// kind of document it is, so there is nothing a manifest field would add
    /// and no schema version to argue about.
    nonisolated var originalFileNames: [String] {
        if !originalFiles.isEmpty { return originalFiles.keys.sorted() }
        if let zip {
            return zip.names
                .filter { $0.hasPrefix("Originals/") }
                .map { String($0.dropFirst("Originals/".count)) }
                .filter { !$0.isEmpty }
                .sorted()
        }
        if let directoryURL {
            let directory = directoryURL.appendingPathComponent("Originals", isDirectory: true)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            return names.filter { !$0.hasPrefix(".") }.sorted()
        }
        return []
    }

    nonisolated func originalData(named fileName: String) -> Data? {
        guard Self.isSafeFileName(fileName) else { return nil }
        if let data = originalFiles[fileName] { return data }
        if let data = zipSource?.data(named: "Originals/\(fileName)") { return data }
        if let directoryURL {
            let file = directoryURL.appendingPathComponent("Originals/\(fileName)")
            return try? Data(contentsOf: file, options: .mappedIfSafe)
        }
        return nil
    }

    /// Works whose HTML copy is in this file (`KudosBackupHTMLCopies`). Found by the entry
    /// names, as originals are. Only a ZIP has them: the older directory form and the sync
    /// folder never do.
    nonisolated var htmlCopyIDs: [UUID] {
        guard let zip else { return [] }
        return Set(zip.names.compactMap(KudosBackupHTMLCopies.workID(ofCopy:))).sorted { $0.uuidString < $1.uuidString }
    }

    /// Whether a work without an HTML copy in this file had none, or came from a build (or the
    /// sync folder) that doesn't say.
    nonisolated var carriesHTMLCopies: Bool {
        zip?.uncompressedSize(named: KudosBackupHTMLCopies.markerName) != nil
    }

    /// The pictures in this file, by the work whose copy shows them.
    nonisolated var htmlPictureNames: [UUID: Set<String>] {
        (zip?.names ?? []).reduce(into: [:]) { pictures, entry in
            guard let (id, name) = KudosBackupHTMLCopies.picture(entry) else { return }
            pictures[id, default: []].insert(name)
        }
    }

    /// One entry under `HTML/`. A larger one than `maxBytes` isn't unpacked at all.
    nonisolated func htmlEntry(named name: String, maxBytes: Int) -> Data? {
        guard let size = zip?.uncompressedSize(named: name), size <= maxBytes else { return nil }
        return zipSource?.data(named: name)
    }

    nonisolated func fontData(for fileName: String) -> Data? {
        guard Self.isSafeFileName(fileName) else { return nil }
        if let data = fontFiles[fileName] { return data }
        if let data = zipSource?.data(named: "Fonts/\(fileName)") {
            return data
        }
        if let dir = directoryURL {
            let file = dir.appendingPathComponent("Fonts/\(fileName)")
            return try? Self.readBoundedData(from: file, maxBytes: Self.maxFontEntryBytes)
        }
        return nil
    }

    /// Encodes just the manifest — the sync directory's `manifest.json` and
    /// the archive's first entry share the same bytes.
    nonisolated func manifestData() throws -> Data {
        try Self.makeEncoder().encode(manifest)
    }

    /// Decodes and version-checks a bare manifest (e.g. the sync directory's
    /// `manifest.json`).
    nonisolated static func decodeManifest(_ data: Data) throws -> KudosBackupManifest {
        let manifest = try makeDecoder().decode(KudosBackupManifest.self, from: data)
        guard KudosBackupManifest.supportedVersions.contains(manifest.version) else {
            throw KudosBackupError.unsupportedVersion(manifest.version)
        }
        return manifest
    }

    /// The complete backup as a single stored-entry ZIP archive — the bytes of
    /// a `.kudosbackup` file. Entry order is deterministic (manifest first,
    /// then assets sorted by name) so identical contents produce identical
    /// archives.
    nonisolated func zipData() throws -> Data {
        let encodedManifest = try manifestData()
        var entries: [(name: String, data: Data)] = [(name: "manifest.json", data: encodedManifest)]
        for (id, data) in epubFiles.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            entries.append((name: "Works/\(id.uuidString).epub", data: data))
        }
        for (fileName, data) in fontFiles.sorted(by: { $0.key < $1.key })
            where Self.isSafeFileName(fileName) {
            entries.append((name: "Fonts/\(fileName)", data: data))
        }
        for (fileName, data) in originalFiles.sorted(by: { $0.key < $1.key })
            where Self.isSafeFileName(fileName) {
            entries.append((name: "Originals/\(fileName)", data: data))
        }
        return try MiniZip.archiveData(entries)
    }

    /// Plain `.iso8601` has no fractional-second support (whole-seconds only), which
    /// silently truncates every timestamp on export. Two edits from different devices
    /// landing in the same wall-clock second — a real possibility with auto-sync —
    /// would then be unorderable by every lastModifiedAt-based merge decision in this
    /// file. A custom formatter with fractional seconds fixes that; the decoder falls
    /// back to the plain formatter so older `.kudosbackup` files (encoded without
    /// fractional seconds) still decode correctly.
    /// ISO8601DateFormatter is not Sendable; formatters are configured once and
    /// only read afterwards (thread-safe for that usage). nonisolated(unsafe)
    /// keeps encode/decode helpers callable from nonisolated backup paths.
    private nonisolated(unsafe) static let fractionalSecondsISO8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private nonisolated(unsafe) static let wholeSecondISO8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    nonisolated static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractionalSecondsISO8601Formatter.string(from: date))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    /// How far ahead of "now" a timestamp in an untrusted archive may legitimately
    /// sit. Real backups never carry future dates; the allowance exists only for
    /// clock skew between two of the user's own devices.
    ///
    /// **This is a security boundary, not a tidiness rule.** Every merge decision in
    /// this file ranks records by `lastModifiedAt` — `SyncMerge.shouldApplyIncoming`,
    /// the annotation same-passage dedup, tombstone suppression, and the
    /// `incomingWins` flag that can lower `epubPreservationStatus`. All of those read
    /// their input from a `.kudosbackup` the user was sent, or from a `manifest.json`
    /// in the Library Sync Folder that a cloud-account adversary can write. Without a
    /// bound, a record dated year 3000 wins every comparison forever: it overwrites
    /// newer local metadata, wins the annotation dedup (which then *hard-deletes* the
    /// user's own note), and makes a forged tombstone suppress every future genuine
    /// restore. Clamping at the decode boundary fixes all of those at once, because
    /// this is the single funnel every manifest date passes through.
    nonisolated static let maxFutureTimestampSkew: TimeInterval = 24 * 60 * 60

    /// Clamps a decoded archive timestamp to at most `now + maxFutureTimestampSkew`.
    /// Pure and internal so the boundary itself is unit-testable without a manifest.
    nonisolated static func clampedArchiveDate(_ date: Date, now: Date = Date()) -> Date {
        min(date, now.addingTimeInterval(maxFutureTimestampSkew))
    }

    nonisolated static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = fractionalSecondsISO8601Formatter.date(from: string) {
                return clampedArchiveDate(date)
            }
            if let date = wholeSecondISO8601Formatter.date(from: string) {
                return clampedArchiveDate(date)
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date: \(string)"
            )
        }
        return decoder
    }

    /// Internal (not private): the folder-sync asset writer/reader applies the
    /// same rule when mapping font file names to sync-directory entries.
    nonisolated static func isSafeFileName(_ fileName: String) -> Bool {
        !fileName.isEmpty
            && URL(fileURLWithPath: fileName).lastPathComponent == fileName
            && !fileName.contains("/")
            && !fileName.contains("\\")
    }
}

nonisolated struct KudosBackupManifest: Codable, Equatable {
    // v7 adds permanentDeletionScheduledAt (Recently Deleted / 90-day recovery) to
    // works, collections, and reading queues, plus isDeleted/deletedAt for reading
    // queues (previously never carried in the manifest at all).
    static let currentVersion = 8
    static let supportedVersions: Set<Int> = [1, 2, 3, 4, 5, 6, 7, currentVersion]

    let version: Int
    let exportedAt: Date
    let works: [KudosBackupWork]
    let bookmarks: [KudosBackupBookmark]
    let fonts: [KudosBackupFont]
    let collections: [KudosBackupCollection]
    let readingQueues: [KudosBackupReadingQueue]
    let readingQueueMemberships: [KudosBackupReadingQueueMembership]
    /// In-book bookmarks / highlights / notes (manifest v8+). Decoded as empty
    /// for v1-v7 archives, which predate the feature.
    let annotations: [KudosBackupAnnotation]
    /// Named AO3 searches. Android has written this array for a while; iOS
    /// historically dropped it on both export and import. Additive optional —
    /// archives without the key still decode as `[]`. No version bump: Android
    /// `BackupVersion.isSupported` only accepts 1…8.
    let savedSearches: [KudosBackupSavedSearch]
    /// Local reading-history rows, local stars, and per-fandom visit watermarks.
    /// Additive on the existing v8 manifest — **no version bump**. Android
    /// `BackupVersion.isSupported` is integers 1…8, so a v9 archive is a hard
    /// import failure there (T-211). Android will strip these keys until a
    /// passthrough lands, the same class of issue as T-210 pronunciations.
    /// iOS→iOS round-trip must work.
    ///
    /// **Absent is not empty (T-563).** `nil` means the archive has no such key (Android, an
    /// older build): it says nothing about these rows, so Replace Library leaves local rows
    /// alone and mints no tombstones. A present key, even `[]`, is the whole collection and
    /// replaces it. Every writer here passes an array, so this app always emits the key.
    let readingSessions: [KudosBackupReadingSession]?
    let readingFavorites: [KudosBackupReadingFavorite]?
    let fandomReadWatermarks: [KudosBackupFandomReadWatermark]?
    /// Keys of the other top-level collections that the archive did not carry at all (decoded
    /// as `[]` for the readers, T-563). Replace Library must not read an omitted key as "the
    /// snapshot has none" and soft-delete or tombstone local rows. Not encoded; empty for a
    /// manifest built in code, which always writes every key.
    var omittedKeys: Set<String> = []
    /// Locally followed tags. Optional and omitted (`nil`) when empty so manifests
    /// match older iOS/Android golden archives verbatim.
    let followedTags: [KudosBackupFollowedTag]?
    /// Canonical tag aliases learned passively from AO3 redirects. Optional and
    /// omitted (`nil`) when empty so manifests match older iOS/Android golden archives.
    let tagAliases: [KudosBackupTagAlias]?
    /// Absent means an older writer. An explicit empty array can be used in Replace Library.
    let chapterUpdateEvents: [ChapterUpdateObservation]?
    let ownAO3ActionEvents: [OwnAO3ActionObservation]?
    let settings: KudosBackupSettings
    /// Read-aloud pronunciation corrections. Hand-made, unreconstructible, and
    /// small, so they travel with the reader rather than being stranded on one
    /// device.
    ///
    /// Additive optional, deliberately **without** a version bump — the same
    /// choice `savedSearches` made above and for the same reason: Android's
    /// `BackupVersion.isSupported` accepts only 1…8, so bumping would make
    /// every archive this app writes unreadable there. Archives lacking the key
    /// decode as empty, and Android ignores a key it does not know.
    let pronunciations: KudosBackupPronunciations
    /// Carrying tombstones with the backup means a fresh install/reinstall restoring
    /// this file inherits the source device's deletion history, instead of having zero
    /// tombstone knowledge and silently resurrecting anything deleted after export.
    let tombstones: [KudosBackupTombstone]
    /// Older Android importers reject an unknown type in the shared tombstones list.
    /// Keep signed Insights deletions in an optional v8 field those builds can skip.
    let insightsEventTombstones: [KudosBackupTombstone]?
    /// Unpublished writing saved for crash recovery (T-541). Additive, no version bump; nil
    /// (and absent from the JSON) when there is none, so such a manifest is unchanged.
    var writingRecovery: [KudosBackupRecoveryCopy]?
    /// App data kept in files outside SwiftData (T-541): mail updates, subscription scans.
    var documents: [KudosBackupDocument]?

    init(
        version: Int = currentVersion,
        exportedAt: Date = Date(),
        works: [KudosBackupWork],
        bookmarks: [KudosBackupBookmark],
        fonts: [KudosBackupFont],
        collections: [KudosBackupCollection] = [],
        readingQueues: [KudosBackupReadingQueue] = [],
        readingQueueMemberships: [KudosBackupReadingQueueMembership] = [],
        annotations: [KudosBackupAnnotation] = [],
        savedSearches: [KudosBackupSavedSearch] = [],
        readingSessions: [KudosBackupReadingSession]? = [],
        readingFavorites: [KudosBackupReadingFavorite]? = [],
        fandomReadWatermarks: [KudosBackupFandomReadWatermark]? = [],
        followedTags: [KudosBackupFollowedTag]? = nil,
        tagAliases: [KudosBackupTagAlias]? = nil,
        chapterUpdateEvents: [ChapterUpdateObservation]? = nil,
        ownAO3ActionEvents: [OwnAO3ActionObservation]? = nil,
        settings: KudosBackupSettings,
        pronunciations: KudosBackupPronunciations = .empty,
        tombstones: [KudosBackupTombstone] = []
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.works = works
        self.bookmarks = bookmarks
        self.fonts = fonts
        self.collections = collections
        self.readingQueues = readingQueues
        self.readingQueueMemberships = readingQueueMemberships
        self.annotations = annotations
        self.savedSearches = savedSearches
        self.readingSessions = readingSessions
        self.readingFavorites = readingFavorites
        self.fandomReadWatermarks = fandomReadWatermarks
        self.followedTags = followedTags.flatMap { $0.isEmpty ? nil : $0 }
        self.tagAliases = tagAliases.flatMap { $0.isEmpty ? nil : $0 }
        self.chapterUpdateEvents = chapterUpdateEvents
        self.ownAO3ActionEvents = ownAO3ActionEvents
        self.pronunciations = pronunciations
        self.settings = settings
        self.tombstones = tombstones.filter { !$0.isInsightsEvent }
        let insightsDeletions = tombstones.filter(\.isInsightsEvent)
        self.insightsEventTombstones = insightsDeletions.isEmpty ? nil : insightsDeletions
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case exportedAt
        case works
        case bookmarks
        case fonts
        case collections
        case readingQueues
        case readingQueueMemberships
        case annotations
        case savedSearches
        case readingSessions
        case readingFavorites
        case fandomReadWatermarks
        case followedTags
        case tagAliases
        case chapterUpdateEvents
        case ownAO3ActionEvents
        case settings
        case pronunciations
        case tombstones
        case insightsEventTombstones
        case writingRecovery
        case documents
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        exportedAt = try container.decode(Date.self, forKey: .exportedAt)
        works = try container.decode([KudosBackupWork].self, forKey: .works)
        bookmarks = try container.decode([KudosBackupBookmark].self, forKey: .bookmarks)
        fonts = try container.decode([KudosBackupFont].self, forKey: .fonts)
        collections = try container.decodeIfPresent(
            [KudosBackupCollection].self,
            forKey: .collections
        ) ?? []
        readingQueues = try container.decodeIfPresent(
            [KudosBackupReadingQueue].self,
            forKey: .readingQueues
        ) ?? []
        readingQueueMemberships = try container.decodeIfPresent(
            [KudosBackupReadingQueueMembership].self,
            forKey: .readingQueueMemberships
        ) ?? []
        annotations = try container.decodeIfPresent(
            [KudosBackupAnnotation].self,
            forKey: .annotations
        ) ?? []
        savedSearches = try container.decodeIfPresent(
            [KudosBackupSavedSearch].self,
            forKey: .savedSearches
        ) ?? []
        readingSessions = try container.decodeIfPresent(
            [KudosBackupReadingSession].self,
            forKey: .readingSessions
        )
        readingFavorites = try container.decodeIfPresent(
            [KudosBackupReadingFavorite].self,
            forKey: .readingFavorites
        )
        fandomReadWatermarks = try container.decodeIfPresent(
            [KudosBackupFandomReadWatermark].self,
            forKey: .fandomReadWatermarks
        )
        followedTags = try container.decodeIfPresent(
            [KudosBackupFollowedTag].self,
            forKey: .followedTags
        )
        tagAliases = try container.decodeIfPresent(
            [KudosBackupTagAlias].self,
            forKey: .tagAliases
        )
        chapterUpdateEvents = try container.decodeIfPresent(
            [ChapterUpdateObservation].self, forKey: .chapterUpdateEvents
        )
        ownAO3ActionEvents = try container.decodeIfPresent([OwnAO3ActionObservation].self, forKey: .ownAO3ActionEvents)
        settings = try container.decode(KudosBackupSettings.self, forKey: .settings)
        pronunciations = try container.decodeIfPresent(
            KudosBackupPronunciations.self,
            forKey: .pronunciations
        ) ?? .empty
        tombstones = try container.decodeIfPresent(
            [KudosBackupTombstone].self,
            forKey: .tombstones
        ) ?? []
        insightsEventTombstones = try container.decodeIfPresent(
            [KudosBackupTombstone].self, forKey: .insightsEventTombstones
        )
        omittedKeys = Set(
            [CodingKeys.collections, .readingQueues, .annotations, .savedSearches]
                // JSON `null` reads as an empty array above; it must not authorize a sweep either.
                .filter { !container.contains($0) || ((try? container.decodeNil(forKey: $0)) == true) }
                .map(\.stringValue)
        )
        // Neither may stop the library itself from restoring, and one bad entry must not take
        // the good ones with it (`LossyArray`).
        writingRecovery = (try? container.decodeIfPresent(
            LossyArray<KudosBackupRecoveryCopy>.self, forKey: .writingRecovery
        ))?.values
        documents = (try? container.decodeIfPresent(
            LossyArray<KudosBackupDocument>.self, forKey: .documents
        ))?.values
    }
}

/// The three layers of `KokoroPronunciationStore`, carried verbatim.
///
/// Word and phoneme strings only — no schema of our own beyond the layering,
/// because the phonemizer's own key semantics (case-sensitive, exact spelling)
/// are what make an entry work, and re-shaping them here would be a second
/// place to get that wrong.
nonisolated struct KudosBackupPronunciations: Codable, Equatable {
    static let empty = KudosBackupPronunciations(global: [:], fandoms: [:], works: [:])

    var global: [String: String]
    var fandoms: [String: [String: String]]
    var works: [String: [String: String]]
    /// When each correction was last set or removed on the device that wrote this (T-541),
    /// keyed by `KokoroPronunciationStore.entryID`. A stamp with no entry is a removal. Nil
    /// from an older build or Android.
    var stamps: [String: Date]?
    /// True when some stamp did not decode. Not encoded. A sync then removes nothing.
    var stampsIncomplete = false

    var isEmpty: Bool { global.isEmpty && fandoms.isEmpty && works.isEmpty }

    init(global: [String: String], fandoms: [String: [String: String]],
         works: [String: [String: String]]) {
        self.global = global
        self.fandoms = fandoms
        self.works = works
    }

    /// Read the reader's corrections off disk for export.
    ///
    /// Only corrections. The guessed-word log is deliberately not carried: it
    /// regenerates the moment anything is played, so backing it up would be
    /// paying to move something reconstructible.
    static func capture(
        store: KokoroPronunciationStore = KokoroPronunciationStore()
    ) -> KudosBackupPronunciations {
        let file = store.load()
        var captured = KudosBackupPronunciations(
            global: file.global, fandoms: file.fandoms, works: file.works
        )
        captured.stamps = file.stamps
        return captured
    }

    /// Merge restored corrections into whatever is already on this device.
    ///
    /// Merge, not replace, and the **archive wins** on a conflict: restoring is
    /// an explicit act, and a reader who restores a backup expects to get the
    /// corrections in it. Entries only on this device are kept, because losing
    /// a correction that the archive simply never knew about would be a silent
    /// deletion of hand-made work.
    ///
    /// T-541: that holds for a restore the reader asked for. A sync is not an explicit act,
    /// and it used to put the folder's older correction back over one edited here. On a sync
    /// each correction is judged on its own: the incoming one replaces the local one only
    /// when it was set more recently, and a correction removed elsewhere is removed here. A
    /// correction with no stamp of its own is as old as the copy it came in.
    func apply(
        to store: KokoroPronunciationStore = KokoroPronunciationStore(),
        fromSync: Bool = false,
        archiveDate: Date? = nil
    ) throws {
        guard !isEmpty || !(stamps ?? [:]).isEmpty else { return }
        var file = store.load()
        let now = Date()
        func local(_ id: String) -> SyncedSettingsClock.Stamp? {
            if let date = file.stamps?[id] { return .init(date: date, inferred: false) }
            return file.inferred?[id].map { .init(date: $0, inferred: true) }
        }
        func own(_ id: String) -> SyncedSettingsClock.Stamp? {
            stamps?[id].map { .init(date: KudosBackupContents.clampedArchiveDate($0, now: now), inferred: false) }
        }
        // A correction with no stamp of its own is as old as the copy it came in, and never
        // beats a correction edited on this device (`SyncedSettingsClock.incomingWins`).
        func incoming(_ id: String) -> SyncedSettingsClock.Stamp? {
            own(id) ?? (fromSync ? archiveDate.map {
                .init(date: KudosBackupContents.clampedArchiveDate($0, now: now), inferred: true)
            } : nil)
        }
        func record(_ id: String, _ stamp: SyncedSettingsClock.Stamp?) {
            guard let stamp else { return }
            if stamp.inferred {
                file.inferred = (file.inferred ?? [:]).merging([id: stamp.date]) { _, new in new }
                file.stamps?[id] = nil
            } else {
                file.stamps = (file.stamps ?? [:]).merging([id: stamp.date]) { _, new in new }
                file.inferred?[id] = nil
            }
        }
        func take(_ ipa: String, _ layer: KokoroPronunciationStore.Layer, _ word: String) {
            guard file.value(for: word, in: layer) != ipa else { return }
            let id = KokoroPronunciationStore.entryID(layer, word)
            guard SyncedSettingsClock.incomingWins(local: local(id), incoming: incoming(id), fromSync: fromSync)
            else { return }
            file.set(ipa, for: word, in: layer)
            record(id, incoming(id))
        }
        for (word, ipa) in global { take(ipa, .global, word) }
        for (fandom, entries) in fandoms { for (word, ipa) in entries { take(ipa, .fandom(fandom), word) } }
        for (work, entries) in works { for (word, ipa) in entries { take(ipa, .work(work), word) } }
        // A correction removed elsewhere arrives as its own stamp with no value; an explicit
        // restore honours it too.
        if !stampsIncomplete {
            for id in (stamps ?? [:]).keys {
                guard let (layer, word) = KokoroPronunciationStore.entry(from: id),
                      value(for: word, in: layer) == nil,
                      SyncedSettingsClock.incomingWins(local: local(id), incoming: own(id), fromSync: fromSync)
                else { continue }
                // The stamp is kept even where the word was never here, so this device's next
                // sync-up carries the removal on (fifth review).
                if file.value(for: word, in: layer) != nil { file.set(nil, for: word, in: layer) }
                record(id, own(id))
            }
        }
        try store.save(file)
    }

    private func value(for word: String, in layer: KokoroPronunciationStore.Layer) -> String? {
        switch layer {
        case .global: global[word]
        case .fandom(let key): fandoms[key]?[word]
        case .work(let key): works[key]?[word]
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        global = try container.decodeIfPresent([String: String].self, forKey: .global) ?? [:]
        fandoms = try container.decodeIfPresent(
            [String: [String: String]].self, forKey: .fandoms
        ) ?? [:]
        works = try container.decodeIfPresent(
            [String: [String: String]].self, forKey: .works
        ) ?? [:]
        let decoded = try? container.decodeIfPresent(LossyMap<Date>.self, forKey: .stamps)
        stamps = decoded?.values
        stampsIncomplete = decoded.map(\.hadFailures) ?? container.contains(.stamps)
    }

    // `stampsIncomplete` is a reading of the archive, not data: never written back out.
    private enum CodingKeys: String, CodingKey {
        case global, fandoms, works, stamps
    }
}

nonisolated struct KudosBackupTombstone: Codable, Equatable {
    var isInsightsEvent: Bool { SyncTombstoneRecordType(rawValue: recordTypeRaw)?.isInsightsEvent ?? false }

    let id: UUID
    let recordID: UUID
    let recordTypeRaw: String
    let createdAt: Date
    let lastModifiedAt: Date
    let sourceURL: String
    let ao3WorkID: Int?
    let deletedOnDeviceID: String
    let deletionReason: String
    let signerPublicKey: String
    let signature: String

    init(tombstone: SyncTombstone) {
        id = tombstone.id
        recordID = tombstone.recordID
        recordTypeRaw = tombstone.recordTypeRaw
        createdAt = tombstone.createdAt
        lastModifiedAt = tombstone.lastModifiedAt
        sourceURL = tombstone.sourceURL
        ao3WorkID = tombstone.ao3WorkID
        deletedOnDeviceID = tombstone.deletedOnDeviceID
        deletionReason = tombstone.deletionReason
        signerPublicKey = tombstone.signerPublicKey
        signature = tombstone.signature
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case recordID
        case recordTypeRaw
        case createdAt
        case lastModifiedAt
        case sourceURL
        case ao3WorkID
        case deletedOnDeviceID
        case deletionReason
        case signerPublicKey
        case signature
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        recordID = try container.decode(UUID.self, forKey: .recordID)
        recordTypeRaw = try container.decode(String.self, forKey: .recordTypeRaw)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        lastModifiedAt = try container.decode(Date.self, forKey: .lastModifiedAt)
        sourceURL = try container.decode(String.self, forKey: .sourceURL)
        ao3WorkID = try container.decodeIfPresent(Int.self, forKey: .ao3WorkID)
        deletedOnDeviceID = try container.decode(String.self, forKey: .deletedOnDeviceID)
        deletionReason = try container.decode(String.self, forKey: .deletionReason)
        signerPublicKey = try container.decodeIfPresent(String.self, forKey: .signerPublicKey) ?? ""
        signature = try container.decodeIfPresent(String.self, forKey: .signature) ?? ""
    }
}

nonisolated struct KudosBackupWork: Codable, Equatable {
    let id: UUID
    let title: String
    let author: String
    let summary: String
    let sourceURL: String
    let dateAdded: Date
    let downloadedAt: Date?
    let createdAt: Date?
    let lastModifiedAt: Date?
    let deletedAt: Date?
    let isDeleted: Bool?
    let permanentDeletionScheduledAt: Date?
    let assetIdentifier: String?
    let isFavorite: Bool
    let hasGivenKudos: Bool
    let isSaved: Bool
    let isFinished: Bool
    /// Optional so that "this archive does not carry the field" stays tellable
    /// from "the reader turned it off". An older client that never knew about
    /// the override used to decode as `false` and, on winning the timestamp
    /// comparison, silently clear a preference it had no opinion about.
    let keepInProgressOverride: Bool?
    let readingStatusRaw: String?
    let statusChangedAt: Date??
    let stoppedAt: Date??
    let stopReasonRaw: String?
    let stopTag: String?
    let stopNote: String?
    let stackThreshold: Int?
    let stackBaselineChapterCount: Int?
    let statusWasRecorded: Bool?
    let hasEPUB: Bool
    let isComplete: Bool
    let rating: String
    let language: String
    let wordCount: Int
    let datePublished: String?
    let dateUpdated: String?
    let chapters: String
    let kudos: Int
    let comments: Int
    let bookmarks: Int
    let hits: Int
    let workWarnings: [String]
    let workCategories: [String]
    let seriesTitle: String
    let seriesPosition: Int
    let seriesURL: String
    let ao3SeriesID: Int?
    let lastSpineIndex: Int
    let lastScrollFraction: Double
    let lastReadDate: Date?
    let progressModifiedAt: Date?
    /// Android shares these update-detection fields with `SavedWork`; carrying
    /// them keeps Android→iOS→Android from resetting its chapter baseline.
    let knownChapterCount: Int?
    let lastUpdateCheck: Date?
    let workTags: [String]
    let workFandoms: [String]
    let workCharacters: [String]
    let workRelationships: [String]
    let workFreeforms: [String]
    let workTagsFetched: Bool
    let ao3Unavailable: Bool
    let isQueuedForLater: Bool
    let epubPreservationStatusRaw: String
    let metadataSyncStatusRaw: String
    let preservedAt: Date?
    let lastPreservationAttemptAt: Date?
    let lastAvailabilityCheck: Date?
    let ao3WorkID: Int?
    let userTags: [String]
    let readiumLocator: String?
    /// The macOS reader's whole-publication fraction (`SavedWork.legacyReaderProgress`).
    /// Additive on v8 like `keepInProgressOverride`. Always written, a cleared value
    /// as JSON null (`.some(nil)`); only an absent key — an older build, or Android,
    /// which strips unknown keys — decodes as nil, and that leaves the local value.
    let legacyReaderProgress: Double??
    /// 1ah's hide marker (`SavedWork.hiddenFromHistoryAt`). Additive on v8 and
    /// shaped like `legacyReaderProgress`: always written, a work shown in
    /// History as JSON null (`.some(nil)`) so reading it again on one device
    /// returns it on the others; only an absent key — an older build, Android —
    /// decodes as nil, and that leaves the local value.
    let hiddenFromHistoryAt: Date??
    /// SHA-256 of the EPUB this record was exported with, when known.
    ///
    /// Optional, and absent in every archive written before this — which is
    /// exactly what the comparisons need to tell apart from "the file is
    /// empty". No manifest version bump: later fields are added this way here
    /// (`createdAt`, `isDeleted`), and a decoder that has never heard of it is
    /// unaffected.
    let epubDigest: String?
    /// The bylines as AO3 accounts (T-541), so a restored work's authors stay tappable without
    /// a fresh AO3 request. Nil from an older archive or Android.
    let authorIdentitiesJSON: String?
    /// Omitted for older/Android records; absence never clears a local pin.
    let coverRecipeJSON: String?
    /// T-573 additive: "generated", "embedded" or "follow" (a reset); omitted when the work never had a
    /// choice. Absence never clears a local choice; an unknown value is kept as-is.
    let coverArtPreference: String?
    /// T-573 additive: when the choice was last edited; the choice merges by this alone.
    let coverArtPreferenceChangedAt: Date?
    /// Additive D3 derived fields; omitted when empty so untouched works emit no key.
    let chapterWordCountsJSON: String?
    let wordUnitRaw: String?
    /// Additive Insights provenance (T-536 D8, D9). Each key is written only when the work
    /// recorded it, so an untouched work exports none and older builds and Android never see them.
    let importSourceRaw: String?
    let importSourceSince: Date?
    let kudosAtSave: Int?
    let hitsAtSave: Int?
    let bookmarksAtSave: Int?
    let statsSavedAt: Date?
    let ageDaysAtSave: Int?
    let fandomWorksAtSave: Int?

    @MainActor
    init(work: SavedWork) {
        id = work.id
        title = work.title
        author = work.author
        summary = work.summary
        sourceURL = work.sourceURL
        dateAdded = work.dateAdded
        downloadedAt = work.downloadedAt
        createdAt = work.createdAt
        lastModifiedAt = work.lastModifiedAt
        deletedAt = work.deletedAt
        isDeleted = work.isPendingDeletion
        permanentDeletionScheduledAt = work.permanentDeletionScheduledAt
        assetIdentifier = work.effectiveAssetIdentifier
        isFavorite = work.isFavorite
        hasGivenKudos = work.hasGivenKudos
        isSaved = work.isSaved
        isFinished = work.isFinished
        keepInProgressOverride = work.keepInProgressOverride
        let recorded = work.hasRecordedStatus
        readingStatusRaw = recorded ? work.readingStatusRaw : nil
        statusChangedAt = recorded ? .some(work.statusChangedAt) : nil
        stoppedAt = recorded ? .some(work.stoppedAt) : nil
        stopReasonRaw = recorded ? work.stopReasonRaw : nil
        stopTag = recorded ? work.stopTag : nil
        stopNote = recorded ? work.stopNote : nil
        stackThreshold = recorded ? work.stackThreshold : nil
        stackBaselineChapterCount = recorded ? work.stackBaselineChapterCount : nil
        statusWasRecorded = recorded ? true : nil
        // `|| remoteEPUBPending`: a device that was promised a book and has
        // not received it yet must not publish its absence as fact. The remote
        // file is still there — the prune keeps assets by manifest work id —
        // but a false here removes the only reference to it, and the download
        // pass (`where work.hasEPUB`) then stops looking for good.
        hasEPUB = work.hasEPUB || work.remoteEPUBPending
        isComplete = work.isComplete
        rating = work.rating
        language = work.language
        wordCount = work.wordCount
        datePublished = work.datePublished
        dateUpdated = work.dateUpdated
        chapters = work.chapters
        kudos = work.kudos
        comments = work.comments
        bookmarks = work.bookmarks
        hits = work.hits
        workWarnings = work.workWarnings
        workCategories = work.workCategories
        seriesTitle = work.seriesTitle
        seriesPosition = work.seriesPosition
        seriesURL = work.seriesURL
        ao3SeriesID = work.ao3SeriesID
        lastSpineIndex = work.lastSpineIndex
        lastScrollFraction = work.lastScrollFraction
        lastReadDate = work.lastReadDate
        progressModifiedAt = work.progressModifiedAt
        knownChapterCount = work.knownChapterCount
        lastUpdateCheck = work.lastUpdateCheck
        workTags = work.workTags
        workFandoms = work.workFandoms
        workCharacters = work.workCharacters
        workRelationships = work.workRelationships
        workFreeforms = work.workFreeforms
        workTagsFetched = work.workTagsFetched
        ao3Unavailable = work.ao3Unavailable
        isQueuedForLater = work.isQueuedForLater
        epubPreservationStatusRaw = work.epubPreservationStatusRaw
        metadataSyncStatusRaw = work.metadataSyncStatusRaw
        preservedAt = work.preservedAt
        lastPreservationAttemptAt = work.lastPreservationAttemptAt
        lastAvailabilityCheck = work.lastAvailabilityCheck
        ao3WorkID = work.ao3WorkID
        userTags = work.tags.map(\.name).sorted()
        // Unconditional. `SavedWork.readiumLocator` is a plain String on every
        // platform, so this guard was discarding a value the model was holding:
        // a backup written on macOS, where the Readium reader is not built,
        // serialized nil, and restoring it onto an iPhone lost the exact
        // reading position of every work that had one.
        readiumLocator = work.readiumLocator
        legacyReaderProgress = .some(work.legacyReaderProgress)
        hiddenFromHistoryAt = .some(work.hiddenFromHistoryAt)
        epubDigest = work.epubDigest.isEmpty ? nil : work.epubDigest
        authorIdentitiesJSON = work.authorIdentitiesJSON.isEmpty ? nil : work.authorIdentitiesJSON
        coverRecipeJSON = work.coverRecipeJSON
        coverArtPreference = work.coverArtPreferenceRaw
        coverArtPreferenceChangedAt = work.coverArtPreferenceChangedAt
        chapterWordCountsJSON = work.chapterWordCountsJSON.isEmpty ? nil : work.chapterWordCountsJSON
        wordUnitRaw = work.wordUnitRaw.isEmpty ? nil : work.wordUnitRaw
        importSourceRaw = work.importSourceRaw
        importSourceSince = work.importSourceSince
        kudosAtSave = work.kudosAtSave
        hitsAtSave = work.hitsAtSave
        bookmarksAtSave = work.bookmarksAtSave
        statsSavedAt = work.statsSavedAt
        ageDaysAtSave = work.ageDaysAtSave
        fandomWorksAtSave = work.fandomWorksAtSave
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case author
        case summary
        case sourceURL
        case dateAdded
        case downloadedAt
        case createdAt
        case lastModifiedAt
        case deletedAt
        case isDeleted
        case permanentDeletionScheduledAt
        case assetIdentifier
        case isFavorite
        case hasGivenKudos
        case isSaved
        case isFinished
        case keepInProgressOverride
        case readingStatusRaw
        case statusChangedAt
        case stoppedAt
        case stopReasonRaw
        case stopTag
        case stopNote
        case stackThreshold
        case stackBaselineChapterCount
        case statusWasRecorded
        case hasEPUB
        case isComplete
        case rating
        case language
        case wordCount
        case datePublished
        case dateUpdated
        case chapters
        case kudos
        case comments
        case bookmarks
        case hits
        case workWarnings
        case workCategories
        case seriesTitle
        case seriesPosition
        case seriesURL
        case ao3SeriesID
        case lastSpineIndex
        case lastScrollFraction
        case lastReadDate
        case progressModifiedAt
        case knownChapterCount
        case lastUpdateCheck
        case workTags
        case workFandoms
        case workCharacters
        case workRelationships
        case workFreeforms
        case workTagsFetched
        case ao3Unavailable
        case isQueuedForLater
        case epubPreservationStatusRaw
        case metadataSyncStatusRaw
        case preservedAt
        case lastPreservationAttemptAt
        case lastAvailabilityCheck
        case ao3WorkID
        case userTags
        case readiumLocator
        case legacyReaderProgress
        case hiddenFromHistoryAt
        case epubDigest
        case authorIdentitiesJSON
        case coverRecipeJSON
        case coverArtPreference, coverArtPreferenceChangedAt
        case chapterWordCountsJSON
        case wordUnitRaw
        case importSourceRaw, importSourceSince
        case kudosAtSave, hitsAtSave, bookmarksAtSave, statsSavedAt, ageDaysAtSave, fandomWorksAtSave
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        author = try container.decodeIfPresent(String.self, forKey: .author) ?? ""
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL) ?? ""
        dateAdded = try container.decodeIfPresent(Date.self, forKey: .dateAdded) ?? Date()
        downloadedAt = try container.decodeIfPresent(Date.self, forKey: .downloadedAt)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        lastModifiedAt = try container.decodeIfPresent(Date.self, forKey: .lastModifiedAt)
        deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
        isDeleted = try container.decodeIfPresent(Bool.self, forKey: .isDeleted)
        permanentDeletionScheduledAt = try container.decodeIfPresent(
            Date.self,
            forKey: .permanentDeletionScheduledAt
        )
        assetIdentifier = try container.decodeIfPresent(String.self, forKey: .assetIdentifier)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        hasGivenKudos = try container.decodeIfPresent(Bool.self, forKey: .hasGivenKudos) ?? false
        isSaved = try container.decodeIfPresent(Bool.self, forKey: .isSaved) ?? false
        isFinished = try container.decodeIfPresent(Bool.self, forKey: .isFinished) ?? false
        // No `?? false`: absent must stay absent.
        keepInProgressOverride = try container.decodeIfPresent(
            Bool.self,
            forKey: .keepInProgressOverride
        )
        readingStatusRaw = try container.decodeIfPresent(String.self, forKey: .readingStatusRaw)
        statusChangedAt = container.contains(.statusChangedAt)
            ? .some(try container.decode(Date?.self, forKey: .statusChangedAt)) : nil
        stoppedAt = container.contains(.stoppedAt)
            ? .some(try container.decode(Date?.self, forKey: .stoppedAt)) : nil
        stopReasonRaw = try container.decodeIfPresent(String.self, forKey: .stopReasonRaw)
        stopTag = try container.decodeIfPresent(String.self, forKey: .stopTag)
        stopNote = try container.decodeIfPresent(String.self, forKey: .stopNote)
        stackThreshold = try container.decodeIfPresent(Int.self, forKey: .stackThreshold)
        stackBaselineChapterCount = try container.decodeIfPresent(Int.self, forKey: .stackBaselineChapterCount)
        statusWasRecorded = try container.decodeIfPresent(Bool.self, forKey: .statusWasRecorded)
        hasEPUB = try container.decodeIfPresent(Bool.self, forKey: .hasEPUB) ?? false
        isComplete = try container.decodeIfPresent(Bool.self, forKey: .isComplete) ?? false
        rating = try container.decodeIfPresent(String.self, forKey: .rating) ?? ""
        language = try container.decodeIfPresent(String.self, forKey: .language) ?? ""
        wordCount = try container.decodeIfPresent(Int.self, forKey: .wordCount) ?? 0
        datePublished = try container.decodeIfPresent(String.self, forKey: .datePublished)
        dateUpdated = try container.decodeIfPresent(String.self, forKey: .dateUpdated)
        chapters = try container.decodeIfPresent(String.self, forKey: .chapters) ?? ""
        kudos = try container.decodeIfPresent(Int.self, forKey: .kudos) ?? 0
        comments = try container.decodeIfPresent(Int.self, forKey: .comments) ?? 0
        bookmarks = try container.decodeIfPresent(Int.self, forKey: .bookmarks) ?? 0
        hits = try container.decodeIfPresent(Int.self, forKey: .hits) ?? 0
        workWarnings = try container.decodeIfPresent([String].self, forKey: .workWarnings) ?? []
        workCategories = try container.decodeIfPresent([String].self, forKey: .workCategories) ?? []
        seriesTitle = try container.decodeIfPresent(String.self, forKey: .seriesTitle) ?? ""
        seriesPosition = try container.decodeIfPresent(Int.self, forKey: .seriesPosition) ?? 0
        seriesURL = try container.decodeIfPresent(String.self, forKey: .seriesURL) ?? ""
        ao3SeriesID = try container.decodeIfPresent(Int.self, forKey: .ao3SeriesID)
        lastSpineIndex = try container.decodeIfPresent(Int.self, forKey: .lastSpineIndex) ?? 0
        lastScrollFraction = try container.decodeIfPresent(Double.self, forKey: .lastScrollFraction) ?? 0
        lastReadDate = try container.decodeIfPresent(Date.self, forKey: .lastReadDate)
        progressModifiedAt = try container.decodeIfPresent(Date.self, forKey: .progressModifiedAt)
        knownChapterCount = try container.decodeIfPresent(Int.self, forKey: .knownChapterCount)
        lastUpdateCheck = try container.decodeIfPresent(Date.self, forKey: .lastUpdateCheck)
        workTags = try container.decodeIfPresent([String].self, forKey: .workTags) ?? []
        workFandoms = try container.decodeIfPresent([String].self, forKey: .workFandoms) ?? []
        workCharacters = try container.decodeIfPresent([String].self, forKey: .workCharacters) ?? []
        workRelationships = try container.decodeIfPresent([String].self, forKey: .workRelationships) ?? []
        workFreeforms = try container.decodeIfPresent([String].self, forKey: .workFreeforms) ?? []
        workTagsFetched = try container.decodeIfPresent(Bool.self, forKey: .workTagsFetched) ?? false
        ao3Unavailable = try container.decodeIfPresent(Bool.self, forKey: .ao3Unavailable) ?? false
        isQueuedForLater = try container.decodeIfPresent(Bool.self, forKey: .isQueuedForLater) ?? false
        epubPreservationStatusRaw = try container.decodeIfPresent(
            String.self,
            forKey: .epubPreservationStatusRaw
        ) ?? EPUBPreservationStatus.notPreserved.rawValue
        metadataSyncStatusRaw = try container.decodeIfPresent(
            String.self,
            forKey: .metadataSyncStatusRaw
        ) ?? MetadataSyncStatus.unknown.rawValue
        preservedAt = try container.decodeIfPresent(Date.self, forKey: .preservedAt)
        lastPreservationAttemptAt = try container.decodeIfPresent(
            Date.self,
            forKey: .lastPreservationAttemptAt
        )
        lastAvailabilityCheck = try container.decodeIfPresent(Date.self, forKey: .lastAvailabilityCheck)
        ao3WorkID = try container.decodeIfPresent(Int.self, forKey: .ao3WorkID)
        userTags = try container.decodeIfPresent([String].self, forKey: .userTags) ?? []
        readiumLocator = try container.decodeIfPresent(String.self, forKey: .readiumLocator)
        legacyReaderProgress = container.contains(.legacyReaderProgress)
            ? .some(try container.decode(Double?.self, forKey: .legacyReaderProgress)) : nil
        hiddenFromHistoryAt = container.contains(.hiddenFromHistoryAt)
            ? .some(try container.decode(Date?.self, forKey: .hiddenFromHistoryAt)) : nil
        epubDigest = try container.decodeIfPresent(String.self, forKey: .epubDigest)
        authorIdentitiesJSON = try? container.decodeIfPresent(String.self, forKey: .authorIdentitiesJSON)
        coverRecipeJSON = try container.decodeIfPresent(String.self, forKey: .coverRecipeJSON)
        coverArtPreference = try? container.decodeIfPresent(String.self, forKey: .coverArtPreference)
        coverArtPreferenceChangedAt = try? container.decodeIfPresent(Date.self, forKey: .coverArtPreferenceChangedAt)
        chapterWordCountsJSON = try container.decodeIfPresent(String.self, forKey: .chapterWordCountsJSON)
        wordUnitRaw = try container.decodeIfPresent(String.self, forKey: .wordUnitRaw)
        importSourceRaw = try container.decodeIfPresent(String.self, forKey: .importSourceRaw)
        importSourceSince = try container.decodeIfPresent(Date.self, forKey: .importSourceSince)
        kudosAtSave = try container.decodeIfPresent(Int.self, forKey: .kudosAtSave)
        hitsAtSave = try container.decodeIfPresent(Int.self, forKey: .hitsAtSave)
        bookmarksAtSave = try container.decodeIfPresent(Int.self, forKey: .bookmarksAtSave)
        statsSavedAt = try container.decodeIfPresent(Date.self, forKey: .statsSavedAt)
        ageDaysAtSave = try container.decodeIfPresent(Int.self, forKey: .ageDaysAtSave)
        fandomWorksAtSave = try container.decodeIfPresent(Int.self, forKey: .fandomWorksAtSave)
    }
}

nonisolated struct KudosBackupBookmark: Codable, Equatable {
    let id: UUID
    let title: String
    let urlString: String
    let dateAdded: Date

    private enum CodingKeys: String, CodingKey {
        case id, title, urlString, dateAdded
    }

    @MainActor
    init(bookmark: Bookmark) {
        id = bookmark.id
        title = bookmark.title
        urlString = bookmark.urlString
        dateAdded = bookmark.dateAdded
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Pre-G6 archives have no bookmark id. A fresh UUID cannot match a
        // local tombstone, so those older snapshots still cannot be
        // suppressed by id — only archives written after this field exist.
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try container.decode(String.self, forKey: .title)
        urlString = try container.decode(String.self, forKey: .urlString)
        dateAdded = try container.decode(Date.self, forKey: .dateAdded)
    }
}

nonisolated struct KudosBackupFont: Codable, Equatable {
    let name: String
    let fileName: String
    let dateAdded: Date

    @MainActor
    init(font: CustomFont) {
        name = font.name
        fileName = font.fileName
        dateAdded = font.dateAdded
    }
}

/// Transport form of a named AO3 search. Mirrors Android's `BackupSavedSearch`
/// (`id`, `name`, `dateAdded`, `filters` as a nested JSON object).
///
/// `filters` is `AO3SearchFilters` (Codable) so it encodes as a nested object,
/// not a string — Android declares the field `JsonObject` and rejects anything
/// else. Dates ride the same fractional-seconds ISO-8601 strategy as every other
/// manifest date (`Instant.parse` / `OffsetDateTime.parse` compatible).
nonisolated struct KudosBackupSavedSearch: Codable, Equatable {
    let id: UUID
    let name: String
    let dateAdded: Date
    let filters: AO3SearchFilters
    let lastOpenedAt: Date?

    @MainActor
    init(savedSearch: SavedSearch) {
        id = savedSearch.id
        name = savedSearch.name
        dateAdded = savedSearch.dateAdded
        filters = savedSearch.filters
        lastOpenedAt = savedSearch.lastOpenedAt
    }

    init(id: UUID, name: String, dateAdded: Date, filters: AO3SearchFilters, lastOpenedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.dateAdded = dateAdded
        self.filters = filters
        self.lastOpenedAt = lastOpenedAt
    }
}

nonisolated struct KudosBackupQueueSearchLink: Codable, Equatable {
    let searchID: UUID
    let lastCheckedAt: Date?
    let newResultCount: Int?

    @MainActor init(link: QueueSavedSearchLink) {
        searchID = link.search?.id ?? UUID()
        lastCheckedAt = link.lastCheckedAt
        newResultCount = link.newResultCount
    }
}

/// Lossless JSON value used to carry unknown keys on future queue-source kinds
/// through SwiftData and back out to `.kudosbackup` / Folder Sync untouched.
nonisolated enum KudosBackupJSONValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([KudosBackupJSONValue])
    case object([String: KudosBackupJSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            self = .double(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([KudosBackupJSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: KudosBackupJSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .int(value): try container.encode(value)
        case let .double(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

/// Additive backup representation of a non-search queue source (author, series,
/// tag, or an unknown kind from a newer build kept verbatim with any extra keys).
nonisolated struct KudosBackupQueueSource: Codable, Equatable {
    let id: UUID
    let kindRaw: String
    let targetKey: String
    let displayName: String?
    let subtitle: String?
    let authorUsername: String?
    let authorPseud: String?
    let ao3SeriesID: Int?
    let tagName: String?
    let tagCategoryRaw: String?
    let urlString: String?
    let dateAdded: Date?
    let lastOpenedAt: Date?
    let lastCheckedAt: Date?
    let newResultCount: Int?
    let unknownFields: [String: KudosBackupJSONValue]?

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, kindRaw, targetKey, displayName, subtitle
        case authorUsername, authorPseud, ao3SeriesID, tagName, tagCategoryRaw
        case urlString, dateAdded, lastOpenedAt, lastCheckedAt, newResultCount
    }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ stringValue: String) { self.stringValue = stringValue }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private static let knownKeyNames = Set(CodingKeys.allCases.map(\.rawValue))

    @MainActor
    init(link: QueueSavedSearchLink) {
        id = link.id
        kindRaw = link.effectiveSourceKindRaw
        targetKey = link.targetKey ?? ""
        displayName = link.displayName
        subtitle = link.subtitle
        authorUsername = link.authorUsername
        authorPseud = link.authorPseud
        ao3SeriesID = link.ao3SeriesID
        tagName = link.tagName
        tagCategoryRaw = link.tagCategoryRaw
        urlString = link.urlString
        dateAdded = link.dateAdded
        lastOpenedAt = link.lastOpenedAt
        lastCheckedAt = link.lastCheckedAt
        newResultCount = link.newResultCount
        unknownFields = Self.decodeUnknownFields(from: link.unknownPayloadJSON)
    }

    init(
        id: UUID = UUID(),
        kindRaw: String,
        targetKey: String,
        displayName: String? = nil,
        subtitle: String? = nil,
        authorUsername: String? = nil,
        authorPseud: String? = nil,
        ao3SeriesID: Int? = nil,
        tagName: String? = nil,
        tagCategoryRaw: String? = nil,
        urlString: String? = nil,
        dateAdded: Date? = nil,
        lastOpenedAt: Date? = nil,
        lastCheckedAt: Date? = nil,
        newResultCount: Int? = nil,
        unknownFields: [String: KudosBackupJSONValue]? = nil
    ) {
        self.id = id
        self.kindRaw = kindRaw
        self.targetKey = targetKey
        self.displayName = displayName
        self.subtitle = subtitle
        self.authorUsername = authorUsername
        self.authorPseud = authorPseud
        self.ao3SeriesID = ao3SeriesID
        self.tagName = tagName
        self.tagCategoryRaw = tagCategoryRaw
        self.urlString = urlString
        self.dateAdded = dateAdded
        self.lastOpenedAt = lastOpenedAt
        self.lastCheckedAt = lastCheckedAt
        self.newResultCount = newResultCount
        self.unknownFields = unknownFields?.isEmpty == true ? nil : unknownFields
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kindRaw = try container.decodeIfPresent(String.self, forKey: .kindRaw) ?? ""
        targetKey = try container.decodeIfPresent(String.self, forKey: .targetKey) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        authorUsername = try container.decodeIfPresent(String.self, forKey: .authorUsername)
        authorPseud = try container.decodeIfPresent(String.self, forKey: .authorPseud)
        ao3SeriesID = try container.decodeIfPresent(Int.self, forKey: .ao3SeriesID)
        tagName = try container.decodeIfPresent(String.self, forKey: .tagName)
        tagCategoryRaw = try container.decodeIfPresent(String.self, forKey: .tagCategoryRaw)
        urlString = try container.decodeIfPresent(String.self, forKey: .urlString)
        dateAdded = try container.decodeIfPresent(Date.self, forKey: .dateAdded)
        lastOpenedAt = try container.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        lastCheckedAt = try container.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        newResultCount = try container.decodeIfPresent(Int.self, forKey: .newResultCount)
        let dynamic = try decoder.container(keyedBy: DynamicKey.self)
        var extras: [String: KudosBackupJSONValue] = [:]
        for key in dynamic.allKeys where !Self.knownKeyNames.contains(key.stringValue) {
            if let value = try? dynamic.decode(KudosBackupJSONValue.self, forKey: key) {
                extras[key.stringValue] = value
            }
        }
        unknownFields = extras.isEmpty ? nil : extras
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicKey.self)
        try container.encode(id, forKey: DynamicKey(CodingKeys.id.rawValue))
        try container.encode(kindRaw, forKey: DynamicKey(CodingKeys.kindRaw.rawValue))
        try container.encode(targetKey, forKey: DynamicKey(CodingKeys.targetKey.rawValue))
        try container.encodeIfPresent(displayName, forKey: DynamicKey(CodingKeys.displayName.rawValue))
        try container.encodeIfPresent(subtitle, forKey: DynamicKey(CodingKeys.subtitle.rawValue))
        try container.encodeIfPresent(authorUsername, forKey: DynamicKey(CodingKeys.authorUsername.rawValue))
        try container.encodeIfPresent(authorPseud, forKey: DynamicKey(CodingKeys.authorPseud.rawValue))
        try container.encodeIfPresent(ao3SeriesID, forKey: DynamicKey(CodingKeys.ao3SeriesID.rawValue))
        try container.encodeIfPresent(tagName, forKey: DynamicKey(CodingKeys.tagName.rawValue))
        try container.encodeIfPresent(tagCategoryRaw, forKey: DynamicKey(CodingKeys.tagCategoryRaw.rawValue))
        try container.encodeIfPresent(urlString, forKey: DynamicKey(CodingKeys.urlString.rawValue))
        try container.encodeIfPresent(dateAdded, forKey: DynamicKey(CodingKeys.dateAdded.rawValue))
        try container.encodeIfPresent(lastOpenedAt, forKey: DynamicKey(CodingKeys.lastOpenedAt.rawValue))
        try container.encodeIfPresent(lastCheckedAt, forKey: DynamicKey(CodingKeys.lastCheckedAt.rawValue))
        try container.encodeIfPresent(newResultCount, forKey: DynamicKey(CodingKeys.newResultCount.rawValue))
        if let unknownFields {
            for keyName in unknownFields.keys.sorted() where !Self.knownKeyNames.contains(keyName) {
                if let value = unknownFields[keyName] {
                    try container.encode(value, forKey: DynamicKey(keyName))
                }
            }
        }
    }

    var encodedUnknownPayloadJSON: String? {
        guard let unknownFields, !unknownFields.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(unknownFields) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func decodeUnknownFields(from json: String?) -> [String: KudosBackupJSONValue]? {
        guard let json, !json.isEmpty, let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: KudosBackupJSONValue].self, from: data),
              !decoded.isEmpty
        else { return nil }
        return decoded
    }
}

/// Transport form of one reading-history row. Additive on v8; missing keys
/// decode to the empty defaults so a v7/v8 archive without this array still
/// imports.
nonisolated struct KudosBackupReadingSession: Codable, Equatable {
    let id: UUID
    let workID: UUID
    let ao3WorkID: Int?
    let sourceURL: String
    let workTitle: String
    let startedAt: Date
    let endedAt: Date
    let durationSeconds: Double
    let tzOffsetSeconds: Int?
    let startProgress: Double?
    let startSpineIndex: Int?
    let modeRaw: String?
    let playbackRate: Double?
    let activeSeconds: Double?
    let deviceID: String?
    let rulesVersion: Int?
    let fandoms: [String]?
    let relationships: [String]?
    let characters: [String]?
    let freeformTags: [String]?
    let rating: String?
    let warnings: [String]?
    let categories: [String]?
    let authorAccounts: [String]?
    let language: String?
    let isCompleteAtVisit: Bool?
    let metadataSnapshotRecorded: Bool?
    let ao3SeriesID: Int??
    let seriesPosition: Int?
    let publishedYear: Int??
    /// D7 (T-536), additive: omitted when the sitting recorded no chapter signal.
    let chapterSecondsJSON: String?
    let chapterWordsJSON: String?
    let skimmedChaptersJSON: String?
    let skimmedStoryChaptersJSON: String?
    let reachedStoryChaptersJSON: String?
    let endedAtChapterEnd: Bool?
    let peekedAtEnding: Bool?
    let lastSpineIndex: Int
    let chapterTitle: String
    let endingProgress: Double
    let wordCount: Int
    let chapterCountAtVisit: Int
    let didFinish: Bool
    let lastModifiedAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, workID, ao3WorkID, sourceURL, workTitle, startedAt, endedAt
        case durationSeconds, lastSpineIndex, chapterTitle, endingProgress
        case tzOffsetSeconds, startProgress, startSpineIndex, modeRaw
        case playbackRate, activeSeconds, deviceID, rulesVersion
        case fandoms
        case relationships
        case characters
        case freeformTags
        case rating
        case warnings
        case categories
        case authorAccounts
        case language
        case isCompleteAtVisit
        case metadataSnapshotRecorded
        case ao3SeriesID
        case seriesPosition
        case publishedYear
        case chapterSecondsJSON, chapterWordsJSON, skimmedChaptersJSON, skimmedStoryChaptersJSON
        case reachedStoryChaptersJSON, endedAtChapterEnd, peekedAtEnding
        case wordCount, chapterCountAtVisit, didFinish, lastModifiedAt
    }

    @MainActor
    init(session: ReadingSession) {
        id = session.id
        workID = session.workID
        ao3WorkID = session.ao3WorkID
        sourceURL = session.sourceURL
        workTitle = session.workTitle
        startedAt = session.startedAt
        endedAt = session.endedAt
        durationSeconds = session.durationSeconds
        tzOffsetSeconds = session.tzOffsetSeconds
        startProgress = session.startProgress
        startSpineIndex = session.startSpineIndex
        // A sitting from before T-516, an older build or Android (rulesVersion 0) recorded none of
        // these. Leave the keys out, so such an archive re-exports unchanged.
        let recorded = session.rulesVersion > 0
        modeRaw = recorded ? session.modeRaw : nil
        playbackRate = session.playbackRate
        activeSeconds = session.activeSeconds
        deviceID = session.deviceID.isEmpty ? nil : session.deviceID
        rulesVersion = recorded ? session.rulesVersion : nil
        let snapshot = session.metadataSnapshotRecorded
        fandoms = snapshot ? session.fandoms : nil
        relationships = snapshot ? session.relationships : nil
        characters = snapshot ? session.characters : nil
        freeformTags = snapshot ? session.freeformTags : nil
        rating = snapshot ? session.rating : nil
        warnings = snapshot ? session.warnings : nil
        categories = snapshot ? session.categories : nil
        authorAccounts = snapshot ? session.authorAccounts : nil
        language = snapshot ? session.language : nil
        metadataSnapshotRecorded = snapshot ? true : nil
        isCompleteAtVisit = snapshot ? session.isCompleteAtVisit : nil
        ao3SeriesID = snapshot ? .some(session.ao3SeriesID) : nil
        seriesPosition = snapshot ? session.seriesPosition : nil
        publishedYear = snapshot ? .some(session.publishedYear) : nil
        chapterSecondsJSON = session.chapterSecondsJSON
        chapterWordsJSON = session.chapterWordsJSON
        skimmedChaptersJSON = session.skimmedChaptersJSON
        skimmedStoryChaptersJSON = session.skimmedStoryChaptersJSON
        reachedStoryChaptersJSON = session.reachedStoryChaptersJSON
        endedAtChapterEnd = session.endedAtChapterEnd
        peekedAtEnding = session.peekedAtEnding
        lastSpineIndex = session.lastSpineIndex
        chapterTitle = session.chapterTitle
        endingProgress = session.endingProgress
        wordCount = session.wordCount
        chapterCountAtVisit = session.chapterCountAtVisit
        didFinish = session.didFinish
        lastModifiedAt = session.lastModifiedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        workID = try container.decodeIfPresent(UUID.self, forKey: .workID) ?? UUID()
        ao3WorkID = try container.decodeIfPresent(Int.self, forKey: .ao3WorkID)
        sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL) ?? ""
        workTitle = try container.decodeIfPresent(String.self, forKey: .workTitle) ?? ""
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date()
        endedAt = try container.decodeIfPresent(Date.self, forKey: .endedAt) ?? startedAt
        durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        tzOffsetSeconds = try container.decodeIfPresent(Int.self, forKey: .tzOffsetSeconds)
        startProgress = try container.decodeIfPresent(Double.self, forKey: .startProgress)
        startSpineIndex = try container.decodeIfPresent(Int.self, forKey: .startSpineIndex)
        modeRaw = try container.decodeIfPresent(String.self, forKey: .modeRaw)
        playbackRate = try container.decodeIfPresent(Double.self, forKey: .playbackRate)
        activeSeconds = try container.decodeIfPresent(Double.self, forKey: .activeSeconds)
        deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID)
        rulesVersion = try container.decodeIfPresent(Int.self, forKey: .rulesVersion)
        fandoms = try container.decodeIfPresent([String].self, forKey: .fandoms)
        relationships = try container.decodeIfPresent([String].self, forKey: .relationships)
        characters = try container.decodeIfPresent([String].self, forKey: .characters)
        freeformTags = try container.decodeIfPresent([String].self, forKey: .freeformTags)
        rating = try container.decodeIfPresent(String.self, forKey: .rating)
        warnings = try container.decodeIfPresent([String].self, forKey: .warnings)
        categories = try container.decodeIfPresent([String].self, forKey: .categories)
        authorAccounts = try container.decodeIfPresent([String].self, forKey: .authorAccounts)
        language = try container.decodeIfPresent(String.self, forKey: .language)
        isCompleteAtVisit = try container.decodeIfPresent(Bool.self, forKey: .isCompleteAtVisit)
        metadataSnapshotRecorded = try container.decodeIfPresent(Bool.self, forKey: .metadataSnapshotRecorded)
        ao3SeriesID = container.contains(.ao3SeriesID)
            ? .some(try container.decode(Int?.self, forKey: .ao3SeriesID)) : nil
        seriesPosition = try container.decodeIfPresent(Int.self, forKey: .seriesPosition)
        publishedYear = container.contains(.publishedYear)
            ? .some(try container.decode(Int?.self, forKey: .publishedYear)) : nil
        chapterSecondsJSON = try container.decodeIfPresent(String.self, forKey: .chapterSecondsJSON)
        chapterWordsJSON = try container.decodeIfPresent(String.self, forKey: .chapterWordsJSON)
        skimmedChaptersJSON = try container.decodeIfPresent(String.self, forKey: .skimmedChaptersJSON)
        skimmedStoryChaptersJSON = try container.decodeIfPresent(String.self, forKey: .skimmedStoryChaptersJSON)
        reachedStoryChaptersJSON = try container.decodeIfPresent(String.self, forKey: .reachedStoryChaptersJSON)
        endedAtChapterEnd = try container.decodeIfPresent(Bool.self, forKey: .endedAtChapterEnd)
        peekedAtEnding = try container.decodeIfPresent(Bool.self, forKey: .peekedAtEnding)
        lastSpineIndex = try container.decodeIfPresent(Int.self, forKey: .lastSpineIndex) ?? 0
        chapterTitle = try container.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        endingProgress = try container.decodeIfPresent(Double.self, forKey: .endingProgress) ?? 0
        wordCount = try container.decodeIfPresent(Int.self, forKey: .wordCount) ?? 0
        chapterCountAtVisit = try container.decodeIfPresent(Int.self, forKey: .chapterCountAtVisit) ?? 0
        didFinish = try container.decodeIfPresent(Bool.self, forKey: .didFinish) ?? false
        lastModifiedAt = try container.decodeIfPresent(Date.self, forKey: .lastModifiedAt) ?? endedAt
    }
}

nonisolated struct KudosBackupReadingFavorite: Codable, Equatable {
    let id: UUID
    let kindRaw: String
    let targetKey: String
    let displayName: String
    let createdAt: Date
    let lastModifiedAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, kindRaw, targetKey, displayName, createdAt, lastModifiedAt
    }

    @MainActor
    init(favorite: ReadingFavorite) {
        id = favorite.id
        kindRaw = favorite.kindRaw
        targetKey = favorite.targetKey
        displayName = favorite.displayName
        createdAt = favorite.createdAt
        lastModifiedAt = favorite.lastModifiedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kindRaw = try container.decodeIfPresent(String.self, forKey: .kindRaw)
            ?? ReadingFavoriteKind.work.rawValue
        targetKey = try container.decodeIfPresent(String.self, forKey: .targetKey) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastModifiedAt = try container.decodeIfPresent(Date.self, forKey: .lastModifiedAt) ?? createdAt
    }
}

nonisolated struct KudosBackupFandomReadWatermark: Codable, Equatable {
    let id: UUID
    let fandomName: String
    let lastVisitedAt: Date
    let newestWorkIDSeen: Int?
    let newestWorkTitleSeen: String
    let lastModifiedAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, fandomName, lastVisitedAt, newestWorkIDSeen, newestWorkTitleSeen
        case lastModifiedAt
    }

    @MainActor
    init(watermark: FandomReadWatermark) {
        id = watermark.id
        fandomName = watermark.fandomName
        lastVisitedAt = watermark.lastVisitedAt
        newestWorkIDSeen = watermark.newestWorkIDSeen
        newestWorkTitleSeen = watermark.newestWorkTitleSeen
        lastModifiedAt = watermark.lastModifiedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        fandomName = try container.decodeIfPresent(String.self, forKey: .fandomName) ?? ""
        lastVisitedAt = try container.decodeIfPresent(Date.self, forKey: .lastVisitedAt) ?? Date()
        newestWorkIDSeen = try container.decodeIfPresent(Int.self, forKey: .newestWorkIDSeen)
        newestWorkTitleSeen = try container.decodeIfPresent(String.self, forKey: .newestWorkTitleSeen)
            ?? ""
        lastModifiedAt = try container.decodeIfPresent(Date.self, forKey: .lastModifiedAt)
            ?? lastVisitedAt
    }
}

/// Additive backup representation of `FollowedTag`. Optional runtime values leave
/// `nil` rather than emitting placeholder keys until a feed check or user edit sets them.
nonisolated struct KudosBackupFollowedTag: Codable, Equatable {
    let id: UUID
    let ao3TagID: Int
    let name: String
    let tagCategoryRaw: String?
    let tagURLString: String?
    let showOnHome: Bool
    let completeOnly: Bool
    let hideExplicit: Bool
    let followedAt: Date
    let lastCheckedAt: Date?
    let lastSeenWorkID: Int?
    let lastSeenPublishedAt: Date?
    let seenWorkIDs: [Int]?
    let lastModifiedAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, ao3TagID, name, tagCategoryRaw, tagURLString
        case showOnHome, completeOnly, hideExplicit
        case followedAt, lastCheckedAt, lastSeenWorkID, lastSeenPublishedAt, seenWorkIDs
        case lastModifiedAt
    }

    @MainActor
    init(tag: FollowedTag) {
        id = tag.id
        ao3TagID = tag.ao3TagID
        name = tag.name
        tagCategoryRaw = tag.tagCategoryRaw
        tagURLString = tag.tagURLString
        showOnHome = tag.showOnHome
        completeOnly = tag.completeOnly
        hideExplicit = tag.hideExplicit
        followedAt = tag.followedAt
        lastCheckedAt = tag.lastCheckedAt
        lastSeenWorkID = tag.lastSeenWorkID
        lastSeenPublishedAt = tag.lastSeenPublishedAt
        let ids = tag.seenWorkIDs
        seenWorkIDs = ids.isEmpty ? nil : ids
        lastModifiedAt = tag.lastModifiedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        ao3TagID = try container.decodeIfPresent(Int.self, forKey: .ao3TagID) ?? 0
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        tagCategoryRaw = try container.decodeIfPresent(String.self, forKey: .tagCategoryRaw)
        tagURLString = try container.decodeIfPresent(String.self, forKey: .tagURLString)
        showOnHome = try container.decodeIfPresent(Bool.self, forKey: .showOnHome) ?? true
        completeOnly = try container.decodeIfPresent(Bool.self, forKey: .completeOnly) ?? false
        hideExplicit = try container.decodeIfPresent(Bool.self, forKey: .hideExplicit) ?? false
        followedAt = try container.decodeIfPresent(Date.self, forKey: .followedAt) ?? Date()
        lastCheckedAt = try container.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        lastSeenWorkID = try container.decodeIfPresent(Int.self, forKey: .lastSeenWorkID)
        lastSeenPublishedAt = try container.decodeIfPresent(Date.self, forKey: .lastSeenPublishedAt)
        let decodedIDs = try container.decodeIfPresent([Int].self, forKey: .seenWorkIDs)
        seenWorkIDs = decodedIDs?.isEmpty == true ? nil : decodedIDs
        lastModifiedAt = try container.decodeIfPresent(Date.self, forKey: .lastModifiedAt)
            ?? followedAt
    }
}

/// Codable backup entry for a learned AO3 canonical tag alias (`TagAlias`).
nonisolated struct KudosBackupTagAlias: Codable, Equatable {
    let id: UUID
    let name: String
    let canonicalName: String
    let kindRaw: String
    let parentFandoms: [String]?
    let learnedAt: Date
    let lastModifiedAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, name, canonicalName, kindRaw, parentFandoms, learnedAt, lastModifiedAt
    }

    @MainActor
    init(alias: TagAlias) {
        id = alias.id
        name = alias.name
        canonicalName = alias.canonicalName
        kindRaw = alias.kindRaw
        let parents = LearnedTagAlias.normalizedParentFandoms(alias.parentFandoms)
        parentFandoms = parents.isEmpty ? nil : parents
        learnedAt = alias.learnedAt
        lastModifiedAt = alias.lastModifiedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = (try container.decodeIfPresent(String.self, forKey: .name) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        canonicalName = (try container.decodeIfPresent(String.self, forKey: .canonicalName) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        kindRaw = try container.decodeIfPresent(String.self, forKey: .kindRaw)
            ?? TagAliasKind.freeform.rawValue
        let decodedParents = try container.decodeIfPresent([String].self, forKey: .parentFandoms)
            .map(LearnedTagAlias.normalizedParentFandoms)
        parentFandoms = decodedParents?.isEmpty == true ? nil : decodedParents
        learnedAt = try container.decodeIfPresent(Date.self, forKey: .learnedAt) ?? Date()
        lastModifiedAt = try container.decodeIfPresent(Date.self, forKey: .lastModifiedAt)
            ?? learnedAt
    }
}

/// Matches Android `BackupCollection` (`backup/BackupManifest.kt`):
/// `id`, `name`, `dateAdded`, `workIDs`, optional `description`/`sortOrder`
/// (`String?` / `Int?`), plus the Apple sync tombstone fields.
///
/// `description` and `sortOrder` are passthrough for Android. iOS does not edit
/// them in UI — they exist so a restore does not destroy the other platform's
/// data. Decoded with optional synthesis (`decodeIfPresent`); nil encodes as
/// *absent* (Swift `encodeIfPresent`), matching Android `BackupJson`
/// (`explicitNulls = false`) so null stays null rather than becoming `""`.
nonisolated struct KudosBackupCollection: Codable, Equatable {
    let id: UUID
    let name: String
    let dateAdded: Date
    let createdAt: Date?
    let lastModifiedAt: Date?
    let deletedAt: Date?
    let isDeleted: Bool?
    let permanentDeletionScheduledAt: Date?
    let syncStatusRaw: String?
    let workIDs: [UUID]
    /// Android `BackupCollection.description: String?` — wire key `description`.
    let description: String?
    /// Android `BackupCollection.sortOrder: Int?` — wire key `sortOrder`.
    let sortOrder: Int?
    /// 1bk's stored collection colour. Optional and added after v8, so it decodes
    /// as `nil` from every older archive and from Android, which does not write
    /// it — and `nil` is exactly "take the colour from the name", the state those
    /// archives were written in. Same additive shape as `ReadingQueue.hue`.
    let hue: Double?
    /// The exact "+" colour (`WorkCollection.colorHex`). Additive like `hue`;
    /// merged with it by `SyncMerge.chosenColor`.
    let colorHex: String?
    /// 1bk's Behaviour group. Additive optionals for the same reason as `hue`:
    /// an older archive and Android carry neither, and `nil` there is the state
    /// they were written in — never asked, and not shown on Home.
    let keepsWorksOffline: Bool?
    let showsOnHome: Bool?
    /// 1bk's manual work order. Additive and optional; `nil` from an older
    /// archive or Android means "never reordered", which is the state they were
    /// written in.
    let workOrderRaw: String?
    /// When a work last joined or left the shelf (T-541). Nil from an older archive or Android.
    let lastMembershipChangedAt: Date?

    @MainActor
    init(collection: WorkCollection) {
        id = collection.id
        name = collection.name
        dateAdded = collection.dateAdded
        createdAt = collection.createdAt
        lastModifiedAt = collection.lastModifiedAt
        deletedAt = collection.deletedAt
        isDeleted = collection.isPendingDeletion
        permanentDeletionScheduledAt = collection.permanentDeletionScheduledAt
        syncStatusRaw = collection.syncStatusRaw
        workIDs = collection.works.map(\.id).sorted { $0.uuidString < $1.uuidString }
        description = collection.collectionDescription
        sortOrder = collection.sortOrder
        hue = collection.hue
        colorHex = collection.colorHex
        keepsWorksOffline = collection.keepsWorksOffline
        showsOnHome = collection.showsOnHome
        workOrderRaw = collection.workOrderRaw
        lastMembershipChangedAt = collection.lastMembershipChangedAt
    }
}

nonisolated struct KudosBackupReadingQueue: Codable, Equatable {
    let id: UUID
    let name: String
    let kindRaw: String
    let sortOrder: Int
    let dateCreated: Date
    let dateUpdated: Date
    let lastMembershipChangedAt: Date?
    let deletedAt: Date?
    let isDeleted: Bool?
    let permanentDeletionScheduledAt: Date?
    /// 1j's stored queue colour. Optional and added after v8, so it decodes as
    /// `nil` from every older archive and from Android, which does not write it —
    /// and `nil` is exactly "take the colour from the name", the state those
    /// archives were written in. No version bump: this is additive, and the
    /// existing optional fields here were added the same way.
    let hue: Double?
    /// The exact "+" colour (`ReadingQueue.colorHex`), owner call 2026-10-01.
    /// Additive like `hue`, no version bump: an older archive or Android carries
    /// none, and `SyncMerge.chosenColor` keeps a local one through it.
    let colorHex: String?
    /// 1h/1i's queue tags, by name — the same identity `SavedWork`'s `userTags`
    /// uses, because they are the same `Tag`. Optional and additive for the same
    /// reason as `hue`.
    let tagNames: [String]?
    /// 1i's pin and 1h's offline choice. Optional and additive for the same
    /// reason as `hue` and `tagNames`: an older archive, or Android, simply
    /// does not carry them, and `nil` is the state those archives were written
    /// in — unpinned, and never asked about offline.
    let isPinned: Bool?
    let keepsWorksOffline: Bool?
    /// 1h's queue description (`ReadingQueue.notes`). Optional and additive like
    /// `hue`: an older archive or Android carries none, and `nil` there is "no
    /// description", never an instruction to clear one.
    let notes: String?
    /// T-533 smart-queue rules. One JSON string, omitted when the queue has
    /// none. An older archive or Android drops the key; import must not treat
    /// that as "clear the rules". No manifest version bump.
    let smartRulesJSON: String?
    let searchSources: [KudosBackupQueueSearchLink]?
    let searchSourcesModifiedAt: Date?
    /// T-530 non-search queue sources (author, series, tag, and unknown future
    /// kinds preserved verbatim). Additive on v8; omitted when unrecorded/empty.
    let sources: [KudosBackupQueueSource]?
    let sourcesModifiedAt: Date?

    @MainActor
    init(queue: ReadingQueue) {
        id = queue.id
        name = queue.name
        kindRaw = queue.kindRaw
        sortOrder = queue.sortOrder
        dateCreated = queue.dateCreated
        dateUpdated = queue.dateUpdated
        lastMembershipChangedAt = queue.lastMembershipChangedAt
        deletedAt = queue.deletedAt
        isDeleted = queue.isPendingDeletion
        permanentDeletionScheduledAt = queue.permanentDeletionScheduledAt
        hue = queue.hue
        colorHex = queue.colorHex
        tagNames = queue.tags.map(\.name).sorted()
        isPinned = queue.isPinned
        keepsWorksOffline = queue.kind == .smart ? false : queue.keepsWorksOffline
        notes = queue.notes
        // Rules travel only on a queue whose kind uses them, so a custom queue
        // never carries rules that would read as a smart queue elsewhere.
        smartRulesJSON = queue.kindRaw == ReadingQueueKind.custom.rawValue || queue.kind == .savedForLater
            ? nil : queue.smartRulesJSON
        let links = queue.kind == .smart
            ? []
            : queue.searchLinks.filter { $0.isSavedSearchSource && $0.search != nil }
        searchSources = queue.kind == .smart || (queue.searchSourcesModifiedAt == nil && links.isEmpty)
            ? nil : links.map(KudosBackupQueueSearchLink.init)
        searchSourcesModifiedAt = queue.kind == .smart ? nil : queue.searchSourcesModifiedAt
        let otherSources = queue.kind == .smart
            ? []
            : queue.searchLinks.filter { !$0.isSavedSearchSource }.sorted { $0.dedupKey < $1.dedupKey }
        sources = queue.kind == .smart || (queue.sourcesModifiedAt == nil && otherSources.isEmpty)
            ? nil : otherSources.map(KudosBackupQueueSource.init)
        sourcesModifiedAt = queue.kind == .smart ? nil : queue.sourcesModifiedAt
    }

    func effectiveModifiedAt(memberships: [KudosBackupReadingQueueMembership]) -> Date? {
        SyncMerge.effectiveQueueModifiedAt(
            queueUpdatedAt: dateUpdated,
            lastMembershipChangedAt: lastMembershipChangedAt,
            membershipModifiedAts: memberships.map { $0.lastModifiedAt ?? $0.queuedAt }
        )
    }
}

nonisolated struct KudosBackupReadingQueueMembership: Codable, Equatable {
    let id: UUID
    let queueID: UUID
    let workID: UUID
    let queuedAt: Date
    let lastModifiedAt: Date?
    let sortOrderInQueue: Int
    let note: String
    /// Omitted when unrecorded `.inLine` so existing archives stay byte-identical;
    /// `stateWasRecorded == true` lets `.reconcile` distinguish an explicit sort
    /// into `.inLine` from Android / older-iOS manifests stripping unknown keys.
    let stateRaw: String?
    let stateWasRecorded: Bool?
    let originKindRaw: String?
    let originSearchID: UUID?
    let originLabel: String?

    @MainActor
    init?(membership: ReadingQueueMembership) {
        guard let queueID = membership.queue?.id,
              let workID = membership.work?.id
        else { return nil }
        id = membership.id
        self.queueID = queueID
        self.workID = workID
        queuedAt = membership.queuedAt
        lastModifiedAt = membership.lastModifiedAt
        sortOrderInQueue = membership.sortOrderInQueue
        note = membership.note
        let recorded = membership.stateWasRecorded || membership.state != .inLine
        stateRaw = recorded ? membership.state.rawValue : nil
        stateWasRecorded = recorded ? true : nil
        let origin = membership.origin
        originKindRaw = origin?.kind.rawValue
        originSearchID = origin?.searchID
        originLabel = origin?.label
    }

    var restoredState: ReadingQueueMembershipState {
        stateRaw.flatMap(ReadingQueueMembershipState.init(rawValue:)) ?? .inLine
    }

    var restoredOrigin: ReadingQueueMembershipOrigin? {
        ReadingQueueMembershipOrigin.normalized(
            kindRaw: originKindRaw,
            searchID: originSearchID,
            label: originLabel
        )
    }
}

/// One in-book bookmark / highlight / note in transport form.
///
/// The anchor is the Readium `Locator` string — the same encoding used for
/// reading progress (`SavedWork.readiumLocator`), so a restored annotation
/// resolves through exactly one locator path. `selectedText` travels with it
/// because a locator can dangle if the EPUB is re-downloaded or the author
/// edits a posted chapter; the snapshot keeps the annotation meaningful (and
/// listable) even then.
nonisolated struct KudosBackupAnnotation: Codable, Equatable {
    let id: UUID
    let workID: UUID
    let kindRaw: String
    let colorRaw: String
    let locatorString: String
    let selectedText: String
    let note: String
    let progression: Double
    let spineIndex: Int
    let chapterTitle: String
    let createdAt: Date
    let lastModifiedAt: Date?
    let deletedAt: Date?
    let isPendingDeletion: Bool

    @MainActor
    init?(annotation: ReadingAnnotation) {
        guard let workID = annotation.work?.id else { return nil }
        id = annotation.id
        self.workID = workID
        kindRaw = annotation.kindRaw
        colorRaw = annotation.colorRaw
        locatorString = annotation.locatorString
        selectedText = annotation.selectedText
        note = annotation.note
        progression = annotation.progression
        spineIndex = annotation.spineIndex
        chapterTitle = annotation.chapterTitle
        createdAt = annotation.createdAt
        lastModifiedAt = annotation.lastModifiedAt
        deletedAt = annotation.deletedAt
        isPendingDeletion = annotation.isPendingDeletion
    }
}

nonisolated struct KudosBackupSettings: Codable, Equatable {
    private static let defaultReaderFontSizePt: Double = 18
    private static let defaultReaderLineHeight: Double = 1.65
    private static let defaultReaderMargin: Double = 28

    var readerFontID: String
    /// Set by restore when `readerFontID` names a custom font whose file is not on this
    /// device: the font is then left as it is here. Never encoded.
    var skipsReaderFont = false
    var readerMode: String
    var readerTwoPage: Bool
    var readerCustomize: Bool
    var readerBoldText: Bool
    var readerFontPt: Double
    var readerLineHeight: Double
    var readerLetterSpacing: Double
    var readerWordSpacing: Double
    var readerMargin: Double
    var readerJustify: Bool
    var confirmBeforeDelete: Bool
    var hideMatureContent: Bool
    var matureContentMode: String
    var requireBiometricToReveal: Bool
    var appTheme: String
    var readerTheme: String
    var matchAppReaderTheme: Bool
    /// Nil when the key is absent or JSON null, and when capture found no stored
    /// accent. Apply writes a present value except `#990000`, the old unchosen
    /// default. Same absent-vs-present shape as `libraryPageArrangement`.
    var accentColorHex: String?
    var autoPreserveSmallSeriesOnSaveForLater: Bool
    var autoPreserveSeriesWorkThreshold: Int
    /// Which Library shelves are sections, and which are buttons. Nil when the
    /// key is absent (an older archive, or Android) or the value does not
    /// decode. Apply writes it only when it is present, so the local layout
    /// stays. Additive — no manifest version bump.
    var libraryPageArrangement: LibraryPageArrangement?
    /// Settings › Appearance › Work Symbols (`WorkSymbolPlacement`'s raw value). Nil when
    /// the key is absent (an older archive, or Android) or nothing is stored, so a device
    /// that never chose cannot reset one that did through folder sync. Apply writes only a
    /// value this build knows. Additive — no manifest version bump.
    var workSymbolPlacement: String?
    /// Nil means an older backup has no opinion about the local preference.
    var useEmbeddedCoverArt: Bool?
    /// Settings › Library's weekly saved-series check (T-519b). Nil = an older backup has no opinion.
    var checksSavedSeriesWeekly: Bool?
    /// Reader page-turn style (`ReaderPageTurnStyle.storageKey`). Nil when the key is
    /// absent, so an older archive leaves the local choice. An unknown string is kept
    /// on the value for a round-trip but not applied. Additive — no manifest version bump.
    var readerPageTurn: String?
    /// Settings › Listening's pinned voice id (`ReaderSpeechPreferences.voiceIDKey`).
    /// Nil when absent or nothing is stored so exports with no pinned voice omit it.
    var readerSpeechVoiceID: String?
    /// Settings › Listening's picked voice display name (`ReaderSpeechPreferences.voiceNameKey`).
    /// Applied only alongside `readerSpeechVoiceID` so one device's label never lands on another's id.
    var readerSpeechVoiceName: String?
    var lastAddedReadingQueueID: String?
    /// Reading Insights options (D5). Nil when unset or absent so untouched
    /// devices omit them and older/Android payloads leave local choices alone.
    var discreetMode: Bool?
    var hideReadingTime: Bool?
    var countRereads: Bool?
    var countReadAloud: Bool?
    var askAboutUntouched: Bool?
    var untouchedDays: Int?
    var excludedFandoms: [String]?
    var excludedTags: [String]?
    var excludedWorkIDs: [String]?

    /// When each setting last changed on the device that wrote this (T-541), keyed by its
    /// `UserDefaults` key. Nil from an older build or Android. See `SyncedSettingsClock`.
    var modifiedAt: [String: Date]?
    /// Settings carried by key rather than as a named field (T-541): only stored choices, and
    /// only keys on `extraKeys`.
    var extras: [String: KudosBackupSettingValue]?
    /// True when some entry of `extras` did not decode. Not encoded. A sync then removes no
    /// setting, since a missing value might be the one that failed.
    var extrasIncomplete = false
    /// `UserDefaults` keys of named settings whose value was present in the copy but did not
    /// decode (seventh T-541 review). Not encoded. Such a field is neither applied nor taken
    /// for a reset, whatever its stamp: unreadable is not the same as removed.
    var malformedNamed: Set<String> = []

    /// The four privacy gates. Not assigned by recency (a restore may tighten them, never loosen them), but watched by
    /// the clock like any setting, so a change made here is stamped and uploaded, and an older copy can't undo it
    /// (owner, 2026-11-27: "i just turned off blur mature works, and when i opened the app again it was back on").
    static let privacyGateKeys = [
        "confirmBeforeDelete", "hideMatureContent", "requireBiometricToReveal", "matureContentMode"
    ]
    /// Settings a restore assigns by recency. The four privacy gates are not here: a restore
    /// may tighten them and never loosen them. `readerFontID` is local.
    static let recencyKeys = [
        "readerMode", "readerTwoPage", "readerCustomize", "readerBoldText", "readerFontPt",
        "readerLineHeight", "readerLetterSpacing", "readerWordSpacing", "readerMargin",
        "readerJustify", "appTheme", "readerTheme", "matchAppReaderTheme", "accentColorHex",
        "autoPreserveSmallSeriesOnSaveForLater", "autoPreserveSeriesWorkThreshold",
        "library.page.arrangement", "workSymbolPlacement", "readerFontID",
        // Named fields the integration branch added after T-541 forked: they travel under
        // their own keys (Android and older builds read those) and are stamped like the rest.
        "useEmbeddedCoverArt", "checksSavedSeriesWeekly", "readerPageTurn", "readerSpeechVoiceID",
        "readerSpeechVoiceName", "lastAddedReadingQueueID",
        "kudos.insights.discreetMode", "kudos.insights.hideReadingTime",
        "kudos.insights.countRereads", "kudos.insights.countReadAloud",
        "kudos.insights.askAboutUntouched", "kudos.insights.untouchedDays",
        "kudos.insights.excludedFandoms", "kudos.insights.excludedTags",
        "kudos.insights.excludedWorkIDs"
    ]

    /// Everything else the reader chose, carried by key since T-541 (owner, 2026-11-16: "backups
    /// and sync folders should be a complete snapshot of all the data of the app - everything
    /// except login data or cookies"). Literal keys: the types that own them are main-actor,
    /// and `SyncedSettingsTests` checks each against its owner.
    ///
    /// Deliberately not here, and why (see docs/DATA_AND_PERSISTENCE_INVARIANTS.md): sign-in
    /// state; this device's own wiring (the sync folder connection, device and signing ids,
    /// migration flags, crash counters, which voice pack this device downloaded, the open
    /// tab, onboarding, the reader's Rotation Lock and its pinned orientation, since an iPad
    /// held in landscape must not pin an iPhone); AO3 politeness timers, which belong to
    /// this device's traffic; and the developer-only demo and debug switches.

    static let extraKeys: [String: KudosBackupSettingValue.Kind] = [
        "keepScreenAwake": .bool,
        ReaderEndState.preferenceKey: .bool,
        "workExportIncludesCover": .bool,
        "showsZeroStats": .bool,
        "downloadOnSubscribe": .bool,
        "keepsWorksYouRead": .bool,
        "savesHTMLPictures": .bool,
        "browse.fandoms.groupsVariants": .bool,
        "search.showSummaries": .bool,
        "browse.fandomWorks.showSummaries": .bool,
        "browse.tagWorks.showSummaries": .bool,
        "author.lists.showSummaries": .bool,
        "series.showSummaries": .bool,
        "account.yourWorks.arrangement": .string,
        "readerSpeechRate": .number,
        "readerSpeechPitch": .number,
        "readerSpeechReadAuthorNotes": .bool,
        "workDetailTagsExpanded": .bool,
        "workDetailSeriesExpanded": .bool,
        "workDetailMyCopyExpanded": .bool,
        "readerCustomPaperHex": .string,
        "account.markedForLater.arrangement": .string,
        "account.bookmarks.arrangement": .string,
        "account.ao3History.arrangement": .string,
        "library.allWorks.arrangement": .string,
        "library.imported.arrangement": .string,
        "account.displayMode": .string,
        "authorProfile.displayMode": .string,
        "collection.displayMode": .string,
        "library.favorites.order": .string,
        "library.favorites.scope": .string,
        "library.favorites.quickFilter": .string,
        "library.favorites.authorQuickFilter": .string,
        "library.favorites.tagsUnreadOnly": .bool,
        "library.history.scope": .string,
        "library.queueOrganizer.tagFilter": .string,
        "library.readingQueueBrowser.lastSelectedID": .string,
        "readerHighlightColor": .string,
        "readerSpeechEngine": .string,
        "ttsDevContinuationPause": .number,
        "ttsDevLinePause": .number,
        "ttsDevParagraphPause": .number,
        "ttsDevScenePause": .number,
        "ttsDevChapterPause": .number,
        "ttsDevPackTarget": .number,
        "ttsDevPackMin": .number,
        "ttsDevPackMax": .number,
        "ttsDevSplitThreshold": .number,
        "ttsDevDialogueBarrier": .bool,
        "ttsDevLineBreakPauses": .bool,
        "account.shortcuts": .string,
        "writing.recentTags.v1": .data,
        "ao3PostingPseudByUsername": .stringMap,
        "ao3CommentDrafts": .stringMap,
        "ao3.subscriptions.watermarks": .data,
        "ao3.markedForLater.watermarks": .data,
        "ao3.search.lastSeenKudos": .data
    ]

    /// Per-list layouts whose key names a list (a shelf, a queue, a collection), as prefix and
    /// suffix. `library.page.arrangement` is a named field above.
    static let extraKeyPatterns: [(prefix: String, suffix: String, kind: KudosBackupSettingValue.Kind)] = [
        ("library.", ".arrangement", .string),
        ("home.", ".arrangement", .string),
        ("collection.", ".arrangement", .string),
        ("account.ao3Collection.", ".arrangement", .string),
        ("library.readingQueueBrowser.arrangement.", "", .string)
    ]

    static func extraKind(for key: String) -> KudosBackupSettingValue.Kind? {
        if let kind = extraKeys[key] { return kind }
        guard key != "library.page.arrangement", key.count <= 200 else { return nil }
        return extraKeyPatterns.first { key.hasPrefix($0.prefix) && key.hasSuffix($0.suffix)
            && key.count > $0.prefix.count + $0.suffix.count }?.kind
    }

    /// The settings this device tracks: the named ones, the listed extras, and every stored
    /// per-list layout, plus any extra an incoming copy names. Map-valued ones separately.
    static func observedKeys(
        in defaults: UserDefaults, adding incoming: [String] = []
    ) -> (keys: [String], maps: Set<String>) {
        let patterned = defaults.dictionaryRepresentation().keys.filter {
            extraKeys[$0] == nil && extraKind(for: $0) != nil
        }
        // A patterned key this device once knew (stamped, learned from a copy, or seen) but has
        // since removed stays observed, so the clock can see it vanish and record the removal
        // (sixth and seventh T-541 reviews).
        let knownIDs = SyncedSettingsClock.knownIDs(in: defaults)
        let stamped = knownIDs.compactMap { id -> String? in
            let key = SyncedSettingsClock.entry(from: id)?.key ?? id
            return extraKind(for: key) != nil ? key : nil
        }
        let all = Set(recencyKeys + privacyGateKeys + extraKeys.keys + patterned + stamped
            + incoming.filter { extraKind(for: $0) != nil })
        let maps = Set(all.filter { extraKind(for: $0) == .stringMap })
        return (all.sorted(), maps)
    }

    init(
        readerFontID: String,
        readerMode: String,
        readerTwoPage: Bool,
        readerCustomize: Bool,
        readerBoldText: Bool,
        readerFontPt: Double,
        readerLineHeight: Double,
        readerLetterSpacing: Double,
        readerWordSpacing: Double,
        readerMargin: Double,
        readerJustify: Bool,
        confirmBeforeDelete: Bool,
        hideMatureContent: Bool,
        matureContentMode: String,
        requireBiometricToReveal: Bool,
        appTheme: String,
        readerTheme: String,
        matchAppReaderTheme: Bool,
        accentColorHex: String?,
        autoPreserveSmallSeriesOnSaveForLater: Bool,
        autoPreserveSeriesWorkThreshold: Int,
        libraryPageArrangement: LibraryPageArrangement? = nil,
        workSymbolPlacement: String? = nil,
        useEmbeddedCoverArt: Bool? = nil,
        checksSavedSeriesWeekly: Bool? = nil,
        readerPageTurn: String? = nil,
        readerSpeechVoiceID: String? = nil,
        readerSpeechVoiceName: String? = nil,
        lastAddedReadingQueueID: String? = nil,
        discreetMode: Bool? = nil,
        hideReadingTime: Bool? = nil,
        countRereads: Bool? = nil,
        countReadAloud: Bool? = nil,
        askAboutUntouched: Bool? = nil,
        untouchedDays: Int? = nil,
        excludedFandoms: [String]? = nil,
        excludedTags: [String]? = nil,
        excludedWorkIDs: [String]? = nil
    ) {
        self.readerFontID = readerFontID
        self.readerMode = readerMode
        self.readerTwoPage = readerTwoPage
        self.readerCustomize = readerCustomize
        self.readerBoldText = readerBoldText
        self.readerFontPt = readerFontPt
        self.readerLineHeight = readerLineHeight
        self.readerLetterSpacing = readerLetterSpacing
        self.readerWordSpacing = readerWordSpacing
        self.readerMargin = readerMargin
        self.readerJustify = readerJustify
        self.confirmBeforeDelete = confirmBeforeDelete
        self.hideMatureContent = hideMatureContent
        self.matureContentMode = matureContentMode
        self.requireBiometricToReveal = requireBiometricToReveal
        self.appTheme = appTheme
        self.readerTheme = readerTheme
        self.matchAppReaderTheme = matchAppReaderTheme
        self.accentColorHex = accentColorHex
        self.autoPreserveSmallSeriesOnSaveForLater = autoPreserveSmallSeriesOnSaveForLater
        self.autoPreserveSeriesWorkThreshold = autoPreserveSeriesWorkThreshold
        self.libraryPageArrangement = libraryPageArrangement
        self.workSymbolPlacement = workSymbolPlacement
        self.useEmbeddedCoverArt = useEmbeddedCoverArt
        self.checksSavedSeriesWeekly = checksSavedSeriesWeekly
        self.readerPageTurn = readerPageTurn
        self.readerSpeechVoiceID = readerSpeechVoiceID
        self.readerSpeechVoiceName = readerSpeechVoiceName
        self.lastAddedReadingQueueID = lastAddedReadingQueueID
        self.discreetMode = discreetMode
        self.hideReadingTime = hideReadingTime
        self.countRereads = countRereads
        self.countReadAloud = countReadAloud
        self.askAboutUntouched = askAboutUntouched
        self.untouchedDays = untouchedDays
        self.excludedFandoms = excludedFandoms
        self.excludedTags = excludedTags
        self.excludedWorkIDs = excludedWorkIDs
    }

    private enum CodingKeys: String, CodingKey {
        case readerFontID
        case readerMode
        case readerTwoPage
        case readerCustomize
        case readerBoldText
        case readerFontPt
        case readerLineHeight
        case readerLetterSpacing
        case readerWordSpacing
        case readerMargin
        case readerJustify
        case confirmBeforeDelete
        case hideMatureContent
        case matureContentMode
        case requireBiometricToReveal
        case appTheme
        case readerTheme
        case matchAppReaderTheme
        case accentColorHex
        case autoPreserveSmallSeriesOnSaveForLater
        case autoPreserveSeriesWorkThreshold
        case libraryPageArrangement
        case workSymbolPlacement
        case modifiedAt
        case extras
        case useEmbeddedCoverArt
        case checksSavedSeriesWeekly
        case readerPageTurn
        case readerSpeechVoiceID
        case readerSpeechVoiceName
        case lastAddedReadingQueueID
        case discreetMode
        case hideReadingTime
        case countRereads
        case countReadAloud
        case askAboutUntouched
        case untouchedDays
        case excludedFandoms
        case excludedTags
        case excludedWorkIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            readerFontID: container.decodeIfPresent(String.self, forKey: .readerFontID) ?? "system",
            readerMode: container.decodeIfPresent(String.self, forKey: .readerMode)
                ?? ReadingMode.scroll.rawValue,
            readerTwoPage: container.decodeIfPresent(Bool.self, forKey: .readerTwoPage) ?? false,
            readerCustomize: container.decodeIfPresent(Bool.self, forKey: .readerCustomize) ?? false,
            readerBoldText: container.decodeIfPresent(Bool.self, forKey: .readerBoldText) ?? false,
            readerFontPt: container.decodeIfPresent(Double.self, forKey: .readerFontPt)
                ?? Self.defaultReaderFontSizePt,
            readerLineHeight: container.decodeIfPresent(Double.self, forKey: .readerLineHeight)
                ?? Self.defaultReaderLineHeight,
            readerLetterSpacing: container.decodeIfPresent(Double.self, forKey: .readerLetterSpacing) ?? 0,
            readerWordSpacing: container.decodeIfPresent(Double.self, forKey: .readerWordSpacing) ?? 0,
            readerMargin: container.decodeIfPresent(Double.self, forKey: .readerMargin)
                ?? Self.defaultReaderMargin,
            readerJustify: container.decodeIfPresent(Bool.self, forKey: .readerJustify) ?? false,
            confirmBeforeDelete: container.decodeIfPresent(Bool.self, forKey: .confirmBeforeDelete) ?? true,
            hideMatureContent: container.decodeIfPresent(Bool.self, forKey: .hideMatureContent) ?? true,
            matureContentMode: container.decodeIfPresent(String.self, forKey: .matureContentMode)
                ?? MaturePrivacyMode.obscure.rawValue,
            requireBiometricToReveal: container.decodeIfPresent(
                Bool.self,
                forKey: .requireBiometricToReveal
            ) ?? false,
            appTheme: container.decodeIfPresent(String.self, forKey: .appTheme)
                ?? ReaderTheme.light.rawValue,
            readerTheme: container.decodeIfPresent(String.self, forKey: .readerTheme)
                ?? ReaderTheme.light.rawValue,
            matchAppReaderTheme: container.decodeIfPresent(Bool.self, forKey: .matchAppReaderTheme) ?? true,
            accentColorHex: container.decodeIfPresent(String.self, forKey: .accentColorHex),
            autoPreserveSmallSeriesOnSaveForLater: container.decodeIfPresent(
                Bool.self,
                forKey: .autoPreserveSmallSeriesOnSaveForLater
            ) ?? false,
            autoPreserveSeriesWorkThreshold: container.decodeIfPresent(
                Int.self,
                forKey: .autoPreserveSeriesWorkThreshold
            ) ?? 5,
            // `try?` so a present but malformed value is nil, not a failure of
            // the whole manifest. Absent and JSON null are nil too.
            libraryPageArrangement: (try? container.decodeIfPresent(
                LibraryPageArrangement.self,
                forKey: .libraryPageArrangement
            )) ?? nil,
            workSymbolPlacement: (try? container.decodeIfPresent(
                String.self,
                forKey: .workSymbolPlacement
            )) ?? nil,
            useEmbeddedCoverArt: (try? container.decodeIfPresent(Bool.self, forKey: .useEmbeddedCoverArt)) ?? nil,
            checksSavedSeriesWeekly: (try? container.decodeIfPresent(
                Bool.self, forKey: .checksSavedSeriesWeekly
            )) ?? nil,
            readerPageTurn: (try? container.decodeIfPresent(
                String.self, forKey: .readerPageTurn
            )) ?? nil,
            readerSpeechVoiceID: (try? container.decodeIfPresent(
                String.self,
                forKey: .readerSpeechVoiceID
            )) ?? nil,
            readerSpeechVoiceName: (try? container.decodeIfPresent(
                String.self,
                forKey: .readerSpeechVoiceName
            )) ?? nil,
            lastAddedReadingQueueID: (try? container.decodeIfPresent(
                String.self,
                forKey: .lastAddedReadingQueueID
            )) ?? nil,
            discreetMode: (try? container.decodeIfPresent(Bool.self, forKey: .discreetMode)) ?? nil,
            hideReadingTime: (try? container.decodeIfPresent(Bool.self, forKey: .hideReadingTime)) ?? nil,
            countRereads: (try? container.decodeIfPresent(Bool.self, forKey: .countRereads)) ?? nil,
            countReadAloud: (try? container.decodeIfPresent(Bool.self, forKey: .countReadAloud)) ?? nil,
            askAboutUntouched: (try? container.decodeIfPresent(Bool.self, forKey: .askAboutUntouched)) ?? nil,
            untouchedDays: (try? container.decodeIfPresent(Int.self, forKey: .untouchedDays)) ?? nil,
            excludedFandoms: (try? container.decodeIfPresent([String].self, forKey: .excludedFandoms)) ?? nil,
            excludedTags: (try? container.decodeIfPresent([String].self, forKey: .excludedTags)) ?? nil,
            excludedWorkIDs: (try? container.decodeIfPresent([String].self, forKey: .excludedWorkIDs)) ?? nil
        )
        // Entry by entry: one bad entry must not drop the rest, and must not read as the
        // whole map being absent, which a removal would take as "reset everywhere".
        let stamps = try? container.decodeIfPresent(LossyMap<Date>.self, forKey: .modifiedAt)
        modifiedAt = stamps?.values
        let decodedExtras = try? container.decodeIfPresent(LossyMap<KudosBackupSettingValue>.self, forKey: .extras)
        extras = decodedExtras?.values
        extrasIncomplete = decodedExtras.map(\.hadFailures) ?? container.contains(.extras)
        let named: [(CodingKeys, String, Bool)] = [
            (.accentColorHex, "accentColorHex", accentColorHex == nil),
            (.libraryPageArrangement, LibraryPageArrangement.storageKey, libraryPageArrangement == nil),
            (.workSymbolPlacement, WorkSymbolPlacement.storageKey, workSymbolPlacement == nil),
            (.useEmbeddedCoverArt, "useEmbeddedCoverArt", useEmbeddedCoverArt == nil),
            (.checksSavedSeriesWeekly, "checksSavedSeriesWeekly", checksSavedSeriesWeekly == nil),
            (.readerPageTurn, ReaderPageTurnStyle.storageKey, readerPageTurn == nil),
            (.readerSpeechVoiceID, ReaderSpeechPreferences.voiceIDKey, readerSpeechVoiceID == nil),
            (.readerSpeechVoiceName, ReaderSpeechPreferences.voiceNameKey, readerSpeechVoiceName == nil),
            (.lastAddedReadingQueueID, "lastAddedReadingQueueID", lastAddedReadingQueueID == nil),
            (.discreetMode, InsightsOptions.Keys.discreetMode, discreetMode == nil),
            (.hideReadingTime, InsightsOptions.Keys.hideReadingTime, hideReadingTime == nil),
            (.countRereads, InsightsOptions.Keys.countRereads, countRereads == nil),
            (.countReadAloud, InsightsOptions.Keys.countReadAloud, countReadAloud == nil),
            (.askAboutUntouched, InsightsOptions.Keys.askAboutUntouched, askAboutUntouched == nil),
            (.untouchedDays, InsightsOptions.Keys.untouchedDays, untouchedDays == nil),
            (.excludedFandoms, InsightsOptions.Keys.excludedFandoms, excludedFandoms == nil),
            (.excludedTags, InsightsOptions.Keys.excludedTags, excludedTags == nil),
            (.excludedWorkIDs, InsightsOptions.Keys.excludedWorkIDs, excludedWorkIDs == nil)
        ]
        for (codingKey, defaultsKey, isNil) in named
        where isNil && container.contains(codingKey) && ((try? container.decodeNil(forKey: codingKey)) != true) {
            malformedNamed.insert(defaultsKey)
        }
    }

    static func capture(defaults: UserDefaults = .standard) -> Self {
        var settings = values(defaults: defaults)
        // Stamp what changed here since the last check, then send the real edit stamps with
        // the values so the reader's other devices can tell newer from older.
        let observed = observedKeys(in: defaults)
        SyncedSettingsClock.noteLocalChanges(keys: observed.keys, mapKeys: observed.maps, in: defaults)
        // Any key this build knows, held here or not: a reset adopted from elsewhere travels on.
        let stamps = SyncedSettingsClock.stamps(in: defaults).filter { id, _ in
            let key = SyncedSettingsClock.entry(from: id)?.key ?? id
            return observed.keys.contains(key) || extraKind(for: key) != nil
        }
        settings.modifiedAt = stamps.isEmpty ? nil : stamps
        var extras: [String: KudosBackupSettingValue] = [:]
        for key in observed.keys {
            guard let kind = extraKind(for: key) else { continue }
            extras[key] = KudosBackupSettingValue.stored(key, kind: kind, in: defaults)
        }
        settings.extras = extras.isEmpty ? nil : extras
        return settings
    }

    private static func values(defaults: UserDefaults) -> Self {
        let capturedVoiceID = nonEmptyString(defaults, ReaderSpeechPreferences.voiceIDKey)
        let capturedVoiceName = capturedVoiceID == nil
            ? nil
            : nonEmptyString(defaults, ReaderSpeechPreferences.voiceNameKey)
        return Self(
            readerFontID: defaults.string(forKey: "readerFontID") ?? "system",
            readerMode: defaults.string(forKey: "readerMode") ?? ReadingMode.scroll.rawValue,
            readerTwoPage: bool(defaults, "readerTwoPage", fallback: false),
            readerCustomize: bool(defaults, "readerCustomize", fallback: false),
            readerBoldText: bool(defaults, "readerBoldText", fallback: false),
            readerFontPt: number(
                defaults,
                "readerFontPt",
                fallback: defaultReaderFontSizePt
            ),
            readerLineHeight: number(
                defaults,
                "readerLineHeight",
                fallback: defaultReaderLineHeight
            ),
            readerLetterSpacing: number(defaults, "readerLetterSpacing", fallback: 0),
            readerWordSpacing: number(defaults, "readerWordSpacing", fallback: 0),
            readerMargin: number(
                defaults,
                "readerMargin",
                fallback: defaultReaderMargin
            ),
            readerJustify: bool(defaults, "readerJustify", fallback: false),
            confirmBeforeDelete: bool(defaults, "confirmBeforeDelete", fallback: true),
            hideMatureContent: bool(defaults, "hideMatureContent", fallback: true),
            matureContentMode: defaults.string(forKey: "matureContentMode")
                ?? MaturePrivacyMode.obscure.rawValue,
            requireBiometricToReveal: bool(
                defaults,
                "requireBiometricToReveal",
                fallback: false
            ),
            appTheme: defaults.string(forKey: "appTheme") ?? ReaderTheme.light.rawValue,
            readerTheme: defaults.string(forKey: "readerTheme") ?? ReaderTheme.light.rawValue,
            matchAppReaderTheme: bool(defaults, "matchAppReaderTheme", fallback: true),
            // Only a stored accent. Omitting the key keeps an unchosen device from
            // replacing a current build's colour through folder sync. Older builds
            // and today's Android still apply #990000 for a missing key.
            accentColorHex: defaults.string(forKey: "accentColorHex"),
            autoPreserveSmallSeriesOnSaveForLater: bool(
                defaults,
                "autoPreserveSmallSeriesOnSaveForLater",
                fallback: false
            ),
            autoPreserveSeriesWorkThreshold: Int(number(
                defaults,
                "autoPreserveSeriesWorkThreshold",
                fallback: 5
            )),
            libraryPageArrangement: LibraryPageArrangement.stored(in: defaults),
            // Only a stored choice, like `accentColorHex`.
            workSymbolPlacement: defaults.string(forKey: WorkSymbolPlacement.storageKey),
            useEmbeddedCoverArt: defaults.object(forKey: "useEmbeddedCoverArt") == nil
                ? nil : defaults.bool(forKey: "useEmbeddedCoverArt"),
            checksSavedSeriesWeekly: defaults.object(forKey: "checksSavedSeriesWeekly") == nil
                ? nil : defaults.bool(forKey: "checksSavedSeriesWeekly"),
            readerPageTurn: {
                let raw = defaults.string(forKey: ReaderPageTurnStyle.storageKey)
                guard let raw, !raw.isEmpty else { return nil }
                return raw
            }(),
            readerSpeechVoiceID: capturedVoiceID,
            readerSpeechVoiceName: capturedVoiceName,
            lastAddedReadingQueueID: defaults.string(forKey: "lastAddedReadingQueueID"),
            discreetMode: defaults.object(forKey: InsightsOptions.Keys.discreetMode) == nil
                ? nil : defaults.bool(forKey: InsightsOptions.Keys.discreetMode),
            hideReadingTime: defaults.object(forKey: InsightsOptions.Keys.hideReadingTime) == nil
                ? nil : defaults.bool(forKey: InsightsOptions.Keys.hideReadingTime),
            countRereads: defaults.object(forKey: InsightsOptions.Keys.countRereads) == nil
                ? nil : defaults.bool(forKey: InsightsOptions.Keys.countRereads),
            countReadAloud: defaults.object(forKey: InsightsOptions.Keys.countReadAloud) == nil
                ? nil : defaults.bool(forKey: InsightsOptions.Keys.countReadAloud),
            askAboutUntouched: defaults.object(forKey: InsightsOptions.Keys.askAboutUntouched) == nil
                ? nil : defaults.bool(forKey: InsightsOptions.Keys.askAboutUntouched),
            untouchedDays: defaults.object(forKey: InsightsOptions.Keys.untouchedDays) == nil
                ? nil : InsightsOptions.clampUntouchedDays(defaults.integer(forKey: InsightsOptions.Keys.untouchedDays)),
            excludedFandoms: defaults.object(forKey: InsightsOptions.Keys.excludedFandoms) == nil
                ? nil : InsightsOptions.normalizedNames(defaults.stringArray(forKey: InsightsOptions.Keys.excludedFandoms) ?? []),
            excludedTags: defaults.object(forKey: InsightsOptions.Keys.excludedTags) == nil
                ? nil : InsightsOptions.normalizedNames(defaults.stringArray(forKey: InsightsOptions.Keys.excludedTags) ?? []),
            excludedWorkIDs: defaults.object(forKey: InsightsOptions.Keys.excludedWorkIDs) == nil
                ? nil : InsightsOptions.normalizedWorkIDs(defaults.stringArray(forKey: InsightsOptions.Keys.excludedWorkIDs) ?? [])
        )
    }

    func apply(to defaults: UserDefaults = .standard, fromSync: Bool = false, archiveDate: Date? = nil) {
        // Restored `ttsDev*` tuning must reach a reader that already read it (fifth review).
        defer { if defaults === UserDefaults.standard { ReaderSpeechTuning.invalidate() } }
        // T-541. Until now every restore assigned every setting, so each sync-down put the
        // folder's copy over whatever had been changed here since. Now a sync writes a setting
        // only when its stamp is newer than this device's (`SyncedSettingsClock.incomingWins`).
        // Keys named only by a reset's stamp count too, so a device that never held them keeps it.
        let resetKeys = (modifiedAt ?? [:]).keys.map { SyncedSettingsClock.entry(from: $0)?.key ?? $0 }
        let observed = Self.observedKeys(in: defaults, adding: Array((extras ?? [:]).keys) + resetKeys)
        let localStamps = SyncedSettingsClock.noteLocalChanges(
            keys: observed.keys, mapKeys: observed.maps, in: defaults
        )
        let now = Date()
        // A value's own stamp is a real edit time. Without one (an older build, Android) it is
        // as old as the copy it came in, and says so. Explicit restores need no date.
        func ownStamp(_ id: String) -> SyncedSettingsClock.Stamp? {
            modifiedAt?[id].map { .init(date: KudosBackupContents.clampedArchiveDate($0, now: now), inferred: false) }
        }
        func stamp(_ id: String) -> SyncedSettingsClock.Stamp? {
            ownStamp(id) ?? (fromSync ? archiveDate.map {
                .init(date: KudosBackupContents.clampedArchiveDate($0, now: now), inferred: true)
            } : nil)
        }
        func wins(_ id: String, _ incoming: SyncedSettingsClock.Stamp?) -> Bool {
            SyncedSettingsClock.incomingWins(local: localStamps[id], incoming: incoming, fromSync: fromSync)
        }
        @discardableResult
        func write(_ value: Any, _ key: String) -> Bool {
            let incoming = stamp(key)
            guard wins(key, incoming) else { return false }
            defaults.set(value, forKey: key)
            SyncedSettingsClock.adopt(key: key, stamp: incoming, in: defaults)
            return true
        }
        // A map setting merges entry by entry: comment drafts typed on two devices both stay.
        func merge(_ incoming: [String: String], into key: String) {
            let stored = defaults.dictionary(forKey: key) as? [String: String]
            var local = stored ?? [:]
            var adopted: [(String, SyncedSettingsClock.Stamp?)] = []
            for (entry, value) in incoming where local[entry] != value {
                let id = SyncedSettingsClock.entryID(key, entry)
                guard wins(id, stamp(id)) else { continue }
                local[entry] = value
                adopted.append((entry, stamp(id)))
            }
            // An entry removed elsewhere arrives as its own stamp with no value.
            if !extrasIncomplete {
                for id in (modifiedAt ?? [:]).keys {
                    guard let (owner, entry) = SyncedSettingsClock.entry(from: id), owner == key,
                          incoming[entry] == nil, wins(id, ownStamp(id)) else { continue }
                    // Kept even where the entry was never here, so the removal travels on.
                    local[entry] = nil
                    adopted.append((entry, ownStamp(id)))
                }
            }
            guard !adopted.isEmpty else { return }
            if local != (stored ?? [:]) { defaults.set(local, forKey: key) }
            for (entry, stamp) in adopted {
                SyncedSettingsClock.adopt(key: key, entry: entry, value: local[entry], stamp: stamp, in: defaults)
            }
        }
        // The reader font travels like any setting since T-541 (owner, 2026-11-16: a complete
        // snapshot; Codex's third review). M21's reason for keeping it local still holds, so a
        // custom font is taken only when its file is on this device (the caller checks after
        // the font files are restored, and sets `skipsReaderFont` otherwise): the reader is
        // never switched to a font it cannot draw, and this device's choice stays.
        if !skipsReaderFont { write(readerFontID, "readerFontID") }
        write(readerMode, "readerMode")
        write(readerTwoPage, "readerTwoPage")
        write(readerCustomize, "readerCustomize")
        write(readerBoldText, "readerBoldText")
        write(readerFontPt, "readerFontPt")
        write(readerLineHeight, "readerLineHeight")
        write(readerLetterSpacing, "readerLetterSpacing")
        write(readerWordSpacing, "readerWordSpacing")
        write(readerMargin, "readerMargin")
        write(readerJustify, "readerJustify")
        // M3. These four are safety gates, and until the 2026-08 audit an archive could
        // *relax* every one of them by blind assignment. That is not only an import-time
        // problem: `KudosBackupService.restore` always ends here (it is the last thing it
        // does), and `FolderSyncService` calls `restore` from four separate places
        // — foldConflictContents, syncDown, the legacy package fold and foldConflictVersions
        // — none of which shows any UI. Auto Sync is on by default and syncDown runs at
        // launch and on every foreground, so a `manifest.json` in the Library Sync Folder
        // could silently turn off mature-content hiding and the biometric reveal prompt.
        //
        // A confirmation prompt on the Settings import path would have covered none of those
        // four. So the rule lives here, at the single funnel every restore passes through:
        // **a restore may tighten a privacy gate, never loosen one.** The user relaxes them
        // in Settings, on the device in their hand.
        //
        // Consequence worth knowing: a relaxation cannot propagate between the user's own
        // devices either — once a gate is on anywhere it stays on until it is turned off on
        // each device. That is the intended direction of the trade.
        //
        // And a gate turned off here stays off: tightening takes the clock's verdict like any
        // setting, so a copy older than this device's own change (the folder's copy from before
        // the reader switched it off, synced down at the next launch) can't switch it back on.
        // A newer change made elsewhere still tightens; nothing here ever loosens, including
        // over a gate whose default is on (`confirmBeforeDelete`, `hideMatureContent`).
        // A gate already set when it first joins the clock's watch list (the first launch after this
        // shipped) is stamped as this device's edit: that is how a reader who turned it off before
        // the update keeps it off at that launch (the owner's report). A stamped "off" can never
        // tighten anything elsewhere, so the stamp only gives this device's choice precedence.
        func tighten(_ key: String, to incomingOn: Bool) {
            let local = defaults.bool(forKey: key)
            if incomingOn, !local {
                let incoming = stamp(key)
                guard wins(key, incoming) else { return }
                defaults.set(true, forKey: key)
                SyncedSettingsClock.adopt(key: key, stamp: incoming, in: defaults)
            } else if defaults.object(forKey: key) == nil {
                // Unchanged from before: a gate never set here takes the copy's value (whether a restore onto a fresh
                // device should carry "off" is an owner decision, DECISIONS-NEEDED 2026-11-27).
                defaults.set(local || incomingOn, forKey: key)
            }
        }
        tighten("confirmBeforeDelete", to: confirmBeforeDelete)
        tighten("hideMatureContent", to: hideMatureContent)
        tighten("requireBiometricToReveal", to: requireBiometricToReveal)
        // `.hide` is stricter than `.obscure`. An unrecognised incoming string keeps the local
        // value rather than being coerced — the same fail-closed shape as M2's tombstone types.
        if MaturePrivacyMode(rawValue: matureContentMode) == .hide {
            let localMode = MaturePrivacyMode(
                rawValue: defaults.string(forKey: "matureContentMode") ?? ""
            ) ?? .obscure
            let incoming = stamp("matureContentMode")
            if localMode != .hide, wins("matureContentMode", incoming) {
                defaults.set(MaturePrivacyMode.hide.rawValue, forKey: "matureContentMode")
                SyncedSettingsClock.adopt(key: "matureContentMode", stamp: incoming, in: defaults)
            }
        }
        write(appTheme, "appTheme")
        write(readerTheme, "readerTheme")
        write(matchAppReaderTheme, "matchAppReaderTheme")
        // Absent (or JSON null, which decodes as nil) leaves the local accent.
        // `#990000` in any case is the pre-2026-10-29 default, not a choice.
        // Any other present value is applied as stored, including a custom colour.
        if let accentColorHex, !ThemeManager.isLegacyUnchosenAccent(accentColorHex) {
            write(accentColorHex, "accentColorHex")
        }
        write(autoPreserveSmallSeriesOnSaveForLater, "autoPreserveSmallSeriesOnSaveForLater")
        write(autoPreserveSeriesWorkThreshold, "autoPreserveSeriesWorkThreshold")
        // An absent or malformed key stays nil. An older archive, or a folder
        // sync from Android, must leave the reader's own Library layout alone.
        if let libraryPageArrangement {
            write(libraryPageArrangement.rawValue, LibraryPageArrangement.storageKey)
        }
        // Same rule; a value this build does not know is ignored.
        if let workSymbolPlacement, WorkSymbolPlacement(rawValue: workSymbolPlacement) != nil {
            write(workSymbolPlacement, WorkSymbolPlacement.storageKey)
        }
        // Only keys this build knows, and only a value of the kind it expects.
        for (key, value) in extras ?? [:] where Self.extraKind(for: key) == value.kind {
            if case .stringMap(let map) = value {
                merge(map, into: key)
            } else {
                write(value.object, key)
            }
        }
        // A map emptied elsewhere is absent from `extras` but its entries' removal stamps are not.
        for key in observed.maps where extras?[key] == nil && Self.extraKind(for: key) != nil {
            merge([:], into: key)
        }
        // A choice reset on another device arrives as a stamp with no value. It is removed
        // here only on the key's own real stamp (a copy that does not know the key carries
        // neither, and that is not a reset), never when part of the copy was unreadable, and on
        // an explicit restore as well as a sync, so a restore reproduces the snapshot (Codex's
        // third review).
        // The three named settings that may be absent follow the same rule (Codex's fourth
        // review): absent with their own stamp is a reset, absent without one is an older or
        // unaware writer.
        let namedOptional: [(key: String, absent: Bool)] = [
            ("accentColorHex", accentColorHex == nil),
            (LibraryPageArrangement.storageKey, libraryPageArrangement == nil),
            (WorkSymbolPlacement.storageKey, workSymbolPlacement == nil)
        ]
        // The stamp is adopted even where the value was never set here, so this device's next
        // sync-up carries the reset on instead of dropping it (fifth review).
        for named in namedOptional where named.absent && !malformedNamed.contains(named.key) {
            guard let own = ownStamp(named.key), wins(named.key, own) else { continue }
            defaults.removeObject(forKey: named.key)
            SyncedSettingsClock.adopt(key: named.key, stamp: own, in: defaults)
        }
        // The integration's named fields are not part of `extras`, so an unreadable entry there
        // does not stop them.
        // The voice id and its label are one setting (seventh and eighth T-541 reviews): one
        // effective stamp per side (the later of the two), applied or reset together, and the
        // result adopted into the clock so a cleanup made here by a sync is never a local edit.
        // A copy whose id or label is present but unreadable is ignored whole.
        func applyVoicePair() {
            let idKey = ReaderSpeechPreferences.voiceIDKey
            let nameKey = ReaderSpeechPreferences.voiceNameKey
            guard !malformedNamed.contains(idKey), !malformedNamed.contains(nameKey) else { return }
            func later(_ a: SyncedSettingsClock.Stamp?, _ b: SyncedSettingsClock.Stamp?) -> SyncedSettingsClock.Stamp? {
                guard let a else { return b }
                guard let b else { return a }
                if a.inferred != b.inferred { return a.inferred ? b : a }
                return a.date >= b.date ? a : b
            }
            let local = later(localStamps[idKey], localStamps[nameKey])
            if let voiceID = Self.trimmedNonEmpty(readerSpeechVoiceID) {
                let incoming = later(stamp(idKey), stamp(nameKey))
                guard SyncedSettingsClock.incomingWins(local: local, incoming: incoming, fromSync: fromSync)
                else { return }
                let localID = Self.nonEmptyString(defaults, idKey)
                defaults.set(voiceID, forKey: idKey)
                if let name = Self.trimmedNonEmpty(readerSpeechVoiceName) {
                    defaults.set(name, forKey: nameKey)
                } else if localID != voiceID || ownStamp(nameKey) != nil {
                    // A new voice has no label of its own here, and a stamped omission is a
                    // reset of the label; an unstamped one is an older writer that never sent it.
                    defaults.removeObject(forKey: nameKey)
                }
                SyncedSettingsClock.adopt(key: idKey, stamp: incoming, in: defaults)
                SyncedSettingsClock.adopt(key: nameKey, stamp: incoming, in: defaults)
            } else if Self.trimmedNonEmpty(readerSpeechVoiceName) == nil {
                // Reset: only on a real stamp, compared once for the pair, clearing both.
                guard let own = later(ownStamp(idKey), ownStamp(nameKey)),
                      SyncedSettingsClock.incomingWins(local: local, incoming: own, fromSync: fromSync)
                else { return }
                defaults.removeObject(forKey: idKey)
                defaults.removeObject(forKey: nameKey)
                SyncedSettingsClock.adopt(key: idKey, stamp: own, in: defaults)
                SyncedSettingsClock.adopt(key: nameKey, stamp: own, in: defaults)
            }
        }
        applyNamedByRecency(
            write: { write($0, $1) },
            reset: { key, absent in
                // A field that was present but unreadable is never a reset.
                guard absent, !malformedNamed.contains(key), let own = ownStamp(key), wins(key, own) else { return }
                defaults.removeObject(forKey: key)
                SyncedSettingsClock.adopt(key: key, stamp: own, in: defaults)
            },
            applyVoice: applyVoicePair
        )
        guard !extrasIncomplete else { return }
        for key in observed.keys where !observed.maps.contains(key) && Self.extraKind(for: key) != nil
            && extras?[key] == nil {
            guard let own = ownStamp(key), wins(key, own) else { continue }
            defaults.removeObject(forKey: key)
            SyncedSettingsClock.adopt(key: key, stamp: own, in: defaults)
        }
    }

    /// The named fields the integration branch added: written by recency like every other
    /// setting, and reset when the sender's own stamp says it removed the value.
    private func applyNamedByRecency(
        write: (Any, String) -> Bool, reset: (String, Bool) -> Void, applyVoice: () -> Void
    ) {
        @discardableResult func put(_ value: Any, _ key: String) -> Bool { write(value, key) }
        if let useEmbeddedCoverArt { put(useEmbeddedCoverArt, "useEmbeddedCoverArt") }
        if let checksSavedSeriesWeekly { put(checksSavedSeriesWeekly, "checksSavedSeriesWeekly") }
        // Absent leaves the local page-turn style. A string this build does not
        // know stays in the archive (capture keeps it) but is not written.
        if let readerPageTurn, ReaderPageTurnStyle(rawValue: readerPageTurn) != nil {
            put(readerPageTurn, ReaderPageTurnStyle.storageKey)
        }
        applyVoice()
        if let lastAddedReadingQueueID, UUID(uuidString: lastAddedReadingQueueID) != nil {
            put(lastAddedReadingQueueID, "lastAddedReadingQueueID")
        }
        if let discreetMode { put(discreetMode, InsightsOptions.Keys.discreetMode) }
        if let hideReadingTime { put(hideReadingTime, InsightsOptions.Keys.hideReadingTime) }
        if let countRereads { put(countRereads, InsightsOptions.Keys.countRereads) }
        if let countReadAloud { put(countReadAloud, InsightsOptions.Keys.countReadAloud) }
        if let askAboutUntouched { put(askAboutUntouched, InsightsOptions.Keys.askAboutUntouched) }
        if let untouchedDays {
            put(InsightsOptions.clampUntouchedDays(untouchedDays), InsightsOptions.Keys.untouchedDays)
        }
        if let excludedFandoms {
            put(InsightsOptions.normalizedNames(excludedFandoms), InsightsOptions.Keys.excludedFandoms)
        }
        if let excludedTags {
            put(InsightsOptions.normalizedNames(excludedTags), InsightsOptions.Keys.excludedTags)
        }
        if let excludedWorkIDs {
            put(InsightsOptions.normalizedWorkIDs(excludedWorkIDs), InsightsOptions.Keys.excludedWorkIDs)
        }
        // Absent with the sender's own stamp is a reset there; absent without one is an older
        // build or Android that never wrote the field.
        reset("useEmbeddedCoverArt", useEmbeddedCoverArt == nil)
        reset("checksSavedSeriesWeekly", checksSavedSeriesWeekly == nil)
        reset(ReaderPageTurnStyle.storageKey, readerPageTurn == nil)
        reset("lastAddedReadingQueueID", lastAddedReadingQueueID == nil)
        reset(InsightsOptions.Keys.discreetMode, discreetMode == nil)
        reset(InsightsOptions.Keys.hideReadingTime, hideReadingTime == nil)
        reset(InsightsOptions.Keys.countRereads, countRereads == nil)
        reset(InsightsOptions.Keys.countReadAloud, countReadAloud == nil)
        reset(InsightsOptions.Keys.askAboutUntouched, askAboutUntouched == nil)
        reset(InsightsOptions.Keys.untouchedDays, untouchedDays == nil)
        reset(InsightsOptions.Keys.excludedFandoms, excludedFandoms == nil)
        reset(InsightsOptions.Keys.excludedTags, excludedTags == nil)
        reset(InsightsOptions.Keys.excludedWorkIDs, excludedWorkIDs == nil)
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func nonEmptyString(_ defaults: UserDefaults, _ key: String) -> String? {
        trimmedNonEmpty(defaults.string(forKey: key))
    }

    private static func bool(
        _ defaults: UserDefaults,
        _ key: String,
        fallback: Bool
    ) -> Bool {
        defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }

    private static func number(
        _ defaults: UserDefaults,
        _ key: String,
        fallback: Double
    ) -> Double {
        defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key)
    }
}

nonisolated struct KudosBackupRestoreSummary: Equatable {
    let works: Int
    let bookmarks: Int
    let fonts: Int
    var suppressedQueues: Int = 0
    var suppressedQueueMemberships: Int = 0
    /// Archived memberships targeting a `.smart` queue (computed from rules, never stored).
    var skippedSmartQueueMemberships: Int = 0
    var revivedQueues: Int = 0
    var restoredRevivedQueueMemberships: Int = 0
    var ambiguousQueueConflicts: Int = 0
    var suppressedCollections: Int = 0
    var revivedCollections: Int = 0
    var ambiguousCollectionConflicts: Int = 0
    var skippedInvalidEPUBs: Int = 0
    /// Works whose manifest entry said `hasEPUB` but whose bytes never arrived:
    /// missing from the archive, or refused because the entry failed its CRC.
    /// Distinct from `skippedInvalidEPUBs`, which protected an existing local
    /// copy — here there is no copy, so the work restores as metadata only.
    /// Collection memberships dropped because a trusted tombstone said they
    /// were removed on another device.
    var removedCollectionMemberships: Int = 0
    var worksMissingPromisedEPUB: Int = 0
    /// Missing local EPUBs refilled from the archive during a merge. The audit
    /// asked for "records skipped versus files recovered" — this is the
    /// recovered half, and it is the whole point of merging a backup after a
    /// download has gone missing.
    var recoveredMissingEPUBs: Int = 0
    /// Cover pins whose tier or ring the restore brought up to date; announced to sync only after the save.
    var reconciledCoverPins: Int = 0
    /// Imported originals written back — the documents converted works were
    /// made from, which backups did not carry at all until now.
    var restoredOriginals: Int = 0
    var failedOriginalIDs: Set<UUID> = []

    var failedOriginals: Int { failedOriginalIDs.count }

    /// Phone test build: HTML copies put back from a backup file, and ones that weren't.
    var restoredHTMLCopies: Int = 0
    var failedHTMLCopies: Int = 0
    /// Pictures of HTML copies that are here and that the backup has, which couldn't be saved.
    var failedHTMLPictures: Int = 0
    /// Places in HTML copies that the backup has and that couldn't be read.
    var failedHTMLPlaces: Int = 0

    static func originalRestoreWarning(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        let subject = count == 1 ? "original" : "originals"
        return "\(count.formatted()) \(subject) couldn't be restored."
    }
    var suppressedAnnotations: Int = 0
    var removedWorks: Int = 0
    var removedCollections: Int = 0
    var removedQueues: Int = 0

    /// Everything the merge actually changed, one item per line, for the
    /// post-import confirmation. Separate from `conflictMessage`, which reports
    /// only the caveats — this is the "what landed" half, and it deliberately
    /// lists zero counts too so the reader can tell "nothing of this kind was in
    /// the backup" apart from "this kind was skipped".
    var changeMessage: String {
        func line(_ count: Int, _ singular: String, _ plural: String) -> String {
            "• \(count) \(count == 1 ? singular : plural)"
        }
        var parts = [
            line(works, "Library record", "Library records"),
            line(bookmarks, "saved link", "saved links"),
            line(fonts, "custom font", "custom fonts")
        ]
        if recoveredMissingEPUBs > 0 {
            parts.append(line(recoveredMissingEPUBs, "recovered EPUB file", "recovered EPUB files"))
        }
        if restoredOriginals > 0 {
            parts.append(line(restoredOriginals, "imported original", "imported originals"))
        }
        if restoredHTMLCopies > 0 {
            parts.append(line(restoredHTMLCopies, "HTML download", "HTML downloads"))
        }
        if revivedQueues > 0 {
            parts.append(line(revivedQueues, "restored Reading Queue", "restored Reading Queues"))
        }
        if restoredRevivedQueueMemberships > 0 {
            parts.append(
                line(restoredRevivedQueueMemberships, "queue membership", "queue memberships")
            )
        }
        if revivedCollections > 0 {
            parts.append(line(revivedCollections, "restored Collection", "restored Collections"))
        }
        if removedWorks > 0 {
            parts.append(line(removedWorks, "work removed", "works removed"))
        }
        if removedCollections > 0 {
            parts.append(line(removedCollections, "collection removed", "collections removed"))
        }
        if removedQueues > 0 {
            parts.append(line(removedQueues, "queue removed", "queues removed"))
        }
        return parts.joined(separator: "\n")
    }

    var conflictMessage: String {
        var parts: [String] = []
        if let warning = Self.originalRestoreWarning(failedOriginals) { parts.append(warning) }
        if failedHTMLCopies > 0 {
            parts.append("\(failedHTMLCopies.formatted()) HTML download\(failedHTMLCopies == 1 ? "" : "s") "
                + "couldn't be restored. Check that there's free space, then import this backup again "
                + "or download \(failedHTMLCopies == 1 ? "it" : "them") from AO3."
                + (failedHTMLPlaces == 0 ? " Your place is kept." : ""))
        }
        if failedHTMLPlaces > 0 {
            parts.append("Your place in \(failedHTMLPlaces.formatted()) HTML "
                + "download\(failedHTMLPlaces == 1 ? "" : "s") couldn't be read from the backup.")
        }
        if failedHTMLPictures > 0 {
            parts.append("\(failedHTMLPictures.formatted()) picture\(failedHTMLPictures == 1 ? "" : "s") in HTML "
                + "downloads couldn't be saved. Check that there's free space, then import this backup again.")
        }
        if skippedInvalidEPUBs > 0 {
            parts.append("Skipped \(skippedInvalidEPUBs) invalid EPUB file"
                + "\(skippedInvalidEPUBs == 1 ? "" : "s") to protect your existing copy.")
        }
        if removedCollectionMemberships > 0 {
            parts.append("Removed \(removedCollectionMemberships) collection membership"
                + "\(removedCollectionMemberships == 1 ? "" : "s") deleted on another device.")
        }
        if worksMissingPromisedEPUB > 0 {
            parts.append("\(worksMissingPromisedEPUB) work"
                + "\(worksMissingPromisedEPUB == 1 ? "" : "s") restored without "
                + "\(worksMissingPromisedEPUB == 1 ? "its" : "their") EPUB — the backup "
                + "listed the file but did not contain readable bytes for it.")
        }
        if revivedQueues > 0 {
            parts.append("Restored \(revivedQueues) queue\(revivedQueues == 1 ? "" : "s") "
                + "with newer changes than a previous deletion.")
        }
        if suppressedQueues > 0 {
            parts.append("Skipped \(suppressedQueues) previously deleted queue"
                + "\(suppressedQueues == 1 ? "" : "s") and "
                + "\(suppressedQueueMemberships) membership"
                + "\(suppressedQueueMemberships == 1 ? "" : "s").")
        }
        if ambiguousQueueConflicts > 0 {
            parts.append("Preserved \(ambiguousQueueConflicts) queue conflict"
                + "\(ambiguousQueueConflicts == 1 ? "" : "s") because the state was ambiguous.")
        }
        if revivedCollections > 0 {
            parts.append("Restored \(revivedCollections) collection\(revivedCollections == 1 ? "" : "s") "
                + "with newer changes than a previous deletion.")
        }
        if suppressedCollections > 0 {
            parts.append("Skipped \(suppressedCollections) previously deleted collection"
                + "\(suppressedCollections == 1 ? "" : "s").")
        }
        if ambiguousCollectionConflicts > 0 {
            parts.append("Preserved \(ambiguousCollectionConflicts) collection conflict"
                + "\(ambiguousCollectionConflicts == 1 ? "" : "s") because the state was ambiguous.")
        }
        return parts.joined(separator: " ")
    }
}

nonisolated enum KudosBackupError: LocalizedError, Equatable {
    case invalidPackage
    case unsupportedVersion(Int)
    /// The file Settings confirmed is not the file it is about to restore.
    case sourceChanged

    var errorDescription: String? {
        switch self {
        case .invalidPackage:
            "This file is not a valid Kudos backup."
        case let .unsupportedVersion(version):
            "This backup uses unsupported format version \(version)."
        case .sourceChanged:
            "This backup file changed after you reviewed it. Choose the file again."
        }
    }
}

/// Controls how a backup import interacts with the existing library.
///
/// - `reconcile`: Folder-sync / default. Existing LWW `apply` on overlap.
///   Incoming tombstones are still dropped (Phase 1). This is **not**
///   Replace — it never deletes local works that the snapshot omitted.
/// - `merge`: File-import Merge. Add works not already present. Existing
///   works are left untouched. Nothing is deleted.
/// - `replaceLibrary`: This device's works, progress, collections, queues,
///   and annotations become the snapshot. Works absent from the backup are
///   soft-deleted (without creating tombstones) so a later merge can still
///   re-add them. Omitted bookmarks and saved searches are hard-deleted
///   and get an immediate-delete tombstone (annotation pattern). Reading
///   sessions, local favorites, and fandom watermarks are the same
///   immediate-delete class as saved searches.
nonisolated enum BackupImportMode {
    case reconcile
    case merge
    case replaceLibrary
}

// Backup restore stays intentionally linear so conflict and asset safety rules remain auditable.
@MainActor
// swiftlint:disable:next type_body_length
enum KudosBackupService {
    static func makeContents(
        works: [SavedWork],
        bookmarks: [Bookmark],
        fonts: [CustomFont],
        collections: [WorkCollection] = [],
        readingQueues: [ReadingQueue],
        annotations: [ReadingAnnotation] = [],
        savedSearches: [SavedSearch] = [],
        readingSessions: [ReadingSession] = [],
        readingFavorites: [ReadingFavorite] = [],
        fandomReadWatermarks: [FandomReadWatermark] = [],
        followedTags: [FollowedTag] = [],
        tagAliases: [TagAlias] = [],
        chapterUpdateEvents: [ChapterUpdateObservation]? = nil,
        ownAO3ActionEvents: [OwnAO3ActionObservation]? = nil,
        tombstones: [SyncTombstone] = [],
        excludingOriginalIDs: Set<UUID> = [],
        additionalWorkRecords: [KudosBackupWork] = [],
        defaults: UserDefaults = .standard
    ) throws -> KudosBackupContents {
        var epubFiles: [UUID: Data] = [:]
        for work in works where work.hasEPUB {
            // M17 RESIDUAL: .mappedIfSafe can cause SIGBUS if the underlying file is truncated by another process while mapped.
            if let data = try? Data(contentsOf: work.fileURL, options: .mappedIfSafe) {
                epubFiles[work.id] = data
            }
        }

        var fontFiles: [String: Data] = [:]
        for font in fonts {
            // M17 RESIDUAL: .mappedIfSafe can cause SIGBUS if the underlying file is truncated by another process while mapped.
            if let data = try? Data(contentsOf: font.fileURL, options: .mappedIfSafe) {
                fontFiles[font.fileName] = data
            }
        }

        let queueMemberships = readingQueues
            .filter { $0.kind != .smart }
            .flatMap(\.memberships)
            .compactMap(KudosBackupReadingQueueMembership.init)
        var originalFiles: [String: Data] = [:]
        var omittedOriginalTitles: [String] = []
        for source in originalExportSources(for: works.filter { !excludingOriginalIDs.contains($0.id) }) {
            guard let original = source.original,
                  (try? original.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: original, options: .mappedIfSafe)
            else {
                omittedOriginalTitles.append(source.title)
                continue
            }
            originalFiles[original.lastPathComponent] = data
            if let record = source.record, let data = try? Data(contentsOf: record, options: .mappedIfSafe) {
                originalFiles[record.lastPathComponent] = data
            }
        }

        var manifest = KudosBackupManifest(
            works: works.map(KudosBackupWork.init) + additionalWorkRecords,
            bookmarks: bookmarks.map(KudosBackupBookmark.init),
            fonts: fonts.map(KudosBackupFont.init),
            collections: collections.map(KudosBackupCollection.init),
            readingQueues: readingQueues.map(KudosBackupReadingQueue.init),
            readingQueueMemberships: queueMemberships,
            annotations: annotations.compactMap(KudosBackupAnnotation.init),
            savedSearches: savedSearches.map(KudosBackupSavedSearch.init),
            readingSessions: readingSessions.map(KudosBackupReadingSession.init),
            readingFavorites: readingFavorites.map(KudosBackupReadingFavorite.init),
            fandomReadWatermarks: fandomReadWatermarks.map(KudosBackupFandomReadWatermark.init),
            followedTags: followedTags.map(KudosBackupFollowedTag.init),
            tagAliases: tagAliases.map(KudosBackupTagAlias.init),
            chapterUpdateEvents: chapterUpdateEvents,
            ownAO3ActionEvents: ownAO3ActionEvents,
            settings: .capture(defaults: defaults),
            pronunciations: .capture(),
            tombstones: tombstones.map(KudosBackupTombstone.init)
        )
        let recovery = KudosBackupRecoveryCopy.capture()
        manifest.writingRecovery = recovery.isEmpty ? nil : recovery
        let documents = KudosBackupDocument.capture()
        manifest.documents = documents.isEmpty ? nil : documents
        return KudosBackupContents(
            manifest: manifest,
            epubFiles: epubFiles,
            fontFiles: fontFiles,
            originalFiles: originalFiles,
            omittedOriginalTitles: omittedOriginalTitles
        )
    }

    /// Restores with an explicit commit boundary: **nothing reaches the store unless the
    /// whole merge succeeds** (M15a/M20). A hostile archive that is rejected part-way must
    /// leave no trace, and before this the caller's `@Environment` context autosaved, so a
    /// throw left partial merge state to be committed by the next autosave tick.
    ///
    /// **Why the caller's own context and not an isolated one.** The ratified design said
    /// to run on a separate `ModelContext` over the same container. Implemented and
    /// measured, that failed twice over: intermediate `saveBestEffort` calls inside
    /// `ReadingQueueService` still committed mid-merge (now guarded at the helper), and —
    /// decisively — SwiftData exposes no parent/child contexts, so an already-live sibling
    /// context does **not** observe what the isolated one saved.
    /// `FolderSyncService.performSyncDown` reads back through the context it passed in, and
    /// `syncDownRetriesManifestReferencedEPUBOnceItAppears` went red on exactly that.
    ///
    /// So: run on the caller's context, and make `rollback()` safe rather than avoiding it.
    /// The design rejected rollback because the shared context may hold unsaved work
    /// belonging to the rest of the app — true, and answered by flushing that work first.
    /// After the pre-flush, the only uncommitted changes are restore's own, so rolling back
    /// discards exactly them and nothing else.
    ///
    /// `onWorksMatched` tells which work here each of the archive's works became.
    static func restore(
        _ contents: KudosBackupContents,
        into context: ModelContext,
        defaults: UserDefaults = .standard,
        mode: BackupImportMode = .reconcile,
        fromSync: Bool = false,
        onWorksMatched: ([UUID: UUID]) -> Void = { _ in }
    ) throws -> KudosBackupRestoreSummary {
        // Flush anything the caller had pending, so the rollback below can only ever
        // discard changes this restore made.
        if context.hasChanges {
            try context.save()
        }

        // Suppress autosave AND `saveBestEffort` (which honours this same flag) for the
        // duration, so the merge has exactly one commit point: the save on success.
        let callerAutosave = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = callerAutosave }

        // The filesystem half of the discard-on-throw contract. `rollback()`
        // only undoes the database.
        let journal = EPUBDisplacementJournal()
        do {
            let summary = try restoreIsolatedContents(
                contents, into: context, defaults: defaults, mode: mode, fromSync: fromSync,
                journal: journal, onWorksMatched: onWorksMatched
            )
            journal.discard()
            // Replace can move works to Recently Deleted without changing a row count or a stamp.
            if summary.reconciledCoverPins > 0 || (mode == .replaceLibrary && !fromSync) {
                FolderSyncService.markDirty(defaults: defaults)
                NotificationCenter.default.post(name: .kudosSyncRelevantSettingChanged, object: nil)
            }
            return summary
        } catch {
            journal.restoreDisplaced()
            context.rollback()
            throw error
        }
    }

    /// Parks an EPUB before a restore overwrites it, so a restore that fails
    /// later can put it back.
    ///
    /// `restore` discards its database work on failure (`context.rollback()`),
    /// but the filesystem has no rollback and the EPUB writes are deliberately
    /// monotonic. Worse, `ReadingQueueService.replaceEPUB` replaces with
    /// `backupItemName: nil`, which *discards* the file it displaces — correct
    /// for a download, wrong for a restore. So a restore that threw partway
    /// through had already, permanently, swapped every EPUB it had reached and
    /// thrown the originals away.
    ///
    /// Parking the original first also means the destination is absent when
    /// `replaceEPUB` runs, so it moves into place instead of replacing — there
    /// is nothing left for `backupItemName: nil` to throw away.
    final class EPUBDisplacementJournal {
        private var moves: [(original: URL, parked: URL)] = []

        /// Parks whatever is at `url` beside itself. A missing file is not an
        /// error — there is nothing to protect.
        ///
        /// Beside, deliberately, and not in `temporaryDirectory`. A park across
        /// volumes is a copy: putting a large book back then needs room for a
        /// second copy at exactly the moment the disk is full, and the failure
        /// would land on the recovery path. Renaming within one directory needs
        /// no free space, cannot half-copy, and keeps the only remaining copy
        /// somewhere the system will not purge between a crash and the next
        /// launch.
        func displace(_ url: URL) throws {
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: url.path) else { return }
            let parked = url.deletingLastPathComponent().appendingPathComponent(
                ".kudos-restore-\(UUID().uuidString)-\(url.lastPathComponent)"
            )
            try fileManager.moveItem(at: url, to: parked)
            moves.append((original: url, parked: parked))
        }

        /// Puts back the one file parked for `url`, used when a single work is
        /// skipped and the restore carries on. The entry is kept if the move
        /// back fails, so the later sweep tries again rather than discarding it.
        func undoDisplacement(of url: URL) {
            guard let index = moves.lastIndex(where: { $0.original == url }) else { return }
            if putBack(moves[index]) { moves.remove(at: index) }
        }

        /// Puts every parked file back, newest first. An entry that will not go
        /// back is LEFT on disk under its parked name rather than tidied away:
        /// at that point it is the reader's only copy, and a failure here is
        /// exactly when it must not be deleted.
        func restoreDisplaced() {
            moves = moves.reversed().filter { !putBack($0) }
        }

        /// The restore committed, so the parked copies are the old versions and
        /// can go. Only reached on success.
        func discard() {
            let fileManager = FileManager.default
            for move in moves { try? fileManager.removeItem(at: move.parked) }
            moves.removeAll()
        }

        private func putBack(_ move: (original: URL, parked: URL)) -> Bool {
            let fileManager = FileManager.default
            do {
                if fileManager.fileExists(atPath: move.original.path) {
                    try fileManager.removeItem(at: move.original)
                }
                try fileManager.moveItem(at: move.parked, to: move.original)
                return true
            } catch {
                Log.library.error(
                    "A displaced EPUB could not be put back; it is kept at its parked name."
                )
                return false
            }
        }
    }

    /// `.missingFile` is a statement about the bytes: "this is a work the reader
    /// chose to keep, and I no longer have it." Once the bytes are back that is
    /// simply untrue, so installing an EPUB puts the work back to `.preserved`.
    ///
    /// A promotion, which the monotonic rule in `apply(_:to:isNewRecord:)`
    /// allows — that rule exists to stop an *archive* demoting a preserved
    /// work, and this is driven by something observed instead: the file was
    /// written a line ago. `ReadingQueueService` already does the same repair
    /// for a queued work whose file it finds present again.
    private static func markPreservedIfFileRestored(_ work: SavedWork) {
        guard work.epubPreservationStatus == .missingFile else { return }
        work.epubPreservationStatus = .preserved
        if work.preservedAt == nil { work.preservedAt = Date() }
    }

    /// Deletes local non-search sources a trusted tombstone says were removed
    /// elsewhere. Runs for every restored queue, whether or not the archive carries
    /// `sources` (an archive from a device whose list is empty and unstamped omits
    /// it but still carries the tombstones). Matched by `dedupKey`, never by row id.
    private static func sweepRemovedQueueSources(
        in queue: ReadingQueue, tombstones: TombstoneIndex, context: ModelContext
    ) {
        for link in queue.searchLinks where !link.isSavedSearchSource {
            if case .suppressStaleData = tombstones.queueSourceResolution(
                id: QueueSourceDraft.tombstoneID(queue: queue, dedupKey: link.dedupKey),
                incomingModifiedAt: link.dateAdded ?? .distantPast
            ) {
                queue.searchLinks.removeAll { $0.id == link.id }
                context.delete(link)
            }
        }
    }

    /// Restores additive non-search queue sources (author, series, tag, and unknown
    /// kinds preserved verbatim).
    ///
    /// Same rule as queue memberships and followed tags, per source rather than
    /// per list: Merge and Reconcile UNION by identity (`dedupKey`) and never
    /// delete a local source for being absent from the archive; a removal travels
    /// as that source's own `.queueSource` tombstone, honoured against the
    /// source's `dateAdded`, so a source re-added later (new id) comes back.
    /// Replace Library is the snapshot: unlisted local sources go (tombstoned),
    /// listed ones take the archive's fields and stamps, `nil` included.
    private static func restoreQueueNonSearchSources(
        _ incoming: [KudosBackupQueueSource],
        modifiedAt sourceStamp: Date,
        into queue: ReadingQueue,
        mode: BackupImportMode,
        tombstones: TombstoneIndex,
        context: ModelContext
    ) {
        guard queue.kind != .smart else { return }
        func targetKey(_ entry: KudosBackupQueueSource) -> String {
            guard entry.targetKey.isEmpty else { return entry.targetKey }
            return QueueSourceDraft.derivedTargetKey(
                kindRaw: entry.kindRaw, authorUsername: entry.authorUsername,
                authorPseud: entry.authorPseud, ao3SeriesID: entry.ao3SeriesID, tagName: entry.tagName
            ) ?? ""
        }
        func key(_ entry: KudosBackupQueueSource, kind: String) -> String {
            QueueSourceDraft.dedupKey(kindRaw: kind, targetKey: targetKey(entry), fallbackID: entry.id)
        }
        let validIncoming = incoming.filter { entry in
            let kind = entry.kindRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            return !kind.isEmpty && kind != QueueSourceKind.savedSearch.rawValue
        }
        // Rows deleted a moment ago can still sit in the relationship until the
        // save; a lookup must never land on one (it would be updated, then lost).
        func drop(_ link: QueueSavedSearchLink, tombstone: Bool) {
            if tombstone { SyncTombstones.recordDeletion(of: link, in: queue, context: context) }
            queue.searchLinks.removeAll { $0.id == link.id }
            context.delete(link)
        }
        if mode == .replaceLibrary {
            let incomingKeys = Set(validIncoming.map {
                key($0, kind: $0.kindRaw.trimmingCharacters(in: .whitespacesAndNewlines))
            })
            for link in queue.searchLinks where !link.isSavedSearchSource && !incomingKeys.contains(link.dedupKey) {
                drop(link, tombstone: link.isKnownSource)
            }
            queue.sourcesModifiedAt = sourceStamp
        }
        var seenKeys = Set<String>()
        for entry in validIncoming {
            let kind = entry.kindRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            let dedup = key(entry, kind: kind)
            guard seenKeys.insert(dedup).inserted else { continue }
            if mode != .replaceLibrary,
               case .suppressStaleData = tombstones.queueSourceResolution(
                   id: QueueSourceDraft.tombstoneID(queue: queue, dedupKey: dedup),
                   incomingModifiedAt: entry.dateAdded ?? .distantPast
               ) { continue }
            let link: QueueSavedSearchLink
            let isReplacing = mode == .replaceLibrary
            if let existing = queue.searchLinks.first(where: { !$0.isSavedSearchSource && $0.dedupKey == dedup }) {
                link = existing
                if isReplacing {
                    link.sourceKindRaw = kind
                    link.targetKey = targetKey(entry)
                    link.displayName = entry.displayName
                    link.subtitle = entry.subtitle
                    link.authorUsername = entry.authorUsername
                    link.authorPseud = entry.authorPseud
                    link.ao3SeriesID = entry.ao3SeriesID
                    link.tagName = entry.tagName
                    link.tagCategoryRaw = entry.tagCategoryRaw
                    link.urlString = entry.urlString
                    link.dateAdded = entry.dateAdded ?? link.dateAdded
                    link.unknownPayloadJSON = entry.encodedUnknownPayloadJSON
                    // A snapshot says what the stamps were then, `nil` included.
                    link.lastOpenedAt = entry.lastOpenedAt
                    link.lastCheckedAt = entry.lastCheckedAt
                    link.newResultCount = entry.newResultCount
                } else {
                    if let opened = entry.lastOpenedAt, opened > (link.lastOpenedAt ?? .distantPast) {
                        link.lastOpenedAt = opened
                    }
                    if let checked = entry.lastCheckedAt, checked > (link.lastCheckedAt ?? .distantPast) {
                        link.lastCheckedAt = checked
                        link.newResultCount = entry.newResultCount
                    }
                }
            } else {
                let created = QueueSavedSearchLink(
                    id: entry.id,
                    queue: queue,
                    kindRaw: kind,
                    targetKey: targetKey(entry),
                    displayName: entry.displayName,
                    subtitle: entry.subtitle,
                    authorUsername: entry.authorUsername,
                    authorPseud: entry.authorPseud,
                    ao3SeriesID: entry.ao3SeriesID,
                    tagName: entry.tagName,
                    tagCategoryRaw: entry.tagCategoryRaw,
                    urlString: entry.urlString,
                    lastOpenedAt: entry.lastOpenedAt,
                    lastCheckedAt: entry.lastCheckedAt,
                    newResultCount: entry.newResultCount,
                    dateAdded: entry.dateAdded,
                    unknownPayloadJSON: entry.encodedUnknownPayloadJSON
                )
                context.insert(created)
                link = created
            }
            // A visit clears the badge even when no new check has run.
            if let opened = link.lastOpenedAt,
               opened > (link.lastCheckedAt ?? .distantPast) {
                link.newResultCount = 0
            }
        }
    }

    // Intentionally linear for data-safety review.
    //
    // RC merge (G5): WP-A's M15 split `restore` into this inner implementation
    // plus an outer wrapper that owns the isolated-context / discard-on-throw
    // contract, while the tombstone tree added `mode` to a single-function
    // `restore`. Both are required, so `mode` is threaded through to the inner
    // body that actually branches on it.
    //
    // The disable directive must stay glued to the declaration: `disable:next`
    // covers exactly one following line, so any comment inserted between the
    // two silently un-suppresses the function (and reports the directive itself
    // as superfluous).
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func restoreIsolatedContents(
        _ contents: KudosBackupContents,
        into context: ModelContext,
        defaults: UserDefaults,
        mode: BackupImportMode,
        fromSync: Bool,
        journal: EPUBDisplacementJournal,
        onWorksMatched: ([UUID: UUID]) -> Void
    ) throws -> KudosBackupRestoreSummary {
        let existingWorks = try context.fetch(FetchDescriptor<SavedWork>())
        var workIndex = WorkRestoreIndex(existingWorks)
        var restoredWorksByArchivedID: [UUID: SavedWork] = [:]
        var skippedInvalidEPUBs = 0
        var worksMissingPromisedEPUB = 0
        var recoveredMissingEPUBs = 0
        var reconciledCoverPins = 0

        // Phase 1: unsigned incoming tombstones still drop.
        // Phase 2: adopt only if the signature verifies over the incoming
        // fields and signerPublicKey is already in the local trust store.
        // A .kudosbackup never writes the trust store.
        TombstoneSigning.resignLocalUnsignedIfNeeded(in: context, defaults: defaults)
        let localTombstones = try context.fetch(FetchDescriptor<SyncTombstone>())
        var batchTombstones = localTombstones
        // Keyed by identity rather than a plain seen-set, because "already have
        // one for this record" is not the question — "which deletion happened
        // last" is. The suppression key is `lastModifiedAt`, so keeping an
        // older tombstone keeps a narrower window, and a snapshot dated between
        // the two deletions walks back through it and resurrects the record.
        var tombstonesByKey = Dictionary(
            localTombstones.map {
                ("\($0.recordTypeRaw)|\($0.recordID.uuidString.lowercased())", $0)
            },
            uniquingKeysWith: { first, second in
                first.lastModifiedAt >= second.lastModifiedAt ? first : second
            }
        )
        let insightsDeletions = (contents.manifest.insightsEventTombstones ?? []).filter(\.isInsightsEvent)
        for archived in contents.manifest.tombstones + insightsDeletions {
            guard TombstoneSigning.shouldAdopt(archived, defaults: defaults) else {
                // A verified-but-untrusted signer is the count-only Settings
                // badge's data source — the moment a delete failed to land
                // because nobody paired that device yet. Not the same case as
                // a forged/invalid signature (verify() false): that is not
                // "someone I haven't met," it is not a signature at all, and
                // surfacing it would just be noise a user can do nothing
                // about. Count only, never a key or name — the badge's own
                // action is "Scan QR," never "Trust this key from a file."
                if !archived.signature.isEmpty, !archived.signerPublicKey.isEmpty,
                   TombstoneSigning.verify(archived),
                   !TombstoneTrustStore.isTrusted(archived.signerPublicKey, defaults: defaults) {
                    UnknownSignerTracker.recordEncounter(defaults: defaults)
                }
                continue
            }
            let key = "\(archived.recordTypeRaw)|\(archived.recordID.uuidString.lowercased())"
            guard let adopted = makeTombstone(from: archived) else { continue }
            // RC merge (G5) + TOMB-1: `makeTombstone` pins lastModifiedAt to the
            // signed createdAt (lastModifiedAt is unsigned and is the
            // suppression key). Keep WP-A's exportedAt clamp as defence in
            // depth — a tombstone cannot legitimately be newer than the
            // snapshot that carries it.
            adopted.lastModifiedAt = min(adopted.lastModifiedAt, contents.manifest.exportedAt)

            if let held = tombstonesByKey[key] {
                // A deletion that differs from the one held (another device's, whichever is
                // newer) is remembered for Sort New's Undo before it can be dropped below.
                if adopted.signature != held.signature || adopted.deletedOnDeviceID != held.deletedOnDeviceID {
                    SyncDeletionWitness.record(recordTypeRaw: archived.recordTypeRaw, recordID: archived.recordID)
                }
                // Newest deletion wins. An older one is not evidence that the
                // later one did not happen, and the record only stays deleted
                // for as long as the widest tombstone says it does. Carried onto
                // the row already on file rather than inserted beside it, so the
                // device keeps one tombstone per record and the next restore
                // starts from the later date too.
                guard adopted.lastModifiedAt > held.lastModifiedAt
                    || (adopted.lastModifiedAt == held.lastModifiedAt
                        && SyncTombstones.isPermanent(adopted) && !SyncTombstones.isPermanent(held))
                else { continue }
                held.createdAt = adopted.createdAt
                held.lastModifiedAt = adopted.lastModifiedAt
                // The reason goes with the date: a later "deleted for good" must not keep the
                // earlier "moved to Recently Deleted" reason (sixth T-541 review).
                held.deletionReason = adopted.deletionReason
                // The signature travels with the date it signs, or the row stops
                // verifying. `shouldAdopt` already vouched for this pair.
                held.signerPublicKey = adopted.signerPublicKey
                held.signature = adopted.signature
                // `ao3WorkID` and the canonical `sourceURL` are INSIDE the signed
                // payload (`TombstoneSigning.payload`), so they travel with the
                // signature or the row stops verifying. Keeping a local value
                // "because it was populated" paired one identity with another
                // one's signature: re-exported it was rejected by peers, and
                // locally it went on suppressing the record it no longer named.
                held.sourceURL = adopted.sourceURL
                held.ao3WorkID = adopted.ao3WorkID
                held.deletedOnDeviceID = adopted.deletedOnDeviceID
                held.deletionReason = adopted.deletionReason
                continue
            }

            context.insert(adopted)
            batchTombstones.append(adopted)
            tombstonesByKey[key] = adopted
        }
        let tombstones = TombstoneIndex(batchTombstones)

        let existingTags = try context.fetch(FetchDescriptor<Tag>())
        var tagsByName = Dictionary(
            existingTags.map { ($0.name, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Asset writes are deliberately monotonic, not atomic with the database
        // save below. A crash can still leave the filesystem ahead of SwiftData
        // for a non-preserved work. That trade-off is intentional: re-running the
        // restore safely converges, while staging/journaling cleanup is defeated
        // by an uncatchable signal. Existing hasEPUB/.missingFile reconciliation
        // already models and repairs the opposite, database-ahead-of-disk state.
        for archived in contents.manifest.works {
            let work: SavedWork
            let isNewRecord: Bool
            // True only for a row this restore just inserted. Its `lastModifiedAt`
            // is the placeholder "now" from `SavedWork.init`, which is not a local
            // edit and must not win `max` against the archive. Replace of an
            // existing row is not this case: that row already has a real clock.
            var createdNewWork = false
            if let existing = workIndex.existingWork(for: archived) {
                if mode == .merge {
                    if existing.isPendingDeletion, archived.isDeleted != true {
                        // A live archive copy can undo Replace parking. An archived
                        // deletion keeps the local recovery window and tombstone.
                        existing.isPendingDeletion = false
                        existing.deletedAt = nil
                        existing.permanentDeletionScheduledAt = nil
                        PreservedWorkService.retractTombstone(
                            recordID: existing.id,
                            type: .savedWork,
                            ao3WorkID: existing.ao3WorkID
                                ?? archived.ao3WorkID
                                ?? WorkTags.ao3WorkID(from: existing.sourceURL),
                            sourceURL: existing.sourceURL.isEmpty ? archived.sourceURL : existing.sourceURL,
                            in: context
                        )
                        work = existing
                        isNewRecord = false
                    } else {
                        // Existing overlap: leave local state entirely — a stale
                        // backup must not overwrite metadata the reader has
                        // moved on from.
                        //
                        // An absent *file* is the exception, and used to be
                        // swept up by the same `continue`. There is nothing
                        // local to protect, the archive holds the only copy
                        // left, and restoring a backup is exactly what someone
                        // does when a download has gone missing — yet merge
                        // bypassed asset restoration entirely and still counted
                        // the work as restored. Metadata stays untouched; only
                        // the missing bytes are filled, through the same
                        // validate-then-install helper every other path uses.
                        // `replaceEPUB` moves rather than replaces when the
                        // destination is absent, so nothing can be displaced.
                        if !FileManager.default.fileExists(atPath: existing.fileURL.path),
                           let epub = contents.epubData(for: archived.id) {
                            let staged = FileManager.default.temporaryDirectory
                                .appendingPathComponent("\(UUID().uuidString).epub")
                            let readsHTML = AO3HTMLLibraryStore.readsHTMLWithoutEPUB(existing)
                            do {
                                try epub.write(to: staged, options: .atomic)
                                try ReadingQueueService.replaceEPUB(for: existing, with: staged)
                                existing.hasEPUB = true
                                AO3HTMLLibraryStore.keepOpeningHTML(existing, if: readsHTML)
                                markPreservedIfFileRestored(existing)
                                recoveredMissingEPUBs += 1
                            } catch {
                                try? FileManager.default.removeItem(at: staged)
                                skippedInvalidEPUBs += 1
                                Log.library.notice("Invalid backup EPUB while filling a gap.")
                            }
                        }
                        restoredWorksByArchivedID[archived.id] = existing
                        continue
                    }
                } else {
                    work = existing
                    // Replace is a snapshot, not LWW: the file wins even when
                    // the local overlap is newer.
                    isNewRecord = mode == .replaceLibrary
                }
            } else if mode != .replaceLibrary, tombstones.suppressesResurrection(of: archived) {
                // The user explicitly deleted this work on this device and this backup
                // predates that deletion — do not resurrect it.
                continue
            } else {
                work = SavedWork(
                    id: archived.id,
                    title: archived.title,
                    author: archived.author
                )
                context.insert(work)
                isNewRecord = true
                createdNewWork = true
            }
            // Captured before `apply` / `applyArchivedProgress`, which raises
            // `work.lastModifiedAt` to the incoming value and would make every
            // archive look current.
            let incomingAssetIsNewer = isNewRecord
                || mode == .replaceLibrary
                || SyncMerge.shouldApplyIncoming(
                    localModifiedAt: work.lastModifiedAt,
                    incomingModifiedAt: archived.lastModifiedAt ?? archived.dateAdded
                )
            if apply(
                archived,
                to: work,
                isNewRecord: isNewRecord,
                mode: mode
            ) {
                reconciledCoverPins += 1
            }
            restoredWorksByArchivedID[archived.id] = work
            workIndex.index(work)

            // Union-only: a stale archive must never remove a tag the user added locally
            // after the snapshot was taken (A2-F1). There is no per-tag tombstone, so the
            // only safe removal policy is "never infer deletion from absence" — this only
            // ever adds a missing archived tag, matching exact `Tag.name` identity (the
            // model's `@Attribute(.unique)` constraint is case-sensitive), never drops one.
            var existingTagNames = Set(work.tags.map(\.name))
            for name in archived.userTags {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, existingTagNames.insert(trimmed).inserted else { continue }
                let tag: Tag
                if let existingTag = tagsByName[trimmed] {
                    tag = existingTag
                } else {
                    tag = Tag(name: trimmed)
                    context.insert(tag)
                    tagsByName[trimmed] = tag
                }
                work.tags.append(tag)
            }
            // Merged/created from source-of-truth archive fields — the derived search
            // text (never carried in the backup itself) is rebuilt here so restored
            // works are searchable immediately, not only after the next launch sweep.
            // Deliberately after the user-tag union above: tag names are part of the
            // index (v2), so reindexing before linking them would drop them until the
            // next unrelated reindex.
            WorkSearchIndex.reindex(work)

            // D6: gate BEFORE materialising. `epubData(for:)` inflates the entry (WP-C
            // made extraction lazy precisely so a restore holds one EPUB at a time), so
            // running the cheap preservation check first means a work we are going to
            // skip never costs an inflation at all. Order matters for M4's memory win,
            // not just for readability.
            //
            // D7: no `archivedID` parameter — a matching record id is not evidence of
            // provenance, because an A4 adversary reads record UUIDs straight out of the
            // sync folder's own manifest.
            if Self.mayReplaceEPUB(
                local: work, isNewRecord: isNewRecord, incomingIsNewer: incomingAssetIsNewer
            ), let epub = contents.epubData(for: archived.id) {
                // A5-F3: never let corrupt/untrusted bytes overwrite a valid local EPUB.
                // Stage to a scratch file and preflight through the same hardened
                // validator (`EPUBDocument.inspectPackage`, backed by the hardened
                // MiniZip) that `ReadingQueueService.replaceEPUB` already uses for
                // AO3-download/user-import replacement, then reuse that exact
                // validate-then-atomic-replace helper so backup/folder-sync restore
                // shares the one safe path. An invalid asset is skipped — recorded and
                // logged — without touching the existing file, hasEPUB, or preservation
                // state; the rest of the restore transaction still completes.
                let staged = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString).epub")
                let readsHTML = AO3HTMLLibraryStore.readsHTMLWithoutEPUB(work)
                do {
                    try epub.write(to: staged, options: .atomic)
                    // Park the copy this is about to replace. `replaceEPUB`
                    // discards what it displaces, and the restore's failure path
                    // rolls back the database but cannot roll back the disk.
                    try journal.displace(work.fileURL)
                    try ReadingQueueService.replaceEPUB(for: work, with: staged)
                    work.hasEPUB = true
                    AO3HTMLLibraryStore.keepOpeningHTML(work, if: readsHTML)
                    markPreservedIfFileRestored(work)
                    // `replaceEPUB` clears derived chapter counts when EPUB bytes change;
                    // re-apply any validated D3 fields from the matching incoming record.
                    if let validCounts = SavedWork.validatedChapterWordCountsJSON(archived.chapterWordCountsJSON) {
                        work.chapterWordCountsJSON = validCounts
                    }
                    if let validUnit = SavedWork.validatedWordUnitRaw(archived.wordUnitRaw) {
                        work.wordUnitRaw = validUnit
                    }
                } catch {
                    try? FileManager.default.removeItem(at: staged)
                    // This one work is being skipped while the restore carries
                    // on, so its original goes back now rather than at the end.
                    journal.undoDisplacement(of: work.fileURL)
                    skippedInvalidEPUBs += 1
                    Log.library.notice(
                        "Skipped an invalid backup EPUB: \(error.localizedDescription, privacy: .public)"
                    )
                }
            } else if !FileManager.default.fileExists(atPath: work.fileURL.path) {
                // The manifest promised a file and nothing usable arrived: the
                // entry is absent from the archive, or `ZipSource` refused it
                // because its CRC did not match. Until this was counted, that
                // outcome was indistinguishable from a work that never had an
                // EPUB — both simply landed in the "N Library records" total,
                // and the reader found out on opening the work.
                if archived.hasEPUB {
                    worksMissingPromisedEPUB += 1
                    // The archive said this work has an EPUB; we just do not
                    // have the bytes. Remembering that is what stops the next
                    // sync-up telling every other device the book is gone.
                    work.remoteEPUBPending = true
                    Log.library.notice(
                        "Backup listed an EPUB for a work but supplied no readable bytes."
                    )
                }
                work.hasEPUB = false
                if work.epubPreservationStatus == .preserved {
                    work.epubPreservationStatus = .missingFile
                }
            }
            // Runs after the EPUB step so `work.epubDigest` names the bytes this
            // device actually keeps when a progress tie spans different copies.
            applyArchivedProgress(
                archived,
                to: work,
                mode: mode,
                adoptsArchiveClock: createdNewWork
            )
        }

        // Not done here (Codex's fourth T-541 review): finishing a copy that is in Recently
        // Deleted because another device deleted it for good. The only thing that says "for
        // good" is `deletionReason`, which the signature does not cover and Android does not
        // write, so acting on it could end a recovery window on a forged or misread record.
        // Until permanence is signed on both platforms (T-541b), such a copy runs out its own
        // window here, and the archive's copy of it is still refused by the rule below.

        let existingCollections = try context.fetch(FetchDescriptor<WorkCollection>())
        var collectionsByID = Dictionary(
            existingCollections.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var suppressedCollections = 0
        var removedCollectionMemberships = 0
        var revivedCollections = 0
        var ambiguousCollectionConflicts = 0
        for archived in contents.manifest.collections {
            let incomingModifiedAt = archived.lastModifiedAt ?? archived.dateAdded
            let collection: WorkCollection
            let isNewCollection: Bool
            if let existing = collectionsByID[archived.id] {
                // Mirror the work path: Merge must be able to undo a prior
                // Replace that parked this collection in Recently Deleted.
                if mode == .merge, existing.isPendingDeletion, archived.isDeleted != true {
                    existing.isPendingDeletion = false
                    existing.deletedAt = nil
                    existing.permanentDeletionScheduledAt = nil
                }
                collection = existing
                isNewCollection = false
            } else {
                switch tombstones.collectionResolution(
                    id: archived.id,
                    incomingModifiedAt: incomingModifiedAt,
                    archived: archived
                ) {
                case .suppressStaleData:
                    suppressedCollections += 1
                    continue
                case .preserveAmbiguous:
                    ambiguousCollectionConflicts += 1
                    Log.library.notice(
                        "Preserving ambiguous collection \(archived.id.uuidString, privacy: .public)"
                    )
                case .reviveNewerData:
                    revivedCollections += 1
                case .noTombstone:
                    break
                }
                collection = WorkCollection(name: archived.name)
                collection.id = archived.id
                context.insert(collection)
                collectionsByID[archived.id] = collection
                isNewCollection = true
            }

            // File Merge is add-only: keep the local collection name/fields.
            let incomingWins = switch mode {
            case .merge: isNewCollection
            // Snapshot: a rename or a setting changed here since the backup is
            // exactly what Replace is being asked to undo.
            case .replaceLibrary: true
            case .reconcile:
                isNewCollection || SyncMerge.shouldApplyIncoming(
                    localModifiedAt: collection.lastModifiedAt,
                    incomingModifiedAt: incomingModifiedAt
                )
            }
            if incomingWins || collection.name.isEmpty {
                collection.name = archived.name
                collection.syncStatusRaw = archived.syncStatusRaw ?? collection.syncStatusRaw
            }
            // Only ever fills a colour in, never clears one — an archive written
            // before `hue` existed, or by Android which does not write it, carries
            // nil, and letting that win would strip a colour the reader chose here.
            (collection.hue, collection.colorHex) = SyncMerge.chosenColor(
                local: (collection.hue, collection.colorHex),
                incoming: (archived.hue, archived.colorHex),
                incomingWins: incomingWins
            )
            // Same fill-in-only rule as the queue's. `nil` is "never asked", so
            // an older archive cannot be read as the reader having said no.
            if let archivedOffline = archived.keepsWorksOffline,
               incomingWins || collection.keepsWorksOffline == nil {
                collection.keepsWorksOffline = archivedOffline
            }
            // An archive carrying false must not take a collection off Home
            // unless it genuinely wins on recency — which is why this assigns
            // rather than ORs. See the identical case on `queue.isPinned`: the
            // guard's other branch already implies `showsOnHome == false`, so
            // an OR here would only bite when the archive HAS won.
            if let archivedHome = archived.showsOnHome, incomingWins || !collection.showsOnHome {
                collection.showsOnHome = archivedHome
            }
            // Fill-in-only: an empty order is "never reordered", and letting that
            // win would throw away an arrangement made on this device.
            if let archivedOrder = archived.workOrderRaw, !archivedOrder.isEmpty,
               incomingWins || collection.workOrderRaw.isEmpty {
                collection.workOrderRaw = archivedOrder
            }
            collection.dateAdded = min(collection.dateAdded, archived.dateAdded)
            if let archivedCreatedAt = archived.createdAt {
                collection.createdAt = min(collection.createdAt, archivedCreatedAt)
            }
            if let archivedChange = archived.lastMembershipChangedAt {
                let incoming = KudosBackupContents.clampedArchiveDate(archivedChange)
                collection.lastMembershipChangedAt = max(collection.lastMembershipChangedAt ?? incoming, incoming)
            }
            // A brand-new collection's `lastModifiedAt` is the restore clock.
            // `max` with that placeholder would make the restored shelf newer
            // than the archive and win every later sync. New records adopt the
            // archive clock (`DATA_AND_PERSISTENCE_INVARIANTS`: new records
            // always adopt archive values). An existing shelf still keeps the
            // newer of the two clocks.
            collection.lastModifiedAt = isNewCollection
                ? incomingModifiedAt
                : max(collection.lastModifiedAt, incomingModifiedAt)
            collection.deletedAt = collection.deletedAt ?? archived.deletedAt
            // Gated the same way as SavedWork's isFavorite/isSaved/isFinished/isComplete
            // fix: an unconditional merge here would let an older, non-deleted snapshot
            // permanently flip a soft-deleted collection back to not-deleted the moment
            // it syncs in, the same bug class fixed for those boolean flags.
            if incomingWins {
                let deletion = Self.archivedDeletionState(
                    incomingIsDeleted: archived.isDeleted ?? false,
                    localIsPendingDeletion: collection.isPendingDeletion,
                    localScheduledAt: collection.permanentDeletionScheduledAt
                )
                collection.isPendingDeletion = deletion.isPendingDeletion
                collection.permanentDeletionScheduledAt = deletion.scheduledAt
            }
            // Android merge: `archived.description ?: existing.description` (and the
            // same for sortOrder) — non-null archive wins; null/absent never wipes a
            // local value. On a brand-new collection the local defaults are already
            // nil, so this is a straight assign of whatever the archive carried.
            if isNewCollection || incomingWins {
                collection.collectionDescription =
                    archived.description ?? collection.collectionDescription
                collection.sortOrder = archived.sortOrder ?? collection.sortOrder
            }

            // Memberships this archive listed and that survived the tombstone
            // check below. The sweep at the end of this block must leave them
            // alone: their fate was already decided against the archive's
            // clock, which is the only clock that can see the re-add.
            var archiveAffirmedMemberships: Set<UUID> = []
            for workID in archived.workIDs {
                guard let work = restoredWorksByArchivedID[workID] else { continue }
                // A stale manifest can still list a work the user explicitly removed
                // from this collection since — don't let the union-merge below silently
                // re-add it unless the archive is demonstrably newer than that removal.
                if tombstones.suppressesCollectionMembership(
                    collectionID: collection.id,
                    workID: work.id,
                    incomingModifiedAt: incomingModifiedAt
                ) {
                    continue
                }
                archiveAffirmedMemberships.insert(work.id)
                if !collection.works.contains(where: { $0.id == work.id }) {
                    collection.works.append(work)
                }
                if !work.collections.contains(where: { $0.id == collection.id }) {
                    work.collections.append(collection)
                }
            }

            // Memberships this device still has that a trusted tombstone says
            // were removed elsewhere. The loop above only declines to re-ADD
            // one; nothing ever took away a membership already here, so a work
            // removed from a collection on one device stayed in it on the
            // other — and that device published it again on its next export,
            // so the removal could never settle.
            //
            // Skipped under Replace, which bypasses tombstones entirely and
            // has already made memberships match the snapshot above.
            if mode != .replaceLibrary {
                // `lastMembershipChangedAt` is when this device's reader last
                // chose the contents of this collection. A membership chosen
                // after the deletion elsewhere is a deliberate re-add and stays.
                // Falling back to `lastModifiedAt` keeps a collection that
                // predates the field safe rather than treating "unknown" as
                // "delete it" — which is the direction that loses data.
                let locallyChangedAt = collection.lastMembershipChangedAt
                    ?? collection.lastModifiedAt
                let doomed = collection.works.filter { member in
                    // Judged already, and by a better-informed clock: the loop
                    // above kept this one because the archive was newer than the
                    // removal. Re-testing it here against the *local* membership
                    // clock would delete a re-add this device simply has not
                    // heard about yet — and delete it again after every sync.
                    !archiveAffirmedMemberships.contains(member.id)
                        && tombstones.suppressesCollectionMembership(
                        collectionID: collection.id,
                        workID: member.id,
                        incomingModifiedAt: locallyChangedAt
                    )
                }
                for member in doomed {
                    member.collections.removeAll { $0.id == collection.id }
                }
                if !doomed.isEmpty {
                    let doomedIDs = Set(doomed.map(\.id))
                    collection.works.removeAll { doomedIDs.contains($0.id) }
                    removedCollectionMemberships += doomed.count
                }
            }

            // Snapshot semantics: a work this archive does not list in the
            // collection is not in it. The loop above is union-only, which is
            // right for Merge — absence in a stale archive is not evidence of
            // removal — and wrong for Replace, where absence is the whole point.
            if mode == .replaceLibrary {
                let snapshotWorkIDs = Set(
                    archived.workIDs.compactMap { restoredWorksByArchivedID[$0]?.id }
                )
                for member in collection.works where !snapshotWorkIDs.contains(member.id) {
                    member.collections.removeAll { $0.id == collection.id }
                }
                collection.works.removeAll { !snapshotWorkIDs.contains($0.id) }
            }
        }

        let hadSavedForLaterQueue = ((try? context.fetch(FetchDescriptor<ReadingQueue>())) ?? [])
            .contains { $0.kind == .savedForLater }
        let savedForLaterQueue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        let existingQueues = try context.fetch(FetchDescriptor<ReadingQueue>())
        var queuesByID = Dictionary(
            existingQueues.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let archivedMembershipsByQueueID = Dictionary(
            grouping: contents.manifest.readingQueueMemberships,
            by: \.queueID
        )
        var queueIDMap: [UUID: ReadingQueue] = [:]
        var suppressedQueueIDs: Set<UUID> = []
        var revivedQueueIDs: Set<UUID> = []
        var suppressedQueues = 0
        var suppressedQueueMemberships = 0
        var skippedSmartQueueMemberships = 0
        var suppressedAnnotations = 0
        var revivedQueues = 0
        var restoredRevivedQueueMemberships = 0
        var ambiguousQueueConflicts = 0
        for archived in contents.manifest.readingQueues {
            let queue: ReadingQueue
            let kind = ReadingQueueKind(rawValue: archived.kindRaw) ?? .custom
            let archivedMemberships = archivedMembershipsByQueueID[archived.id] ?? []
            let incomingModifiedAt = archived.effectiveModifiedAt(memberships: archivedMemberships)
            let hadExistingQueue = queuesByID[archived.id] != nil
            let resolution = kind == .savedForLater ? .noTombstone : tombstones.queueResolution(
                id: archived.id,
                incomingModifiedAt: incomingModifiedAt,
                archived: archived
            )
            if kind == .savedForLater {
                queue = savedForLaterQueue
            } else if let existing = queuesByID[archived.id] {
                // Mirror the work path: Merge must be able to undo a prior
                // Replace that parked this queue in Recently Deleted.
                if mode == .merge, existing.isPendingDeletion, archived.isDeleted != true {
                    existing.isPendingDeletion = false
                    existing.deletedAt = nil
                    existing.permanentDeletionScheduledAt = nil
                }
                queue = existing
            } else {
                let archivedQueueID = archived.id.uuidString
                switch resolution {
                case .suppressStaleData:
                    // This queue snapshot is older than a local explicit delete.
                    // Drop its memberships with it; never re-home them elsewhere.
                    suppressedQueueIDs.insert(archived.id)
                    suppressedQueues += 1
                    suppressedQueueMemberships += archivedMemberships.count
                    continue
                case .reviveNewerData:
                    revivedQueueIDs.insert(archived.id)
                    revivedQueues += 1
                    Log.library.notice(
                        "Reviving queue \(archivedQueueID, privacy: .public) because backup is newer than tombstone"
                    )
                case .preserveAmbiguous:
                    ambiguousQueueConflicts += 1
                    Log.library.notice(
                        "Preserving queue \(archivedQueueID, privacy: .public) because tombstone conflict is ambiguous"
                    )
                case .noTombstone:
                    break
                }
                queue = ReadingQueue(
                    id: archived.id,
                    name: archived.name,
                    kind: kind,
                    sortOrder: archived.sortOrder,
                    dateCreated: archived.dateCreated,
                    dateUpdated: archived.dateUpdated
                )
                // `kind` collapses an unknown raw value to `.custom`. Keep the
                // archived string so a later export still says what it said.
                if kind != .savedForLater, !archived.kindRaw.isEmpty {
                    queue.kindRaw = archived.kindRaw
                }
                context.insert(queue)
                queuesByID[archived.id] = queue
            }

            if hadExistingQueue, resolution != .noTombstone,
               !revivedQueueIDs.contains(archived.id) {
                ambiguousQueueConflicts += 1
                Log.library.notice(
                    "Preserving existing queue \(archived.id.uuidString, privacy: .public) despite tombstone conflict"
                )
            }
            let localModifiedAt = SyncMerge.effectiveQueueModifiedAt(queue)
            let incomingWins = switch mode {
            // File Merge is add-only, but a queue this restore created takes the archive's
            // state, as a new collection does: a deleted queue arrived live (3gj).
            case .merge: !hadExistingQueue && kind != .savedForLater
            case .replaceLibrary: true
            case .reconcile:
                SyncMerge.shouldApplyIncoming(
                    localModifiedAt: localModifiedAt,
                    incomingModifiedAt: incomingModifiedAt
                )
            }
            // `queue.kind` too: an archive that reuses Saved for Later's id under
            // another kind must not turn the built-in queue into that kind.
            if kind == .savedForLater || queue.kind == .savedForLater {
                queue.name = ReadingQueueService.savedForLaterName
                queue.kind = .savedForLater
            } else if incomingWins || queue.name.isEmpty {
                queue.name = archived.name
                // Write the archived string, not `kind`. `ReadingQueueKind(rawValue:)`
                // maps anything it does not know — including a future kind — to
                // `.custom`, and assigning that would erase it on the way back out.
                // Older shipped iOS builds decode unknown kinds as `.custom`, so an
                // archive's "custom" never downgrades a queue this device knows as
                // another kind, with or without rules (no UI turns a queue custom).
                if incomingWins, !archived.kindRaw.isEmpty,
                   !(archived.kindRaw == ReadingQueueKind.custom.rawValue
                     && queue.kindRaw != ReadingQueueKind.custom.rawValue) {
                    queue.kindRaw = archived.kindRaw
                }
                queue.sortOrder = archived.sortOrder
            }
            // Only ever fills a colour in, never clears one: an archive written
            // before `hue` existed (or by Android, which does not write it) carries
            // nil, and letting that win would strip a colour the reader had picked
            // on this device.
            (queue.hue, queue.colorHex) = SyncMerge.chosenColor(
                local: (queue.hue, queue.colorHex),
                incoming: (archived.hue, archived.colorHex),
                incomingWins: incomingWins
            )
            // Same rule for the pin and the offline choice. `isPinned` only ever
            // fills a pin IN — an archive carrying nil, or false, must not unpin
            // a queue the reader pinned on this device unless it genuinely wins
            // on recency.
            if let archivedPin = archived.isPinned, incomingWins || !queue.isPinned {
                // Assign, not OR. The OR could only ever change the outcome
                // when `incomingWins` — the one case the comment above says the
                // archive is allowed to unpin — because the other branch of the
                // guard already implies `queue.isPinned == false`. So it fired
                // exclusively where it must not.
                queue.isPinned = archivedPin
            }
            // `nil` here is "never asked", which is why it is optional: an older
            // archive cannot be read as the reader having chosen "no".
            // Smart queues never keep works offline; leaving `nil` would read as
            // "never asked" (`KeepOffline.queueKeeps(nil) == true`).
            if queue.kind == .smart {
                queue.keepsWorksOffline = false
            } else if let archivedOffline = archived.keepsWorksOffline,
                      incomingWins || queue.keepsWorksOffline == nil {
                queue.keepsWorksOffline = archivedOffline
            }
            // The description fills in, and a winning archive's "" clears it.
            if let archivedNotes = archived.notes, incomingWins || queue.notes == nil {
                queue.notes = archivedNotes
            }
            // Same as notes: a missing key is an older archive or Android, not
            // a request to drop rules this device already stored. Replace
            // included — the key's absence is not part of the snapshot.
            // A custom queue (or one an older build downgraded) never stores
            // rules: they would be re-exported and read as a smart queue.
            if let archivedRules = archived.smartRulesJSON,
               queue.kindRaw != ReadingQueueKind.custom.rawValue, queue.kind != .savedForLater,
               incomingWins || queue.smartRulesJSON == nil {
                queue.smartRulesJSON = archivedRules
            }
            // Union-only under merge and reconcile, exactly like SavedWork's
            // user tags above: there is no per-tag tombstone, so absence from a
            // stale archive can never be read as a deletion. Replace is the
            // exception — it is not a stale archive, it is the reader asking
            // for this file's contents exactly — so it drops tags the snapshot
            // does not carry, below. Matches on exact `Tag.name`, which is the model's
            // `@Attribute(.unique)` identity, and reuses the existing Tag rather
            // than inserting a duplicate — inserting one by name would throw.
            var existingQueueTagNames = Set(queue.tags.map(\.name))
            for name in archived.tagNames ?? [] {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, existingQueueTagNames.insert(trimmed).inserted else { continue }
                let tag: Tag
                if let existingTag = tagsByName[trimmed] {
                    tag = existingTag
                } else {
                    tag = Tag(name: trimmed)
                    context.insert(tag)
                    tagsByName[trimmed] = tag
                }
                queue.tags.append(tag)
            }
            if mode == .replaceLibrary {
                // The snapshot is the answer, so a tag only this device has is
                // one the reader asked to be rid of. The `Tag` rows themselves
                // are left alone — they are shared with works and other queues.
                let snapshot = Set(
                    (archived.tagNames ?? []).map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                )
                queue.tags.removeAll { !snapshot.contains($0.name) }
            }
            queue.dateCreated = min(queue.dateCreated, archived.dateCreated)
            // `ensureSavedForLaterQueue` inserts the system queue at "now" when
            // this library did not have one. `max` against that placeholder
            // stamps `dateUpdated` / `lastMembershipChangedAt` to the restore
            // clock. `WorkCollection.markMembershipChanged` is deliberately not
            // stamped by a restore, for the same reason: a restored copy must
            // not look freshly edited and win every later sync. A queue that
            // already lived here still keeps the newer clock.
            if kind == .savedForLater, !hadSavedForLaterQueue {
                queue.dateUpdated = archived.dateUpdated
                queue.lastMembershipChangedAt = archived.lastMembershipChangedAt ?? archived.dateUpdated
            } else {
                queue.dateUpdated = max(queue.dateUpdated, archived.dateUpdated)
                if let archivedChangedAt = archived.lastMembershipChangedAt {
                    // A queue this restore created keeps the archive's own clock: its
                    // initializer's placeholder (`dateUpdated`) is not a membership change,
                    // and `max` against it moved the clock to the queue's last edit (3ge;
                    // Android restores the clock as written).
                    // Saved for Later is matched by kind, not id, so this library's own
                    // system queue is not "existing" by id; it keeps the newer clock too (A73-7).
                    queue.lastMembershipChangedAt = hadExistingQueue || kind == .savedForLater
                        ? max(queue.lastMembershipChangedAt, archivedChangedAt)
                        : archivedChangedAt
                }
            }
            queue.deletedAt = newest(queue.deletedAt, archived.deletedAt)
            // Same incomingWins gating as SavedWork/WorkCollection's isDeleted merge —
            // a device that already restored a queue must win over a stale device that
            // hasn't synced the restore yet.
            if incomingWins {
                let deletion = Self.archivedDeletionState(
                    incomingIsDeleted: archived.isDeleted ?? false,
                    localIsPendingDeletion: queue.isPendingDeletion,
                    localScheduledAt: queue.permanentDeletionScheduledAt
                )
                queue.isPendingDeletion = deletion.isPendingDeletion
                queue.permanentDeletionScheduledAt = deletion.scheduledAt
            }
            queueIDMap[archived.id] = queue
        }

        for archived in contents.manifest.readingQueueMemberships {
            guard let work = restoredWorksByArchivedID[archived.workID] else { continue }
            switch tombstones.membershipResolution(
                id: archived.id,
                incomingModifiedAt: archived.lastModifiedAt ?? archived.queuedAt
            ) {
            case .suppressStaleData:
                // The user explicitly removed this queue membership on this device —
                // don't resurrect it from an older backup.
                suppressedQueueMemberships += 1
                continue
            case .preserveAmbiguous:
                ambiguousQueueConflicts += 1
            case .reviveNewerData, .noTombstone:
                break
            }
            if suppressedQueueIDs.contains(archived.queueID) {
                // Its whole queue was deleted here; dropping the membership with it is
                // the user's intent — never re-home it into Saved for Later.
                continue
            }
            let queue: ReadingQueue
            if let mapped = queueIDMap[archived.queueID] {
                queue = mapped
            } else if let existing = queuesByID[archived.queueID], existing.kind == .smart {
                skippedSmartQueueMemberships += 1
                continue
            } else {
                // A malformed/older backup can contain a membership without the queue
                // metadata. Preserve it in a clearly-restored custom queue instead of
                // silently dumping it into Saved for Later.
                let date = archived.lastModifiedAt ?? archived.queuedAt
                let restoredQueue = ReadingQueue(
                    id: archived.queueID,
                    name: "Restored Queue",
                    kind: .custom,
                    sortOrder: queuesByID.count,
                    dateCreated: archived.queuedAt,
                    dateUpdated: date
                )
                restoredQueue.lastMembershipChangedAt = date
                context.insert(restoredQueue)
                queuesByID[archived.queueID] = restoredQueue
                queueIDMap[archived.queueID] = restoredQueue
                ambiguousQueueConflicts += 1
                queue = restoredQueue
            }
            // Smart queues compute their works from rules; never attach stored memberships.
            guard queue.kind != .smart else {
                skippedSmartQueueMemberships += 1
                continue
            }
            if let existing = work.queueMemberships.first(where: { $0.queue?.id == queue.id }) {
                let incomingModifiedAt = archived.lastModifiedAt ?? archived.queuedAt
                // Replace takes the archive's order and note outright. Leaving
                // this gated on recency meant a membership the reader had moved
                // or annotated SINCE the backup kept its local position — which
                // is precisely the edit a Replace is asking to undo, so Replace
                // silently did not restore the queue's order. Merge still never
                // touches an existing membership; reconcile still settles on
                // recency.
                let membershipWins = switch mode {
                case .merge: false
                case .replaceLibrary: true
                case .reconcile:
                    SyncMerge.shouldApplyIncoming(
                        localModifiedAt: existing.lastModifiedAt,
                        incomingModifiedAt: incomingModifiedAt
                    )
                }
                if membershipWins {
                    existing.sortOrderInQueue = archived.sortOrderInQueue
                    existing.note = archived.note
                    if mode == .replaceLibrary || archived.stateRaw != nil || archived.stateWasRecorded == true {
                        let recorded = archived.stateWasRecorded ?? (archived.stateRaw != nil)
                        existing.state = archived.restoredState
                        existing.stateWasRecorded = recorded
                    }
                    if mode == .replaceLibrary {
                        existing.origin = archived.restoredOrigin
                    } else if let incomingOrigin = archived.restoredOrigin {
                        existing.origin = incomingOrigin
                    }
                    existing.lastModifiedAt = incomingModifiedAt
                    queue.lastMembershipChangedAt = max(queue.lastMembershipChangedAt, incomingModifiedAt)
                }
                work.isQueuedForLater = true
                continue
            }
            let membership = ReadingQueueMembership(
                id: archived.id,
                queue: queue,
                work: work,
                queuedAt: archived.queuedAt,
                sortOrderInQueue: archived.sortOrderInQueue,
                note: archived.note,
                state: archived.restoredState,
                stateWasRecorded: archived.stateWasRecorded ?? (archived.stateRaw != nil),
                origin: archived.restoredOrigin
            )
            membership.lastModifiedAt = archived.lastModifiedAt ?? archived.queuedAt
            context.insert(membership)
            queue.memberships.append(membership)
            work.queueMemberships.append(membership)
            queue.lastMembershipChangedAt = max(queue.lastMembershipChangedAt, membership.lastModifiedAt)
            work.isQueuedForLater = true
            if revivedQueueIDs.contains(queue.id) {
                restoredRevivedQueueMemberships += 1
            }
        }
        // T-366 (audit A12). A membership removed on another device arrives as a
        // tombstone with no record behind it, so the loop above never meets it and
        // the work stayed in the queue here, and went out again in the next export.
        // The same second pass saved searches and reading sessions have, on the
        // membership's own clock: one changed after the removal survives.
        let membershipsAfterRestore = (try? context.fetch(FetchDescriptor<ReadingQueueMembership>())) ?? []
        var nonSmartMemberships: [ReadingQueueMembership] = []
        for membership in membershipsAfterRestore {
            if membership.queue?.kind == .smart {
                membership.queue?.memberships.removeAll { $0.id == membership.id }
                membership.work?.queueMemberships.removeAll { $0.id == membership.id }
                context.delete(membership)
            } else {
                nonSmartMemberships.append(membership)
            }
        }
        applyTombstonesToExisting(nonSmartMemberships, in: context, mode: mode) {
            tombstones.membershipResolution(id: $0.id, incomingModifiedAt: $0.lastModifiedAt)
        }
        ReadingQueueService.normalizeAllQueuedWorks(in: context)

        restoreAnnotations(
            contents: contents,
            context: context,
            tombstones: tombstones,
            restoredWorksByArchivedID: restoredWorksByArchivedID,
            mode: mode,
            suppressed: &suppressedAnnotations
        )

        // Saved searches: match by id, update in place if present, insert if not.
        // Name collisions keep the incoming name (no uniqueName inventing on iOS;
        // Android de-dupes names only on *insert* of a new id — we keep parity
        // with the rest of this restore function's "incoming name wins" style).
        let existingSavedSearches = try context.fetch(FetchDescriptor<SavedSearch>())
        var savedSearchesByID = Dictionary(
            existingSavedSearches.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for archived in contents.manifest.savedSearches {
            if mode != .replaceLibrary {
                switch tombstones.savedSearchResolution(
                    id: archived.id,
                    incomingModifiedAt: archived.dateAdded
                ) {
                case .suppressStaleData:
                    continue
                case .reviveNewerData, .preserveAmbiguous, .noTombstone:
                    break
                }
            }
            if let existing = savedSearchesByID[archived.id] {
                existing.name = archived.name
                existing.dateAdded = archived.dateAdded
                existing.filters = archived.filters
                if let opened = archived.lastOpenedAt,
                   mode == .replaceLibrary || opened > (existing.lastOpenedAt ?? .distantPast) {
                    existing.lastOpenedAt = opened
                }
            } else {
                let search = SavedSearch(name: archived.name, filters: archived.filters)
                search.id = archived.id
                search.dateAdded = archived.dateAdded
                search.lastOpenedAt = archived.lastOpenedAt
                context.insert(search)
                savedSearchesByID[archived.id] = search
            }
        }
        // An absent key is an older or Android snapshot, not a request to
        // detach sources already recorded on this device.
        for archived in contents.manifest.readingQueues {
            // Saved for Later restores into this device's own row (its id differs
            // per device), which `queueIDMap` knows and `queuesByID` does not.
            guard !suppressedQueueIDs.contains(archived.id),
                  let queue = queueIDMap[archived.id] ?? queuesByID[archived.id],
                  queue.kind != .smart
            else { continue }
            if let searchSources = archived.searchSources {
                let sourceStamp = archived.searchSourcesModifiedAt ?? archived.dateUpdated
                let applyMembership = mode == .replaceLibrary
                    || sourceStamp > (queue.searchSourcesModifiedAt ?? .distantPast)
                if applyMembership {
                    let incomingIDs = Set(searchSources.map(\.searchID))
                    for link in queue.searchLinks
                    where link.isSavedSearchSource && (link.search.map({ !incomingIDs.contains($0.id) }) ?? true) {
                        context.delete(link)
                    }
                    queue.searchSourcesModifiedAt = sourceStamp
                }
                var seenSourceIDs = Set<UUID>()
                for source in searchSources {
                    guard seenSourceIDs.insert(source.searchID).inserted else { continue }
                    guard let search = savedSearchesByID[source.searchID] else { continue }
                    let existing = queue.searchLinks.first {
                        $0.isSavedSearchSource && $0.search?.id == source.searchID
                    }
                    guard applyMembership || existing != nil else { continue }
                    let link = existing ?? {
                        let created = QueueSavedSearchLink(queue: queue, search: search)
                        context.insert(created)
                        return created
                    }()
                    if let checked = source.lastCheckedAt,
                       mode == .replaceLibrary || checked > (link.lastCheckedAt ?? .distantPast) {
                        link.lastCheckedAt = checked
                        link.newResultCount = source.newResultCount
                    }
                    // A visit clears the badge even when no new check has run.
                    if let opened = search.lastOpenedAt,
                       opened > (link.lastCheckedAt ?? .distantPast) {
                        link.newResultCount = 0
                    }
                }
            }
            if mode != .replaceLibrary {
                sweepRemovedQueueSources(in: queue, tombstones: tombstones, context: context)
            }
            if let nonSearchSources = archived.sources {
                restoreQueueNonSearchSources(
                    nonSearchSources,
                    modifiedAt: archived.sourcesModifiedAt ?? archived.dateUpdated,
                    into: queue,
                    mode: mode,
                    tombstones: tombstones,
                    context: context
                )
            }
        }
        // Smart queues never carry sources; sweep any stray links targeting them.
        for queue in queuesByID.values where queue.kind == .smart && !queue.searchLinks.isEmpty {
            for link in queue.searchLinks {
                context.delete(link)
            }
            queue.searchSourcesModifiedAt = nil
            queue.sourcesModifiedAt = nil
        }
        // Searches this device still has that a trusted tombstone says were
        // deleted elsewhere. The loop above only declines to *add* one back;
        // nothing ever took away a copy already here, so a search deleted on
        // one paired device stayed visible on the other — and that device
        // published it again on its next export, so the deletion could never
        // settle. Same pass the reading-log restorers run, and skipped in
        // `replaceLibrary` for the reason the helper documents.
        applyTombstonesToExisting(existingSavedSearches, in: context, mode: mode) {
            tombstones.savedSearchResolution(id: $0.id, incomingModifiedAt: $0.dateAdded)
        }

        if mode == .replaceLibrary, !contents.manifest.omittedKeys.contains("savedSearches") {
            let snapshotSearchIDs = Set(contents.manifest.savedSearches.map(\.id))
            for search in existingSavedSearches where !snapshotSearchIDs.contains(search.id) {
                SyncTombstones.recordDeletion(of: search, in: context)
                context.delete(search)
            }
        }

        try InsightsEventStore.restore(
            ChapterUpdateEvent.self, archived: contents.manifest.chapterUpdateEvents,
            tombstones: tombstones.insightsEvents[.chapterUpdateEvent] ?? [:], mode: mode, in: context
        )
        try InsightsEventStore.restore(
            OwnAO3ActionEvent.self, archived: contents.manifest.ownAO3ActionEvents,
            tombstones: tombstones.insightsEvents[.ownAO3ActionEvent] ?? [:], mode: mode, in: context
        )
        restoreReadingSessions(
            contents: contents, context: context, tombstones: tombstones, mode: mode,
            restoredWorksByArchivedID: restoredWorksByArchivedID
        )
        restoreReadingFavorites(
            contents: contents, context: context, tombstones: tombstones, mode: mode,
            restoredWorksByArchivedID: restoredWorksByArchivedID
        )
        restoreFandomReadWatermarks(
            contents: contents, context: context, tombstones: tombstones, mode: mode
        )
        restoreFollowedTags(
            contents: contents, context: context, tombstones: tombstones, mode: mode
        )
        restoreTagAliases(
            contents: contents, context: context, tombstones: tombstones, mode: mode
        )

        let existingBookmarks = try context.fetch(FetchDescriptor<Bookmark>())
        var bookmarksByURL = Dictionary(
            existingBookmarks.map { ($0.urlString, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var suppressedBookmarkIDsByURL: [String: UUID] = [:]
        for archived in contents.manifest.bookmarks {
            if mode != .replaceLibrary {
                switch tombstones.bookmarkResolution(
                    id: archived.id,
                    incomingModifiedAt: archived.dateAdded
                ) {
                case .suppressStaleData:
                    suppressedBookmarkIDsByURL[archived.urlString] = archived.id
                    continue
                case .reviveNewerData, .preserveAmbiguous, .noTombstone:
                    break
                }
            }
            let bookmark: Bookmark
            if let existing = bookmarksByURL[archived.urlString] {
                bookmark = existing
            } else {
                bookmark = Bookmark(title: archived.title, urlString: archived.urlString)
                bookmark.id = archived.id
                context.insert(bookmark)
                bookmarksByURL[archived.urlString] = bookmark
            }
            bookmark.title = archived.title
            bookmark.dateAdded = archived.dateAdded
        }
        // T-366 (audit A12): a saved link removed on another device is removed here
        // too, judged on this copy's own Date Added, so one saved again after the
        // removal survives. Links match by address and keep their local id, so a
        // copy here can carry a different id from the one the tombstone names: when
        // the archive still lists a copy at the same address and that copy was
        // suppressed, this copy is tested against that marker as well (Android's
        // rule, `briefs/3bs-result.md` item 7). **Not covered** (audit A27-1): a link
        // each device saved on its own, deleted on one. The deleting device's archive
        // no longer lists the address and the record names only its own id, so the
        // copy here stays and goes back. A deletion record would have to carry the
        // address; that is a change to what is signed (owner question 20).
        applyTombstonesToExisting(existingBookmarks, in: context, mode: mode) { bookmark in
            if case .suppressStaleData = tombstones.bookmarkResolution(
                id: bookmark.id, incomingModifiedAt: bookmark.dateAdded
            ) { return .suppressStaleData }
            guard let archivedID = suppressedBookmarkIDsByURL[bookmark.urlString] else { return .noTombstone }
            return tombstones.bookmarkResolution(id: archivedID, incomingModifiedAt: bookmark.dateAdded)
        }
        if mode == .replaceLibrary {
            // Immediate-delete class, same as ReadingAnnotation: mint a
            // signed tombstone then hard-delete. No Recently Deleted UI.
            let snapshotURLs = Set(contents.manifest.bookmarks.map(\.urlString))
            for bookmark in existingBookmarks where !snapshotURLs.contains(bookmark.urlString) {
                SyncTombstones.recordDeletion(of: bookmark, in: context)
                context.delete(bookmark)
            }
        }

        let existingFonts = try context.fetch(FetchDescriptor<CustomFont>())
        let fontsByFoldedFileName = Dictionary(
            grouping: existingFonts,
            by: { $0.fileName.lowercased() }
        )

        // M21: validate the entire applicable font set *before* writing any file.
        // One bad font rejects the whole batch — no partial font state on disk.
        let maxSingleFontBytes = KudosBackupContents.maxFontEntryBytes
        let maxAggregateFontBytes = KudosBackupContents.maxTotalFontBytes
        let allowedExtensions: Set<String> = ["ttf", "otf"]

        // Collect only fonts that have incoming bytes (the ones that would be written).
        var validatedFonts: [(archived: KudosBackupFont, data: Data)] = []
        var validatedFileNames = Set<String>()
        var aggregateBytes = 0
        for archived in contents.manifest.fonts {
            guard let data = contents.fontData(for: archived.fileName) else { continue }

            // Basename-only: no path separators, no traversal.
            let fileName = archived.fileName
            guard KudosBackupContents.isSafeFileName(fileName),
                  URL(fileURLWithPath: fileName).lastPathComponent == fileName
            else {
                throw KudosBackupError.invalidPackage
            }
            guard validatedFileNames.insert(fileName.lowercased()).inserted else {
                throw KudosBackupError.invalidPackage
            }

            // Extension must be .ttf or .otf (case-insensitive).
            let ext = (fileName as NSString).pathExtension.lowercased()
            guard allowedExtensions.contains(ext) else {
                throw KudosBackupError.invalidPackage
            }

            // Per-font size limit.
            guard data.count <= maxSingleFontBytes else {
                throw KudosBackupError.invalidPackage
            }

            aggregateBytes += data.count
            guard aggregateBytes <= maxAggregateFontBytes else {
                throw KudosBackupError.invalidPackage
            }

            // Font must be loadable by the system font stack.
            guard let provider = CGDataProvider(data: data as CFData),
                  CGFont(provider) != nil
            else {
                throw KudosBackupError.invalidPackage
            }

            validatedFonts.append((archived: archived, data: data))
        }

        // All fonts validated — now write.
        let fileManager = FileManager.default
        let localFontURLs = (try? fileManager.contentsOfDirectory(
            at: Storage.fontsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey]
        ).filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
        }) ?? []
        let localFontURLsByFoldedName = Dictionary(
            grouping: localFontURLs,
            by: { $0.lastPathComponent.lowercased() }
        )
        var takenFileNames = Set(
            (
                existingFonts.map(\.fileName) + localFontURLs.map(\.lastPathComponent) +
                    validatedFonts.map { $0.archived.fileName }
            ).map { $0.lowercased() }
        )

        func uniqueRestoredFileName(for fileName: String) -> String {
            let name = fileName as NSString
            let ext = name.pathExtension
            let base = name.deletingPathExtension
            var index = 1
            while true {
                let candidate = ext.isEmpty
                    ? "\(base)-restored-\(index)"
                    : "\(base)-restored-\(index).\(ext)"
                if !takenFileNames.contains(candidate.lowercased()) {
                    takenFileNames.insert(candidate.lowercased())
                    return candidate
                }
                index += 1
            }
        }

        var restoredFonts = 0
        // Archived file name → the name it landed under, so the reader font can follow a font
        // restored under a collision-safe name (Codex's fourth review; Android's
        // `retargetRenamedFont` does the same).
        var restoredFontNames: [String: String] = [:]
        for (archived, data) in validatedFonts {
            let foldedName = archived.fileName.lowercased()
            let existingMatches = fontsByFoldedFileName[foldedName] ?? []
            let localMatches = localFontURLsByFoldedName[foldedName] ?? []
            var finalFileName = archived.fileName
            var matchedFont: CustomFont?
            var shouldWrite = true

            if existingMatches.count > 1 || localMatches.count > 1 {
                finalFileName = uniqueRestoredFileName(for: archived.fileName)
            } else if let existing = existingMatches.first {
                let exactLocalURL = localMatches.first {
                    $0.lastPathComponent == existing.fileName
                }
                if let exactLocalURL,
                   let size = try? exactLocalURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   size <= maxSingleFontBytes,
                   let localData = try? Data(contentsOf: exactLocalURL, options: .mappedIfSafe),
                   localData == data {
                    finalFileName = existing.fileName
                    matchedFont = existing
                    shouldWrite = false
                } else if localMatches.isEmpty,
                          !fileManager.fileExists(atPath: existing.fileURL.path) {
                    // The row still names this exact path and no case-variant occupies it.
                    // Heal the missing bytes without ever repointing the row.
                    finalFileName = existing.fileName
                    matchedFont = existing
                } else {
                    finalFileName = uniqueRestoredFileName(for: archived.fileName)
                }
            } else if let localURL = localMatches.first,
                      let size = try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size <= maxSingleFontBytes,
                      let localData = try? Data(contentsOf: localURL, options: .mappedIfSafe),
                      localData == data {
                // A sole byte-identical folded match is an orphan worth adopting.
                finalFileName = localURL.lastPathComponent
                shouldWrite = false
            } else if !localMatches.isEmpty
                        || fileManager.fileExists(
                            atPath: Storage.fontsDirectory
                                .appendingPathComponent(archived.fileName).path
                        ) {
                finalFileName = uniqueRestoredFileName(for: archived.fileName)
            }

            let resolvedFont: CustomFont
            if let matchedFont {
                resolvedFont = matchedFont
            } else {
                resolvedFont = CustomFont(name: archived.name, fileName: finalFileName)
                context.insert(resolvedFont)
            }
            let font = resolvedFont
            font.name = archived.name
            font.dateAdded = archived.dateAdded
            if shouldWrite {
                try data.write(to: font.fileURL, options: .atomic)
            }
            restoredFontNames[archived.fileName] = font.fileName
            restoredFonts += 1
        }

        var removedWorks = 0
        var removedCollections = 0
        var removedQueues = 0
        if mode == .replaceLibrary {
            // Soft-delete works not present in the snapshot, without minting
            // tombstones — absence in the snapshot is sufficient for this load,
            // and standing unsigned tombstones would block a later merge of the
            // user's real backup. Works land in Recently Deleted (90-day
            // recovery) the same way user-initiated deletes do, just without
            // the SyncTombstone.
            let snapshotWorkIDs = Set(restoredWorksByArchivedID.values.map(\.id))
            let now = Date()
            let recoveryDeadline = now.addingTimeInterval(PreservedWorkService.recoveryWindow)
            for work in existingWorks where !snapshotWorkIDs.contains(work.id) {
                guard !work.isPendingDeletion else { continue }
                work.isPendingDeletion = true
                work.deletedAt = now
                work.permanentDeletionScheduledAt = recoveryDeadline
                removedWorks += 1
            }

            // An omitted key says nothing about these rows (T-563): no sweep for it.
            let omitted = contents.manifest.omittedKeys
            let snapshotCollectionIDs = Set(contents.manifest.collections.map(\.id))
            for collection in existingCollections
            where !omitted.contains("collections") && !snapshotCollectionIDs.contains(collection.id) {
                guard !collection.isPendingDeletion else { continue }
                collection.isPendingDeletion = true
                collection.deletedAt = now
                collection.permanentDeletionScheduledAt = recoveryDeadline
                removedCollections += 1
            }

            let snapshotQueueIDs = Set(contents.manifest.readingQueues.map(\.id))
            for queue in existingQueues {
                guard !omitted.contains("readingQueues") else { break }
                guard queue.kind != .savedForLater else { continue }
                guard !snapshotQueueIDs.contains(queue.id) else { continue }
                guard !queue.isPendingDeletion else { continue }
                queue.isPendingDeletion = true
                queue.deletedAt = now
                queue.permanentDeletionScheduledAt = recoveryDeadline
                removedQueues += 1
            }

            let snapshotAnnotationIDs = Set(contents.manifest.annotations.map(\.id))
            let allAnnotations = (try? context.fetch(FetchDescriptor<ReadingAnnotation>())) ?? []
            for annotation in allAnnotations
            where !omitted.contains("annotations") && !snapshotAnnotationIDs.contains(annotation.id) {
                guard !annotation.isPendingDeletion else { continue }
                annotation.isPendingDeletion = true
                annotation.deletedAt = now
            }
        }

        try context.save()
        let originals = restoreOriginalFiles(
            from: contents, workIDsByArchivedID: restoredWorksByArchivedID.mapValues(\.id), fromSync: fromSync
        )
        if mode != .replaceLibrary {
            var settings = contents.manifest.settings
            // M21 still holds for the font the reader is switched to: a built-in family this
            // build knows, or a custom font whose file is here. Anything else leaves this
            // device's choice alone.
            if !settings.readerFontID.hasPrefix("custom:"),
               !ReaderFontOption.builtIns.contains(where: { $0.id == settings.readerFontID }) {
                settings.skipsReaderFont = true
            }
            if settings.readerFontID.hasPrefix("custom:"),
               let landed = restoredFontNames[String(settings.readerFontID.dropFirst("custom:".count))] {
                settings.readerFontID = "custom:" + landed
            }
            if settings.readerFontID.hasPrefix("custom:") {
                let fileName = String(settings.readerFontID.dropFirst("custom:".count))
                if !FileManager.default.fileExists(
                    atPath: Storage.fontsDirectory.appendingPathComponent(fileName).path
                ) {
                    settings.skipsReaderFont = true
                }
            }
            settings.apply(to: defaults, fromSync: fromSync, archiveDate: contents.manifest.exportedAt)
        }
        // Applied on every mode, including replaceLibrary. Corrections are not
        // library content — they are how the reader wants words said — so a
        // full library replacement should not silently discard them. Failure is
        // swallowed for the same reason the export tolerates a missing file:
        // losing a restore over a pronunciation write would be the worse
        // outcome by a wide margin.
        try? contents.manifest.pronunciations.apply(
            fromSync: fromSync, archiveDate: contents.manifest.exportedAt
        )
        // Same reasoning, every mode: unpublished writing and app data files are not library
        // content, and each only ever adds or replaces with something newer.
        KudosBackupRecoveryCopy.apply(contents.manifest.writingRecovery ?? [])
        KudosBackupDocument.apply(contents.manifest.documents ?? [])
        onWorksMatched(restoredWorksByArchivedID.mapValues(\.id))
        return KudosBackupRestoreSummary(
            // Count what was actually applied — tombstone-suppressed works are skipped
            // and must not inflate the user-facing "N works restored" confirmation.
            works: restoredWorksByArchivedID.count,
            bookmarks: contents.manifest.bookmarks.count,
            fonts: restoredFonts,
            suppressedQueues: suppressedQueues,
            suppressedQueueMemberships: suppressedQueueMemberships,
            skippedSmartQueueMemberships: skippedSmartQueueMemberships,
            revivedQueues: revivedQueues,
            restoredRevivedQueueMemberships: restoredRevivedQueueMemberships,
            ambiguousQueueConflicts: ambiguousQueueConflicts,
            suppressedCollections: suppressedCollections,
            revivedCollections: revivedCollections,
            ambiguousCollectionConflicts: ambiguousCollectionConflicts,
            skippedInvalidEPUBs: skippedInvalidEPUBs,
            removedCollectionMemberships: removedCollectionMemberships,
            worksMissingPromisedEPUB: worksMissingPromisedEPUB,
            recoveredMissingEPUBs: recoveredMissingEPUBs,
            reconciledCoverPins: reconciledCoverPins,
            restoredOriginals: originals.restored,
            failedOriginalIDs: originals.failures,
            suppressedAnnotations: suppressedAnnotations,
            removedWorks: removedWorks,
            removedCollections: removedCollections,
            removedQueues: removedQueues
        )
    }

    /// Immediate-delete class (SavedSearch): LWW by `lastModifiedAt`, tombstone
    /// suppresses resurrection, replace-mode omission mints a signed tombstone
    /// and hard-deletes. History is not tied to a live `SavedWork` row.
    private static func restoreReadingSessions(
        contents: KudosBackupContents,
        context: ModelContext,
        tombstones: TombstoneIndex,
        mode: BackupImportMode,
        restoredWorksByArchivedID: [UUID: SavedWork]
    ) {
        let existing = (try? context.fetch(FetchDescriptor<ReadingSession>())) ?? []
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        /// Local rows the archive actually accounted for — matched or created.
        /// Replace-mode cleanup deletes what is *not* here, which is not the same
        /// as "not in the archive's id list" once matching by anything but id is
        /// possible.
        var resolvedLocalIDs: Set<UUID> = []
        for archived in contents.manifest.readingSessions ?? [] {
            if mode != .replaceLibrary {
                switch tombstones.readingSessionResolution(
                    id: archived.id,
                    incomingModifiedAt: archived.lastModifiedAt
                ) {
                case .suppressStaleData:
                    continue
                case .reviveNewerData, .preserveAmbiguous, .noTombstone:
                    break
                }
            }
            // A work merged into an existing local copy keeps the *local* UUID, so
            // the archived workID is stale. History pointing at the archived id
            // would vanish from every query for the surviving work. A session whose
            // work is genuinely absent keeps its archived id and stays detached
            // history — the log is deliberately not tied to a live row.
            let resolvedWorkID = restoredWorksByArchivedID[archived.workID]?.id ?? archived.workID
            if let local = byID[archived.id] {
                resolvedLocalIDs.insert(local.id)
                applyChapterTiming(archived, to: local, fillOnly: true)
                if mode == .merge { continue }
                guard SyncMerge.shouldApplyIncoming(
                    localModifiedAt: local.lastModifiedAt,
                    incomingModifiedAt: archived.lastModifiedAt
                ) else { continue }
                apply(archived, to: local, resolvedWorkID: resolvedWorkID)
            } else {
                let session = ReadingSession(
                    id: archived.id,
                    workID: resolvedWorkID,
                    ao3WorkID: archived.ao3WorkID,
                    sourceURL: archived.sourceURL,
                    workTitle: archived.workTitle,
                    startedAt: archived.startedAt,
                    endedAt: archived.endedAt,
                    durationSeconds: archived.durationSeconds,
                    tzOffsetSeconds: archived.tzOffsetSeconds,
                    startProgress: archived.startProgress,
                    startSpineIndex: archived.startSpineIndex,
                    modeRaw: archived.modeRaw ?? "read",
                    playbackRate: archived.playbackRate,
                    activeSeconds: archived.activeSeconds,
                    deviceID: archived.deviceID ?? "",
                    rulesVersion: archived.rulesVersion ?? 0,
                    lastSpineIndex: archived.lastSpineIndex,
                    chapterTitle: archived.chapterTitle,
                    endingProgress: archived.endingProgress,
                    wordCount: archived.wordCount,
                    chapterCountAtVisit: archived.chapterCountAtVisit,
                    didFinish: archived.didFinish,
                    lastModifiedAt: archived.lastModifiedAt
                )
                session.fandoms = archived.fandoms ?? session.fandoms
                session.relationships = archived.relationships ?? session.relationships
                session.characters = archived.characters ?? session.characters
                session.freeformTags = archived.freeformTags ?? session.freeformTags
                session.rating = archived.rating ?? session.rating
                session.warnings = archived.warnings ?? session.warnings
                session.categories = archived.categories ?? session.categories
                session.authorAccounts = archived.authorAccounts ?? session.authorAccounts
                session.language = archived.language ?? session.language
                session.isCompleteAtVisit = archived.isCompleteAtVisit ?? session.isCompleteAtVisit
                session.metadataSnapshotRecorded = archived.metadataSnapshotRecorded
                    ?? session.metadataSnapshotRecorded
                if let value = archived.ao3SeriesID { session.ao3SeriesID = value }
                session.seriesPosition = archived.seriesPosition ?? session.seriesPosition
                if let value = archived.publishedYear { session.publishedYear = value }
                applyChapterTiming(archived, to: session)
                context.insert(session)
                byID[archived.id] = session
                resolvedLocalIDs.insert(session.id)
            }
        }

        // A record deleted on another device arrives as a tombstone with no record
        // behind it, so the loop above never sees it and the local copy survives.
        // Deletions have to be applied against what is already here.
        applyTombstonesToExisting(existing, in: context, mode: mode) {
            tombstones.readingSessionResolution(id: $0.id, incomingModifiedAt: $0.lastModifiedAt)
        }

        // An absent key leaves local rows alone and mints no tombstones (T-563).
        if mode == .replaceLibrary, contents.manifest.readingSessions != nil {
            for session in existing where !resolvedLocalIDs.contains(session.id) {
                SyncTombstones.recordDeletion(of: session, in: context)
                context.delete(session)
            }
        }
    }

    /// Deletes local records an accepted, newer tombstone covers.
    ///
    /// `resolution` is the same check the incoming loop runs, asked the other way
    /// round: not "should this arriving record be suppressed" but "has this record
    /// already here been deleted elsewhere".
    ///
    /// **Never in `replaceLibrary`.** That mode deliberately bypasses tombstones —
    /// it is "make this device look like the archive", and the archive wins even
    /// over a local delete. Running this pass there made a repeated identical
    /// replacement destructive: the first replace restores a record the archive
    /// contains, the tombstone from the earlier local delete is still on file, and
    /// the second replace deletes what it had just restored. [1,1,1] became
    /// [0,0,0] on the second run. The same `mode` guard the incoming loop already
    /// has belongs here.
    private static func applyTombstonesToExisting<Record: PersistentModel>(
        _ records: [Record],
        in context: ModelContext,
        mode: BackupImportMode,
        resolution: (Record) -> SyncMerge.TombstoneResolution
    ) {
        guard mode != .replaceLibrary else { return }
        for record in records {
            if case .suppressStaleData = resolution(record) {
                context.delete(record)
            }
        }
    }

    /// D7 fields: an absent or malformed key leaves what the row has, so a sitting re-exported by
    /// an older build or Android (which drop these keys) never wipes the chapter timing.
    /// `fillOnly` writes just the members the row has none of (a matched sitting a legacy archive
    /// restored without timing, met again in Merge or an older-clock Reconcile).
    private static func applyChapterTiming(
        _ archived: KudosBackupReadingSession, to session: ReadingSession, fillOnly: Bool = false
    ) {
        if ChapterTiming.isValidSeconds(archived.chapterSecondsJSON), !fillOnly || session.chapterSecondsJSON == nil {
            session.chapterSecondsJSON = archived.chapterSecondsJSON
        }
        if ChapterTiming.isValidWords(archived.chapterWordsJSON), !fillOnly || session.chapterWordsJSON == nil {
            session.chapterWordsJSON = archived.chapterWordsJSON
        }
        if ChapterTiming.isValidList(archived.skimmedChaptersJSON), !fillOnly || session.skimmedChaptersJSON == nil {
            session.skimmedChaptersJSON = archived.skimmedChaptersJSON
        }
        if ChapterTiming.isValidList(archived.reachedStoryChaptersJSON) {
            let chapters = Set(ChapterTiming.decodeList(session.reachedStoryChaptersJSON))
                .union(ChapterTiming.decodeList(archived.reachedStoryChaptersJSON))
            session.reachedStoryChaptersJSON = ChapterTiming.encode(list: chapters.sorted())
        }
        if ChapterTiming.isValidList(archived.skimmedStoryChaptersJSON),
           !fillOnly || session.skimmedStoryChaptersJSON == nil {
            session.skimmedStoryChaptersJSON = archived.skimmedStoryChaptersJSON
        }
        if !fillOnly || session.endedAtChapterEnd == nil {
            session.endedAtChapterEnd = archived.endedAtChapterEnd ?? session.endedAtChapterEnd
        }
        if !fillOnly || session.peekedAtEnding == nil {
            session.peekedAtEnding = archived.peekedAtEnding ?? session.peekedAtEnding
        }
    }

    private static func apply(
        _ archived: KudosBackupReadingSession,
        to session: ReadingSession,
        resolvedWorkID: UUID
    ) {
        session.workID = resolvedWorkID
        session.ao3WorkID = archived.ao3WorkID
        session.sourceURL = archived.sourceURL
        session.workTitle = archived.workTitle
        session.startedAt = archived.startedAt
        session.endedAt = archived.endedAt
        session.durationSeconds = max(0, archived.durationSeconds)
        session.tzOffsetSeconds = archived.tzOffsetSeconds ?? session.tzOffsetSeconds
        session.startProgress = archived.startProgress ?? session.startProgress
        session.startSpineIndex = archived.startSpineIndex ?? session.startSpineIndex
        session.modeRaw = archived.modeRaw ?? session.modeRaw
        session.playbackRate = archived.playbackRate ?? session.playbackRate
        session.activeSeconds = archived.activeSeconds ?? session.activeSeconds
        session.deviceID = archived.deviceID ?? session.deviceID
        session.rulesVersion = archived.rulesVersion ?? session.rulesVersion
        session.fandoms = archived.fandoms ?? session.fandoms
        session.relationships = archived.relationships ?? session.relationships
        session.characters = archived.characters ?? session.characters
        session.freeformTags = archived.freeformTags ?? session.freeformTags
        session.rating = archived.rating ?? session.rating
        session.warnings = archived.warnings ?? session.warnings
        session.categories = archived.categories ?? session.categories
        session.authorAccounts = archived.authorAccounts ?? session.authorAccounts
        session.language = archived.language ?? session.language
        session.isCompleteAtVisit = archived.isCompleteAtVisit ?? session.isCompleteAtVisit
        session.metadataSnapshotRecorded = archived.metadataSnapshotRecorded
            ?? session.metadataSnapshotRecorded
        if let value = archived.ao3SeriesID { session.ao3SeriesID = value }
        session.seriesPosition = archived.seriesPosition ?? session.seriesPosition
        if let value = archived.publishedYear { session.publishedYear = value }
        applyChapterTiming(archived, to: session)
        session.lastSpineIndex = archived.lastSpineIndex
        session.chapterTitle = archived.chapterTitle
        session.endingProgress = min(1, max(0, archived.endingProgress))
        session.wordCount = archived.wordCount
        session.chapterCountAtVisit = archived.chapterCountAtVisit
        session.didFinish = archived.didFinish
        session.lastModifiedAt = archived.lastModifiedAt
    }

    /// Unique on (`kind`, `targetKey`) at application level. Match by id first,
    /// then by that pair so a restore cannot stack two stars on the same target.
    private static func restoreReadingFavorites(
        contents: KudosBackupContents,
        context: ModelContext,
        tombstones: TombstoneIndex,
        mode: BackupImportMode,
        restoredWorksByArchivedID: [UUID: SavedWork]
    ) {
        let existing = (try? context.fetch(FetchDescriptor<ReadingFavorite>())) ?? []
        var resolvedLocalIDs: Set<UUID> = []
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byTarget = Dictionary(
            existing.map { ("\($0.kindRaw)|\($0.targetKey)", $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for archived in contents.manifest.readingFavorites ?? [] {
            if mode != .replaceLibrary {
                switch tombstones.readingFavoriteResolution(
                    id: archived.id,
                    incomingModifiedAt: archived.lastModifiedAt
                ) {
                case .suppressStaleData:
                    continue
                case .reviveNewerData, .preserveAmbiguous, .noTombstone:
                    break
                }
            }
            // A `.work` star targets a work UUID, and a merged work kept the local
            // one — so the archived target is stale exactly as a session's workID
            // is. Other kinds target a name and need no remapping.
            let resolvedTarget = resolvedFavoriteTarget(
                archived, restoredWorksByArchivedID: restoredWorksByArchivedID
            )
            let targetKey = "\(archived.kindRaw)|\(resolvedTarget)"
            let local = byID[archived.id] ?? byTarget[targetKey]
            if let local {
                resolvedLocalIDs.insert(local.id)
                if mode == .merge, byID[archived.id] != nil { continue }
                guard SyncMerge.shouldApplyIncoming(
                    localModifiedAt: local.lastModifiedAt,
                    incomingModifiedAt: archived.lastModifiedAt
                ) else { continue }
                local.kindRaw = archived.kindRaw
                local.targetKey = resolvedTarget
                local.displayName = archived.displayName
                local.createdAt = min(local.createdAt, archived.createdAt)
                local.lastModifiedAt = archived.lastModifiedAt
                byID[local.id] = local
                byTarget[targetKey] = local
            } else {
                let favorite = ReadingFavorite(
                    id: archived.id,
                    kind: ReadingFavoriteKind(rawValue: archived.kindRaw) ?? .work,
                    targetKey: resolvedTarget,
                    displayName: archived.displayName,
                    createdAt: archived.createdAt
                )
                favorite.lastModifiedAt = archived.lastModifiedAt
                context.insert(favorite)
                byID[favorite.id] = favorite
                byTarget[targetKey] = favorite
                resolvedLocalIDs.insert(favorite.id)
            }
        }

        applyTombstonesToExisting(existing, in: context, mode: mode) {
            tombstones.readingFavoriteResolution(id: $0.id, incomingModifiedAt: $0.lastModifiedAt)
        }

        if mode == .replaceLibrary, contents.manifest.readingFavorites != nil {
            // Not `snapshotIDs`: a favourite matched by *target* keeps its own
            // local UUID, which the archive has never heard of. Deleting on
            // id-absence therefore deleted the record that had just been matched
            // and updated — one of each went in, zero of each came out.
            for favorite in existing where !resolvedLocalIDs.contains(favorite.id) {
                SyncTombstones.recordDeletion(of: favorite, in: context)
                context.delete(favorite)
            }
        }
    }

    /// A favourite's target after work merging. Only `.work` stars carry a UUID;
    /// everything else targets a name that restore does not rewrite.
    private static func resolvedFavoriteTarget(
        _ archived: KudosBackupReadingFavorite,
        restoredWorksByArchivedID: [UUID: SavedWork]
    ) -> String {
        guard ReadingFavoriteKind(rawValue: archived.kindRaw) == .work,
              let archivedWorkID = UUID(uuidString: archived.targetKey),
              let resolved = restoredWorksByArchivedID[archivedWorkID]
        else { return archived.targetKey }
        return resolved.id.uuidString
    }

    /// Unique on raw fandom name at application level.
    private static func restoreFandomReadWatermarks(
        contents: KudosBackupContents,
        context: ModelContext,
        tombstones: TombstoneIndex,
        mode: BackupImportMode
    ) {
        let existing = (try? context.fetch(FetchDescriptor<FandomReadWatermark>())) ?? []
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byName = Dictionary(
            existing.map { ($0.fandomName, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var resolvedLocalIDs: Set<UUID> = []
        for archived in contents.manifest.fandomReadWatermarks ?? [] {
            if mode != .replaceLibrary {
                switch tombstones.fandomReadWatermarkResolution(
                    id: archived.id,
                    incomingModifiedAt: archived.lastModifiedAt
                ) {
                case .suppressStaleData:
                    continue
                case .reviveNewerData, .preserveAmbiguous, .noTombstone:
                    break
                }
            }
            let local = byID[archived.id] ?? byName[archived.fandomName]
            if let local {
                resolvedLocalIDs.insert(local.id)
                if mode == .merge, byID[archived.id] != nil { continue }
                guard SyncMerge.shouldApplyIncoming(
                    localModifiedAt: local.lastModifiedAt,
                    incomingModifiedAt: archived.lastModifiedAt
                ) else { continue }
                local.fandomName = archived.fandomName
                local.lastVisitedAt = archived.lastVisitedAt
                local.newestWorkIDSeen = archived.newestWorkIDSeen
                local.newestWorkTitleSeen = archived.newestWorkTitleSeen
                local.lastModifiedAt = archived.lastModifiedAt
                byID[local.id] = local
                byName[archived.fandomName] = local
            } else {
                let watermark = FandomReadWatermark(
                    id: archived.id,
                    fandomName: archived.fandomName,
                    lastVisitedAt: archived.lastVisitedAt,
                    newestWorkIDSeen: archived.newestWorkIDSeen,
                    newestWorkTitleSeen: archived.newestWorkTitleSeen,
                    lastModifiedAt: archived.lastModifiedAt
                )
                context.insert(watermark)
                byID[watermark.id] = watermark
                byName[archived.fandomName] = watermark
                resolvedLocalIDs.insert(watermark.id)
            }
        }

        applyTombstonesToExisting(existing, in: context, mode: mode) {
            tombstones.fandomReadWatermarkResolution(
                id: $0.id, incomingModifiedAt: $0.lastModifiedAt
            )
        }

        if mode == .replaceLibrary, contents.manifest.fandomReadWatermarks != nil {
            // Matched-by-name watermarks keep their local UUID, which the archive
            // does not contain — the same defect the favourites cleanup had.
            for watermark in existing where !resolvedLocalIDs.contains(watermark.id) {
                SyncTombstones.recordDeletion(of: watermark, in: context)
                context.delete(watermark)
            }
        }
    }

    /// Restores locally followed tags when `manifest.followedTags` is present.
    ///
    /// Older iOS backups and Android archives omit `followedTags` (`nil`), in which case
    /// existing local followed tags are left completely untouched.
    private static func restoreFollowedTags(
        contents: KudosBackupContents,
        context: ModelContext,
        tombstones: TombstoneIndex,
        mode: BackupImportMode
    ) {
        guard let archivedTags = contents.manifest.followedTags else { return }

        let existing = (try? context.fetch(FetchDescriptor<FollowedTag>())) ?? []
        // Suppress tombstoned local rows before counting survivors against the 20-tag cap
        // so unfollows from another device free slots for incoming follows in the same pass.
        var suppressedLocalIDs: Set<UUID> = []
        if mode != .replaceLibrary {
            for tag in existing {
                if case .suppressStaleData = tombstones.followedTagResolution(
                    id: tag.id,
                    incomingModifiedAt: tag.lastModifiedAt
                ) {
                    suppressedLocalIDs.insert(tag.id)
                    context.delete(tag)
                }
            }
        }
        let survivors = existing.filter { !suppressedLocalIDs.contains($0.id) }
        var byID = Dictionary(survivors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byAO3TagID = Dictionary(
            survivors.map { ($0.ao3TagID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var resolvedLocalIDs: Set<UUID> = []

        for archived in archivedTags {
            guard archived.ao3TagID > 0 else { continue }
            if mode != .replaceLibrary {
                switch tombstones.followedTagResolution(
                    id: archived.id,
                    incomingModifiedAt: archived.lastModifiedAt
                ) {
                case .suppressStaleData:
                    continue
                case .reviveNewerData, .preserveAmbiguous, .noTombstone:
                    break
                }
            }

            if let local = byID[archived.id] ?? byAO3TagID[archived.ao3TagID] {
                resolvedLocalIDs.insert(local.id)
                if mode == .merge, byID[archived.id] != nil { continue }
                guard SyncMerge.shouldApplyIncoming(
                    localModifiedAt: local.lastModifiedAt,
                    incomingModifiedAt: archived.lastModifiedAt
                ) else { continue }
                apply(archived, to: local)
                byID[local.id] = local
                byAO3TagID[local.ao3TagID] = local
            } else {
                if mode == .replaceLibrary {
                    guard resolvedLocalIDs.count < FollowedTag.maxFollowedCount else { continue }
                } else {
                    guard byID.count < FollowedTag.maxFollowedCount else { continue }
                }
                let tag = FollowedTag(
                    id: archived.id,
                    ao3TagID: archived.ao3TagID,
                    name: archived.name,
                    tagCategoryRaw: archived.tagCategoryRaw,
                    tagURLString: archived.tagURLString,
                    showOnHome: archived.showOnHome,
                    completeOnly: archived.completeOnly,
                    hideExplicit: archived.hideExplicit,
                    followedAt: archived.followedAt,
                    lastCheckedAt: archived.lastCheckedAt,
                    lastSeenWorkID: archived.lastSeenWorkID,
                    lastSeenPublishedAt: archived.lastSeenPublishedAt,
                    seenWorkIDs: archived.seenWorkIDs ?? [],
                    lastModifiedAt: archived.lastModifiedAt
                )
                context.insert(tag)
                byID[tag.id] = tag
                byAO3TagID[tag.ao3TagID] = tag
                resolvedLocalIDs.insert(tag.id)
            }
        }

        if mode == .replaceLibrary {
            for tag in existing where !resolvedLocalIDs.contains(tag.id) {
                SyncTombstones.recordDeletion(of: tag, in: context)
                context.delete(tag)
            }
        }
    }

    private static func apply(_ archived: KudosBackupFollowedTag, to local: FollowedTag) {
        local.ao3TagID = archived.ao3TagID
        local.name = archived.name
        local.tagCategoryRaw = archived.tagCategoryRaw
        local.tagURLString = archived.tagURLString
        local.showOnHome = archived.showOnHome
        local.completeOnly = archived.completeOnly
        local.hideExplicit = archived.hideExplicit
        local.followedAt = archived.followedAt
        if let archivedChecked = archived.lastCheckedAt,
           local.lastCheckedAt == nil || archivedChecked > (local.lastCheckedAt ?? .distantPast) {
            local.lastCheckedAt = archivedChecked
        }
        if let archivedWorkID = archived.lastSeenWorkID,
           local.lastSeenPublishedAt == nil
            || (archived.lastSeenPublishedAt ?? .distantPast)
            >= (local.lastSeenPublishedAt ?? .distantPast) {
            local.lastSeenWorkID = archivedWorkID
            local.lastSeenPublishedAt = archived.lastSeenPublishedAt
        }
        if let archivedSeen = archived.seenWorkIDs, !archivedSeen.isEmpty {
            local.seenWorkIDs += archivedSeen
        }
        local.lastModifiedAt = archived.lastModifiedAt
    }

    /// Restores learned canonical tag aliases when `manifest.tagAliases` is present.
    ///
    /// Older iOS backups and Android archives omit `tagAliases` (`nil`), in which case
    /// existing local aliases are left completely untouched.
    private static func restoreTagAliases(
        contents: KudosBackupContents,
        context: ModelContext,
        tombstones: TombstoneIndex,
        mode: BackupImportMode
    ) {
        let archivedAliases = contents.manifest.tagAliases
        if archivedAliases == nil, !tombstones.hasTagAliasTombstones {
            return
        }

        let existing = (try? context.fetch(FetchDescriptor<TagAlias>())) ?? []
        var suppressedLocalIDs: Set<UUID> = []
        if mode != .replaceLibrary {
            for alias in existing {
                if case .suppressStaleData = tombstones.tagAliasResolution(
                    id: alias.id,
                    incomingModifiedAt: alias.lastModifiedAt
                ) {
                    suppressedLocalIDs.insert(alias.id)
                    context.delete(alias)
                }
            }
        }

        // Legacy/Android archives omit `tagAliases` (`nil`); after applying any
        // explicit deletions above, leave surviving local aliases untouched.
        guard let archivedAliases else { return }

        let survivors = existing.filter { !suppressedLocalIDs.contains($0.id) }
        var byID = Dictionary(survivors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byNaturalKey = Dictionary(
            survivors.map { (TagAlias.normalizedKey(name: $0.name, kind: $0.kind), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var resolvedLocalIDs: Set<UUID> = []

        for archived in archivedAliases {
            let name = archived.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let canonicalName = archived.canonicalName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !canonicalName.isEmpty, name != canonicalName else { continue }
            let kind = TagAliasKind(rawValue: archived.kindRaw) ?? .freeform
            let naturalKey = TagAlias.normalizedKey(name: name, kind: kind)
            let incomingParents = LearnedTagAlias.normalizedParentFandoms(archived.parentFandoms ?? [])

            if mode != .replaceLibrary {
                switch tombstones.tagAliasResolution(
                    id: archived.id,
                    incomingModifiedAt: archived.lastModifiedAt
                ) {
                case .suppressStaleData:
                    continue
                case .reviveNewerData, .preserveAmbiguous, .noTombstone:
                    break
                }
            }

            if let local = byID[archived.id] ?? byNaturalKey[naturalKey] {
                resolvedLocalIDs.insert(local.id)
                if mode == .merge, byID[archived.id] != nil { continue }
                if mode != .replaceLibrary {
                    guard SyncMerge.shouldApplyIncoming(
                        localModifiedAt: local.lastModifiedAt,
                        incomingModifiedAt: archived.lastModifiedAt
                    ) else { continue }
                }
                local.name = name
                local.canonicalName = canonicalName
                local.kind = kind
                if mode == .replaceLibrary {
                    local.parentFandoms = incomingParents
                } else if !incomingParents.isEmpty {
                    local.parentFandoms = LearnedTagAlias.normalizedParentFandoms(
                        local.parentFandoms + incomingParents
                    )
                }
                local.learnedAt = archived.learnedAt
                local.lastModifiedAt = archived.lastModifiedAt
                byID[local.id] = local
                byNaturalKey[naturalKey] = local
            } else {
                let alias = TagAlias(
                    id: archived.id,
                    name: name,
                    canonicalName: canonicalName,
                    kind: kind,
                    parentFandoms: incomingParents,
                    learnedAt: archived.learnedAt,
                    lastModifiedAt: archived.lastModifiedAt
                )
                context.insert(alias)
                byID[alias.id] = alias
                byNaturalKey[naturalKey] = alias
                resolvedLocalIDs.insert(alias.id)
            }
        }

        if mode == .replaceLibrary {
            for alias in existing where !resolvedLocalIDs.contains(alias.id) {
                SyncTombstones.recordDeletion(of: alias, in: context)
                context.delete(alias)
            }
        }
    }

    /// Prevents backup import from resurrecting a record the user explicitly deleted on
    /// this device. A work tombstone only suppresses recreation when it is at least as
    /// new as the archived snapshot — an archived work with a strictly newer modification
    /// time (the user re-saved it after deleting it, then took a fresh backup) is let
    /// through normally rather than blocked forever by a stale tombstone. Queue and
    /// membership tombstones use the same timestamp-aware policy: newer queue or
    /// membership activity revives older tombstones, while older stale snapshots stay
    /// suppressed.
    /// Merges archived in-book bookmarks / highlights / notes into the store.
    ///
    /// Same rules the rest of restore follows (`DATA_AND_PERSISTENCE_INVARIANTS`):
    /// an explicit local delete wins over an older archive via the annotation
    /// tombstone; an existing record only takes archive values when the archive
    /// is newer (`SyncMerge.shouldApplyIncoming`); a new record adopts them
    /// wholesale. Annotations whose work isn't in this restore are skipped
    /// rather than orphaned — the anchor is meaningless without its book.
    private static func restoreAnnotations(
        contents: KudosBackupContents,
        context: ModelContext,
        tombstones: TombstoneIndex,
        restoredWorksByArchivedID: [UUID: SavedWork],
        mode: BackupImportMode,
        suppressed: inout Int
    ) {
        let existing = (try? context.fetch(FetchDescriptor<ReadingAnnotation>())) ?? []
        // T-366 (audit A12). A highlight, note or bookmark deleted on another device
        // arrives as a tombstone with no record behind it; the loop below only
        // declines to add one back, so the copy here stayed and was published again.
        // Run even when the archive lists no annotations at all (the usual shape of
        // "deleted the last one"), and on the copy's own clock: one edited after the
        // deletion survives.
        // Returns what it removed: a row deleted here is still in the context until
        // the save, and the dedupe below must not rank it against a live one.
        func removeDeletedElsewhere() -> Set<UUID> {
            guard mode != .replaceLibrary else { return [] }
            var removed: Set<UUID> = []
            for annotation in existing {
                if case .suppressStaleData = tombstones.annotationResolution(
                    id: annotation.id, incomingModifiedAt: annotation.lastModifiedAt
                ) {
                    removed.insert(annotation.id)
                    context.delete(annotation)
                }
            }
            return removed
        }
        guard !contents.manifest.annotations.isEmpty else {
            _ = removeDeletedElsewhere()
            return
        }
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Everything that already belonged to this device before the archive was
        // applied. `dedupeSamePassageAnnotations` must never hard-delete one of these
        // (see its doc comment); it needs the set to tell them from records this
        // restore has just inserted.
        let preexistingIDs = Set(existing.map(\.id))

        for archived in contents.manifest.annotations {
            guard let work = restoredWorksByArchivedID[archived.workID] else { continue }
            let incomingModifiedAt = archived.lastModifiedAt ?? archived.createdAt

            switch tombstones.annotationResolution(id: archived.id, incomingModifiedAt: incomingModifiedAt) {
            case .suppressStaleData:
                // Deleted here on purpose — an older archive must not revive it.
                suppressed += 1
                continue
            case .reviveNewerData, .preserveAmbiguous, .noTombstone:
                break
            }

            if let local = byID[archived.id] {
                // File Merge is add-only by annotation id: never overwrite a
                // highlight/note this device already has. New ids still insert.
                // Except a copy here that the sweep below is about to remove (it is
                // older than the deletion) when the archive's is the one made after
                // that deletion: skipped, the old copy was swept and the newer one
                // never installed, so neither was left (audit A30-4). Reconcile and
                // Replace already take it.
                if mode == .merge {
                    guard case .suppressStaleData = tombstones.annotationResolution(
                        id: local.id, incomingModifiedAt: local.lastModifiedAt
                    ) else { continue }
                }
                // Replace is a snapshot; a note edited here since the backup is
                // one of the things the reader is asking to roll back.
                if mode != .replaceLibrary {
                    guard SyncMerge.shouldApplyIncoming(
                        localModifiedAt: local.lastModifiedAt,
                        incomingModifiedAt: incomingModifiedAt
                    ) else { continue }
                }
                // M1f. This id-keyed path — not the dedup path below — is where a forged
                // annotation actually lands: an A4 adversary reads the real UUID out of the
                // sync folder's own `manifest.json`, so there is no dedup loser and the
                // pre-existing guard in `dedupeSamePassageAnnotations` never runs. Straight
                // LWW here would overwrite the user's note text in place, unrecoverably, with
                // no interaction beyond having trusted the folder.
                //
                // The live row still takes LWW (deletion flags included — annotation delete
                // between the user's own devices depends on it, because
                // `annotationResolution(.suppressStaleData)` only skips and never sets the
                // flag). Only the displaced *text* is preserved, on a hidden sibling.
                if preexistingIDs.contains(local.id), !local.note.isEmpty, archived.note != local.note {
                    parkDisplacedNote(local.note, from: local, work: work, in: context)
                }
                local.kindRaw = archived.kindRaw
                local.colorRaw = archived.colorRaw
                local.locatorString = archived.locatorString
                local.selectedText = archived.selectedText
                local.note = archived.note
                local.progression = archived.progression
                local.spineIndex = archived.spineIndex
                local.chapterTitle = archived.chapterTitle
                local.createdAt = min(local.createdAt, archived.createdAt)
                local.lastModifiedAt = incomingModifiedAt
                local.deletedAt = archived.deletedAt
                local.isPendingDeletion = archived.isPendingDeletion
                // Re-home onto the work this restore just resolved — usually a
                // no-op (stable UUIDs), but a dedup-by-canonical-URL match can
                // land archived.workID on a *different* local SavedWork record
                // than `local.work` still points to, silently orphaning the mark.
                local.work = work
                continue
            }

            let restored = ReadingAnnotation(
                id: archived.id,
                work: work,
                kind: ReadingAnnotationKind(rawValue: archived.kindRaw) ?? .bookmark,
                locatorString: archived.locatorString,
                selectedText: archived.selectedText,
                note: archived.note,
                color: ReadingAnnotationColor(rawValue: archived.colorRaw) ?? .yellow,
                progression: archived.progression,
                spineIndex: archived.spineIndex,
                chapterTitle: archived.chapterTitle,
                createdAt: archived.createdAt
            )
            // The initializer only accepts a preset. A well colour is `#RRGGBB`
            // in the same column; write it back or a restore turns it yellow.
            // The merge path above copies `colorRaw` and already keeps it.
            restored.colorRaw = ReadingAnnotationColorStorage.normalizedRaw(archived.colorRaw)
            restored.lastModifiedAt = incomingModifiedAt
            restored.deletedAt = archived.deletedAt
            restored.isPendingDeletion = archived.isPendingDeletion
            context.insert(restored)
            byID[archived.id] = restored
        }

        // Before the dedupe, not after (audit A27-3). After it, a copy here that the
        // other device had deleted could first win the passage over that device's
        // newer mark (which the dedupe then deleted and tombstoned), and be removed
        // itself: both marks gone, on both devices. Android has always swept first.
        var removed = removeDeletedElsewhere()
        if mode == .replaceLibrary, !contents.manifest.omittedKeys.contains("annotations") {
            // Replace hides every mark the snapshot does not list (`restore`, after this).
            // One of those must not first win its passage over the snapshot's own mark:
            // the dedupe deleted and tombstoned that one, Replace then hid the winner, and
            // no mark was left, here or (by the tombstone) anywhere else (audit A30-3).
            let inSnapshot = Set(contents.manifest.annotations.map(\.id))
            removed.formUnion(existing.map(\.id).filter { !inSnapshot.contains($0) })
        }
        dedupeSamePassageAnnotations(context: context, preexistingIDs: preexistingIDs, excluding: removed)
    }

    /// Parks note text that a merge is about to overwrite onto a hidden, already-soft-deleted
    /// copy of the row it came from, so the live row can take a clean last-write-wins update
    /// without the user's typing being destroyed.
    ///
    /// **Why a sibling row rather than appending onto the live note.** Appending was the first
    /// design and it fails twice. It injects the other side's text into what the user actually
    /// sees — an attacker-supplied note ends up *in* the user's note rather than merely
    /// replacing it. And because `SyncMerge.shouldApplyIncoming` is `incoming >= local`
    /// (`PersistenceSync.swift`) while modified annotations re-export on every snapshot, two of
    /// the user's own devices that legitimately disagree ping-pong the concatenation and it
    /// grows without bound on every sync cycle. Parking keeps the live row a clean LWW winner,
    /// converges, and still never loses a byte the user typed.
    ///
    /// **Honest limitation.** There is no Recently Deleted surface for annotations
    /// (`RecentlyDeletedView` lists works, collections and queues only). "Recoverable" here
    /// means the text survives in the store and round-trips through backup — *not* that the
    /// user can tap to restore it. Do not describe this as a recovery flow.
    ///
    /// **Known consequence, flagged rather than optimised away.** Restore cannot tell a forged
    /// same-id record from the user's own honest edit arriving from another device — that
    /// asymmetry is the premise of the whole rule — so a parked row is created on *every*
    /// divergent note update a device receives, not only on an attack. In effect the store
    /// keeps a version history of every note that has ever been edited on two devices, and
    /// those rows are exported in every backup. Bounding it is tempting and the obvious bounds
    /// are unsafe: keeping only the most recent parked row lets an attacker overwrite twice,
    /// the second write displacing the user's real text out of the single slot. Left unbounded
    /// deliberately; if the row count ever becomes a real problem the fix is a pruning policy
    /// with an explicit retention rule, not a smaller buffer.
    @discardableResult
    private static func parkDisplacedNote(
        _ note: String,
        from original: ReadingAnnotation,
        work: SavedWork,
        in context: ModelContext,
        now: Date = Date()
    ) -> ReadingAnnotation? {
        guard !note.isEmpty else { return nil }
        let parked = ReadingAnnotation(
            work: work,
            kind: original.kind,
            locatorString: original.locatorString,
            selectedText: original.selectedText,
            note: note,
            color: original.color,
            progression: original.progression,
            spineIndex: original.spineIndex,
            chapterTitle: original.chapterTitle,
            createdAt: original.createdAt
        )
        // Born hidden: it is a salvage record, not a second live highlight. Dedup skips
        // pending-deletion rows, so it never competes with the live one it was split from.
        parked.isPendingDeletion = true
        parked.deletedAt = now
        parked.lastModifiedAt = now
        context.insert(parked)
        return parked
    }

    /// ANN-8: two devices creating the "same" highlight/bookmark offline
    /// produce two different UUIDs, so id-keyed merging above never notices.
    /// After the restore merge, collapse any still-live annotations that
    /// share (work, kind, **exact** locator string) — same-kind only, never a
    /// fuzzy text match. The most recently modified one wins.
    ///
    /// **Security rule added after the 2026-08 audit:** a record that existed on this
    /// device *before* the archive was applied is never `context.delete`d here. The
    /// ranking key is `lastModifiedAt`, which for an incoming record comes straight
    /// from an untrusted manifest — so an attacker who knows a locator (an A4 adversary
    /// reads it out of the sync folder's own manifest) could otherwise post a colliding,
    /// newer-dated annotation and have the user's note row hard-deleted, note text and
    /// all, with no user interaction. Pre-existing losers are soft-deleted instead, so the
    /// row and its text survive; a losing note that would otherwise be dropped is filled
    /// onto an empty winner, or parked on a hidden sibling when both notes are non-empty
    /// (see `parkDisplacedNote` for why this is not a concatenation).
    private static func dedupeSamePassageAnnotations(
        context: ModelContext,
        preexistingIDs: Set<UUID>,
        excluding removed: Set<UUID> = []
    ) {
        let live = ((try? context.fetch(FetchDescriptor<ReadingAnnotation>())) ?? [])
            .filter { !$0.isPendingDeletion && $0.deletedAt == nil && !removed.contains($0.id) }

        var groups: [String: [ReadingAnnotation]] = [:]
        for annotation in live {
            guard let workID = annotation.work?.id else { continue }
            let key = "\(workID.uuidString)|\(annotation.kindRaw)|\(annotation.locatorString)"
            groups[key, default: []].append(annotation)
        }

        for group in groups.values where group.count > 1 {
            let ranked = group.sorted {
                if $0.lastModifiedAt != $1.lastModifiedAt { return $0.lastModifiedAt > $1.lastModifiedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
            guard let winner = ranked.first else { continue }
            for loser in ranked.dropFirst() {
                if !loser.note.isEmpty, winner.note != loser.note {
                    if winner.note.isEmpty {
                        // Empty-winner fill, as before the audit: no text is in contention,
                        // so the rescued note simply becomes the winner's.
                        winner.note = loser.note
                        // Salvaging is a real content edit: without stamping it, the winner
                        // keeps its old `lastModifiedAt`, and the very next merge would see a
                        // "newer" remote copy of the winner (which still has an empty note)
                        // and overwrite the rescued note — silently undoing this salvage.
                        winner.markModified()
                    } else if let work = loser.work {
                        // Both notes are non-empty and different. Concatenating them onto the
                        // winner was the first fix and it ping-pongs without bound between two
                        // honest devices (see `parkDisplacedNote`). Park instead: the winner
                        // stays a clean LWW result and the loser's text is still not lost.
                        parkDisplacedNote(loser.note, from: loser, work: work, in: context)
                    }
                }
                SyncTombstones.recordDeletion(of: loser, in: context, reason: "samePassageDeduped")
                if preexistingIDs.contains(loser.id) {
                    // Soft-delete: the row and its text survive and can be recovered.
                    loser.isPendingDeletion = true
                    loser.deletedAt = Date()
                    loser.markModified()
                } else {
                    context.delete(loser)
                }
            }
        }
    }

    private struct TombstoneIndex {
        private var savedWorkTombstonesByID: [UUID: SyncTombstone] = [:]
        private var savedWorkTombstonesByAO3WorkID: [Int: SyncTombstone] = [:]
        private var savedWorkTombstonesByCanonicalURL: [String: SyncTombstone] = [:]
        private var collectionTombstonesByID: [UUID: SyncTombstone] = [:]
        private var queueTombstonesByID: [UUID: SyncTombstone] = [:]
        private var membershipTombstonesByID: [UUID: SyncTombstone] = [:]
        private var collectionMembershipTombstonesByID: [UUID: SyncTombstone] = [:]
        private var annotationTombstonesByID: [UUID: SyncTombstone] = [:]
        private var bookmarkTombstonesByID: [UUID: SyncTombstone] = [:]
        private var savedSearchTombstonesByID: [UUID: SyncTombstone] = [:]
        private var readingSessionTombstonesByID: [UUID: SyncTombstone] = [:]
        private var readingFavoriteTombstonesByID: [UUID: SyncTombstone] = [:]
        private var fandomReadWatermarkTombstonesByID: [UUID: SyncTombstone] = [:]
        private var followedTagTombstonesByID: [UUID: SyncTombstone] = [:]
        private var tagAliasTombstonesByID: [UUID: SyncTombstone] = [:]
        private(set) var insightsEvents: [SyncTombstoneRecordType: [UUID: SyncTombstone]] = [:]
        private var queueSourceTombstonesByID: [UUID: SyncTombstone] = [:]

        init(_ tombstones: [SyncTombstone]) {
            for tombstone in tombstones {
                switch tombstone.recordType {
                case .savedWork:
                    // Delete → re-download → delete leaves several tombstones sharing an
                    // AO3 identity, and the fetch order is unspecified — always keep the
                    // newest so a stale tombstone can't wrongly re-admit an old snapshot.
                    indexNewest(tombstone, byID: tombstone.recordID)
                    if let ao3WorkID = tombstone.ao3WorkID {
                        indexNewest(tombstone, byAO3WorkID: ao3WorkID)
                    }
                    if let canonicalURL = WorkTags.canonicalAO3WorkURL(from: tombstone.sourceURL) {
                        indexNewest(tombstone, byCanonicalURL: canonicalURL)
                    }
                case .workCollection:
                    indexNewest(tombstone, byCollectionID: tombstone.recordID)
                case .readingQueue:
                    indexNewest(tombstone, byQueueID: tombstone.recordID)
                case .readingQueueMembership:
                    indexNewest(tombstone, byMembershipID: tombstone.recordID)
                case .workCollectionMembership:
                    indexNewest(tombstone, byCollectionMembershipID: tombstone.recordID)
                case .readingAnnotation:
                    indexNewest(tombstone, byAnnotationID: tombstone.recordID)
                case .bookmark:
                    indexNewest(tombstone, byBookmarkID: tombstone.recordID)
                case .savedSearch:
                    indexNewest(tombstone, bySavedSearchID: tombstone.recordID)
                case .readingSession:
                    indexNewest(tombstone, byReadingSessionID: tombstone.recordID)
                case .readingFavorite:
                    indexNewest(tombstone, byReadingFavoriteID: tombstone.recordID)
                case .fandomReadWatermark:
                    indexNewest(tombstone, byFandomReadWatermarkID: tombstone.recordID)
                case .followedTag:
                    indexNewest(tombstone, byFollowedTagID: tombstone.recordID)
                case .tagAlias:
                    indexNewest(tombstone, byTagAliasID: tombstone.recordID)
                case .chapterUpdateEvent, .ownAO3ActionEvent:
                    let type = tombstone.recordType
                    let id = tombstone.recordID
                    if let existing = insightsEvents[type]?[id], !SyncTombstones.replaces(tombstone, existing) {
                        continue
                    }
                    insightsEvents[type, default: [:]][id] = tombstone
                case .queueSource:
                    indexNewest(tombstone, byQueueSourceID: tombstone.recordID)
                }
            }
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byID id: UUID) {
            if let existing = savedWorkTombstonesByID[id], !SyncTombstones.replaces(tombstone, existing) {
                return
            }
            savedWorkTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byAO3WorkID id: Int) {
            if let existing = savedWorkTombstonesByAO3WorkID[id], !SyncTombstones.replaces(tombstone, existing) {
                return
            }
            savedWorkTombstonesByAO3WorkID[id] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byCanonicalURL url: String) {
            if let existing = savedWorkTombstonesByCanonicalURL[url], !SyncTombstones.replaces(tombstone, existing) {
                return
            }
            savedWorkTombstonesByCanonicalURL[url] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byCollectionID id: UUID) {
            if let existing = collectionTombstonesByID[id], !SyncTombstones.replaces(tombstone, existing) {
                return
            }
            collectionTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byQueueID id: UUID) {
            if let existing = queueTombstonesByID[id], !SyncTombstones.replaces(tombstone, existing) {
                return
            }
            queueTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byMembershipID id: UUID) {
            if let existing = membershipTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            membershipTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byAnnotationID id: UUID) {
            if let existing = annotationTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            annotationTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byCollectionMembershipID id: UUID) {
            if let existing = collectionMembershipTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            collectionMembershipTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byBookmarkID id: UUID) {
            if let existing = bookmarkTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            bookmarkTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byQueueSourceID id: UUID) {
            if let existing = queueSourceTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            queueSourceTombstonesByID[id] = tombstone
        }

        func queueSourceResolution(id: UUID, incomingModifiedAt: Date?) -> SyncMerge.TombstoneResolution {
            SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: queueSourceTombstonesByID[id]?.lastModifiedAt
            )
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, bySavedSearchID id: UUID) {
            if let existing = savedSearchTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            savedSearchTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byReadingSessionID id: UUID) {
            if let existing = readingSessionTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            readingSessionTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(_ tombstone: SyncTombstone, byReadingFavoriteID id: UUID) {
            if let existing = readingFavoriteTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            readingFavoriteTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(
            _ tombstone: SyncTombstone, byFandomReadWatermarkID id: UUID
        ) {
            if let existing = fandomReadWatermarkTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            fandomReadWatermarkTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(
            _ tombstone: SyncTombstone, byFollowedTagID id: UUID
        ) {
            if let existing = followedTagTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            followedTagTombstonesByID[id] = tombstone
        }

        private mutating func indexNewest(
            _ tombstone: SyncTombstone, byTagAliasID id: UUID
        ) {
            if let existing = tagAliasTombstonesByID[id],
               existing.lastModifiedAt >= tombstone.lastModifiedAt {
                return
            }
            tagAliasTombstonesByID[id] = tombstone
        }

        /// Whether importing this archived work would resurrect an explicit local delete.
        func suppressesResurrection(of archived: KudosBackupWork) -> Bool {
            let tombstone: SyncTombstone? = if let archivedAO3WorkID = archived.ao3WorkID ?? WorkTags.ao3WorkID(from: archived.sourceURL),
                                               let match = savedWorkTombstonesByAO3WorkID[archivedAO3WorkID] {
                match
            } else if let canonicalURL = WorkTags.canonicalAO3WorkURL(from: archived.sourceURL),
                      let match = savedWorkTombstonesByCanonicalURL[canonicalURL] {
                match
            } else {
                savedWorkTombstonesByID[archived.id]
            }
            guard let tombstone else { return false }
            let archivedModifiedAt = archived.lastModifiedAt ?? archived.dateAdded
            // T-541. Moving a work to Recently Deleted records a tombstone in the same moment
            // it stamps the work, so the archive's own copy of a recently deleted work always
            // looked "older than its deletion" and was dropped: on a new device, Recently
            // Deleted came back empty. That copy is the deletion, not something it predates.
            // Restore it into Recently Deleted (`apply` keeps it pending) while its recovery
            // window is open, unless a later tombstone (a permanent delete) follows it.
            // Not for a permanent delete (Codex's third T-541 review): within the 120 seconds a
            // "Delete Permanently" right after the move to Recently Deleted looked like the move
            // itself, and the archive's copy came back.
            if archived.isDeleted == true, let deletedAt = archived.deletedAt,
               tombstone.deletionReason != SyncTombstones.workPermanentlyDeletedReason {
                let scheduled = archived.permanentDeletionScheduledAt
                    ?? deletedAt.addingTimeInterval(PreservedWorkService.recoveryWindow)
                if scheduled > Date(),
                   tombstone.lastModifiedAt <= max(archivedModifiedAt, deletedAt).addingTimeInterval(120) {
                    return false
                }
            }
            return tombstone.lastModifiedAt >= archivedModifiedAt
        }

        func collectionResolution(
            id: UUID, incomingModifiedAt: Date?, archived: KudosBackupCollection? = nil
        ) -> SyncMerge.TombstoneResolution {
            let tombstone = collectionTombstonesByID[id]
            if let archived, Self.isRecentlyDeletedCopy(
                isDeleted: archived.isDeleted, deletedAt: archived.deletedAt,
                scheduledAt: archived.permanentDeletionScheduledAt, modifiedAt: incomingModifiedAt,
                tombstone: tombstone, permanentReason: SyncTombstones.collectionPermanentlyDeletedReason
            ) { return .noTombstone }
            return SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: tombstone?.lastModifiedAt
            )
        }

        func queueResolution(
            id: UUID, incomingModifiedAt: Date?, archived: KudosBackupReadingQueue? = nil
        ) -> SyncMerge.TombstoneResolution {
            let tombstone = queueTombstonesByID[id]
            if let archived, Self.isRecentlyDeletedCopy(
                isDeleted: archived.isDeleted, deletedAt: archived.deletedAt,
                scheduledAt: archived.permanentDeletionScheduledAt, modifiedAt: incomingModifiedAt,
                tombstone: tombstone, permanentReason: SyncTombstones.queuePermanentlyDeletedReason
            ) { return .noTombstone }
            return SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: tombstone?.lastModifiedAt
            )
        }

        /// The works rule in `suppressesResurrection`, for collections and queues (fifth T-541
        /// review): an archive's copy of something moved to Recently Deleted is the deletion
        /// itself, not data it predates, so it is restored into Recently Deleted while its
        /// window is open — unless a permanent delete followed.
        private static func isRecentlyDeletedCopy(
            isDeleted: Bool?, deletedAt: Date?, scheduledAt: Date?, modifiedAt: Date?,
            tombstone: SyncTombstone?, permanentReason: String
        ) -> Bool {
            guard isDeleted == true, let deletedAt, let tombstone,
                  tombstone.deletionReason != permanentReason else { return false }
            let scheduled = scheduledAt ?? deletedAt.addingTimeInterval(PreservedWorkService.recoveryWindow)
            return scheduled > Date()
                && tombstone.lastModifiedAt <= max(modifiedAt ?? deletedAt, deletedAt).addingTimeInterval(120)
        }

        func annotationResolution(id: UUID, incomingModifiedAt: Date?) -> SyncMerge.TombstoneResolution {
            SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: annotationTombstonesByID[id]?.lastModifiedAt
            )
        }

        func bookmarkResolution(id: UUID, incomingModifiedAt: Date?) -> SyncMerge.TombstoneResolution {
            SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: bookmarkTombstonesByID[id]?.lastModifiedAt
            )
        }

        func savedSearchResolution(id: UUID, incomingModifiedAt: Date?) -> SyncMerge.TombstoneResolution {
            SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: savedSearchTombstonesByID[id]?.lastModifiedAt
            )
        }

        func readingSessionResolution(
            id: UUID, incomingModifiedAt: Date?
        ) -> SyncMerge.TombstoneResolution {
            SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: readingSessionTombstonesByID[id]?.lastModifiedAt
            )
        }

        func readingFavoriteResolution(
            id: UUID, incomingModifiedAt: Date?
        ) -> SyncMerge.TombstoneResolution {
            SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: readingFavoriteTombstonesByID[id]?.lastModifiedAt
            )
        }

        func fandomReadWatermarkResolution(
            id: UUID, incomingModifiedAt: Date?
        ) -> SyncMerge.TombstoneResolution {
            SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: fandomReadWatermarkTombstonesByID[id]?.lastModifiedAt
            )
        }

        func followedTagResolution(
            id: UUID, incomingModifiedAt: Date?
        ) -> SyncMerge.TombstoneResolution {
            SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: followedTagTombstonesByID[id]?.lastModifiedAt
            )
        }

        var hasTagAliasTombstones: Bool {
            !tagAliasTombstonesByID.isEmpty
        }

        func tagAliasResolution(
            id: UUID, incomingModifiedAt: Date?
        ) -> SyncMerge.TombstoneResolution {
            SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: tagAliasTombstonesByID[id]?.lastModifiedAt
            )
        }

        func membershipResolution(id: UUID, incomingModifiedAt: Date?) -> SyncMerge.TombstoneResolution {
            SyncMerge.tombstoneResolution(
                incomingModifiedAt: incomingModifiedAt,
                tombstoneDeletedAt: membershipTombstonesByID[id]?.lastModifiedAt
            )
        }

        /// Whether a work explicitly removed from this collection should stay removed
        /// rather than being re-added by an archived manifest that still lists it.
        func suppressesCollectionMembership(
            collectionID: UUID,
            workID: UUID,
            incomingModifiedAt: Date?
        ) -> Bool {
            let id = SyncTombstone.collectionMembershipID(collectionID: collectionID, workID: workID)
            guard let tombstone = collectionMembershipTombstonesByID[id] else { return false }
            guard let incomingModifiedAt else { return true }
            return tombstone.lastModifiedAt >= incomingModifiedAt
        }
    }

    private static func makeTombstone(from archived: KudosBackupTombstone) -> SyncTombstone? {
        guard let recordType = SyncTombstoneRecordType(rawValue: archived.recordTypeRaw) else {
            return nil
        }
        let tombstone = SyncTombstone(
            recordID: archived.recordID,
            recordType: recordType,
            sourceURL: archived.sourceURL,
            ao3WorkID: archived.ao3WorkID,
            createdAt: archived.createdAt,
            deletedOnDeviceID: archived.deletedOnDeviceID,
            deletionReason: archived.deletionReason,
            signerPublicKey: archived.signerPublicKey,
            signature: archived.signature
        )
        tombstone.id = archived.id
        // Only createdAt is inside the signed payload. lastModifiedAt decides
        // suppression, so never let an unsigned wire field set it.
        tombstone.lastModifiedAt = archived.createdAt
        return tombstone
    }

    /// Thin adapter over the shared `WorkIdentityIndex` for archived backup records
    /// (which carry the originating record's UUID as a last-resort identity tier).
    private struct WorkRestoreIndex {
        private var identity: WorkIdentityIndex

        init(_ works: [SavedWork]) {
            identity = WorkIdentityIndex(works)
        }

        mutating func index(_ work: SavedWork) {
            identity.index(work)
        }

        func existingWork(for archived: KudosBackupWork) -> SavedWork? {
            identity.existingWork(
                ao3WorkID: archived.ao3WorkID,
                sourceURL: archived.sourceURL,
                recordID: archived.id
            )
        }
    }

    /// Whether a restore may overwrite `local`'s EPUB bytes with an archived asset.
    ///
    /// The old code replaced whenever `contents.epubFiles[archived.id]` existed — no
    /// timestamp check, no preservation check, nothing. That is a *separate* hole from
    /// the merge-priority one: `WorkRestoreIndex.existingWork` binds an archived record
    /// to a local work by **`ao3WorkID` first**, and AO3 work ids are public, so any
    /// archive naming a work id the victim happens to own could replace that work's
    /// file with attacker bytes. Clamping timestamps does not touch this path.
    ///
    /// The rule: **a `.preserved` work that still has its file is never byte-replaced by a
    /// restore.** Preservation is the app's promise that this exact copy is being kept — often
    /// of a fic that no longer exists upstream — so a merge must not silently swap it. A work
    /// with no local file can always be filled in, and a brand-new record has nothing to lose.
    ///
    /// An earlier draft also allowed replacement when `local.id == archivedID`, reasoning that
    /// a record round-tripping through the user's own backup should be able to restore itself.
    /// That hatch is attacker-reachable: an A4 adversary reads record UUIDs straight out of the
    /// sync folder's `manifest.json` (the same read that yields annotation locators), and
    /// `FolderSyncService.readChangedRemoteAssets` treats a size difference as a change signal
    /// and hands the remote bytes to `restore` under that very id. Same-id was therefore no
    /// evidence of provenance at all. Dropped — a preserved file that is still on disk does not
    /// need restoring over the top of itself.
    ///
    /// **Must ship with M1d.** `apply(_:to:isNewRecord:)` runs earlier in the same loop
    /// iteration than the EPUB branch, so without the monotonic-preservation rule a single
    /// restore can flip `.preserved` to `.notPreserved` and then satisfy this gate on the very
    /// next line.
    ///
    /// Pure and internal so the policy is unit-testable without a `ModelContext`.
    /// `incomingIsNewer` closes review finding 2: an ordinary work still has
    /// bytes worth keeping, and an archive whose record is older than this
    /// device's has no claim to replace them. It defaults to true so the gate's
    /// own trust-boundary cases — which are about what may be replaced, not
    /// about which copy is newer — read unchanged.
    ///
    /// Metadata freshness is a proxy for asset freshness, and an imperfect one:
    /// a device can edit a record without touching the book. It fails by
    /// declining a replacement rather than by making one, which is the right
    /// direction — a skipped replacement is staleness, an unwanted one is a
    /// destroyed book. This had to land with the digest comparison in
    /// `readChangedRemoteAssets`: that change hands more bytes to this gate, and
    /// without a freshness check more bytes means more overwritten books.
    nonisolated static func mayReplaceEPUB(
        local: SavedWork,
        isNewRecord: Bool,
        incomingIsNewer: Bool = true
    ) -> Bool {
        if isNewRecord { return true }
        if !local.hasEPUB { return true }
        guard local.epubPreservationStatus != .preserved else { return false }
        return incomingIsNewer
    }

    /// The `(isPendingDeletion, permanentDeletionScheduledAt)` a soft-deletable record should
    /// carry once an archive-supplied `isDeleted` flag has been applied to it.
    ///
    /// **`permanentDeletionScheduledAt` is never copied from the archive.** It was, at every one
    /// of the three merge sites (works, collections, queues), and that is a whole-library
    /// destruction bug: `PreservedWorkService.sweepExpired` hard-deletes anything with
    /// `isPendingDeletion && scheduledAt <= now` (`PreservedWorkService.swift:150-176`) and runs
    /// on **every launch** from `ContentView.swift:94`, deliberately independent of folder sync.
    /// So one `manifest.json` in the Library Sync Folder carrying `isDeleted: true` plus a
    /// past `permanentDeletionScheduledAt` — with a `lastModifiedAt` high enough to win
    /// `incomingWins` — permanently destroys every work, collection and queue on the next
    /// launch, straight through the 90-day Recently Deleted window that
    /// `DATA_AND_PERSISTENCE_INVARIANTS.md` promises. No user interaction beyond having
    /// trusted the folder.
    ///
    /// The countdown is therefore always this device's own: `now + recoveryWindow` when a
    /// record enters Recently Deleted, `nil` when it leaves. Soft-delete still syncs in both
    /// directions — only the *schedule* is refused.
    ///
    /// Pure and internal so the policy is unit-testable without a `ModelContext`.
    nonisolated static func archivedDeletionState(
        incomingIsDeleted: Bool,
        localIsPendingDeletion: Bool,
        localScheduledAt: Date?,
        now: Date = Date()
    ) -> (isPendingDeletion: Bool, scheduledAt: Date?) {
        guard incomingIsDeleted else { return (false, nil) }
        // Already counting down on this device: keep that countdown. Restarting it every time
        // the flag round-trips through sync would push the sweep date out forever and the
        // record would never actually be swept.
        if localIsPendingDeletion, let localScheduledAt { return (true, localScheduledAt) }
        return (true, now.addingTimeInterval(PreservedWorkService.recoveryWindow))
    }

    /// Insights provenance (T-536 D8, D9). These are facts about when something first happened,
    /// so they merge by their own meaning and never by the work's sync clock: the at-save group and
    /// the import source are set once (a local value stays; Replace Library adopts the archive's
    /// when it carries one), A key the
    /// archive lacks (older iOS, Android) leaves the local value, whatever the mode.
    private static func mergeProvenance(
        _ archived: KudosBackupWork,
        into work: SavedWork,
        mode: BackupImportMode
    ) {
        let replaces = mode == .replaceLibrary
        if let raw = archived.importSourceRaw, !raw.isEmpty, work.importSourceRaw == nil || replaces {
            work.importSourceRaw = raw
            work.importSourceSince = archived.importSourceSince ?? work.importSourceSince
        }
        if let savedAt = archived.statsSavedAt, work.statsSavedAt == nil || replaces {
            work.statsSavedAt = savedAt
            // Member by member: a key the archive record omits never clears what is here.
            if let value = archived.kudosAtSave { work.kudosAtSave = value }
            if let value = archived.hitsAtSave { work.hitsAtSave = value }
            if let value = archived.bookmarksAtSave { work.bookmarksAtSave = value }
            if let value = archived.ageDaysAtSave { work.ageDaysAtSave = value }
            if let value = archived.fandomWorksAtSave { work.fandomWorksAtSave = value }
        }
    }

    /// Returns whether the work's cover pin was reconciled (see `restore`).
    @discardableResult
    private static func apply(
        _ archived: KudosBackupWork,
        to work: SavedWork,
        isNewRecord: Bool,
        mode: BackupImportMode
    ) -> Bool {
        let incomingModifiedAt = archived.lastModifiedAt ?? archived.dateAdded
        // A freshly-created placeholder's lastModifiedAt is "now" (restore time), which is
        // always at least as new as any real archived snapshot — so incomingWins alone would
        // never let a brand-new record adopt the archive's flags. Treat "no prior local state
        // to protect" the same way mergedText/mergedPositive already treat an empty/zero
        // current value: always accept the incoming value.
        let incomingWins = isNewRecord || SyncMerge.shouldApplyIncoming(
            localModifiedAt: work.lastModifiedAt,
            incomingModifiedAt: incomingModifiedAt
        )

        work.createdAt = min(work.createdAt, archived.createdAt ?? archived.dateAdded)
        work.dateAdded = min(work.dateAdded, archived.dateAdded)
        // Missing means an older client had no opinion; it must never erase a
        // date already captured or edited on this device.
        if let downloadedAt = archived.downloadedAt,
           incomingWins || work.downloadedAt == nil {
            work.downloadedAt = downloadedAt
        }
        if let assetIdentifier = archived.assetIdentifier, !assetIdentifier.isEmpty {
            work.assetIdentifier = work.assetIdentifier.isEmpty ? assetIdentifier : work.assetIdentifier
        }

        work.title = mergedText(current: work.title, incoming: archived.title, incomingWins: incomingWins)
        work.author = mergedText(current: work.author, incoming: archived.author, incomingWins: incomingWins)
        work.summary = mergedText(current: work.summary, incoming: archived.summary, incomingWins: incomingWins)
        work.sourceURL = mergedText(current: work.sourceURL, incoming: archived.sourceURL, incomingWins: incomingWins)
        work.rating = mergedText(current: work.rating, incoming: archived.rating, incomingWins: incomingWins)
        work.language = mergedText(current: work.language, incoming: archived.language, incomingWins: incomingWins)
        work.datePublished = mergedText(
            current: work.datePublished,
            incoming: archived.datePublished ?? "",
            incomingWins: incomingWins
        )
        work.dateUpdated = mergedText(
            current: work.dateUpdated,
            incoming: archived.dateUpdated ?? "",
            incomingWins: incomingWins
        )
        work.chapters = mergedText(current: work.chapters, incoming: archived.chapters, incomingWins: incomingWins)
        work.seriesTitle = mergedText(
            current: work.seriesTitle,
            incoming: archived.seriesTitle,
            incomingWins: incomingWins
        )
        work.seriesURL = mergedText(current: work.seriesURL, incoming: archived.seriesURL, incomingWins: incomingWins)

        work.isFavorite = incomingWins ? archived.isFavorite : work.isFavorite
        // OR, not incomingWins-gated like the toggleable flags around it: kudos-given
        // is monotonic (AO3 has no way to un-give kudos), so once any device recorded
        // a successful give, a merge must never flip it back to false just because
        // that device's own sync record happens to be older than another device's.
        work.hasGivenKudos = work.hasGivenKudos || archived.hasGivenKudos
        work.isSaved = incomingWins ? archived.isSaved : work.isSaved
        work.isFinished = incomingWins ? archived.isFinished : work.isFinished
        // An archive that carries no opinion cannot overrule one the reader has
        // expressed here, however new that archive is.
        if incomingWins {
            if let value = archived.readingStatusRaw { work.readingStatusRaw = value }
            if let value = archived.stopReasonRaw { work.stopReasonRaw = value }
            if let value = archived.stopTag { work.stopTag = value }
            if let value = archived.stopNote { work.stopNote = value }
            if let value = archived.stackThreshold { work.stackThreshold = value }
            if let value = archived.stackBaselineChapterCount { work.stackBaselineChapterCount = value }
            if let value = archived.statusWasRecorded { work.statusWasRecorded = value }
            if let value = archived.statusChangedAt { work.statusChangedAt = value }
            if let value = archived.stoppedAt { work.stoppedAt = value }
        }
        if let archivedKeepInProgress = archived.keepInProgressOverride, incomingWins {
            work.keepInProgressOverride = archivedKeepInProgress
        }
        // Same rule for 1ah's hide marker; a present null is "shown in History".
        if let archivedHidden = archived.hiddenFromHistoryAt, incomingWins {
            work.hiddenFromHistoryAt = archivedHidden
        }
        work.isComplete = incomingWins ? archived.isComplete : work.isComplete
        // Fill-in, or newer wins; an absent value never clears bylines learned here.
        if let identities = archived.authorIdentitiesJSON, !identities.isEmpty,
           incomingWins || work.authorIdentitiesJSON.isEmpty {
            work.authorIdentitiesJSON = identities
        }
        work.deletedAt = newest(work.deletedAt, archived.deletedAt)
        // incomingWins-gated like the flags above — a device that already called restore()
        // must win over a stale device that hasn't synced the restore yet. The *schedule*
        // is this device's own and is never taken from the archive: see
        // `archivedDeletionState`.
        if incomingWins {
            let deletion = archivedDeletionState(
                incomingIsDeleted: archived.isDeleted ?? false,
                localIsPendingDeletion: work.isPendingDeletion,
                localScheduledAt: work.permanentDeletionScheduledAt
            )
            work.isPendingDeletion = deletion.isPendingDeletion
            work.permanentDeletionScheduledAt = deletion.scheduledAt
        }

        work.wordCount = mergedPositive(
            current: work.wordCount,
            incoming: archived.wordCount,
            incomingWins: incomingWins
        )
        work.kudos = mergedPositive(current: work.kudos, incoming: archived.kudos, incomingWins: incomingWins)
        work.comments = mergedPositive(current: work.comments, incoming: archived.comments, incomingWins: incomingWins)
        work.bookmarks = mergedPositive(
            current: work.bookmarks,
            incoming: archived.bookmarks,
            incomingWins: incomingWins
        )
        work.hits = mergedPositive(current: work.hits, incoming: archived.hits, incomingWins: incomingWins)
        if incomingWins || work.seriesPosition == 0 {
            work.seriesPosition = max(work.seriesPosition, archived.seriesPosition)
        }
        work.ao3SeriesID = work.ao3SeriesID ?? archived.ao3SeriesID
        work.ao3WorkID = work.ao3WorkID ?? archived.ao3WorkID ?? WorkTags.ao3WorkID(from: archived.sourceURL)
        if let archivedChapterCount = archived.knownChapterCount,
           incomingWins || work.knownChapterCount == 0 {
            work.knownChapterCount = archivedChapterCount
        }
        work.lastUpdateCheck = newest(work.lastUpdateCheck, archived.lastUpdateCheck)

        work.workWarnings = TagMerge.merged(work.workWarnings, archived.workWarnings)
        work.workCategories = TagMerge.merged(work.workCategories, archived.workCategories)
        work.workTags = TagMerge.merged(work.workTags, archived.workTags)
        work.workFandoms = TagMerge.merged(work.workFandoms, archived.workFandoms)
        work.workCharacters = TagMerge.merged(work.workCharacters, archived.workCharacters)
        work.workRelationships = TagMerge.merged(work.workRelationships, archived.workRelationships)
        work.workFreeforms = TagMerge.merged(work.workFreeforms, archived.workFreeforms)
        if let coverRecipeJSON = archived.coverRecipeJSON,
           mode == .replaceLibrary || shouldApplyIncomingCover(
               localJSON: work.coverRecipeJSON,
               incomingJSON: coverRecipeJSON
           ) {
            work.coverRecipeJSON = GeneratedCoverRecipe.clampingFuturePinIfSupported(coverRecipeJSON)
        }
        // T-573: the choice is its own field with its own clock (`CoverArtPreference.incomingWins`);
        // `lastModifiedAt` (reading, refreshing, favouriting) plays no part. Replace Library adopts any
        // present value so a restore rolls back; an absent key never clears in any mode.
        if let archivedPreference = archived.coverArtPreference {
            let now = Date()
            // A stamp from a fast clock is healed to the ceiling here, so it cannot outrank every later edit
            // from other devices for as long as it stays in the future.
            if let local = work.coverArtPreferenceChangedAt,
               case let healed = KudosBackupContents.clampedArchiveDate(local, now: now), healed != local {
                work.coverArtPreferenceChangedAt = healed
            }
            let incomingStamp = archived.coverArtPreferenceChangedAt.map {
                KudosBackupContents.clampedArchiveDate($0, now: now)
            }
            if mode == .replaceLibrary || CoverArtPreference.incomingWins(
                localRaw: work.coverArtPreferenceRaw, localStamp: work.coverArtPreferenceChangedAt,
                incomingRaw: archivedPreference, incomingStamp: incomingStamp, now: now) {
                work.coverArtPreferenceRaw = archivedPreference
                work.coverArtPreferenceChangedAt = incomingStamp
            }
        }
        if let incomingCounts = SavedWork.validatedChapterWordCountsJSON(archived.chapterWordCountsJSON),
           work.chapterWordCountsJSON.isEmpty || mode == .replaceLibrary || incomingWins {
            work.chapterWordCountsJSON = incomingCounts
        }
        if let incomingUnit = SavedWork.validatedWordUnitRaw(archived.wordUnitRaw),
           work.wordUnitRaw.isEmpty || mode == .replaceLibrary || incomingWins {
            work.wordUnitRaw = incomingUnit
        }
        mergeProvenance(archived, into: work, mode: mode)
        let coverPinReconciled = work.reconcileCoverMetadata(notifySync: false)
        work.workTagsFetched = work.workTagsFetched || archived.workTagsFetched
        work.ao3Unavailable = mergedAvailabilityFlag(
            local: work.ao3Unavailable, localCheck: work.lastAvailabilityCheck,
            incoming: archived.ao3Unavailable, incomingCheck: archived.lastAvailabilityCheck
        )
        work.isQueuedForLater = work.isQueuedForLater || archived.isQueuedForLater

        // Preservation is monotonic under merge: an archive may promote a work to
        // `.preserved`, never demote one. A future-dated record used to win
        // `incomingWins` and flip a preserved work back to `.notPreserved`, which both
        // loses the user's explicit intent and re-opens the byte-replacement path that
        // `mayReplaceEPUB` closes. Local `.preserved` is the floor; only the user
        // un-preserves, through the UI.
        if work.epubPreservationStatus != .preserved,
           incomingWins || work.epubPreservationStatus == .notPreserved {
            work.epubPreservationStatusRaw = archived.epubPreservationStatusRaw
        }
        if incomingWins || work.metadataSyncStatus == .unknown {
            work.metadataSyncStatusRaw = archived.metadataSyncStatusRaw
        }
        // `epubDigest` is deliberately NOT restored from the archive. It
        // describes the bytes on this disk, not the record, and a restore that
        // copied it would describe bytes that may never have arrived: the asset
        // fetch can fail (an iCloud file not yet materialized) while the
        // metadata lands regardless. The local file would then carry the remote
        // file's identity, the next sync would compare the two digests, find
        // them equal, and skip the download — permanently, because nothing
        // would ever disagree again. `ReadingQueueService.replaceEPUB` stamps
        // the digest where the bytes are actually written, which is the only
        // place that can know it is true; a book whose digest is still empty is
        // hashed by `PersistenceSync.backfillEPUBDigests`.
        work.preservedAt = newest(work.preservedAt, archived.preservedAt)
        work.lastPreservationAttemptAt = newest(
            work.lastPreservationAttemptAt,
            archived.lastPreservationAttemptAt
        )
        work.lastAvailabilityCheck = newest(work.lastAvailabilityCheck, archived.lastAvailabilityCheck)
        return coverPinReconciled
    }

    /// T-684: the Last Copy flag follows the newer availability check, so a device that
    /// saw a work come back clears the flag on every device. A plain OR re-set a flag
    /// that a newer check had cleared. When only one side has a check, that side knows
    /// more. Records from builds that flagged without stamping a check (neither side has
    /// one) keep the old OR rule, so nothing those builds flagged is lost.
    static func mergedAvailabilityFlag(
        local: Bool, localCheck: Date?, incoming: Bool, incomingCheck: Date?, now: Date = Date()
    ) -> Bool {
        let localStamp = localCheck.map { KudosBackupContents.clampedArchiveDate($0, now: now) }
        let incomingStamp = incomingCheck.map { KudosBackupContents.clampedArchiveDate($0, now: now) }
        switch (localStamp, incomingStamp) {
        case let (localDate?, incomingDate?):
            if localDate > incomingDate { return local }
            if incomingDate > localDate { return incoming }
            return local || incoming
        case (.some, nil):
            return local
        case (nil, .some):
            return incoming
        case (nil, nil):
            return local || incoming
        }
    }

    private static func applyArchivedProgress(
        _ archived: KudosBackupWork,
        to work: SavedWork,
        mode: BackupImportMode,
        adoptsArchiveClock: Bool
    ) {
        let incomingModifiedAt = archived.lastModifiedAt ?? archived.dateAdded
        SyncMerge.applyProgress(
            SyncMerge.ProgressSnapshot(
                lastSpineIndex: archived.lastSpineIndex,
                lastScrollFraction: archived.lastScrollFraction,
                readiumLocator: archived.readiumLocator,
                lastReadDate: archived.lastReadDate,
                modifiedAt: archived.progressModifiedAt,
                legacyReaderProgress: archived.legacyReaderProgress,
                epubDigest: archived.epubDigest
            ),
            to: work,
            // Replace is a snapshot: the archive's reading position wins even
            // when this device has read further since.
            force: mode == .replaceLibrary
        )
        // The placeholder "now" on a row this restore just inserted is not a
        // local edit. Keeping it would make the restored work newer than the
        // archive (`DATA_AND_PERSISTENCE_INVARIANTS`: new records adopt archive
        // values) and it would win every later sync on recency. `incomingWins`
        // is already forced for that row so the flags adopt; the clock must too.
        work.lastModifiedAt = adoptsArchiveClock
            ? incomingModifiedAt
            : max(work.lastModifiedAt, incomingModifiedAt)
    }

    private static func shouldApplyIncomingCover(localJSON: String?, incomingJSON: String) -> Bool {
        guard let localJSON else { return true }
        let now = Date()
        let localTime = GeneratedCoverRecipe.pinnedAt(in: localJSON, now: now)
        let incomingTime = GeneratedCoverRecipe.pinnedAt(in: incomingJSON, now: now)
        let epoch = Date(timeIntervalSince1970: 0)
        if localTime == epoch, incomingTime == epoch,
           let local = GeneratedCoverRecipe.supportedPin(in: localJSON),
           let incoming = GeneratedCoverRecipe.supportedPin(in: incomingJSON) {
            let localRank = (local.fandom.isEmpty ? 0 : 1, local.closedRing ? 1 : 0, local.tier)
            let incomingRank = (incoming.fandom.isEmpty ? 0 : 1, incoming.closedRing ? 1 : 0, incoming.tier)
            if incomingRank != localRank { return incomingRank > localRank }
            return incomingJSON > localJSON
        }
        return SyncMerge.shouldApplyIncoming(localModifiedAt: localTime, incomingModifiedAt: incomingTime)
    }

    private static func mergedText(current: String, incoming: String, incomingWins: Bool) -> String {
        let trimmed = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return current }
        return current.isEmpty || incomingWins ? incoming : current
    }

    private static func mergedPositive(current: Int, incoming: Int, incomingWins: Bool) -> Int {
        guard incoming > 0 else { return current }
        return current == 0 || incomingWins ? incoming : current
    }

    private static func newest(_ first: Date?, _ second: Date?) -> Date? {
        switch (first, second) {
        case let (first?, second?): max(first, second)
        case let (first?, nil): first
        case let (nil, second?): second
        case (nil, nil): nil
        }
    }
}
