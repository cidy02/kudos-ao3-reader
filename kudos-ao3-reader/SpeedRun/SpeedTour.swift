#if KUDOS_SPEED && os(iOS)
import Foundation
import ReadiumNavigator
import SwiftData
import SwiftUI
import UIKit

/// Walks the running app through the things a person waits for, the same way each time, and writes what
/// each one cost. It changes the same state a tap changes (the tab, the navigation path, the text field, the
/// scroll position), so the app's own code does the rest.
///
/// What this can't see: work done by the system's render process, and the delay before a touch reaches the app.
@MainActor
final class SpeedTour {
    static let shared = SpeedTour()

    struct Step: Encodable {
        let name: String
        /// How long until the app could answer again: the end of the last main-thread stall of 50 ms or more
        /// that followed the action. 0 when nothing stalled.
        var wait = 0.0
        /// How long until the last stretch of 8 ms or more, a frame's worth, had run. Work cut into small slices,
        /// or landing late from the background behind a placeholder, still counts here.
        var done = 0.0
        /// The longest single stretch in which the main thread could not answer.
        var longest = 0.0
        /// Main-thread time beyond 50 ms per stretch, added up.
        var blocked = 0.0
        var mainCPU = 0.0
        var allCPU = 0.0
        var memory = 0.0
        /// How long the step was watched. CPU figures cover all of it.
        var watched = 0.0
        var settled = true
        var frames: Int?
        var lateFrames: Int?
        /// Milliseconds by which frames came late, per second of scrolling (Apple calls over 10 critical).
        var hitch: Double?
        var worstFrame: Double?
        /// The middle one of the gaps between frames.
        var typicalFrame: Double?
        /// Main-thread work per frame drawn. A quicker build draws more frames, so its total can't fall.
        var frameCPU: Double?
        /// For typing: from when a letter was due to the first frame after it, one figure per letter.
        var letters: [Double]?
        var note: String?
        /// Marked in a recording, so flame.py can name it.
        var marked = false
    }

    private struct Report: Encodable {
        let label: String
        let works: Int
        let device: String
        let system: String
        let lowPower: Bool
        let heat: Int
        let refreshRate: Int
        let started: Date
        let upkeep: String
        let homeAppeared: Double
        let peakMemory: Double
        let steps: [Step]
    }

    private let monitor = SpeedMonitor.shared
    private var paths: [AppTab: Binding<NavigationPath>] = [:]
    private var router: AppRouter?
    private var context: ModelContext?
    private var steps: [Step] = []
    private var homeAppeared = 0.0
    private var hasStarted = false
    private var pictures = 0
    private var soFar = ""
    /// What taking the pictures cost, to leave it out of the totals.
    private var pictureCPU = (main: 0.0, all: 0.0)

    /// Called by every tab's root when it appears.
    func attach(tab: AppTab, path: Binding<NavigationPath>, router: AppRouter, context: ModelContext) {
        paths[tab] = path
        self.router = router
        self.context = context
        guard tab == .home, !hasStarted else { return }
        hasStarted = true
        homeAppeared = SpeedMonitor.now() - monitor.processStart
        switch SpeedRun.mode {
        case .tour: Task { await run() }
        case .prepare: Task { await prepare() }
        default: break
        }
    }

    // MARK: Runs

    /// One launch that lets the app's own upkeep finish and its caches fill, so a timed run starts from the
    /// state of an app that has been in use. Not timed.
    private func prepare() async {
        await pause(8)
        for tab in [AppTab.library, .browse, .search, .home] {
            router?.selection = tab
            await pause(tab == .browse ? 25 : 6)
        }
        // Nothing left to catch up on, five seconds in a row.
        guard let context else { return }
        var calm = 0
        while calm < 5 {
            await pause(1)
            calm = SpeedRun.upkeep(in: context) == "done" ? calm + 1 : 0
            SpeedRun.write(Data("\(SpeedRun.upkeep(in: context))\n".utf8), named: "preparing.txt")
        }
        try? context.save()
        await pause(2)
        SpeedRun.finish(writing: Data("prepared\n".utf8), named: "prepared.txt")
    }

    private func run() async {
        await measureLaunch()
        await dashboards()
        await lists()
        await openWork()
        await read()
        await search()
        await browse()
        await rest()
        await lastLook()
        await write()
    }

    private func measureLaunch() async {
        guard wants("launch") else { return }
        let start = monitor.processStart
        let result = await monitor.settled(since: start, window: SpeedMonitor.now() - start + 4_000, quiet: 1_500)
        add("launch", from: start, to: result.end, cpu: (0, 0), settled: result.quiet)
        await picture("launch")
    }

