import SwiftData
import SwiftUI

// Board 19's stats card: nine labelled figures in a 3×3 grid on one panel. It
// replaces the old Kudos/Comments/Bookmarks/Hits strip, the "English · words ·
// upd" headline row, the Published row and the Chapters cell of the figure strip.

/// What the stats card prints, as plain data so the order, the formatting and
/// the empty states are testable without a view.
enum WorkDetailStats {
    struct Cell: Equatable, Identifiable {
        let label: String
        let value: String
        /// The Kudos cell once the reader has tapped kudos: the heart before the
        /// figure (a state about the reader, so the app colour). nil draws none.
        var heart: KudosPhase?
        var showsGivenHeart: Bool { heart?.isFilled == true }
        /// What VoiceOver reads instead of "label value".
        let accessibilityText: String

        var id: String { label }
    }

    /// What a cell prints when the field is genuinely unknown, rather than
    /// leaving a blank ninth of the card that reads as a layout gap.
    static let emptyFigure = "—"

    /// An imported file has no AO3 behind it, so a figure it lacks can never
    /// arrive: leave it out rather than print a dash.
    static func possibleCells(_ cells: [Cell], isImported: Bool) -> [Cell] {
        isImported ? cells.filter { $0.value != emptyFigure } : cells
    }

    /// The nine cells in the board's order, row by row. Every cell is always
    /// present: a work with no hits figure shows a dash, so the card keeps its
    /// 3×3 shape instead of reflowing from one work to the next.
    /// `kudosGiven` is the saved record; `kudosPhase` is what this session's tap came to.
    static func cells(
        words: Int?, chapters: String, kudos: Int?, kudosGiven: Bool, kudosPhase: KudosPhase = .notGiven,
        hits: Int?, comments: Int?, bookmarks: Int?, published: String, updated: String, language: String
    ) -> [Cell] {
        let chapterText = chapters.trimmingCharacters(in: .whitespacesAndNewlines)
        let phase: KudosPhase = kudosGiven ? .given : kudosPhase
        let kudosNote = switch phase {
        case .notGiven, .failed: ""
        case .pending: ", sending yours"
        case .given: ", given by you"
        }
        return [
            Cell(
                label: "Words", value: words?.formatted() ?? emptyFigure,
                accessibilityText: words.map { $0.formatted() + " words" } ?? "Words unknown"
            ),
            Cell(
                label: "Chapters", value: chapterText.isEmpty ? emptyFigure : chapterText,
                accessibilityText: chapterText.isEmpty ? "Chapters unknown" : chapterText + " chapters"
            ),
            Cell(
                label: "Kudos", value: kudos?.formatted() ?? emptyFigure,
                heart: phase == .notGiven ? nil : phase,
                accessibilityText: (kudos.map { $0.formatted() + " kudos" } ?? "Kudos unknown") + kudosNote
            ),
            Cell(
                label: "Hits", value: hits?.compactCount ?? emptyFigure,
                accessibilityText: hits.map { $0.formatted() + " hits" } ?? "Hits unknown"
            ),
            Cell(
                label: "Comments", value: comments?.compactCount ?? emptyFigure,
                accessibilityText: comments.map { $0.formatted() + " comments" } ?? "Comments unknown"
            ),
            Cell(
                label: "Bookmarks", value: bookmarks?.compactCount ?? emptyFigure,
                accessibilityText: bookmarks.map { $0.formatted() + " bookmarks" } ?? "Bookmarks unknown"
            ),
            dateCell("Published", published),
            dateCell("Updated", updated),
            Cell(
                label: "Language", value: language.isEmpty ? emptyFigure : language,
                accessibilityText: language.isEmpty ? "Language unknown" : "Language: " + language
            )
        ]
    }

    /// The board's short date: "Mar 3", with the year added through `WorkStat.displayDate`
    /// when it is not the current one. An unparseable string prints as AO3 wrote it.
    static func shortDate(
        _ raw: String,
        now: Date = Date(),
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        guard let date = WorkStat.date(from: raw) else { return raw }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        if utc.component(.year, from: date) == utc.component(.year, from: now) {
            return date.formatted(
                Date.FormatStyle(locale: locale, calendar: utc, timeZone: utc.timeZone)
                    .month(.abbreviated)
                    .day()
            )
        }
        return WorkStat.displayDate(raw, locale: locale)
    }

    private static func dateCell(_ label: String, _ raw: String) -> Cell {
        guard !raw.isEmpty else {
            return Cell(label: label, value: emptyFigure, accessibilityText: label + " date unknown")
        }
        let printed = shortDate(raw)
        return Cell(label: label, value: printed, accessibilityText: label + " " + printed)
    }
}

