import CryptoKit
import Foundation

/// Streaming SHA-256 of a Kokoro runtime tree.
///
/// Root files stay in pack order (the model, then `rootSupportFileNames` in
/// the order listed). Only the files under `supportDirectoryNames` are
/// sorted, so a lexical reorder of the root names cannot change the digest.
nonisolated enum KokoroRuntimeFingerprint {
    /// Token table, Misaki lexicon, BART G2P vocabulary.
    static let rootSupportFileNames = ["vocab.json", "us_lexicon_cache.json", "g2p_vocab.json"]
    /// Voice style vectors and the two BART G2P Core ML bundles.
    static let supportDirectoryNames = ["voices", "G2PEncoder.mlmodelc", "G2PDecoder.mlmodelc"]
    static let voicesDirectoryName = "voices"
    private static let chunkSize = 1_048_576

    static func rootFileNames(modelFileName: String) -> [String] {
        [modelFileName] + rootSupportFileNames
    }

    static func sha256Hex(ofFile url: URL) throws -> String {
        var hasher = SHA256()
        try update(&hasher, withFileAt: url)
        return hex(hasher.finalize())
    }

    static func byteCount(of url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let fileSize = values.fileSize else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Int64(fileSize)
    }

    static func runtimeContentSHA256(
        modelFileName: String,
        in modelDirectory: URL
    ) throws -> String {
        var hasher = SHA256()
        for file in try runtimeContentFiles(
            modelFileName: modelFileName,
            in: modelDirectory
        ) {
            hasher.update(data: Data(file.relativePath.utf8))
            hasher.update(data: Data([0]))
            try update(&hasher, withFileAt: file.url)
            hasher.update(data: Data([0]))
        }
        return hex(hasher.finalize())
    }

    static func runtimeContentFiles(
        modelFileName: String,
        in modelDirectory: URL
    ) throws -> [(relativePath: String, url: URL)] {
        let fileManager = FileManager.default
        var files: [(relativePath: String, url: URL)] = []
        for fileName in rootFileNames(modelFileName: modelFileName) {
            let url = modelDirectory.appendingPathComponent(fileName)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue
            else {
                throw CocoaError(.fileNoSuchFile)
            }
            files.append((fileName, url))
        }

        var subtreeFiles: [(relativePath: String, url: URL)] = []
        for directoryName in supportDirectoryNames {
            let directory = modelDirectory.appendingPathComponent(
                directoryName,
                isDirectory: true
            )
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  let enumerator = fileManager.enumerator(
                      at: directory,
                      includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
                  )
            else {
                throw CocoaError(.fileNoSuchFile)
            }

            var found = 0
            while let url = enumerator.nextObject() as? URL {
                let values = try url.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
                )
                if values.isSymbolicLink == true {
                    throw CocoaError(.fileReadCorruptFile)
                }
                guard values.isRegularFile == true else { continue }
                // Relative to the resolved directory path, so `/var` vs
                // `/private/var` cannot shift the prefix.
                let base = directory.resolvingSymlinksInPath().path
                let path = url.resolvingSymlinksInPath().path
                guard path.hasPrefix(base + "/") else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let relativePath = "\(directoryName)/" + String(path.dropFirst(base.count + 1))
                subtreeFiles.append((relativePath, url))
                found += 1
            }
            guard found > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        return files + subtreeFiles.sorted { $0.relativePath < $1.relativePath }
    }

    static func hasCompleteSupportFiles(in directory: URL) -> Bool {
        let fileManager = FileManager.default
        for fileName in rootSupportFileNames {
            let url = directory.appendingPathComponent(fileName)
            guard fileManager.fileExists(atPath: url.path),
                  ((try? byteCount(of: url)) ?? 0) > 0
            else {
                return false
            }
        }
        for directoryName in supportDirectoryNames {
            var isDirectory: ObjCBool = false
            let url = directory.appendingPathComponent(directoryName, isDirectory: true)
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else {
                return false
            }
        }
        let voices = directory.appendingPathComponent(voicesDirectoryName, isDirectory: true)
        let voiceFiles = (try? fileManager.contentsOfDirectory(atPath: voices.path)) ?? []
        return voiceFiles.contains { $0.hasSuffix(".bin") }
    }

    private static func update(_ hasher: inout SHA256, withFileAt url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while let data = try handle.read(upToCount: chunkSize), !data.isEmpty {
            hasher.update(data: data)
        }
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
