import Foundation
import OSLog
import SwiftData

/// Gets the pictures of saved HTML copies, once each, one at a time, in the order the
/// works show them (`docs/html-library/DESIGN.md`, "Pictures"). The text is saved and can
/// be read before this starts; until a picture is here, the page shows its description.
///
/// What is left to get is written beside the copy, so a work saved just before the app
/// closed gets the rest the next time it is open. A picture its site refuses is given up
/// at once, and one that doesn't come after a few tries.
actor AO3HTMLPictureSaver {
    static let shared = AO3HTMLPictureSaver()

    enum Answer: Equatable, Sendable {
        case picture(Data)
        /// Not there, not allowed, or not a picture: asking again changes nothing.
        case refused
        /// The site is down or busy.
        case noAnswer
        /// Nobody can be asked now: no connection, or AO3 told the app to wait.
        case notNow
    }

    typealias Fetch = @Sendable (URL) async throws -> Answer

    static let maxTries = 3
    static let maxSilences = 5
    /// The first few follow each other as the pacer lets them. After those the rest leave
    /// the pacer room for what the reader does meanwhile: it allows 40 requests a minute, and
    /// a picture that is redirected takes two.
    static let quickPictures = 8
    static let slowPause: Duration = .seconds(3)

    private let fetch: Fetch
    private let pause: Duration
    private let rest: TimeInterval
    private let defaults: UserDefaults
    private let isOn: @Sendable () -> Bool
    private let copy: @Sendable (UUID) -> URL
    private let isInLibrary: @Sendable (UUID) async -> Bool
    private var queue: [UUID] = []
    private var run: Task<Void, Never>?
    /// Asked to go on while a run was under way: the app came back, say, and the request it
    /// had when it left is failing. One more run then takes up what this one leaves.
    private var goesOn = false
    private var waiters: [UUID: [UUID: CheckedContinuation<Void, Never>]] = [:]

    init(
        pause: Duration = slowPause,
        rest: TimeInterval = 30 * 60,
        defaults: UserDefaults = .standard,
        isOn: @escaping @Sendable () -> Bool = { AO3HTMLPictures.isOn },
        copy: @escaping @Sendable (UUID) -> URL = { AO3HTMLLibraryStore.htmlURL(forWorkID: $0) },
        isInLibrary: @escaping @Sendable (UUID) async -> Bool = { await AO3HTMLPictureSaver.isInLibrary($0) },
        fetch: @escaping Fetch = { try await AO3Client.shared.picture(at: $0) }
    ) {
        self.pause = pause
        self.rest = rest
        self.defaults = defaults
        self.isOn = isOn
        self.copy = copy
        self.isInLibrary = isInLibrary
        self.fetch = fetch
    }

    /// False for a work in Recently Deleted, or gone for good.
    @MainActor
    private static func isInLibrary(_ id: UUID) -> Bool {
        var descriptor = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        let work = try? MyApp.sharedModelContainer.mainContext.fetch(descriptor).first
        return work.map { !$0.isPendingDeletion } ?? false
    }

    // MARK: Asking

    /// A copy is about to be saved. Noted first, so an app that closes right after the save
    /// still knows to look at it.
    func expect(_ id: UUID) {
        unfinished.insert(id)
    }

    /// Starts on a copy that was just saved, before any older one.
    func save(forWorkID id: UUID) {
        unfinished.insert(id)
        queue.removeAll { $0 == id }
        queue.insert(id, at: 0)
        start()
    }

    /// Goes on with copies that aren't finished. Asks nobody when there are none.
    func resume() {
        guard isOn() else { return }
        goesOn = run != nil
        queue += unfinished.subtracting(queue).sorted { $0.uuidString < $1.uuidString }
        if !queue.isEmpty { start() }
    }

    /// Returns once nothing more is being fetched for this work, or after `limit`. For Read:
    /// a page made without its pictures shows descriptions until it is made again.
    func wait(forWorkID id: UUID, atMost limit: Duration) async {
        guard queue.contains(id), run != nil else { return }
        let waiter = UUID()
        let timeout = Task {
            try? await Task.sleep(for: limit)
            release(waiter, of: id)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters[id, default: [:]][waiter] = continuation
                if Task.isCancelled { release(waiter, of: id) }
            }
        } onCancel: {
            Task { await self.release(waiter, of: id) }
        }
        timeout.cancel()
    }

    private func release(_ waiter: UUID, of id: UUID) {
        waiters[id]?.removeValue(forKey: waiter)?.resume()
    }

    private func releaseAll(of id: UUID) {
        waiters.removeValue(forKey: id)?.values.forEach { $0.resume() }
    }

    // MARK: Fetching

    private func start() {
        guard run == nil else { return }
        // Detached: the screen that saved the work isn't waiting on AO3 for its pictures.
        run = Task.detached(priority: .utility) { await self.fetchAll() }
    }

    /// What one run has learned about the sites it asks.
    private struct Sites {
        /// Didn't answer: left alone until the next run.
        var resting: Set<String> = []
        var answered: Set<String> = []
        var asked = 0
        /// A picture was saved that nobody has been told of yet.
        var hasNews = false
    }

    private func fetchAll() async {
        var sites = Sites()
        while let id = queue.first {
            let stopped = await fetchNext(for: id, sites: &sites)
            if stopped { break }
        }
        for id in queue { releaseAll(of: id) }
        queue = []
        run = nil
        if goesOn {
            goesOn = false
            resume()
        }
        if sites.hasNews { await AO3HTMLLibraryActivity.shared.notePictures() }
    }

    /// Didn't answer in this run, or a short while ago: asking again now would only count as
    /// one more try while it's the connection that is bad.
    private func isResting(_ picture: AO3HTMLPictures.Picture, _ sites: Sites) -> Bool {
        sites.resting.contains(Self.site(of: picture))
            || picture.unansweredAt.map { abs($0.timeIntervalSinceNow) < rest } ?? false
    }

    /// One picture of `id`, or the end of its turn. True when the run can't go on.
    private func fetchNext(for id: UUID, sites: inout Sites) async -> Bool {
        let copy = copy(id)
        guard isOn() else {
            goesOn = false
            return true
        }
        // Deleted: nobody is asked for a picture nobody will see. What is left stays written
        // down, so a work brought back from Recently Deleted gets the rest.
        guard await isInLibrary(id) else {
            queue.removeAll { $0 == id }
            releaseAll(of: id)
            return false
        }
        // Read again for every picture: the copy can be updated or removed meanwhile.
        let wanted = AO3HTMLPictures.wanted(besideCopy: copy)
        guard let next = wanted.first(where: { !isResting($0, sites) }) else {
            queue.removeAll { $0 == id }
            if wanted.isEmpty { unfinished.remove(id) }
            if sites.hasNews {
                sites.hasNews = false
                await AO3HTMLLibraryActivity.shared.notePictures()
            }
            releaseAll(of: id)
            return false
        }
        let answer: Answer
        do {
            if sites.asked >= Self.quickPictures { try await Task.sleep(for: pause) }
            sites.asked += 1
            answer = try await fetch(next.url)
        } catch {
            return true
        }
        let site = Self.site(of: next)
        switch answer {
        case .notNow: return true
        case .noAnswer: sites.resting.insert(site)
        case .picture, .refused: sites.answered.insert(site)
        }
        let isSilent = !sites.answered.contains(site)
        do {
            // Not wanted any more, or the folder gone: the copy was updated or removed.
            let isSaved = try AO3HTMLPictures.changeWanted(besideCopy: copy) { left in
                guard let index = left.firstIndex(where: { $0.name == next.name }) else { return false }
                return try Self.settle(answer, at: index, in: &left, isSilent: isSilent, besideCopy: copy)
            }
            if isSaved == true { sites.hasNews = true }
            return false
        } catch {
            // The disk is full, most likely. Going on would ask for the same picture again.
            Log.library.error("Saving a picture failed: \(error.localizedDescription, privacy: .public)")
            return true
        }
    }

    private static func site(of picture: AO3HTMLPictures.Picture) -> String { picture.url.host ?? "" }

    /// Stores what came for the picture at `index`, and takes off the list what is settled.
    /// True when a picture was saved.
    private static func settle(
        _ answer: Answer, at index: Int, in left: inout [AO3HTMLPictures.Picture], isSilent: Bool, besideCopy copy: URL
    ) throws -> Bool {
        let picture = left[index]
        let others = left.indices.filter { site(of: left[$0]) == site(of: picture) }
        switch answer {
        case .notNow:
            return false
        case .noAnswer:
            // One file that never comes mustn't cost the others on its site, so it goes to
            // the back. A site that is gone would be asked once a picture, so it is given up
            // whole after a few silent occasions.
            let now = Date()
            if isSilent {
                for other in others {
                    left[other].silences += 1
                    left[other].unansweredAt = now
                }
            }
            var last = left.remove(at: index)
            last.tries += 1
            last.unansweredAt = now
            left.append(last)
            left.removeAll { $0.tries >= maxTries || $0.silences >= maxSilences }
        case .refused:
            for other in others { (left[other].silences, left[other].unansweredAt) = (0, nil) }
            left.remove(at: index)
        case let .picture(data):
            for other in others { (left[other].silences, left[other].unansweredAt) = (0, nil) }
            if data.count > AO3HTMLPictures.maxBytes || AO3HTMLPictures.mediaType(of: data) == nil {
                left.remove(at: index)
            } else if AO3HTMLPictures.savedBytes(besideCopy: copy) + data.count > AO3HTMLPictures.maxBytesPerWork {
                // This work has had its share. The rest would only be fetched to be thrown away.
                left = []
            } else {
                try AO3HTMLPictures.save(data, as: picture.name, besideCopy: copy)
                left.remove(at: index)
                return true
            }
        }
        return false
    }

    // MARK: Unfinished copies

    private static let unfinishedKey = "htmlPictures.unfinished"

    /// Works with pictures left to get, so a launch looks at those folders and no others.
    private var unfinished: Set<UUID> {
        get { Set((defaults.stringArray(forKey: Self.unfinishedKey) ?? []).compactMap(UUID.init(uuidString:))) }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.unfinishedKey)
            } else {
                defaults.set(newValue.map(\.uuidString).sorted(), forKey: Self.unfinishedKey)
            }
        }
    }
}
