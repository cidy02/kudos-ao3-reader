import Testing
@testable import Kudos

/// Which control each Work Detail sheet grows out of. Whether the zoom looks right is for a device.
@MainActor
struct WorkDetailSheetOriginTests {
    /// A second sheet asked for from elsewhere must not move the first one's origin: changing the id
    /// of a sheet that is up rebuilds its content.
    @Test func eachSheetKeepsItsOwnAsker() {
        var askers = SheetAskers<WorkDetailSheet, WorkDetailSheetOrigin>()
        #expect(askers[.myCopy] == nil)
        askers.ask(.myCopy, from: .storage)
        askers.ask(.addToQueue, from: .more)
        #expect(askers[.myCopy] == .storage)
        #expect(askers[.addToQueue] == .more)
    }

    /// The menu asked last time; this time a row inside another sheet did. No stale zoom.
    @Test func askingFromNowhereClearsTheLastAsker() {
        var askers = SheetAskers<WorkDetailSheet, WorkDetailSheetOrigin>()
        askers.ask(.addToQueue, from: .more)
        askers.ask(.addToQueue, from: nil)
        #expect(askers[.addToQueue] == nil)
    }

    @Test func menuSheetsHaveNoOriginOnTheRail() {
        #expect(WorkDetailSheetOrigin.menu(onRail: false) == .more)
        #expect(WorkDetailSheetOrigin.menu(onRail: true) == nil)
    }

    @Test func myCopyCellsThatOpenASheetHaveTheirOwnOrigin() {
        #expect(WorkDetailSheetOrigin.cell(.downloaded) == .downloaded)
        #expect(WorkDetailSheetOrigin.cell(.collections) == .collections)
        #expect(WorkDetailSheetOrigin.cell(.queues) == .queues)
        // Tags asks in an alert; the other two have no button.
        #expect(WorkDetailSheetOrigin.cell(.tags) == nil)
        #expect(WorkDetailSheetOrigin.cell(.progress) == nil)
        #expect(WorkDetailSheetOrigin.cell(.file) == nil)
    }
}