    private func dashboards() async {
        await scroll("home-scroll")
        await step("library-first", window: 2_500) { self.router?.selection = .library }
        await scroll("library-scroll")
        await scroll("shelf-scroll", sideways: true)
        await step("home-again") { self.router?.selection = .home }
        await step("library-again") { self.router?.selection = .library }
    }

    private func lists() async {
        await list("all-works", LibraryCatalogueDestination(kind: .allWorks))
        await list("finished", LibrarySectionRoute(kind: .finished, originKicker: "Library"))
        await list("favorites", LibrarySectionRoute(kind: .favorites, originKicker: "Library"))
        for size in [50, 100] { await queue(size) }
        for size in [200, 400, 1_000] where SpeedRun.asks(for: "queue-\(size)") { await queue(size) }
    }

    private func list(_ name: String, _ destination: some Hashable) async {
        guard wants(name) else { return }
        await go(.library)
        await step("\(name)-open", window: 1_800) { self.push(destination, on: .library) }
        await scroll("\(name)-scroll")
        await step("\(name)-back") { self.pop(.library) }
    }

    private func queue(_ size: Int) async {
        guard wants("queue-\(size)") else { return }
        await go(.library)
        let destination = AllReadingQueuesDestination(initialQueueID: SpeedLibrary.queueID(ofSize: size))
        await step("queue-\(size)-open", window: 1_800) { self.push(destination, on: .library) }
        if size == 100 { await scroll("queue-\(size)-scroll") }
        await step("queue-\(size)-back") { self.pop(.library) }
    }

    private func openWork() async {
        guard wants("detail"), let work = work(SpeedLibrary.detailOrdinal) else { return }
        await go(.library)
        await step("detail-open", window: 1_800) { self.push(LocalWorkDestination.detail(work), on: .library) }
        // A copy of what the card menu's Favorite does (WorkCardActions.toggleFavorite is private). It times what
        // follows a save: a change to that function itself doesn't show here.
        await step("favorite-tap") {
            work.isFavorite.toggle()
            work.markModified()
            try? self.context?.save()
        }
        await step("detail-back") { self.pop(.library) }
    }

    private func read() async {
        guard wants("reader"), let work = work(SpeedLibrary.readingOrdinal) else { return }
        await go(.home)
        await step("reader-open", window: 6_000) { self.push(LocalWorkDestination.reader(work), on: .home) }
        guard let navigator = Self.find(EPUBNavigatorViewController.self) else {
            return note("page-turns", "The reader never showed a book")
        }
        // One page every 2.4 s: reading speed, and past the app's two-second save interval.
        var moved = 0
        await step("page-turns") {
            let start = SpeedMonitor.now()
            for turn in 0..<10 {
                await self.wait(until: start + Double(turn) * 2_400)
                if await navigator.goForward(options: NavigatorGoOptions(animated: false)) { moved += 1 }
            }
            await self.wait(until: start + 24_000)
        }
        steps[steps.count - 1].note = "\(moved) of 10 pages turned"
        await step("reader-close", window: 2_500) { self.pop(.home) }
    }

    private func search() async {
        guard wants("search") else { return }
        await step("search-open", window: 1_800) { self.router?.selection = .search }
        // A quick thumb leaves no time to search between letters; a slow one searches after each.
        await type("search-type", "slow burn", every: 90)
        await type("search-type-slowly", "found family", every: 320)
        await step("ao3-results", window: 5_000) { self.router?.searchAO3(.freeform, SpeedWords.trope(0)) }
        await scroll("ao3-scroll")
        let page = try? await AO3Client.shared.search(filters: AO3SearchFilters(), page: 3)
        // A work the library doesn't have.
        guard let remote = page?.works.first(where: { $0.id > SpeedLibrary.ao3ID(for: 4_000_000) }) else {
            return note("remote-detail-open", "No AO3 page to open a work from")
        }
        await step("remote-detail-open", window: 3_000) { self.push(remote, on: .search) }
        await step("remote-detail-back") { self.pop(.search) }
    }

    private func browse() async {
        guard wants("browse") else { return }
        await step("browse-open", window: 4_000) { self.router?.selection = .browse }
        await fandoms(300, AO3MediaCategory(name: "Movies", fandoms: [], fandomsURL: "/media/Movies/fandoms"))
        guard SpeedRun.asks(for: "fandoms-2000") else { return }
        await fandoms(2_000, AO3MediaCategory(name: "TV Shows", fandoms: [], fandomsURL: "/media/TV%20Shows/fandoms"))
    }

