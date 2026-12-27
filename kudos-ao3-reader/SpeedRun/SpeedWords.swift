#if KUDOS_SPEED && os(iOS)
import Foundation

/// The same numbers on every run and every device (SplitMix64).
nonisolated struct SpeedRandom {
    private var state: UInt64
    /// Neighboring seeds must not give neighboring works the same words one place along.
    init(seed: UInt64) {
        state = seed &* 0xD6E8_FEB8_6659_FD93
        state = next() ^ seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func below(_ limit: Int) -> Int { Int(next() % UInt64(max(limit, 1))) }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    /// 0 is picked most, `limit - 1` least, the way a library has a few big fandoms and many small ones.
    mutating func skewed(_ limit: Int) -> Int {
        let unit = Double(below(1_000_000)) / 1_000_000
        return min(limit - 1, Int(pow(unit, 2.6) * Double(limit)))
    }
}

/// Invented names, titles and sentences. None of these fandoms, works or people exist.
nonisolated enum SpeedWords {
    private static let first = [
        "Amber", "Brass", "Cinder", "Distant", "Ember", "Fallow", "Gilded", "Hollow", "Ivory", "Juniper", "Kestrel",
        "Lantern", "Marrow", "Northern", "Opal", "Paper", "Quiet", "River", "Silver", "Tidal", "Umber", "Velvet",
        "Winter", "Yonder", "Zephyr"
    ]
    private static let second = [
        "Harbor", "Archive", "Beacon", "Circuit", "Dominion", "Expanse", "Frontier", "Garden", "Horizon", "Isle",
        "Junction", "Kingdom", "Ledger", "Meridian", "Nocturne", "Orchard", "Parade", "Quarry", "Republic", "Signal",
        "Tower", "Undertow", "Valley", "Wardens", "Academy", "Bridge", "Chronicle", "District", "Echo", "Foundry"
    ]
    private static let kinds = [
        "", " (TV)", " (Video Game)", " - All Media Types", " (Movies)", " (Anime & Manga)", " Series", " (Comics)"
    ]
    private static let given = [
        "Ada", "Bram", "Corin", "Delia", "Elio", "Farah", "Gideon", "Hana", "Ines", "Jonas", "Kaya", "Lior", "Mirela",
        "Niko", "Orla", "Pavel", "Quill", "Rosa", "Soren", "Tamsin", "Ulla", "Vidar", "Wren", "Ximena", "Yusuf"
    ]
    private static let family = [
        "Ashdown", "Bellweather", "Carrow", "Dunmore", "Eastlake", "Farrow", "Greaves", "Holloway", "Ironwood",
        "Jessop", "Kettering", "Lockhart", "Merriweather", "Norcross", "Oakes", "Pemberton", "Quince", "Ravenel",
        "Sutter", "Thorne"
    ]
    private static let tropes = [
        "Slow Burn", "Found Family", "Hurt/Comfort", "Alternate Universe - Coffee Shops", "Angst with a Happy Ending",
        "Enemies to Friends", "Mutual Pining", "Canon Divergence", "Fluff", "Case Fic", "Epistolary", "Time Travel",
        "Only One Bed", "Post-Canon", "Missing Scene", "Domestic", "Road Trips", "Letters", "Winter", "Sharing a Tent",
        "Friendship", "Pre-Canon", "Fix-It", "Kid Fic", "Banter"
    ]
    private static let clauses = [
        "the harbor lights go out one at a time", "nobody expected the letter to arrive twice",
        "a map drawn from memory leads the wrong way home", "the archivist keeps a list of everything borrowed",
        "it takes three winters to finish a sentence", "the radio only plays songs from next year",
        "two people argue about a lighthouse and mean something else", "the garden remembers who planted it",
        "someone has been answering the wrong telephone", "a city learns to sleep through the bells",
        "the last train is late on purpose", "she counts the stairs and gets a different number",
        "he returns the key to a door that was never locked", "they agree to be strangers until spring",
        "the river keeps what it is given", "every clock in the house is right about something"
    ]

    static func fandom(_ index: Int) -> String {
        let base = "\(first[index % first.count]) \(second[(index / first.count) % second.count])"
        let volume = index / (first.count * second.count)
        let number = volume == 0 ? "" : " \(volume + 1)"
        return base + number + kinds[(index * 7) % kinds.count]
    }

    static func person(_ index: Int) -> String {
        "\(given[index % given.count]) \(family[(index / given.count) % family.count])"
    }

    static func author(_ index: Int) -> String {
        "\(first[index % first.count].lowercased())_\(second[(index / 25) % second.count].lowercased())_\(index)"
    }

    static func trope(_ index: Int) -> String {
        let base = tropes[index % tropes.count]
        return index < tropes.count ? base : "\(base) in the \(second[(index / tropes.count) % second.count])"
    }

    static func title(_ random: inout SpeedRandom) -> String {
        let start = first[random.below(first.count)]
        let end = second[random.below(second.count)]
        switch random.below(4) {
        case 0: return "The \(start) \(end)"
        case 1: return "\(start) \(end), Late"
        case 2: return "What the \(end) Keeps"
        default: return "A \(start) Kind of \(end)"
        }
    }

    static func sentence(_ random: inout SpeedRandom) -> String {
        let one = clauses[random.below(clauses.count)]
        let two = clauses[random.below(clauses.count)]
        return "When \(one), \(person(random.below(500))) finds that \(two)."
    }

    static func summary(_ random: inout SpeedRandom, sentences: Int) -> String {
        (0..<sentences).map { _ in sentence(&random) }.joined(separator: " ")
    }
}
#endif
