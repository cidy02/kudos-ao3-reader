import CoreGraphics
import Testing
@testable import Kudos

#if os(iOS)
@MainActor
struct DuoFoldDashboardLayoutTests {
    private static func landscape(bookPose: Bool) -> DuoLayoutSignal {
        var regions = ReaderHostRegions(verticalBar: .right)
        regions.fold = CGRect(x: 455, y: 0, width: 40, height: 669)
        return DuoLayoutSignal(regions: regions, width: 951, isVerticalFoldActive: bookPose)
    }

    private static var upright: DuoLayoutSignal {
        var regions = ReaderHostRegions(verticalBar: .none)
        regions.fold = CGRect(x: 0, y: 470, width: 669, height: 10)
        return DuoLayoutSignal(regions: regions, width: 669)
    }

    @Test func openAndBookHomeUseTheBoardOrderAndKeepTheOtherSections() {
        #expect(HomeFoldSections.leading == [.stats, .resume, .newChapters, .pinnedCollections])
        #expect(HomeFoldSections.trailing == [.readingNow, .readingQueues, .subscriptions])
    }

    @Test(arguments: [false, true])
    func libraryDetailPaneNeedsALandscapeFoldAndAnUnobstructedList(bookPose: Bool) {
        let signal = Self.landscape(bookPose: bookPose)

        func isFoldWorkList(
            _ layout: DuoLayoutSignal,
            rightToLeft: Bool = false,
            kind: LibrarySectionKind = .readingNow,
            arrangement: WorkListArrangement = .list
        ) -> Bool {
            LibraryFoldLayout.isFoldWorkList(
                duoLayout: layout,
                rightToLeft: rightToLeft,
                kind: kind,
                arrangement: arrangement
            )
        }

        let foldWorkList = isFoldWorkList(signal)
        #expect(foldWorkList)
        #expect(isFoldWorkList(signal, rightToLeft: true, kind: .favorites))
        #expect(!isFoldWorkList(signal, kind: .history))
        #expect(!isFoldWorkList(signal, kind: .collections))
        #expect(!isFoldWorkList(signal, arrangement: .grid))
        #expect(!isFoldWorkList(Self.upright))
        #expect(!isFoldWorkList(DuoLayoutSignal()))

        #expect(LibraryFoldLayout.showsDetail(
            inFoldWorkList: foldWorkList, accessibilitySize: false, showingFilters: false
        ))
        #expect(!LibraryFoldLayout.showsDetail(
            inFoldWorkList: foldWorkList, accessibilitySize: true, showingFilters: false
        ))
        #expect(!LibraryFoldLayout.showsDetail(
            inFoldWorkList: foldWorkList, accessibilitySize: false, showingFilters: true
        ))
        #expect(!LibraryFoldLayout.showsDetail(
            inFoldWorkList: false, accessibilitySize: false, showingFilters: false
        ))
    }

    @Test func uprightSearchUsesAFormWhileOpenSearchStaysDocked() {
        #expect(FilterPanelPlacement.resolve(
            duoLayout: Self.upright, isWide: true, isDocked: false, presentsUprightDuoAsForm: true
        ) == .formSheet)
        #expect(FilterPanelPlacement.resolve(
            duoLayout: Self.upright, isWide: true, isDocked: false, presentsUprightDuoAsForm: false
        ) == .inspector)
        #expect(FilterPanelPlacement.resolve(
            duoLayout: Self.landscape(bookPose: false), isWide: false, isDocked: true,
            presentsUprightDuoAsForm: true
        ) == .inspector)
        #expect(FilterPanelPlacement.resolve(
            duoLayout: DuoLayoutSignal(), isWide: false, isDocked: false, presentsUprightDuoAsForm: true
        ) == .compactSheet)
    }
}
#endif