    private func fandoms(_ count: Int, _ category: AO3MediaCategory) async {
        await step("fandoms-\(count)-open", window: 4_000) { self.push(category, on: .browse) }
        await scroll("fandoms-\(count)-scroll")
        await step("fandoms-\(count)-back") { self.pop(.browse) }
    }

    /// Not timed: Library and Home from the top, after everything the walk changed. A build whose screens fell
    /// behind what was saved shows it here, and compare.py doesn't judge it.
    private func lastLook() async {
        for tab in [AppTab.library, .home] {
            await go(tab)
            if let view = Self.scrollView(sideways: false) {
                view.setContentOffset(CGPoint(x: 0, y: -view.adjustedContentInset.top), animated: false)
            }
            await pause(3)
            _ = await monitor.settled(since: SpeedMonitor.now(), window: 1_500)
            await picture("last-look-\(tab.rawValue)")
        }
    }

    /// Ten seconds of a person looking at Home: what the app does while nobody asks for anything.
    private func rest() async {
        guard wants("rest") else { return }
        await go(.home)
        await step("rest", window: 10_000) {}
    }

    // MARK: Steps

    private func wants(_ name: String) -> Bool {
        SpeedRun.only.isEmpty || SpeedRun.only.contains { name.hasPrefix($0) || $0.hasPrefix(name) }
    }

    private func step(_ name: String, window: Double = 1_300, _ action: () async -> Void) async {
        await mark()
        let cpu = (monitor.mainThreadCPU(), SpeedMonitor.processCPU())
        let start = SpeedMonitor.now()
        await action()
        let result = await monitor.settled(since: start, window: max(window, SpeedMonitor.now() - start))
        add(name, from: start, to: result.end, cpu: cpu, settled: result.quiet)
        if SpeedRun.marksSteps {
            steps[steps.count - 1].marked = true
            kudosSpeedMarkerEnd()
        }
        await picture(name)
    }

    private func add(
        _ name: String, from start: Double, to end: Double, cpu: (main: Double, all: Double), settled: Bool
    ) {
        let spans = monitor.busy(from: start, to: end)
        let stalls = spans.filter { $0.length >= 50 }
        var step = Step(name: name)
        step.wait = (stalls.last?.end ?? start) - start
        step.done = (spans.last { $0.length >= 8 }?.end ?? start) - start
        step.longest = spans.map(\.length).max() ?? 0
        step.blocked = stalls.reduce(0) { $0 + $1.length - 50 }
        step.mainCPU = monitor.mainThreadCPU() - cpu.main
        step.allCPU = SpeedMonitor.processCPU() - cpu.all
        step.memory = SpeedMonitor.memory().now
        step.watched = end - start
        step.settled = settled
        steps.append(step)
        // So that a step that never ends doesn't take the ones before it along.
        let line = "\(name): finished after \(Int(step.done)) ms, longest freeze \(Int(step.longest)) ms\n"
        soFar += line
        SpeedRun.write(Data(soFar.utf8), named: "so-far.txt")
    }

    private func note(_ name: String, _ text: String) {
        var step = Step(name: name)
        step.settled = false
        step.note = text
        steps.append(step)
    }

