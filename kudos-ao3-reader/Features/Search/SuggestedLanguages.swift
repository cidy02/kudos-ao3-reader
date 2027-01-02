import Foundation

/// The Language list's Suggested rows: the languages this device is set to that AO3
/// has, English, and the last three picked, six at most.
nonisolated enum SuggestedLanguages {
    typealias Language = AO3SearchFilters.Language

    static let storageKey = "search.recentLanguages"
    static let limit = 6
    static let recentLimit = 3

    static func rows(preferred: [String], recent stored: String) -> [Language] {
        let pinned = unique([Language(id: "en")] + recent(stored))
        let device = unique(preferred.compactMap(language(forDevice:)))
        // The device's languages give way first, so English and the last picks fit.
        let extras = device.filter { !pinned.contains($0) }.prefix(max(0, limit - pinned.count))
        return unique(device.filter { pinned.contains($0) || extras.contains($0) } + pinned)
    }

    static func recent(_ stored: String) -> [Language] {
        let known = knownIDs
        return Array(stored.split(separator: ",").map(String.init).filter(known.contains)
            .prefix(recentLimit)).map { Language(id: $0) }
    }

    /// The stored list once `language` is picked: newest first, no repeats.
    static func recording(_ language: Language, in stored: String) -> String {
        guard !language.id.isEmpty else { return stored }
        let ids = [language.id] + recent(stored).map(\.id).filter { $0 != language.id }
        return ids.prefix(recentLimit).joined(separator: ",")
    }

    /// AO3's language for a device identifier such as "pt-BR" or "zh-Hans-CN".
    static func language(forDevice identifier: String) -> Language? {
        let device = Locale.Language(identifier: identifier)
        guard let code = device.languageCode?.identifier else { return nil }
        let id: String
        if code == "pt" {
            // Apple's plain "pt" is Brazilian Portuguese.
            id = (device.region?.identifier ?? "BR") == "BR" ? "ptBR" : "ptPT"
        } else {
            id = aliases[code] ?? code
        }
        return knownIDs.contains(id) ? Language(id: id) : nil
    }

    private static var knownIDs: Set<String> {
        Set(Language.allCases.map(\.id).filter { !$0.isEmpty })
    }

    /// Where AO3's id is not the device's language code.
    private static let aliases = [
        "af": "afr", "am": "amh", "az": "azj", "bo": "bod", "bs": "bos", "fy": "fry", "ha": "hau",
        "ka": "kat", "kk": "kaz", "kl": "kal", "km": "khm", "kn": "kan", "ky": "kir", "mi": "mri",
        "mn": "mon", "nb": "no", "nn": "no", "sl": "slv", "su": "sun", "te": "tel", "ti": "tir",
        "tl": "fil", "tt": "tat", "ug": "uig", "ur": "urd"
    ]

    private static func unique(_ languages: [Language]) -> [Language] {
        var seen: Set<Language> = []
        return languages.filter { seen.insert($0).inserted }
    }
}
