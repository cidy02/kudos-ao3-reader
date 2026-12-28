import CryptoKit
import Foundation

/// The pictures of a saved HTML copy: which ones may be asked for, what they are called,
/// and where they are kept (`docs/html-library/DESIGN.md`, "Pictures"). AO3's HTML download
/// only names them, almost always on other sites.
///
/// `AO3HTMLPictureSaver` gets each one once, when the copy is saved. The copy names only
/// the files made here, never a web address, and the reader loads nothing else.
nonisolated enum AO3HTMLPictures {
    /// Settings, Downloads. On unless the reader turned it off.
    static let settingKey = "savesHTMLPictures"

    static var isOn: Bool {
        #if os(iOS)
        UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true
        #else
        // The Mac's HTML reader shows descriptions only, so it asks no site for a picture.
        false
        #endif
    }

    struct Picture: Codable, Equatable, Sendable {
        /// The file's name beside the copy, and the only thing the copy says about it.
        let name: String
        let url: URL
        /// How often its site didn't answer for it.
        var tries = 0
        /// On how many occasions in a row its site gave no answer at all.
        var silences = 0
        /// When it was last asked for without an answer. It isn't asked for again soon after.
        var unansweredAt: Date?
    }

    // MARK: Limits

    static let maxPerWork = 300
    static let maxBytes = 20 * 1024 * 1024
    static let maxBytesPerWork = 200 * 1024 * 1024

    // MARK: Names

    static let namePrefix = "\(ReaderCopy.htmlPagePrefix)picture-"
    private static let nameDigits = 32

    /// From the address, so the same picture keeps its file when the work is updated.
    static func name(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return namePrefix + digest.prefix(nameDigits)
    }

    static func isName(_ value: String) -> Bool {
        guard value.hasPrefix(namePrefix) else { return false }
        let digits = value.utf8.dropFirst(namePrefix.utf8.count)
        return digits.count == nameDigits
            && digits.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    // MARK: Addresses

    /// What the app asks for a picture written as `source`, or nil when it asks nobody.
    /// Only https (an http address is asked over https, as a browser does on AO3's own
    /// page), and only a public site by name: never an address or a name on the reader's
    /// own network, and on AO3 only its own images, not a page posing as a picture. AO3 goes
    /// by one name here: a short name or a subdomain of it could only be such a page.
    static func address(for source: String) -> URL? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2_048,
              let resolved = URL(string: trimmed, relativeTo: URL(string: "https://\(AO3DownloadPlan.archiveHost)/")),
              var parts = URLComponents(url: resolved, resolvingAgainstBaseURL: true),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == (scheme == "http" ? 80 : 443),
              // Encoded, as it goes out: other letters are punycode by now, and a name spelled
              // with percent signs, which the system would turn into another one, is refused.
              let host = parts.encodedHost?.lowercased(), isPublicName(host)
        else { return nil }
        parts.scheme = "https"
        parts.port = nil
        parts.fragment = nil
        if isAO3(host) {
            guard host == AO3DownloadPlan.archiveHost, parts.path.hasPrefix("/images/"),
                  !parts.path.contains("..") else { return nil }
        }
        return parts.url.flatMap { $0.host == nil ? nil : $0 }
    }

    static func isAO3(_ host: String) -> Bool {
        // Whatever it ends in: AO3 answers at archiveofourown.com and .net too.
        host == "ao3.org" || host.hasSuffix(".ao3.org") || host.split(separator: ".").contains("archiveofourown")
    }

    private static let localEndings: Set<String> = [
        "arpa", "corp", "home", "internal", "intranet", "invalid", "lan", "local", "localdomain", "localhost", "test"
    ]

    private static func isPublicName(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let last = labels.last, let first = last.utf8.first,
              labels.allSatisfy({ !$0.isEmpty }), host.utf8.allSatisfy({ byte in
                  (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39)
                      || byte == 0x2D || byte == 0x2E || byte == 0x5F
              })
        else { return false }
        // A last part that starts with a digit is a numeric address, however it is written.
        return !(first >= 0x30 && first <= 0x39) && !localEndings.contains(String(last))
    }

    // MARK: Files

    /// `<work>.pictures`, beside `<work>.html`.
    static func folder(besideCopy copy: URL) -> URL {
        copy.deletingPathExtension().appendingPathExtension("pictures")
    }

    private static let wantedName = "wanted.json"
    /// An Update rewrites a folder that a picture may be arriving in. Held only for file
    /// work on one folder, never while a site is asked.
    private static let folderLock = NSLock()

    /// The pictures already saved for a copy.
    static func savedNames(besideCopy copy: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(besideCopy: copy).path)) ?? []
        return Set(names.filter(isName))
    }

    /// Makes the folder fit a copy that was just written: a picture it still shows stays,
    /// one it no longer has goes, and the rest are written down to be fetched. Returns how
    /// many those are.
    @discardableResult
    static func prepare(_ pictures: [Picture], besideCopy copy: URL) throws -> Int {
        folderLock.lock()
        defer { folderLock.unlock() }
        let folder = folder(besideCopy: copy)
        guard !pictures.isEmpty else {
            try? FileManager.default.removeItem(at: folder)
            return 0
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = savedNames(besideCopy: copy)
        for name in saved.subtracting(pictures.map(\.name)) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        let wanted = pictures.filter { !saved.contains($0.name) }
        try setWanted(wanted, besideCopy: copy)
        return wanted.count
    }

    /// Writes pictures down before the copy that shows them is in place: an app closed in
    /// between would have lost their addresses. `prepare` then makes the folder fit. Returns
    /// what takes them off again, for a copy that couldn't be saved.
    static func announce(_ pictures: [Picture], besideCopy copy: URL) -> () -> Void {
        folderLock.lock()
        defer { folderLock.unlock() }
        let folder = folder(besideCopy: copy)
        let isNew = !FileManager.default.fileExists(atPath: folder.path)
        let before = wanted(besideCopy: copy)
        let known = savedNames(besideCopy: copy).union(before.map(\.name))
        let added = pictures.filter { !known.contains($0.name) }
        guard !added.isEmpty else { return {} }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? setWanted(before + added, besideCopy: copy)
        let names = Set(added.map(\.name))
        return {
            if isNew {
                remove(besideCopy: copy)
            } else {
                _ = try? changeWanted(besideCopy: copy) { left in left.removeAll { names.contains($0.name) } }
            }
        }
    }

    /// The pictures still to be fetched, in the order the work shows them.
    static func wanted(besideCopy copy: URL) -> [Picture] {
        let file = folder(besideCopy: copy).appendingPathComponent(wantedName)
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Picture].self, from: $0) } ?? []
    }

    /// Changes the list of pictures still wanted, together with any file `change` writes, as
    /// one step that no Update or removal comes between. Nil when the folder is gone, which
    /// this never makes again.
    static func changeWanted<Result>(
        besideCopy copy: URL, _ change: (inout [Picture]) throws -> Result
    ) throws -> Result? {
        folderLock.lock()
        defer { folderLock.unlock() }
        guard FileManager.default.fileExists(atPath: folder(besideCopy: copy).path) else { return nil }
        let before = wanted(besideCopy: copy)
        var after = before
        let result = try change(&after)
        if after != before { try setWanted(after, besideCopy: copy) }
        return result
    }

    static func setWanted(_ pictures: [Picture], besideCopy copy: URL) throws {
        let file = folder(besideCopy: copy).appendingPathComponent(wantedName)
        guard !pictures.isEmpty else {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        try JSONEncoder().encode(pictures).write(to: file, options: .atomic)
    }

    static func save(_ data: Data, as name: String, besideCopy copy: URL) throws {
        try data.write(to: folder(besideCopy: copy).appendingPathComponent(name), options: .atomic)
    }

    /// Saves the pictures a copy from a backup file shows and this device doesn't have, before
    /// the copy itself. `data` is from outside, so only what the app would have saved goes in.
    static func addRestored(_ names: [String], besideCopy copy: URL, data: (String) -> Data?) {
        var total = savedBytes(besideCopy: copy)
        let saved = savedNames(besideCopy: copy)
        // A divider is one picture however often it is shown.
        var seen = Set<String>()
        let names = names.filter { isName($0) && seen.insert($0).inserted }
        for name in names.prefix(maxPerWork) where !saved.contains(name) {
            guard let picture = data(name), picture.count <= maxBytes, mediaType(of: picture) != nil,
                  total + picture.count <= maxBytesPerWork else { continue }
            folderLock.lock()
            defer { folderLock.unlock() }
            let folder = folder(besideCopy: copy)
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
                  (try? save(picture, as: name, besideCopy: copy)) != nil else { return }
            total += picture.count
        }
    }

    /// Makes the folder fit a copy that came from a backup file: only what it shows stays, and
    /// `wanted` are the addresses the backup had for pictures that hadn't come yet. One that
    /// this app wouldn't have written down itself is left out. Returns how many are left to get.
    static func settleRestored(_ names: [String], wanted incoming: [Picture], besideCopy copy: URL) throws -> Int {
        folderLock.lock()
        defer { folderLock.unlock() }
        let folder = folder(besideCopy: copy)
        guard FileManager.default.fileExists(atPath: folder.path) || !incoming.isEmpty else { return 0 }
        let shown = Set(names)
        let saved = savedNames(besideCopy: copy)
        for name in saved.subtracting(shown) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        var known = saved
        let left = (wanted(besideCopy: copy) + incoming.prefix(maxPerWork)).filter { picture in
            let source = picture.url.absoluteString
            return shown.contains(picture.name) && address(for: source)?.absoluteString == source
                && name(for: picture.url) == picture.name && known.insert(picture.name).inserted
        }
        if !left.isEmpty { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        if left.isEmpty, saved.isDisjoint(with: shown) {
            try? FileManager.default.removeItem(at: folder)
        } else {
            try setWanted(left.map { Picture(name: $0.name, url: $0.url) }, besideCopy: copy)
        }
        return left.count
    }

    static func savedBytes(besideCopy copy: URL) -> Int {
        let folder = folder(besideCopy: copy)
        return savedNames(besideCopy: copy).reduce(0) { total, name in
            let file = folder.appendingPathComponent(name)
            return total + ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }

    static func remove(besideCopy copy: URL) {
        folderLock.lock()
        defer { folderLock.unlock() }
        try? FileManager.default.removeItem(at: folder(besideCopy: copy))
    }

    // MARK: Kinds

    /// The kind of picture `data` is, by how it starts and never by what a site calls it.
    /// Nil for anything else, an SVG (which is a document) included.
    static func mediaType(of data: Data) -> String? {
        let start = Array(data.prefix(12))
        func has(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            start.count >= offset + bytes.count && Array(start[offset..<(offset + bytes.count)]) == bytes
        }
        if has([0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if has([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if has(Array("GIF87a".utf8)) || has(Array("GIF89a".utf8)) { return "image/gif" }
        if has(Array("RIFF".utf8)), has(Array("WEBP".utf8), at: 8) { return "image/webp" }
        if has(Array("ftyp".utf8), at: 4), start.count == 12 {
            switch String(decoding: start[8..<12], as: UTF8.self) {
            case "avif", "avis": return "image/avif"
            case "heic", "heix": return "image/heic"
            default: return nil
            }
        }
        return nil
    }
}

nonisolated extension AO3HTMLPictures {
    /// Collects the pictures of one download while it is sanitised, and names their files.
    struct Collector {
        private(set) var pictures: [Picture] = []
        private var names: Set<String> = []
        private var asked = 0
        private let asks: Bool
        private let saved: Set<String>

        /// `saved` are pictures the copy being replaced already has. They stay, also when
        /// the setting is off: nothing is asked for them.
        init(asks: Bool, saved: Set<String> = []) {
            self.asks = asks
            self.saved = saved
        }

        /// No picture is kept. Every one becomes its description.
        static var off: Collector { Collector(asks: false) }

        /// The file for a picture written as `source`; nil to show its description.
        mutating func name(forSource source: String) -> String? {
            guard asks || !saved.isEmpty, let url = AO3HTMLPictures.address(for: source) else { return nil }
            let name = AO3HTMLPictures.name(for: url)
            if names.contains(name) { return name }
            // One that is here already stays, however many new ones come before it.
            if !saved.contains(name) {
                guard asks, asked < AO3HTMLPictures.maxPerWork - saved.count else { return nil }
                asked += 1
            }
            names.insert(name)
            pictures.append(Picture(name: name, url: url))
            return name
        }
    }
}
