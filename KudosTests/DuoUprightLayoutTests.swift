import CoreGraphics
import Foundation
import Testing
@testable import Kudos

#if os(iOS)
@MainActor
struct DuoUprightLayoutTests {
    private static func uprightSignal(width: CGFloat = 669) -> DuoLayoutSignal {
        var regions = ReaderHostRegions(verticalBar: .none)
        regions.fold = CGRect(x: 0, y: 470, width: width, height: 10)
        return DuoLayoutSignal(regions: regions, width: width)
    }

    private static func nonUprightSignals() -> [DuoLayoutSignal] {
        var phone = DuoLayoutSignal()
        phone.width = 393

        var iPad = DuoLayoutSignal()
        iPad.width = 1_024

        let cover = DuoLayoutSignal(regions: ReaderHostRegions(verticalBar: .right), width: 466)

        var openRegions = ReaderHostRegions(verticalBar: .right)
        openRegions.fold = CGRect(x: 455, y: 0, width: 40, height: 669)
        let open = DuoLayoutSignal(regions: openRegions, width: 951, isVerticalFoldActive: false)
        let book = DuoLayoutSignal(regions: openRegions, width: 951, isVerticalFoldActive: true)

        return [DuoLayoutSignal(), phone, iPad, cover, open, book]
    }

    @Test func homeReadingQueuesUseTwoColumnsOnlyOnUprightDuoAtStandardText() {
        let upright = Self.uprightSignal()
        #expect(HomeUprightDuoLayout.usesTwoColumnQueues(duoLayout: upright, accessibilitySize: false))
        #expect(HomeUprightDuoLayout.visibleQueueLimit(duoLayout: upright, accessibilitySize: false) == 4)

        #expect(!HomeUprightDuoLayout.usesTwoColumnQueues(duoLayout: upright, accessibilitySize: true))
        #expect(HomeUprightDuoLayout.visibleQueueLimit(duoLayout: upright, accessibilitySize: true) == 3)

        let narrow = Self.uprightSignal(width: HomeUprightDuoLayout.minimumTwoColumnWidth - 1)
        let exact = Self.uprightSignal(width: HomeUprightDuoLayout.minimumTwoColumnWidth)
        #expect(!HomeUprightDuoLayout.usesTwoColumnQueues(duoLayout: narrow, accessibilitySize: false))
        #expect(HomeUprightDuoLayout.usesTwoColumnQueues(duoLayout: exact, accessibilitySize: false))

        for signal in Self.nonUprightSignals() {
            #expect(!HomeUprightDuoLayout.usesTwoColumnQueues(duoLayout: signal, accessibilitySize: false))
            #expect(HomeUprightDuoLayout.visibleQueueLimit(duoLayout: signal, accessibilitySize: false) == 3)
        }
    }