    /// Moves the screen's largest scroll view at a steady 2,400 points a second for 2.5 seconds: down, and
    /// back up from the end. The position follows the clock, so a slow build is given no less to draw. It ends
    /// at the same place each time, so that pictures can be compared.
    private func scroll(_ name: String, sideways: Bool = false) async {
        guard wants(name) else { return }
        guard let view = Self.scrollView(sideways: sideways) else {
            return note(name, "Nothing on this screen scrolls")
        }
        let speed = sideways ? 900.0 : 2_400.0
        let seconds = 2.5
        var gaps: [Double] = []
        var expected = 1_000.0 / 60
        var elapsed = seconds
        await step(name) {
            let clock = SpeedFrameClock()
            let origin = sideways ? view.contentOffset.x : view.contentOffset.y
            let top = sideways ? -view.adjustedContentInset.left : -view.adjustedContentInset.top
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let start = CACurrentMediaTime()
                var last = start
                clock.start { link in
                    let now = CACurrentMediaTime()
                    expected = (link.targetTimestamp - link.timestamp) * 1_000
                    gaps.append((now - last) * 1_000)
                    last = now
                    let length = sideways
                        ? view.contentSize.width - view.bounds.width : view.contentSize.height - view.bounds.height
                    let room = max(length - origin, 1)
                    let isOver = now - start >= seconds
                    let lap = ((now - start) * speed).truncatingRemainder(dividingBy: room * 2)
                    let offset = isOver ? min(top + speed / 4, length) : origin + (lap <= room ? lap : room * 2 - lap)
                    view.setContentOffset(
                        sideways ? CGPoint(x: offset, y: view.contentOffset.y)
                            : CGPoint(x: view.contentOffset.x, y: offset),
                        animated: false
                    )
                    if isOver {
                        elapsed = now - start
                        clock.stop()
                        continuation.resume()
                    }
                }
            }
        }
        // The first gap runs from the call, not from a frame.
        let real = gaps.dropFirst()
        guard !real.isEmpty else {
            steps[steps.count - 1].settled = false
            steps[steps.count - 1].note = "No frame was drawn while it scrolled"
            return
        }
        steps[steps.count - 1].frames = real.count
        let late = real.filter { $0 > expected * 1.5 }
        steps[steps.count - 1].lateFrames = late.count
        steps[steps.count - 1].hitch = late.reduce(0) { $0 + $1 - expected } / elapsed
        steps[steps.count - 1].worstFrame = real.max()
        steps[steps.count - 1].typicalFrame = real.sorted()[real.count / 2]
        steps[steps.count - 1].frameCPU = steps[steps.count - 1].mainCPU / Double(real.count)
    }

    /// Types into the screen's text field, a letter every `gap` ms. A letter that is still waiting for the one
    /// before it is late, as it would be for a person.
    private func type(_ name: String, _ text: String, every gap: Double) async {
        guard let field = Self.textField() else { return note(name, "No text field on screen") }
        field.becomeFirstResponder()
        for _ in field.text ?? "" { field.deleteBackward() }
        await pause(1.2)
        var letters: [Double] = []
        await step(name, window: 2_500) {
            let start = SpeedMonitor.now()
            for (index, letter) in text.enumerated() {
                let due = start + Double(index) * gap
                await self.wait(until: due)
                field.insertText(String(letter))
                await SpeedFrameClock.nextFrame()
                letters.append(SpeedMonitor.now() - due)
            }
        }
        steps[steps.count - 1].letters = letters
        steps[steps.count - 1].note = "Field holds “\(field.text ?? "")”"
        field.resignFirstResponder()
        await pause(1)
    }

    // MARK: Moving around

    private func push(_ destination: some Hashable, on tab: AppTab) {
        paths[tab]?.wrappedValue.append(destination)
    }

    private func pop(_ tab: AppTab) {
        guard let path = paths[tab], !path.wrappedValue.isEmpty else { return }
        path.wrappedValue.removeLast()
    }

    /// Gets to a tab's first screen between steps, untimed.
    private func go(_ tab: AppTab) async {
        guard let router, router.selection != tab || paths[tab]?.wrappedValue.isEmpty == false else { return }
        router.selection = tab
        paths[tab]?.wrappedValue = NavigationPath()
        _ = await monitor.settled(since: SpeedMonitor.now(), window: 1_500)
    }

    private func work(_ ordinal: Int) -> SavedWork? {
        let id = SpeedLibrary.id(for: ordinal)
        var descriptor = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context?.fetch(descriptor).first
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func wait(until time: Double) async {
        let left = time - SpeedMonitor.now()
        if left > 0 { try? await Task.sleep(for: .milliseconds(left)) }
    }

    /// In a recording run, 40 ms of a function with a known name before each step, so the flame graph can be
    /// cut into steps. Timed runs never do this.
    private func mark() async {
        guard SpeedRun.marksSteps else { return }
        kudosSpeedMarker()
        await pause(0.15)
    }

    // MARK: Finding things on screen

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    private static func views(in view: UIView) -> [UIView] {
        view.subviews.filter { !$0.isHidden && $0.alpha > 0.01 }.flatMap { [$0] + views(in: $0) }
    }

    private static func isOnScreen(_ view: UIView) -> Bool {
        guard let window = view.window else { return false }
        let shown = view.convert(view.bounds, to: window).intersection(window.bounds)
        return !shown.isNull && shown.width > 40 && shown.height > 40
    }

    private static func scrollView(sideways: Bool) -> UIScrollView? {
        guard let window else { return nil }
        return views(in: window).compactMap { $0 as? UIScrollView }.filter { view in
            guard isOnScreen(view), !(view is UITextView) else { return false }
            return sideways
                ? view.contentSize.width > view.bounds.width + 60 && view.contentSize.height < window.bounds.height / 2
                : view.contentSize.height > view.bounds.height + 60
        }.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    private static func textField() -> UITextField? {
        guard let window else { return nil }
        return views(in: window).compactMap { $0 as? UITextField }.first { isOnScreen($0) || $0.bounds.width > 60 }
    }

    private static func find<Controller: UIViewController>(_ type: Controller.Type) -> Controller? {
        func match(in controller: UIViewController) -> Controller? {
            if let found = controller as? Controller { return found }
            for child in controller.children + [controller.presentedViewController].compactMap({ $0 }) {
                if let found = match(in: child) { return found }
            }
            return nil
        }
        return window?.rootViewController.flatMap { match(in: $0) }
    }

    // MARK: Results

    /// What the screen showed after the step, so an old and a new build can be compared by eye and by pixel.
    private func picture(_ name: String) async {
        guard SpeedRun.takesPictures, let window = Self.window else { return }
        await pause(0.4)
        // After the pause: what the app does in it counts as work between the steps.
        let before = (monitor.mainThreadCPU(), SpeedMonitor.processCPU())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        pictures += 1
        let number = pictures < 10 ? "0\(pictures)" : "\(pictures)"
        try? image.pngData()?.write(to: SpeedRun.folder.appendingPathComponent("\(number)-\(name).png"))
        pictureCPU.main += monitor.mainThreadCPU() - before.0
        pictureCPU.all += SpeedMonitor.processCPU() - before.1
        _ = await monitor.settled(since: SpeedMonitor.now(), window: 300)
    }

    /// The whole launch, so work can't hide between the steps.
    private func addTotals() {
        var total = Step(name: "everything")
        total.mainCPU = monitor.mainThreadCPU() - pictureCPU.main
        total.allCPU = SpeedMonitor.processCPU() - pictureCPU.all
        total.memory = SpeedMonitor.memory().peak
        total.watched = SpeedMonitor.now() - monitor.processStart
        steps.append(total)
        // Work put off until a step was over would look like a gain. It lands here.
        var between = Step(name: "between-steps")
        between.mainCPU = total.mainCPU - steps.dropLast().reduce(0) { $0 + $1.mainCPU }
        between.allCPU = total.allCPU - steps.dropLast().reduce(0) { $0 + $1.allCPU }
        between.memory = total.memory
        steps.append(between)
    }

    private func write() async {
        addTotals()
        let screen = Self.window?.screen
        let report = Report(
            label: SpeedRun.label, works: (try? context?.fetchCount(FetchDescriptor<SavedWork>())) ?? 0,
            device: ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"].map { "Simulator \($0)" }
                ?? UIDevice.current.model,
            system: UIDevice.current.systemVersion, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            heat: ProcessInfo.processInfo.thermalState.rawValue, refreshRate: screen?.maximumFramesPerSecond ?? 0,
            started: .now, upkeep: context.map { SpeedRun.upkeep(in: $0) } ?? "unknown",
            homeAppeared: homeAppeared, peakMemory: SpeedMonitor.memory().peak, steps: steps
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // The app stays open: speed.sh then leaves it as a person does, by opening another app, and what got saved
        // is up to Kudos. A recording ends with the app.
        SpeedRun.write((try? encoder.encode(report)) ?? Data(), named: "times.json")
        if SpeedRun.marksSteps { exit(0) }
    }
}

/// See `SpeedTour.mark`. Scripts/speed/flame.py looks for these two names.
@inline(never)
@_optimize(none)
nonisolated func kudosSpeedMarker() {
    let end = SpeedMonitor.now() + 40
    var turns = 0
    while SpeedMonitor.now() < end { turns += 1 }
    withExtendedLifetime(turns) {}
}

@inline(never)
@_optimize(none)
nonisolated func kudosSpeedMarkerEnd() {
    let end = SpeedMonitor.now() + 40
    var turns = 1
    while SpeedMonitor.now() < end { turns += 1 }
    withExtendedLifetime(turns) {}
}

/// Hands a tab's navigation to the tour. Applied where every tab's stack is set up.
struct SpeedHook: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Environment(\.modelContext) private var context
    @Binding var path: NavigationPath
    let tab: AppTab

    func body(content: Content) -> some View {
        content.onAppear { SpeedTour.shared.attach(tab: tab, path: $path, router: router, context: context) }
    }
}
#endif