/// The 3×3 card. Three columns share the width with hairlines between them;
/// the accessibility sizes switch to one labelled row per figure, since three
/// across cannot hold a scaled figure and its caption.
struct WorkDetailStatsCard: View {
    let cells: [WorkDetailStats.Cell]
    /// Set when a kudos did not go through and can be sent again from here.
    var onRetryKudos: (() -> Void)?

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            if dynamicTypeSize.isAccessibilitySize {
                listLayout
            } else {
                gridLayout
            }
            if let message = kudosFailure, let onRetryKudos {
                SubjectRowSeparator()
                kudosRetryRow(message: message, action: onRetryKudos)
            }
        }
        // The Themes board leaves the outer edge of its stats card unruled.
        .subjectPanel(showsHairline: themeManager.appTheme == .light)
    }

    var kudosFailure: String? { cells.lazy.compactMap { $0.heart?.failureMessage }.first }

    /// Why the kudos did not go through, in the card rather than an alert.
    private func kudosRetryRow(message: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Kudos not sent. " + message)
                    .foregroundStyle(.secondaryInk)
                Text("Try Again")
                    .fontWeight(.semibold)
                    .foregroundStyle(.accentInk)
            }
            .font(.footnote)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var gridLayout: some View {
        VStack(spacing: 14) {
            ForEach(Array(stride(from: 0, to: cells.count, by: 3)), id: \.self) { start in
                let row = Array(cells[start ..< min(start + 3, cells.count)])
                HStack(spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { index, cell in
                        if index > 0 {
                            Rectangle()
                                .fill(themeManager.appTheme.glassStroke(0.13))
                                .frame(width: 0.5)
                        }
                        cellView(cell)
                    }
                }
            }
        }
        .padding(.vertical, 14)
    }

    private var listLayout: some View {
        VStack(spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.element.id) { index, cell in
                if index > 0 { SubjectRowSeparator() }
                SubjectFormRow(label: cell.label) {
                    HStack(spacing: 4) {
                        if let heart = cell.heart {
                            KudosHeart(phase: heart)
                                .foregroundStyle(.accentInk)
                        }
                        SubjectFormValue(text: cell.value)
                            .contentTransition(.numericText())
                    }
                    .animation(unlessReduced: .snappy, value: cell.heart)
                }
                .combinedAccessibilityRow(cell.accessibilityText)
            }
        }
    }

    private func cellView(_ cell: WorkDetailStats.Cell) -> some View {
        VStack(spacing: 2) {
            Text(cell.label.uppercased())
                .font(.caption2.weight(.semibold))
                .tracking(0.4)
                .foregroundStyle(.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(spacing: 3) {
                if let heart = cell.heart {
                    KudosHeart(phase: heart)
                        .font(.footnote)
                        .foregroundStyle(.accentInk)
                }
                Text(cell.value)
                    .font(.system(.headline, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
            }
            // Keyed on the heart, not the figure: a refresh that changes a count does not roll it.
            .animation(unlessReduced: .snappy, value: cell.heart)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
        .combinedAccessibilityRow(cell.accessibilityText)
    }
}

/// Work Detail's stats card with the reader's own kudos in it: the heart fills on the tap, and
/// the count goes up by one when AO3 confirms.
struct WorkDetailKudosStatsCard: View {
    let workID: Int?
    /// AO3's count, as last fetched.
    let kudos: Int?
    let actions: AO3WorkActionsModel
    /// The library's record, read when AO3 confirms: a kudos retried from here is saved to it.
    let savedWork: () -> SavedWork?
    let cells: (_ kudos: Int?, _ phase: KudosPhase) -> [WorkDetailStats.Cell]

    @Environment(AO3AuthService.self) private var auth

    /// The retry is this screen's own, so it is there for a kudos that failed in the reader too.
    /// The card shows it only while the shared phase is failed.
    func card(workID: Int, auth: AO3AuthService) -> WorkDetailStatsCard {
        let ledger = actions.kudosLedger
        return WorkDetailStatsCard(
            cells: cells(
                ledger.count(fetched: kudos, workID: workID), ledger.phase(workID: workID, auth: auth)
            ),
            onRetryKudos: { actions.giveKudos(workID: workID, auth: auth, onSuccess: saveKudosGiven) }
        )
    }

    private func saveKudosGiven() {
        guard let work = savedWork(), let context = work.modelContext else { return }
        work.hasGivenKudos = true
        work.markModified()
        context.saveBestEffort(reason: "Saving kudos state failed")
    }

    var body: some View {
        if let workID {
            card(workID: workID, auth: auth).onChange(of: kudos, initial: true) { _, kudos in
                actions.kudosLedger.noteShownCount(kudos, workID: workID)
            }
        } else {
            WorkDetailStatsCard(cells: cells(kudos, .notGiven))
        }
    }
}
