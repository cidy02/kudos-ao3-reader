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

    #if os(iOS)
    /// My copy covers the page, which can't present a second sheet over it: its own rows did
    /// nothing. Each opens its sheet over My copy.
    @Test(arguments: [("Add to queue", "New Queue…"), ("Add to collection", "New Collection")])
    func aRowInMyCopyOpensItsSheetOverIt(row: String, field: String) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .myCopy)
        defer { fixture.cleanUp() }
        fixture.work.rating = "General Audiences"
        let host = try SweepWindow(root: fixture.root(hosting: WorkDetailView(myCopyFor: fixture.work)))
        defer { host.close() }
        let myCopy = try await host.read(until: "Private to this device", attempts: 30)
        try #require(myCopy.sheetDepth == 0 && !myCopy.contains(field))

        try #require(await host.activate(row))
        let opened = try await host.read(until: field, attempts: 30, minimumSheetDepth: 1)
        #expect(opened.sheetDepth == 1)
        #expect(opened.contains(field))
    }
    #endif
}
