import Foundation

/// The language tag for a language as AO3 names it ("English", "Français", "中文-普通话 國語").
///
/// An EPUB carries its language as a tag. AO3's HTML download says `lang="en"` whatever
/// the work is in, so an HTML copy's comes from the work's own AO3 language, or a French
/// work would be read aloud by an English voice.
nonisolated enum WorkLanguageCode {
    /// Nil when the name isn't a language this device knows.
    static func code(forAO3Name name: String) -> String? {
        let wanted = folded(name)
        guard !wanted.isEmpty else { return nil }
        if let special = special.first(where: { wanted.contains(folded($0.name)) }) { return special.code }
        if let exact = codesByName[wanted] { return exact }
        // "Português brasileiro": the language, then which kind of it.
        guard let first = wanted.split(separator: " ").first else { return nil }
        return codesByName[String(first)]
    }

    /// Names that say more than the system's own do. The longer Chinese name comes first.
    private static let special: [(name: String, code: String)] = [
        ("portugues brasileiro", "pt-BR"),
        ("粵語", "zh-HK"),
        ("中文", "zh"),
        ("bahasa indonesia", "id"),
        ("bahasa malaysia", "ms"),
        ("ภาษาไทย", "th"),
        ("қазақша", "kk"),
        ("မြန်မာဘာသာ", "my"),
        ("wikang filipino", "fil"),
        ("lingua latina", "la"),
        ("plattdüütsch", "nds")
    ]

    /// Every language under its own name for itself, and under its English name where
    /// that is free.
    private static let codesByName: [String: String] = {
        let codes = Set(Locale.availableIdentifiers.compactMap {
            Locale(identifier: $0).language.languageCode?.identifier
        }).sorted()
        var names: [String: String] = [:]
        for code in codes {
            guard let own = Locale(identifier: code).localizedString(forLanguageCode: code) else { continue }
            let key = folded(own)
            if names[key] == nil { names[key] = code }
        }
        let english = Locale(identifier: "en")
        for code in codes {
            guard let name = english.localizedString(forLanguageCode: code) else { continue }
            let key = folded(name)
            if names[key] == nil { names[key] = code }
        }
        return names
    }()

    private static func folded(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
            .lowercased()
    }
}
