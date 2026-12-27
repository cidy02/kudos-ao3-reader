import Foundation
import Observation

/// Adult ratings AO3's own work pages showed this session, by AO3 work id.
///
/// A listing or an update mail read before AO3 raised a rating still says the old one. A
/// download that reads the new rating writes it to the library record, but when that
/// download then fails, the record it made is dropped and the listing would show the work
/// again. `PrivacyGate` asks here too, so a work AO3 has rated up stays covered.
@MainActor
@Observable
final class AO3LearnedRatings {
    static let shared = AO3LearnedRatings()

    private var adultRatings: [Int: String] = [:]

    /// Only a rating read from a verified work page belongs here. A blank one says nothing.
    func note(_ rating: String, forWorkID id: Int) {
        guard !PrivacyGate.isBlankRating(rating) else { return }
        if MatureContentRating.isAdult(rating) {
            if adultRatings[id] != rating { adultRatings[id] = rating }
        } else if adultRatings[id] != nil {
            adultRatings[id] = nil
        }
    }

    func isAdult(_ id: Int) -> Bool { adultRatings[id] != nil }

    /// The rating a new library record should start with: `listed`, unless AO3 has since
    /// shown an adult one.
    func current(_ listed: String, forWorkID id: Int) -> String {
        guard let learned = adultRatings[id] else { return listed }
        return MatureContentRating.isAdult(listed) && !PrivacyGate.isBlankRating(listed) ? listed : learned
    }
}
