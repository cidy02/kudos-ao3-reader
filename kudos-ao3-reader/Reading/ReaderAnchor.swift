import Foundation

/// The name of a place inside a page: what follows the `#` in a link.
///
/// Readium goes to one by writing it between the quotes of a line of script, so a quote or a
/// backslash in it would end the string and run the rest. Works are written by strangers, and
/// that script isn't under the page's own policy. Only names that can't do it are followed.
nonisolated enum ReaderAnchor {
    static let maxLength = 512

    static func isPlain(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= maxLength else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            if scalar.isASCII { return plainASCII.contains(scalar) }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
                return false
            default:
                return true
            }
        }
    }

    /// No quote, backslash, angle bracket, percent sign, ampersand or control character.
    private static let plainASCII: Set<Unicode.Scalar> = Set(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -_.:~*()[]+,=@/!?$#^|".unicodeScalars
    )

    /// AO3's own names for a chapter's end notes ("endnotes" in a one-chapter work,
    /// "endnotes3" for chapter 3).
    static func isEndNote(_ name: String) -> Bool {
        name.hasPrefix("endnotes") && name.dropFirst("endnotes".count).allSatisfy { ("0"..."9").contains($0) }
    }
}
