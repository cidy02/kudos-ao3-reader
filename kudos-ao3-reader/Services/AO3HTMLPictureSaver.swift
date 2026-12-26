import Foundation
import OSLog

/// Gets the pictures of saved HTML copies, once each, one at a time, in the order the
/// works show them (`docs/html-library/DESIGN.md`, "Pictures"). The text is saved and can
/// be read before this starts; until a picture is here, the page shows its description.
///
/// What is left to get is written beside the copy, so a work saved just before the app
/// closed gets the rest the next time it is open. A picture its site refuses is given up
/// at once, and all of a work's pictures on a site that doesn't answer after a few tries.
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
    /// The first few follow each other as the pacer lets them. After those the rest leave
    /// the pacer room for what the reader does meanwhile: it allows 40 requests a minute.
    static let quickPictures = 8
    static let slowPause: Duration = .seconds(2)

    private let fetch: Fetch
    private let pause: Duration
    private let defaults: UserDefaults
    private let isOn: @Sendable () -> Bool
    private let copy: @Sendable (UUID) -> URL
    private var queue: [UUID] = []
    private var run: Task<Void, Never>?
    /// Asked to go on while a run was already ending: the app came back, say, while the
    /// request it had when it left was failing.
    private var goesOn = false
    private var waiters: [UUID: [UUID: CheckedContinuation<Void, Never>]] = [:]

    init(
        pause: Duration = slowPause,
        defaults: UserDefaults = .standard,
        isOn: @escaping @Sendable () -> Bool = { AO3HTMLPictures.isOn },
        copy: @escaping @Sendable (UUID) -> URL = { AO3HTMLLibraryStore.htmlURL(forWorkID: $0) },
        fetch: @escaping Fetch = { try await AO3Client.shared.picture(at: $0) }
    ) {
        self.pause = pause
        self.defaults = defaults
        self.isOn = isOn
        self.copy = copy
        self.fetch = fetch
    }

    // MARK: Asking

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

    private func fetchAll() async {
        /// Sites that didn't answer are left alone until the next time.
        var resting: Set<String> = []
        var asked = 0
        while let id = queue.first {
            let stopped = await fetchNext(for: id, resting: &resting, asked: &asked)
            if stopped { break }
        }
        let wasStopped = !queue.isEmpty
        for id in queue { releaseAll(of: id) }
        queue = []
        run = nil
        if wasStopped, goesOn { resume() }
        goesOn = false
    }

    /// One picture of `id`, or the end of its turn. True when nobody can be asked now.
    private func fetchNext(for id: UUID, resting: inout Set<String>, asked: inout Int) async -> Bool {
        let copy = copy(id)
        guard isOn() else {
            goesOn = false
            return true
        }
        // Read again for every picture: the copy can be updated or removed meanwhile.
        let wanted = AO3HTMLPictures.wanted(besideCopy: copy)
        guard let next = wanted.first(where: { !resting.contains($0.url.host ?? "") }) else {
            finish(id, isDone: wanted.isEmpty)
            return false
        }
        let answer: Answer
        do {
            if asked >= Self.quickPictures { try await Task.sleep(for: pause) }
            asked += 1
            answer = try await fetch(next.url)
        } catch {
            return true
        }
        // The copy as it is now: updated or removed meanwhile, it may not want this one.
        var left = AO3HTMLPictures.wanted(besideCopy: copy)
        guard let index = left.firstIndex(where: { $0.name == next.name }) else { return false }
        var stops = false
        switch answer {
        case .notNow:
            return true
        case .refused:
            left.remove(at: index)
        case .noAnswer:
            let site = next.url.host ?? ""
            resting.insert(site)
            Self.countTry(in: &left) { $0.url.host == site }
        case let .picture(data):
            if data.count > AO3HTMLPictures.maxBytes || AO3HTMLPictures.mediaType(of: data) == nil {
                left.remove(at: index)
            } else if AO3HTMLPictures.savedBytes(besideCopy: copy) + data.count > AO3HTMLPictures.maxBytesPerWork {
                // This work has had its share. The rest would only be fetched to be thrown away.
                left = []
            } else {
                do {
                    try AO3HTMLPictures.save(data, as: next.name, besideCopy: copy)
                    left.remove(at: index)
                } catch {
                    // The disk is full, most likely.
                    Log.library.error("Saving a picture failed: \(error.localizedDescription, privacy: .public)")
                    Self.countTry(in: &left) { $0.name == next.name }
                    stops = true
                }
            }
        }
        try? AO3HTMLPictures.setWanted(left, besideCopy: copy)
        return stops
    }

    private static func countTry(
        in pictures: inout [AO3HTMLPictures.Picture], where counts: (AO3HTMLPictures.Picture) -> Bool
    ) {
        for index in pictures.indices where counts(pictures[index]) { pictures[index].tries += 1 }
        pictures.removeAll { $0.tries >= maxTries }
    }

    private func finish(_ id: UUID, isDone: Bool) {
        queue.removeAll { $0 == id }
        if isDone { unfinished.remove(id) }
        releaseAll(of: id)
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
