import CoreGraphics
import Foundation

/// What a backup may carry as a custom font, and what happens to one it may not.
///
/// A font that breaks a rule is **left out and named to the reader**, on the way out and on
/// the way in (T-692). It used to reject the whole backup, so one font from a build that
/// checked nothing at install cost the reader their library. The limits themselves stand: a
/// font over them is never read into memory. An unsafe file name or two fonts under one name
/// is not a font the reader installed, and still rejects the file.
extension KudosBackupContents {
    /// Every condition a restore enforces on one custom font, in the one place installation,
    /// export and restore all ask.
    ///
    /// Returns nil when the font is fine, or a reader-facing reason when it is
    /// not. The aggregate cap belongs to the caller — it needs a running total.
    nonisolated static func fontRejectionReason(fileName: String, data: Data) -> String? {
        if let reason = fontRejectionReason(fileName: fileName, byteCount: data.count) { return reason }
        guard let provider = CGDataProvider(data: data as CFData), CGFont(provider) != nil else {
            return "The system can't read it as a font."
        }
        return nil
    }

    /// The rules that need no bytes, for a caller that must not read a font over the limit.
    nonisolated static func fontRejectionReason(fileName: String, byteCount: Int) -> String? {
        guard isSafeFileName(fileName),
              URL(fileURLWithPath: fileName).lastPathComponent == fileName
        else { return "Its file name can't be stored in a backup." }

        let ext = (fileName as NSString).pathExtension.lowercased()
        guard ["ttf", "otf"].contains(ext) else {
            return "Only TrueType (.ttf) and OpenType (.otf) fonts can be backed up."
        }
        guard byteCount <= maxFontEntryBytes else {
            return "It's bigger than the \(maxFontEntryBytes / (1024 * 1024)) MB "
                + "a backup can carry for one font."
        }
        return nil
    }

    /// One installed font, as an export sees it.
    nonisolated enum InstalledFont {
        /// No file on this device: there is nothing to leave out.
        case missing
        case usable(Data)
        /// The file is here and a restore would not take it.
        case unusable(String)
    }

    nonisolated static func installedFont(fileName: String, at url: URL) -> InstalledFont {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if let reason = fontRejectionReason(fileName: fileName, byteCount: size) { return .unusable(reason) }
        // M17 RESIDUAL: .mappedIfSafe can cause SIGBUS if the underlying file is truncated by another process while mapped.
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return .unusable("The file couldn't be read.")
        }
        if let reason = fontRejectionReason(fileName: fileName, data: data) { return .unusable(reason) }
        return .usable(data)
    }

    /// Whether this backup holds a file for the font, usable or not. Reads no font bytes.
    nonisolated func carriesFont(named fileName: String) -> Bool {
        guard Self.isSafeFileName(fileName) else { return false }
        if fontFiles[fileName] != nil || unusableFontFiles.contains(fileName) { return true }
        if zip?.uncompressedSize(named: "Fonts/\(fileName)") != nil { return true }
        guard let directoryURL else { return false }
        return FileManager.default.fileExists(
            atPath: directoryURL.appendingPathComponent("Fonts/\(fileName)").path
        )
    }

    /// The font's size as its container states it, for limits that apply before any bytes are
    /// read or extracted.
    nonisolated func declaredFontSize(of fileName: String) -> Int? {
        guard Self.isSafeFileName(fileName) else { return nil }
        if let data = fontFiles[fileName] { return data.count }
        if let size = zip?.uncompressedSize(named: "Fonts/\(fileName)") { return size }
        guard let file = directoryURL?.appendingPathComponent("Fonts/\(fileName)") else { return nil }
        return (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
    }

    /// Mirrors `KudosBackupOriginalFiles.exportWarning`.
    nonisolated static func fontExportWarning(for names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let subject = names.count == 1 ? "custom font" : "custom fonts"
        return "\(names.count.formatted()) \(subject) couldn't be included.\n"
            + names.map { "• \($0)" }.joined(separator: "\n")
    }

    /// Mirrors `KudosBackupRestoreSummary.originalRestoreWarning`.
    nonisolated static func fontRestoreWarning(for names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let subject = names.count == 1 ? "custom font" : "custom fonts"
        return "\(names.count.formatted()) \(subject) couldn't be restored: "
            + names.joined(separator: ", ") + "."
    }
}
