import SwiftUI

// Version E's identity block — the things the top of a work's page says before
// it says anything else:
//
//   1. who this is  — tappable fandom label and rule, Title 1 (28 pt), author byline
//   2. what it is   — Home's icon-only four-symbol strip (`.strip`),
//                     drawn by `WorkDetailView.heroSection`
//   3. what to do   — the short Resume card's detail variant and its actions
//
// All three sit directly on the page wash rather than inside `.cardRow()`
// chrome. The old four-cell `WorkDetailFigureStrip` is gone: rating, category,
// warnings and status are the symbols' names now, and the chapter count is a
// cell of the stats card (`WorkDetailStatsCard`).

/// The page header for a work: its tappable primary fandom kicker, the title at
/// Title 1 (28 pt bold), and the tappable author byline underneath (`WD-E-Mix`).
struct WorkDetailIdentityHeader: View {
    let title: String
    let authors: [String]
    let identities: [AO3AuthorIdentity]
    let fandoms: [String]
    let palette: SubjectPalette

    @Environment(AppRouter.self) private var router

    /// The fandom the kicker names. Blank entries are skipped rather than
    /// printed as an empty accent line.
    private var namedFandoms: [String] {
        fandoms.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        let primaryFandom = namedFandoms.first
        SubjectPageHeading(
            fandomKicker: primaryFandom.map(FandomDisplayName.bareTitle),
            // The kicker names one fandom; this is the count of the ones it is
            // not naming. Every fandom is still listed in full under Tags —
            // this is the trace that says to go looking.
            fandomExtraCount: max(0, namedFandoms.count - 1),
            onFandomTap: primaryFandom.map { fandom in
                { router.searchAO3(.fandom, fandom) }
            },
            title: title,
            palette: palette,
            size: .besideArtwork,
            hasTrailing: !authors.isEmpty
        ) {
            AO3AuthorBylineView(
                names: authors,
                identities: identities,
                includesBy: false,
                font: .body,
                expandsHitTarget: false
            )
        }
    }
}

/// Work Detail's short Resume variant. The visual and chapter logic live in the
/// same `WorkResumeCard` Home and queues use, while this seam keeps the detail
/// screen's read/download actions local to that screen.
struct WorkDetailResumeCard: View {
    let actionTitle: String
    let model: ResumeCardModel
    let localWork: SavedWork?
    let isBusy: Bool
    let action: () -> Void
    let readAloud: () -> Void
    let contents: () -> Void
    let updateDownload: (() -> Void)?

    var body: some View {
        // The whole card opens the reader, the way the old detail card did.
        // Resume, Contents and Update stay their own buttons inside the label,
        // so a tap on one of them does not also fire this one.
        Button(action: action) {
            WorkResumeCard(
                model: model,
                localWork: localWork,
                variant: .detail,
                primaryLabel: actionTitle,
                isBusy: isBusy,
                onPrimary: action,
                onReadAloud: readAloud,
                onContents: contents,
                onUpdate: updateDownload
            )
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityElement(children: .contain)
    }
}