    @Test func librarySectionListUsesTwoColumnsOnlyForNonHistoryListOnUprightDuo() {
        let upright = Self.uprightSignal()
        for kind in LibrarySectionKind.allCases where kind != .history {
            #expect(LibraryUprightDuoLayout.usesTwoColumnWorkList(
                duoLayout: upright, accessibilitySize: false, kind: kind, arrangement: .list
            ))
            #expect(!LibraryUprightDuoLayout.usesTwoColumnWorkList(
                duoLayout: upright, accessibilitySize: false, kind: kind, arrangement: .grid
            ))
            #expect(!LibraryUprightDuoLayout.usesTwoColumnWorkList(
                duoLayout: upright, accessibilitySize: true, kind: kind, arrangement: .list
            ))
        }

        #expect(!LibraryUprightDuoLayout.usesTwoColumnWorkList(
            duoLayout: upright, accessibilitySize: false, kind: .history, arrangement: .list
        ))

        let narrow = Self.uprightSignal(width: LibraryUprightDuoLayout.minimumTwoColumnWidth - 1)
        let exact = Self.uprightSignal(width: LibraryUprightDuoLayout.minimumTwoColumnWidth)
        #expect(!LibraryUprightDuoLayout.usesTwoColumnWorkList(
            duoLayout: narrow, accessibilitySize: false, kind: .readingNow, arrangement: .list
        ))
        #expect(LibraryUprightDuoLayout.usesTwoColumnWorkList(
            duoLayout: exact, accessibilitySize: false, kind: .readingNow, arrangement: .list
        ))

        for signal in Self.nonUprightSignals() {
            #expect(!LibraryUprightDuoLayout.usesTwoColumnWorkList(
                duoLayout: signal, accessibilitySize: false, kind: .readingNow, arrangement: .list
            ))
        }
    }

    @Test func searchUsesTwoColumnsOnlyOnUprightDuoAtStandardText() {
        let upright = Self.uprightSignal()
        #expect(SearchUprightDuoLayout.usesTwoColumnResults(duoLayout: upright, accessibilitySize: false))
        #expect(!SearchUprightDuoLayout.usesTwoColumnResults(duoLayout: upright, accessibilitySize: true))

        let narrow = Self.uprightSignal(width: SearchUprightDuoLayout.minimumTwoColumnWidth - 1)
        let exact = Self.uprightSignal(width: SearchUprightDuoLayout.minimumTwoColumnWidth)
        #expect(!SearchUprightDuoLayout.usesTwoColumnResults(duoLayout: narrow, accessibilitySize: false))
        #expect(SearchUprightDuoLayout.usesTwoColumnResults(duoLayout: exact, accessibilitySize: false))

        for signal in Self.nonUprightSignals() {
            #expect(!SearchUprightDuoLayout.usesTwoColumnResults(duoLayout: signal, accessibilitySize: false))
        }
    }

    @Test func searchLibraryHitsAlsoUseTwoColumnsOnTheFoldSplit() {
        var regions = ReaderHostRegions(verticalBar: .right)
        regions.fold = CGRect(x: 455, y: 0, width: 40, height: 669)
        let open = DuoLayoutSignal(regions: regions, width: 951)
        let book = DuoLayoutSignal(regions: regions, width: 951, isVerticalFoldActive: true)
        let cover = DuoLayoutSignal(regions: ReaderHostRegions(verticalBar: .right), width: 466)

        for rightToLeft in [false, true] {
            for signal in [Self.uprightSignal(), open, book] {
                #expect(SearchUprightDuoLayout.usesTwoColumnLibraryResults(
                    duoLayout: signal, accessibilitySize: false, rightToLeft: rightToLeft
                ))
                #expect(!SearchUprightDuoLayout.usesTwoColumnLibraryResults(
                    duoLayout: signal, accessibilitySize: true, rightToLeft: rightToLeft
                ))
            }
            #expect(!SearchUprightDuoLayout.usesTwoColumnLibraryResults(
                duoLayout: cover, accessibilitySize: false, rightToLeft: rightToLeft
            ))
        }
    }

    @Test func workDetailUsesSideBySideHeroOnlyOnUprightDuoWhenWidthAndTextAllow() {
        let upright = Self.uprightSignal()
        let portraitRegions = AdaptiveContentRegions(bounds: CGRect(x: 0, y: 0, width: 669, height: 951))
        let panes = WorkDetailPresentation.contentPanes(in: portraitRegions, accessibilitySize: false)
        #expect(panes.count == 1)
        #expect(WorkDetailPresentation.usesUprightSideBySideHero(
            duoLayout: upright, availableWidth: panes[0].width, accessibilitySize: false
        ))

        #expect(!WorkDetailPresentation.usesUprightSideBySideHero(
            duoLayout: upright, availableWidth: 669, accessibilitySize: true
        ))

        #expect(!WorkDetailPresentation.usesUprightSideBySideHero(
            duoLayout: upright,
            availableWidth: WorkDetailPresentation.uprightHeroMinimumWidth - 1,
            accessibilitySize: false
        ))
        #expect(WorkDetailPresentation.usesUprightSideBySideHero(
            duoLayout: upright,
            availableWidth: WorkDetailPresentation.uprightHeroMinimumWidth,
            accessibilitySize: false
        ))

        for signal in Self.nonUprightSignals() {
            #expect(!WorkDetailPresentation.usesUprightSideBySideHero(
                duoLayout: signal, availableWidth: max(signal.width, 669), accessibilitySize: false
            ))
        }

        // Upright hero folds identity + stats into the top side-by-side block and keeps
        // summary, tags, series, My copy and Comments full width below.
        #expect(WorkDetailPresentation.uprightDuoBlocks.first == .uprightHero)
        #expect(!WorkDetailPresentation.uprightDuoBlocks.contains(.identity))
        #expect(!WorkDetailPresentation.uprightDuoBlocks.contains(.stats))
        #expect(WorkDetailPresentation.uprightDuoBlocks.contains(.summary))
        #expect(WorkDetailPresentation.uprightDuoBlocks.contains(.tags))
        #expect(WorkDetailPresentation.uprightDuoBlocks.contains(.comments))
    }
}
#endif
