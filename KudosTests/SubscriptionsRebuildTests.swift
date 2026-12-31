import Foundation
import SwiftData
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Kudos

/// T-597: Subscriptions rebuilt to the Subs boards. What each row says has to be
/// true: where the reader is, what is new, and colours that stay legible.
@Suite(.serialized)
@MainActor
struct SubscriptionsRebuildTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func facts(
        read: Double?, known: Int = 0, started: Bool = true, finished: Bool = false
    ) -> SubscriptionLibraryFacts {
        SubscriptionLibraryFacts(hasStarted: started, isFinished: finished, readFraction: read, knownChapters: known)
    }

    private func update(_ source: SubscriptionUpdate.Source, _ id: UInt64 = 1) -> SubscriptionUpdate {
        SubscriptionUpdate(
            uid: UInt32(id), workID: id, chapterID: nil, chapterNumber: 3, isNewWork: false,
            isContested: false, isAnchoredToWork: true, workTitle: "Paper Boats", author: "wrenfield",
            at: now, source: source
        )
    }

    // MARK: - The gutter and the line

    /// Reviews 1–4: the rows say only what is recorded.
    @Test func gutterClaimsOnlyWhatIsRecorded() {
        #expect(facts(read: 0.74).gutter(posted: 20) == "74%")
        // Started, but only an older chapter-level position survives.
        #expect(facts(read: nil).gutter(posted: 20) == "—")
        #expect(facts(read: 0, started: false).gutter(posted: 11) == "0/11")
        #expect(facts(read: 0, started: false).gutter(posted: nil) == "—")
        #expect(facts(read: 1, finished: true).gutter(posted: 8) == "✓")
        #expect(facts(read: 0.4).railProgress == 0.4)
        #expect(facts(read: nil).railProgress == 0)
    }

    @Test func theReadingLineClaimsOnlyWhatTheCopyKnows() {
        #expect(WaitingRowBoardCopy.readingLine(library: nil, posted: 20) == nil)
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0, started: false), posted: 11)
            == "Not started · 11 posted")
        // New chapters as Home counts them: AO3's count past the one already shown.
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0.8, known: 16), posted: 20) == "4 new chapters")
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0.8, known: 19), posted: 20) == "1 new chapter")
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0.1, known: 20), posted: 20) == nil)
        // Never baselined, or no AO3 count: nothing to say.
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0.5), posted: 9) == nil)
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0.5, known: 3), posted: nil) == nil)
    }

    @Test func spokenChaptersSayNothingAboutTheReaderWithoutACopy() {
        #expect(SubscriptionLibraryFacts.spokenChapters(library: nil, posted: 16) == "16 chapters posted")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: nil, posted: nil) == "Chapters not known")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(read: 0, started: false), posted: 3)
            == "Not started, 3 chapters posted")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(read: 0.58), posted: 20)
            == "58% read, 20 chapters posted")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(read: nil), posted: nil) == "Started")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(read: 1, finished: true), posted: 8)
            == "Finished, 8 chapters posted")
    }

    /// Review 3: a check reads only a count; the new chapter need not be the last.
    @Test func aCheckedWorksMarkerNeverNamesAChapter() {
        let copy = facts(read: 1, known: 3)
        #expect(WaitingRowBoardCopy.scanBadge(posted: 4, library: copy) == "+1 · 4 posted")
        #expect(WaitingRowBoardCopy.scanBadge(posted: 16, library: nil) == "16 posted")
        #expect(WaitingRowBoardCopy.scanBadge(posted: 3, library: copy) == "3 posted")
    }

    /// Review: Hide judges a row by the saved copy's rating when it shows the copy's symbols.
    @Test func privacyUsesTheSavedCopysRating() {
        var copy = facts(read: 0.1)
        copy.rating = "Explicit"
        let mail = SubscriptionUpdate(
            uid: 9, workID: 9, chapterID: nil, chapterNumber: nil, isNewWork: true, isContested: false,
            isAnchoredToWork: true, workTitle: "T", author: "a", at: now, source: .work, rating: "General Audiences"
        )
        #expect(WaitingRow.privacyRating(mail, library: copy) == "Explicit")
        #expect(WaitingRow.privacyRating(mail, library: nil) == "General Audiences")
        // Review 2: the other way round too — an Explicit mail beats a General copy.
        let explicitMail = SubscriptionUpdate(
            uid: 10, workID: 9, chapterID: nil, chapterNumber: nil, isNewWork: true, isContested: false,
            isAnchoredToWork: true, workTitle: "T", author: "a", at: now, source: .work, rating: "Explicit"
        )
        var general = copy
        general.rating = "General Audiences"
        #expect(WaitingRow.privacyRating(explicitMail, library: general) == "Explicit")
        general.rating = ""
        #expect(WaitingRow.privacyRating(mail, library: general) == "General Audiences")
        // Review 3: a copy's General never clears an update that carries no rating (a scan).
        let scan = SubscriptionUpdate(
            uid: 11, workID: 9, chapterID: nil, chapterNumber: 2, isNewWork: false, isContested: false,
            isAnchoredToWork: true, workTitle: "T", author: "a", at: now, source: .work
        )
        general.rating = "General Audiences"
        #expect(WaitingRow.privacyRating(scan, library: general) == nil)
    }

    @Test func waitingOpensTheSubscriptionSource() throws {
        let gate = PrivacyGate()
        func destination(_ source: SubscriptionUpdate.Source) -> WaitingRow.Destination? {
            WaitingRow.destination(for: update(source, 701), library: nil, gate: gate, enabled: false, mode: .obscure)
        }

        guard case let .work(work) = try #require(destination(.work)),
              case let .series(series) = try #require(destination(.series("Series #84"))),
              case let .author(author) = try #require(destination(.author("source_account")))
        else {
            Issue.record("Waiting should open the subscribed work, series, or author.")
            return
        }
        #expect(work.workURL.path == "/works/701")
        #expect(series.url.path == "/series/84")
        #expect(author.username == "source_account")
        #expect(author.pseud == nil)
        #expect(destination(.unknown) == nil)
        #expect(destination(.series("Unverified series name")) == nil)
    }

    @Test func waitingDestinationsRespectPrivacyForEverySource() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "requireBiometricToReveal")
        defaults.set(false, forKey: "requireBiometricToReveal")
        defer { defaults.set(previous, forKey: "requireBiometricToReveal") }

        let gate = PrivacyGate()
        let tag = SubscriptionUpdate.FollowedTagUpdateSource(
            tagID: 19, name: "Persuasion", category: "Fandom", tagURLString: nil,
            count: 1, isBusy: false, showOnHome: true
        )
        let sources: [SubscriptionUpdate.Source] = [.work, .series("Series #84"), .author("source_account"), .tag(tag)]
        let ratings: [String?] = [nil, "Explicit", "General Audiences"]
        for source in sources {
            for rating in ratings {
                let row = SubscriptionUpdate(
                    uid: 1, workID: 701, chapterID: nil, chapterNumber: nil, isNewWork: true,
                    isContested: false, isAnchoredToWork: source == .work, workTitle: "A work",
                    author: "Pseud", at: now, source: source, rating: rating
                )
                for mode in MaturePrivacyMode.allCases {
                    let target = WaitingRow.destination(for: row, library: nil, gate: gate, enabled: true, mode: mode)
                    #expect((target != nil) == (rating == "General Audiences"))
                }
                gate.reveal(remoteID: 701)
                #expect(WaitingRow.destination(for: row, library: nil, gate: gate, enabled: true, mode: .obscure) != nil)
                gate.clearReveals()
            }
        }
    }

    @Test func followingOnlyOpensWorksThatAreVisibleAndStillOnAO3() {
        let gate = PrivacyGate()
        let sparse = AO3WorkSummary.subscription(id: 701, title: "A work", authors: ["Pseud"])
        var rated = sparse
        rated.rating = "Teen And Up Audiences"
        var adultCopy = facts(read: 0.3)
        adultCopy.rating = "Explicit"

        for mode in MaturePrivacyMode.allCases {
            func destination(
                _ work: AO3WorkSummary, library: SubscriptionLibraryFacts? = nil, deleted: Bool = false
            ) -> AO3WorkSummary? {
                FollowingListView.workDestination(
                    for: work, library: library, isDeleted: deleted, gate: gate, enabled: true, mode: mode
                )
            }
            #expect(destination(rated) == rated)
            #expect(destination(sparse) == nil)
            #expect(destination(rated, library: adultCopy) == nil)
            #expect(destination(rated, deleted: true) == nil)
        }
    }

    // MARK: - Following's wording

    @Test func aFollowGoesQuietOnlyAfterAYearOfAO3sOwnDate() {
        let calendar = Calendar(identifier: .gregorian)
        let elevenMonths = calendar.date(byAdding: .month, value: -11, to: now)
        let twoYears = calendar.date(byAdding: .year, value: -2, to: now)
        #expect(FollowingBoardCopy.dormantLine(updatedAt: nil, now: now, calendar: calendar) == nil)
        #expect(FollowingBoardCopy.dormantLine(updatedAt: elevenMonths, now: now, calendar: calendar) == nil)
        #expect(FollowingBoardCopy.dormantLine(updatedAt: twoYears, now: now, calendar: calendar)
            == "AO3's last update: 2 years ago")
    }

    @Test func aFinishedRowSaysWhatTheReaderDid() {
        #expect(FollowingBoardCopy.finishedLine(author: "saltwindow", library: facts(read: 1, finished: true))
            == "saltwindow · you finished it")
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: facts(read: 0, started: false))
            == "Avery · complete, never opened")
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: facts(read: 0.4))
            == "Avery · complete · 40% read")
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: facts(read: nil))
            == "Avery · complete · started")
        // Without a copy, nothing is claimed about the reader.
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: nil) == "Avery · complete")
        #expect(FollowingBoardCopy.finishedLine(author: "", library: nil) == "Complete")
    }

    @Test func theFinishedNoteKeepsItsSentence() {
        #expect(FollowingBoardCopy.cannotNotifySentence(finished: 4, deleted: 1)
            == "4 works reached 100% complete and 1 was deleted from AO3. None of them can notify you again.")
        #expect(FollowingBoardCopy.cannotNotifySentence(finished: 1, deleted: 0)
            == "1 work reached 100% complete. It can't notify you again.")
    }

    // MARK: - The mix bar

    @Test func theMixCountsKindsInTheBoardsOrder() {
        let updates = [update(.tag(.init(
            tagID: 1, name: "Persuasion", category: "fandom", tagURLString: nil,
            count: 2, isBusy: false, showOnHome: true
        )), 1), update(.work, 2), update(.author("fog"), 3), update(.work, 4)]
        let mix = SubscriptionMix.counts(updates)
        #expect(mix.map(\.kind) == [.work, .author, .tag])
        #expect(mix.map(\.count) == [2, 1, 1])
        #expect(SubscriptionMix.spokenLabel(mix) == "What is waiting: 2 works, 1 author, 1 tag.")
        #expect(SubscriptionKind.series.counted(3) == "3 series")
    }

    // MARK: - Colour

    @Test func everyKindReadsAtFourAndAHalfOnEveryPage() {
        for theme in ReaderTheme.allCases {
            let page = theme.contentBackdrop
            for kind in SubscriptionKind.allCases where kind != .work {
                let ink = kind.ink(accentInk: .red, on: page)
                #expect(ink.contrastRatio(on: page) >= 4.5, "\(kind) on \(theme)")
            }
        }
    }

    /// `readable(on:)` lifts toward white, which turned the amber line white on the
    /// Light page (seen on the simulator).
    @Test func theAmberAndGreenStayVisibleOnEveryPage() {
        for theme in ReaderTheme.allCases {
            let page = theme.contentBackdrop
            for colour in [FollowingBoardCopy.dormantInk, AO3TagPalette.general] {
                #expect(colour.legible(on: page).contrastRatio(on: page) >= 4.5, "\(theme)")
            }
        }
        #expect(FollowingBoardCopy.dormantInk.legible(on: .white).relativeLuminance < 0.3)
    }

    /// Review 5: only a saved copy's adult rating may hide or blur a row with none of its own.
    @Test func onlyAnAdultCopyRatingCounts() {
        var copy = facts(read: 0.2)
        copy.rating = "Mature"
        #expect(WaitingListView.adultRating(copy) == "Mature")
        copy.rating = "General Audiences"
        #expect(WaitingListView.adultRating(copy) == nil)
        copy.rating = ""
        #expect(WaitingListView.adultRating(copy) == nil)
        #expect(WaitingListView.adultRating(nil) == nil)
    }

    @Test func aWorkTakesTheAppsOwnAccentHeldToTheSameLine() {
        let accent = Color(red: 0.2, green: 0.4, blue: 0.6)
        #expect(SubscriptionKind.work.ink(accentInk: accent, on: .white) == accent)
        // Review: a custom white accent must not vanish on the Light page.
        #expect(SubscriptionKind.work.ink(accentInk: .white, on: .white).contrastRatio(on: .white) >= 4.5)
    }

    // MARK: - T-651: cross-row work privacy

    private func mailUpdate(
        uid: UInt32,
        workID: UInt64,
        rating: String?,
        at date: Date,
        title: String = "Salt",
        source: SubscriptionUpdate.Source = .work
    ) -> SubscriptionUpdate {
        SubscriptionUpdate(
            uid: uid, workID: workID, chapterID: nil, chapterNumber: 2, isNewWork: false,
            isContested: false, isAnchoredToWork: source == .work, workTitle: title,
            author: "ada", at: date, source: source, rating: rating
        )
    }

    /// T-651: an older General mail row and a newer Explicit mail row for the same work
    /// must both be covered in Waiting (Hide and Blur) and blocked from navigation; same
    /// when the order is reversed.
    @Test func oneAdultUpdateCoversEveryRowOfThatWorkInEitherOrder() throws {
        let defaults = UserDefaults.standard
        let previousBiometric = defaults.object(forKey: "requireBiometricToReveal")
        defaults.set(false, forKey: "requireBiometricToReveal")
        defer { defaults.set(previousBiometric, forKey: "requireBiometricToReveal") }

        let older = now.addingTimeInterval(-3_600)
        let newer = now
        let cases: [(SubscriptionUpdate, SubscriptionUpdate)] = [
            // Older General + newer Explicit (author raised rating).
            (
                mailUpdate(uid: 1, workID: 55, rating: "General Audiences", at: older, title: "Older General"),
                mailUpdate(uid: 2, workID: 55, rating: "Explicit", at: newer, title: "Newer Explicit")
            ),
            // Reversed timestamps + order: older Explicit + newer General must still cover both.
            (
                mailUpdate(uid: 3, workID: 56, rating: "Explicit", at: older, title: "Older Explicit"),
                mailUpdate(uid: 4, workID: 56, rating: "General Audiences", at: newer, title: "Newer General")
            )
        ]

        let gate = PrivacyGate()
        for (first, second) in cases {
            for ordered in [[first, second], [second, first]] {
                let adultMap = WaitingRow.adultRatingsByWork(in: ordered)
                #expect(adultMap[first.workID] == "Explicit")
                for row in ordered {
                    let rating = WaitingRow.privacyRating(row, library: nil, adultRatingsByWork: adultMap)
                    #expect(rating == "Explicit")
                    #expect(gate.isBlurred(
                        remoteID: Int(row.workID), rating: rating, enabled: true, mode: .obscure
                    ))
                    #expect(gate.isHidden(
                        remoteID: Int(row.workID), rating: rating, enabled: true, mode: .hide
                    ))
                    #expect(WaitingRow.destination(
                        for: row, library: nil, adultRatingsByWork: adultMap,
                        gate: gate, enabled: true, mode: .obscure
                    ) == nil)
                }
                let hidden = WaitingListView.visibleUpdates(
                    from: ordered, library: [:], gate: gate, enabled: true, mode: .hide
                )
                #expect(hidden.updates.isEmpty)
                #expect(hidden.adultRatingsByWork[first.workID] == "Explicit")

                let blurred = WaitingListView.visibleUpdates(
                    from: ordered, library: [:], gate: gate, enabled: true, mode: .obscure
                )
                #expect(blurred.updates.count == 2)
                #expect(blurred.adultRatingsByWork[first.workID] == "Explicit")
            }
        }

        // Strictest adult rating wins regardless of order, and survives into the revealed destination.
        let mature = mailUpdate(uid: 5, workID: 57, rating: "Mature", at: older)
        let explicit = mailUpdate(uid: 6, workID: 57, rating: "Explicit", at: newer)
        let general = mailUpdate(uid: 7, workID: 57, rating: "General Audiences", at: older - 60)
        #expect(WaitingRow.adultRatingsByWork(in: [mature, explicit])[57] == "Explicit")
        #expect(WaitingRow.adultRatingsByWork(in: [explicit, mature])[57] == "Explicit")

        let adultMap = WaitingRow.adultRatingsByWork(in: [general, explicit])
        gate.reveal(remoteID: 57)
        defer { gate.clearReveals() }
        let dest = try #require(WaitingRow.destination(
            for: general, library: nil, adultRatingsByWork: adultMap,
            gate: gate, enabled: true, mode: .obscure
        ))
        guard case let .work(summary) = dest else {
            Issue.record("Expected work destination after reveal")
            return
        }
        #expect(summary.rating == "Explicit")
    }

    /// T-651: tag rows stand for a batch, so an Explicit tag row never covers another work's
    /// row (or even a work row with the same workID), while staying covered itself.
    /// General on a sibling row never uncovers a nil/blank row.
    @Test func tagRowsNeverBleedAndGeneralNeverUncoversUnrated() {
        let tag = SubscriptionUpdate.FollowedTagUpdateSource(
            tagID: 12, name: "Fluff", category: "Freeform", tagURLString: nil,
            count: 6, isBusy: false, showOnHome: true
        )
        let explicitTag = mailUpdate(uid: 10, workID: 80, rating: "Explicit", at: now, source: .tag(tag))
        let otherWorkGeneral = mailUpdate(uid: 11, workID: 81, rating: "General Audiences", at: now)
        let sameIDWorkGeneral = mailUpdate(uid: 12, workID: 80, rating: "General Audiences", at: now)
        let authorGeneral = mailUpdate(
            uid: 13, workID: 90, rating: "General Audiences", at: now - 60, source: .author("ada")
        )
        let workExplicit = mailUpdate(uid: 14, workID: 90, rating: "Explicit", at: now, source: .work)
        let unratedSibling = mailUpdate(uid: 15, workID: 91, rating: nil, at: now)
        let blankSibling = mailUpdate(uid: 16, workID: 91, rating: "   ", at: now - 30)
        let generalSibling = mailUpdate(uid: 17, workID: 91, rating: "General Audiences", at: now - 60)
        let zeroExplicit = mailUpdate(uid: 18, workID: 0, rating: "Explicit", at: now, source: .unknown)
        let zeroGeneral = mailUpdate(uid: 19, workID: 0, rating: "General Audiences", at: now, source: .unknown)

        let all = [
            explicitTag, otherWorkGeneral, sameIDWorkGeneral,
            authorGeneral, workExplicit,
            unratedSibling, blankSibling, generalSibling,
            zeroExplicit, zeroGeneral
        ]
        let gate = PrivacyGate()
        let adultMap = WaitingRow.adultRatingsByWork(in: all)

        // Tag row did not populate adultMap; work 80 and work 81 stay General, while tag row covers itself.
        #expect(adultMap[80] == nil)
        #expect(adultMap[81] == nil)
        #expect(WaitingRow.privacyRating(otherWorkGeneral, library: nil, adultRatingsByWork: adultMap)
            == "General Audiences")
        #expect(WaitingRow.privacyRating(sameIDWorkGeneral, library: nil, adultRatingsByWork: adultMap)
            == "General Audiences")
        #expect(WaitingRow.privacyRating(explicitTag, library: nil, adultRatingsByWork: adultMap) == "Explicit")
        #expect(gate.isHidden(
            remoteID: Int(explicitTag.workID),
            rating: WaitingRow.privacyRating(explicitTag, library: nil, adultRatingsByWork: adultMap),
            enabled: true, mode: .hide
        ))

        // Non-tag author + work rows for work 90 share the Explicit cover.
        #expect(WaitingRow.privacyRating(authorGeneral, library: nil, adultRatingsByWork: adultMap) == "Explicit")

        // General on work 91 never uncovers nil or blank rows of work 91.
        let unratedRating = WaitingRow.privacyRating(unratedSibling, library: nil, adultRatingsByWork: adultMap)
        let blankRating = WaitingRow.privacyRating(blankSibling, library: nil, adultRatingsByWork: adultMap)
        #expect(unratedRating == nil)
        #expect(gate.isBlurred(remoteID: 91, rating: unratedRating, enabled: true, mode: .obscure))
        #expect(gate.isBlurred(remoteID: 91, rating: unratedRating, enabled: true, mode: .hide))
        #expect(gate.isBlurred(remoteID: 91, rating: blankRating, enabled: true, mode: .obscure))
        #expect(gate.isBlurred(remoteID: 91, rating: blankRating, enabled: true, mode: .hide))

        // Zero workID never bleeds across unrelated unknown rows.
        #expect(adultMap[0] == nil)
        #expect(WaitingRow.privacyRating(zeroGeneral, library: nil, adultRatingsByWork: adultMap)
            == "General Audiences")
        #expect(WaitingRow.privacyRating(zeroExplicit, library: nil, adultRatingsByWork: adultMap) == "Explicit")
    }

    /// The library knows the work as Explicit, and an older row from its author's (or a
    /// tag's) updates still says Teen: the row is covered, whoever named the work, with a
    /// copy on this device or without.
    @Test func aRowNobodyPinnedIsCoveredByTheLibrarysRating() {
        let work = SavedWork(title: "Salt", author: "ada", sourceURL: "https://archiveofourown.org/works/130")
        work.ao3WorkID = 130
        work.rating = "Explicit"
        work.hasEPUB = false
        let tag = SubscriptionUpdate.FollowedTagUpdateSource(
            tagID: 5, name: "Angst", category: nil, tagURLString: nil,
            count: 1, isBusy: false, showOnHome: true
        )
        let row = mailUpdate(uid: 31, workID: 130, rating: "Teen And Up Audiences", at: now, source: .tag(tag))
        #expect(WaitingListView.libraryID(row) == nil)
        let gate = PrivacyGate()
        for hasCopy in [false, true] {
            work.hasEPUB = hasCopy
            let library = SubscriptionLibraryFacts.index(
                [work], ids: Set([row].compactMap(WaitingListView.privacyID))
            )
            for visible in [
                WaitingListView.visibleUpdates(from: [row], library: library, gate: gate, enabled: true, mode: .hide),
                HomeView.visibleSubscriptionUpdates(
                    from: [row], library: library, gate: gate, enabled: true, mode: .hide
                )
            ] {
                #expect(visible.updates.isEmpty)
                let rating = WaitingRow.privacyRating(
                    row, library: nil, adultRatingsByWork: visible.adultRatingsByWork
                )
                #expect(gate.isBlurred(remoteID: 130, rating: rating, enabled: true, mode: .obscure))
            }
        }
    }

    /// T-651: Home's Subscriptions section applies the exact same cross-row rule as Waiting.
    @Test func homeSubscriptionsSectionAppliesSameCrossRowWorkPrivacy() {
        let olderGeneral = mailUpdate(uid: 21, workID: 120, rating: "General Audiences", at: now - 3_600)
        let newerExplicit = mailUpdate(uid: 22, workID: 120, rating: "Explicit", at: now)
        let safeOther = mailUpdate(uid: 23, workID: 121, rating: "General Audiences", at: now - 1_800)
        let tag = SubscriptionUpdate.FollowedTagUpdateSource(
            tagID: 4, name: "Angst", category: nil, tagURLString: nil,
            count: 3, isBusy: false, showOnHome: true
        )
        let explicitTag = mailUpdate(uid: 24, workID: 121, rating: "Explicit", at: now - 600, source: .tag(tag))

        let gate = PrivacyGate()
        let candidates = [olderGeneral, newerExplicit, safeOther, explicitTag]

        // Hide mode omits both rows of work 120 and the Explicit tag row, while keeping work 121.
        let hidden = HomeView.visibleSubscriptionUpdates(
            from: candidates, library: [:], gate: gate, enabled: true, mode: .hide
        )
        #expect(hidden.updates.map(\.uid) == [23])
        #expect(hidden.adultRatingsByWork[120] == "Explicit")
        #expect(hidden.adultRatingsByWork[121] == nil)

        // Blur mode keeps the rows sorted newest-first and hands WaitingRow the work-level adult map.
        let blurred = HomeView.visibleSubscriptionUpdates(
            from: candidates, library: [:], gate: gate, enabled: true, mode: .obscure
        )
        #expect(blurred.updates.map(\.uid) == [22, 24, 23, 21])
        #expect(blurred.adultRatingsByWork[120] == "Explicit")
        let olderRating = WaitingRow.privacyRating(
            olderGeneral, library: nil, adultRatingsByWork: blurred.adultRatingsByWork
        )
        #expect(gate.isBlurred(remoteID: 120, rating: olderRating, enabled: true, mode: .obscure))
    }

    #if os(iOS)
    /// T-651: end-to-end view wiring — hosting WaitingListView with an older General row
    /// and a newer Explicit row for the same work conceals both rows in Blur mode.
    @Test func hostedWaitingListConcealsOlderGeneralRowBesideNewerExplicitRow() async throws {
        let defaults = UserDefaults.standard
        let previousHide = defaults.object(forKey: "hideMatureContent")
        let previousMode = defaults.object(forKey: "matureContentMode")
        defaults.set(true, forKey: "hideMatureContent")
        defaults.set(MaturePrivacyMode.obscure.rawValue, forKey: "matureContentMode")
        defer {
            defaults.set(previousHide, forKey: "hideMatureContent")
            defaults.set(previousMode, forKey: "matureContentMode")
        }

        let olderTitle = "SentinelGeneralTitleT651"
        let newerTitle = "SentinelExplicitTitleT651"
        let updates = [
            mailUpdate(uid: 31, workID: 505, rating: "General Audiences", at: now - 3_600, title: olderTitle),
            mailUpdate(uid: 32, workID: 505, rating: "Explicit", at: now, title: newerTitle)
        ]

        let container = try ModelContainer(
            for: SavedWork.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let root = NavigationStack {
            WaitingListView(updates: updates)
        }
        .environment(PrivacyGate())
        .environment(ThemeManager())
        .modelContainer(container)

        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let host = UIHostingController(rootView: root)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        window.layoutIfNeeded()
        for _ in 0 ..< 4 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(120))
        window.layoutIfNeeded()

        var labels: [String] = []
        var visited = Set<ObjectIdentifier>()
        func collect(_ object: NSObject) {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return }
            if let view = object as? UIView, view.isHidden || view.alpha == 0 { return }
            if let label = object.accessibilityLabel, !label.isEmpty {
                labels.append(label)
            }
            guard !object.isAccessibilityElement else { return }
            if let children = object.accessibilityElements as? [NSObject], !children.isEmpty {
                children.forEach(collect)
                return
            }
            let count = object.accessibilityElementCount()
            if count > 0, count != NSNotFound {
                for index in 0 ..< count {
                    if let child = object.accessibilityElement(at: index) as? NSObject {
                        collect(child)
                    }
                }
            }
            if let view = object as? UIView {
                view.subviews.forEach(collect)
            }
        }
        collect(window)

        let hiddenCount = labels.filter { $0 == "Hidden mature work" }.count
        #expect(hiddenCount >= 2, "Expected both rows of work 505 to be concealed, saw labels: \(labels)")
        #expect(!labels.contains { $0.contains(olderTitle) }, "Older General row title leaked: \(labels)")
        #expect(!labels.contains { $0.contains(newerTitle) }, "Newer Explicit row title leaked: \(labels)")
    }

    // MARK: - T-635: hosted view wiring & T-651 destination relock

    #if DEBUG
    /// T-635 (3): SubscriptionsView's More menu shows "Manage on AO3" only while signed in
    /// and routes taps through `AppRouter.open`.
    @Test func hostedSubscriptionsMenuWiresManageOnAO3WhenSignedIn() async throws {
        let signedOutFixture = try ConcealedWorkSweepFixture(screen: .waiting)
        defer { signedOutFixture.cleanUp() }
        let signedOutMenus = SweepMenuItems()
        let signedOutRoot = signedOutFixture.root(hosting: VStack(spacing: 0) {
            NavigationStack { SubscriptionsView() }
                .environment(\.observeToolbarMenu) { signedOutMenus.observe($0) }
            SweepMenuShelf(menus: signedOutMenus)
        })
        let signedOutHost = try SweepWindow(root: signedOutRoot)
        defer { signedOutHost.close() }

        for _ in 0..<12 where signedOutMenus.items(of: "More") == nil {
            try await Task.sleep(for: .milliseconds(40))
        }
        let signedOutItems = try #require(signedOutMenus.items(of: "More"))
        signedOutMenus.hosted = try #require(AnyView(_fromValue: signedOutItems))
        let signedOutSurface = try await signedOutHost.read(until: "Update sources", attempts: 12)
        #expect(signedOutSurface.contains("Update sources"))
        #expect(!signedOutSurface.contains("Manage on AO3"))
        signedOutMenus.hosted = nil
        signedOutHost.close()

        let signedInFixture = try ConcealedWorkSweepFixture(screen: .waiting)
        defer { signedInFixture.cleanUp() }
        await signedInFixture.auth.login(username: "privacy-sweep-fixture", password: "fixture")
        try #require(signedInFixture.auth.isLoggedIn)

        let signedInMenus = SweepMenuItems()
        let signedInRoot = signedInFixture.root(hosting: VStack(spacing: 0) {
            NavigationStack { SubscriptionsView() }
                .environment(\.observeToolbarMenu) { signedInMenus.observe($0) }
            SweepMenuShelf(menus: signedInMenus)
        })
        let signedInHost = try SweepWindow(root: signedInRoot)
        defer { signedInHost.close() }

        try await signedInHost.press(
            "Manage on AO3",
            amongItems: { signedInMenus.items(of: "More") },
            of: signedInMenus
        )
        #expect(signedInFixture.router.isPresentingWebBrowser)
        #expect(
            signedInFixture.router.pendingURL
                == URL(string: "https://archiveofourown.org/users/privacy-sweep-fixture/subscriptions")
        )
    }
    #endif

    /// T-635 (3): Following › Works renders "Load more works" only when `worksHasMore` is true,
    /// does not invoke paging on appear, and fires `onLoadMoreWorks` when tapped.
    @Test func hostedFollowingLoadMoreWorksButtonCallsActionOnlyOnTap() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .following)
        defer { fixture.cleanUp() }
        var safeWork = AO3WorkSummary.subscription(id: 7401, title: "Safe Followed Work", authors: ["saltwindow"])
        safeWork.rating = "General Audiences"

        var calls = 0
        let withMore = NavigationStack {
            FollowingListView(
                works: [safeWork],
                scope: .works,
                unfollowed: .constant([]),
                worksHasMore: true,
                isLoadingMoreWorks: false,
                onLoadMoreWorks: { calls += 1 }
            )
        }
        let host = try SweepWindow(root: fixture.root(hosting: withMore))
        defer { host.close() }

        let loaded = try await host.read(until: "Load more works", alsoContaining: safeWork.title, attempts: 12)
        #expect(loaded.contains("Load more works"))
        #expect(calls == 0)

        let tapped = try await host.activate("Load more works")
        #expect(tapped)
        #expect(calls == 1)
        host.close()

        let withoutMore = NavigationStack {
            FollowingListView(
                works: [safeWork],
                scope: .works,
                unfollowed: .constant([]),
                worksHasMore: false,
                isLoadingMoreWorks: false,
                onLoadMoreWorks: { calls += 1 }
            )
        }
        let endHost = try SweepWindow(root: fixture.root(hosting: withoutMore))
        defer { endHost.close() }
        let endSurface = try await endHost.read(until: safeWork.title, attempts: 12)
        #expect(endSurface.contains(safeWork.title))
        #expect(!endSurface.contains("Load more works"))
        #expect(calls == 1)
    }

    /// T-635 (3): a covered Waiting row and covered Following rows (Still going and Finished)
    /// carry no navigation link or unfollow button until revealed.
    @Test func hostedCoveredWaitingAndFollowingRowsCarryNoLink() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .waiting)
        defer { fixture.cleanUp() }

        let waitingPath = SubscriptionsTestPathBox()
        let waitingView = SubscriptionsTestPathHost(box: waitingPath) {
            WaitingListView(updates: [fixture.update])
        }
        let waitingHost = try SweepWindow(root: fixture.root(hosting: waitingView))
        defer { waitingHost.close() }

        let coveredWaiting = try await waitingHost.read(until: "Hidden mature work", attempts: 12)
        #expect(Set(coveredWaiting.buttons.keys) == ["Hidden mature work"])
        #expect(waitingPath.path.isEmpty)

        // Activating the cover only reveals the row; it must not push Work Detail.
        let revealed = try await waitingHost.activate("Hidden mature work")
        #expect(revealed)
        let revealedWaiting = try await waitingHost.read(until: ConcealedWorkSweepFixture.title, attempts: 12)
        #expect(revealedWaiting.contains(ConcealedWorkSweepFixture.title))
        #expect(waitingPath.path.isEmpty)

        // Once revealed, activating the row pushes the work destination onto the path.
        let pushed = try await waitingHost.activate(ConcealedWorkSweepFixture.title, matchSubstring: true)
        #expect(pushed)
        let detail = try await waitingHost.read(
            until: ConcealedWorkSweepFixture.title, alsoContaining: "More Actions", attempts: 12
        )
        #expect(detail.contains("More Actions"))
        #expect(waitingPath.path.count == 1)
        waitingHost.close()

        // Covered Following rows (Still going + Finished) carry no row link or Unfollow button.
        fixture.gate.clearReveals()
        var stillGoing = fixture.remote
        stillGoing.isComplete = false
        var finished = AO3WorkSummary.subscription(id: 9_616_774, title: "ZZQ Finished Covered", authors: ["ada"])
        finished.rating = "Explicit"
        finished.isComplete = true

        let followingPath = SubscriptionsTestPathBox()
        let followingView = SubscriptionsTestPathHost(box: followingPath) {
            FollowingListView(works: [stillGoing, finished], scope: .works, unfollowed: .constant([]))
        }
        let followingHost = try SweepWindow(root: fixture.root(hosting: followingView))
        defer { followingHost.close() }

        let coveredFollowing = try await followingHost.read(until: "Hidden mature work", attempts: 12)
        let rowButtons = coveredFollowing.buttons.keys.filter { $0 != "Sort" }
        #expect(Set(rowButtons) == ["Hidden mature work"])
        #expect(!coveredFollowing.buttons.keys.contains { $0.contains(stillGoing.title) })
        #expect(!coveredFollowing.buttons.keys.contains { $0.contains(finished.title) })
        #expect(!coveredFollowing.buttons.keys.contains { $0.localizedCaseInsensitiveContains("Unfollow") })
        #expect(followingPath.path.isEmpty)
    }

    /// "Unfollow title?" is up over a revealed mature work when the app locks again. The
    /// question names the work, so it closes with the reveal.
    @Test func unfollowQuestionClosesWhenItsWorkIsCoveredAgain() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .waiting)
        defer { fixture.cleanUp() }
        var finished = AO3WorkSummary.subscription(id: 9_616_774, title: "ZZQ Finished Covered", authors: ["ada"])
        finished.rating = "Explicit"
        finished.isComplete = true
        fixture.gate.reveal(finished)
        let list = NavigationStack {
            FollowingListView(works: [finished], scope: .works, unfollowed: .constant([]))
        }
        let host = try SweepWindow(root: fixture.root(hosting: list))
        defer { host.close() }
        _ = try await host.read(until: finished.title, attempts: 12)
        try #require(await host.activate("Unfollow", matchSubstring: true))
        let asking = try await host.read(until: "This unsubscribes you", attempts: 30)
        try #require(asking.contains("This unsubscribes you"))

        fixture.gate.clearReveals()
        try await Task.sleep(for: .milliseconds(400))
        let covered = try await host.read(until: "Hidden mature work", attempts: 30)
        #expect(!covered.contains("This unsubscribes you"))
        #expect(!covered.contains(finished.title))
        #expect(!covered.buttons.keys.contains { $0.localizedCaseInsensitiveContains("Unfollow") })

        // Shown again, the work is simply there: nothing asks about it.
        fixture.gate.reveal(finished)
        try await Task.sleep(for: .milliseconds(400))
        let shown = try await host.read(until: finished.title, attempts: 30)
        #expect(shown.contains(finished.title))
        #expect(!shown.contains("This unsubscribes you"))
    }

    /// T-635 (1 & 3): Home's fallback for an unroutable update pushes `SubscriptionsRoute`
    /// onto Home's value-based `NavigationPath`, so opening a work from Subscriptions keeps
    /// Subscriptions on the Back stack instead of dropping back to Home.
    @Test func hostedHomeFallbackPushesSubscriptionsOnPathStackAndKeepsItOnBack() async throws {
        let unroutable = SubscriptionUpdate(
            uid: 1, workID: 0, chapterID: nil, chapterNumber: nil, isNewWork: false,
            isContested: false, isAnchoredToWork: false, workTitle: "", author: "",
            at: now, source: .unknown, rating: "General Audiences"
        )
        let routable = SubscriptionUpdate(
            uid: 2, workID: 8821, chapterID: 8822, chapterNumber: 4, isNewWork: false,
            isContested: false, isAnchoredToWork: true, workTitle: "Routable Lantern Follow",
            author: "saltwindow", at: now - 60, source: .work, rating: "General Audiences"
        )
        let fixture = try ConcealedWorkSweepFixture(
            screen: .homeSubscriptionsPreview,
            scanUpdates: [unroutable, routable]
        )
        defer { fixture.cleanUp() }

        let host = try SweepWindow(root: fixture.root(hosting: HomeView()))
        defer { host.close() }

        let home = try await host.read(until: "New in a work you follow", attempts: 12)
        #expect(home.contains("New in a work you follow"))

        // Tap the unroutable row on Home → pushes SubscriptionsView via SubscriptionsRoute.
        let openedSubscriptions = try await host.activate("New in a work you follow", matchSubstring: true)
        #expect(openedSubscriptions)
        let subs = try await host.read(
            until: "Tidy up", alsoContaining: "Routable Lantern Follow", attempts: 12
        )
        #expect(subs.contains("Tidy up"))

        // Tap a value-based work row inside Subscriptions → pushes WorkDetailView on top.
        let openedWork = try await host.activate("Routable Lantern Follow", matchSubstring: true)
        #expect(openedWork)
        let detail = try await host.read(
            until: "Routable Lantern Follow", alsoContaining: "More Actions", attempts: 12
        )
        #expect(detail.contains("More Actions"))
        #expect(detail.buttons["Subscriptions"] != nil, "Expected Back button to name Subscriptions, saw: \(detail.buttons.keys)")

        // Back from WorkDetailView must land on Subscriptions, not Home.
        #expect(host.popNavigation())
        let backOnSubs = try await host.read(until: "Tidy up", attempts: 12)
        #expect(backOnSubs.contains("Tidy up"))
    }

    /// T-635 (2): `AO3AuthorNavigationModifier` registers `WaitingRow.TagDestination` once
    /// per root stack and marks the tag update seen when opened.
    @Test func hostedWaitingTagDestinationOpensFromRootStackAndMarksSeen() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .waiting)
        defer { fixture.cleanUp() }

        let tagDir = fixture.directory.appendingPathComponent("tag-updates", isDirectory: true)
        try FileManager.default.createDirectory(at: tagDir, withIntermediateDirectories: true)
        let tagSource = SubscriptionUpdate.FollowedTagUpdateSource(
            tagID: 42,
            name: "Lighthouse Keepers",
            category: "Freeform",
            tagURLString: "https://archiveofourown.org/tags/Lighthouse%20Keepers/works",
            count: 1,
            isBusy: false,
            showOnHome: true
        )
        let tagUpdate = SubscriptionUpdate(
            uid: 77, workID: 9901, chapterID: nil, chapterNumber: nil, isNewWork: true,
            isContested: false, isAnchoredToWork: false, workTitle: "Tag Story T635",
            author: "ada", at: now, source: .tag(tagSource), rating: "General Audiences"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([tagUpdate]).write(to: tagDir.appendingPathComponent("updates.json"))
        let tagStore = FollowedTagUpdateStore(directory: tagDir)
        try #require(tagStore.unreadCount(forTagID: 42) == 1)

        let pathBox = SubscriptionsTestPathBox()
        let root = SubscriptionsTestRootTagHost(box: pathBox) {
            WaitingListView(updates: [tagUpdate])
        }
        let host = try SweepWindow(root: fixture.root(hosting: root.environment(tagStore)))
        defer { host.close() }

        let list = try await host.read(until: "Tag Story T635", attempts: 12)
        #expect(list.contains("Tag Story T635"))
        let opened = try await host.activate("Tag Story T635", matchSubstring: true)
        #expect(opened)
        for _ in 0..<16 where tagStore.unreadCount(forTagID: 42) != 0 {
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(pathBox.path.count == 1)
        #expect(tagStore.unreadCount(forTagID: 42) == 0)
    }

    /// T-635 (5) / T-651: `WaitingRow.destination` stamps the covering adult rating onto the
    /// pushed summary (and keeps unrated summaries blank), so `WorkDetailView` relocks covered
    /// when opened after reveal without a saved General/Teen copy.
    @Test func waitingDestinationStampsCoveringAdultRatingAndRelocksWorkDetail() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .waiting)
        defer { fixture.cleanUp() }

        // Case 1 (T-651): unrated Waiting update alongside an Explicit sibling update stamps
        // "Explicit" onto the destination, keeping WorkDetailView covered on relock even when
        // a saved General copy exists.
        let unratedWithAdultPeer = mailUpdate(
            uid: 61, workID: 9_616_773, rating: nil, at: now, title: "ZZQ Unrated Peer Title"
        )
        let explicitPeer = mailUpdate(
            uid: 62, workID: 9_616_773, rating: "Explicit", at: now - 60, title: "ZZQ Explicit Peer"
        )
        let generalCopy = SavedWork(
            title: "ZZQ Unrated Peer Title",
            author: "ada",
            sourceURL: "https://archiveofourown.org/works/9616773"
        )
        generalCopy.ao3WorkID = 9_616_773
        generalCopy.rating = "General Audiences"
        generalCopy.lastTagRefreshAttemptAt = .now
        fixture.container.mainContext.insert(generalCopy)
        try fixture.container.mainContext.save()

        let adultMap = WaitingRow.adultRatingsByWork(in: [unratedWithAdultPeer, explicitPeer])
        fixture.gate.reveal(remoteID: 9_616_773)
        let pushedWithPeer = try #require(WaitingRow.destination(
            for: unratedWithAdultPeer,
            library: SubscriptionLibraryFacts(
                hasStarted: false, isFinished: false, readFraction: 0, knownChapters: 1,
                rating: "General Audiences"
            ),
            adultRatingsByWork: adultMap,
            gate: fixture.gate,
            enabled: true,
            mode: .obscure
        ))
        guard case let .work(stampedSummary) = pushedWithPeer else {
            Issue.record("Expected work destination for unrated row with adult peer")
            return
        }
        #expect(stampedSummary.rating == "Explicit")

        let host = try SweepWindow(
            root: fixture.root(hosting: NavigationStack { WorkDetailView(remote: stampedSummary) })
        )
        defer { host.close() }
        let revealed = try await host.read(until: "ZZQ Unrated Peer Title", attempts: 12)
        #expect(revealed.contains("ZZQ Unrated Peer Title"))

        fixture.gate.handleScenePhase(.background)
        let relocked = try await host.read(until: "Hidden mature work", attempts: 12)
        #expect(relocked.contains("Hidden mature work"))
        #expect(!relocked.contains("ZZQ Unrated Peer Title"))
        host.close()

        // Case 2: unrated Waiting update with no saved copy stays blank (undetermined) and
        // relocks covered in WorkDetailView.
        let unratedUnsaved = mailUpdate(
            uid: 63, workID: 9_616_799, rating: nil, at: now, title: "ZZQ Unrated Unsaved Title"
        )
        fixture.gate.reveal(remoteID: 9_616_799)
        let pushedUnsaved = try #require(WaitingRow.destination(
            for: unratedUnsaved, library: nil, adultRatingsByWork: [:],
            gate: fixture.gate, enabled: true, mode: .obscure
        ))
        guard case let .work(unsavedSummary) = pushedUnsaved else {
            Issue.record("Expected work destination for unrated unsaved row")
            return
        }
        #expect(unsavedSummary.rating.isEmpty)

        let unsavedHost = try SweepWindow(
            root: fixture.root(hosting: NavigationStack { WorkDetailView(remote: unsavedSummary) })
        )
        defer { unsavedHost.close() }
        let revealedUnsaved = try await unsavedHost.read(until: "ZZQ Unrated Unsaved Title", attempts: 12)
        #expect(revealedUnsaved.contains("ZZQ Unrated Unsaved Title"))

        fixture.gate.handleScenePhase(.background)
        let relockedUnsaved = try await unsavedHost.read(until: "Hidden mature work", attempts: 12)
        #expect(relockedUnsaved.contains("Hidden mature work"))
        #expect(!relockedUnsaved.contains("ZZQ Unrated Unsaved Title"))
    }
    #endif
}

#if os(iOS)
@MainActor
@Observable
private final class SubscriptionsTestPathBox {
    var path = NavigationPath()
}

private struct SubscriptionsTestPathHost<Content: View>: View {
    @Bindable var box: SubscriptionsTestPathBox
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack(path: $box.path) {
            content()
                .navigationDestination(for: AO3WorkSummary.self) { WorkDetailView(remote: $0) }
                .navigationDestination(for: SubscriptionsRoute.self) { route in
                    SubscriptionsView(initialTab: route.tab, initialKind: route.kind)
                }
        }
    }
}

private struct SubscriptionsTestRootTagHost<Content: View>: View {
    @Bindable var box: SubscriptionsTestPathBox
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack(path: $box.path) {
            content()
                .ao3AuthorNavigation(path: $box.path, tab: .home)
        }
    }
}
#endif
