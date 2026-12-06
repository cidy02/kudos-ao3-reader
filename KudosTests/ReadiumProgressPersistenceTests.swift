import Foundation
import Testing
@testable import Kudos

/// Debounced Readium locator persistence (scrolled-mode hang fix / T-98).
/// Mirrors the guarantees of `ReaderProgressBridgeTests` for the iOS path:
/// interval gating, progression-delta noise filter, trailing write, and flush
/// that always bypasses the window.
@MainActor
struct ReadiumProgressPersistenceTests {

    private func persistence() -> ReadiumProgressPersistence {
        ReadiumProgressPersistence()
    }

    private func locator(total: Double, href: String = "chapter1.xhtml") -> String {
        #"{"href":"\#(href)","type":"application/xhtml+xml","locations":{"totalProgression":\#(total),"progression":\#(total),"position":5}}"#
    }

    @Test func chapterTargetedOpenWaitsForMovementBeforePersisting() {
        var gate = ReadiumInitialPositionPersistenceGate(protectsOpeningPosition: true)
        #expect(!gate.allowsPersistence)

        gate.observeSettledLocator(locator(total: 0.6, href: "chapter7.xhtml"))
        #expect(!gate.allowsPersistence)
        gate.observeSettledLocator(locator(total: 0.6, href: "chapter7.xhtml"))
        #expect(!gate.allowsPersistence)

        gate.observeSettledLocator(locator(total: 0.61, href: "chapter7.xhtml"))
        #expect(gate.allowsPersistence)
    }

    @Test func ordinaryOpenNeverGatesPersistence() {
        var gate = ReadiumInitialPositionPersistenceGate(protectsOpeningPosition: false)
        #expect(gate.allowsPersistence)
        gate.observeSettledLocator(locator(total: 0.2))
        #expect(gate.allowsPersistence)
    }

    // MARK: Debounce window

    @Test func streamedUpdatesAreDebounced() {
        let bridge = persistence()
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var writes: [String] = []
        bridge.onDebouncedWrite = { writes.append($0) }
        bridge.seed(persistedLocatorString: locator(total: 0))
        // Seed does not count as a persist timestamp — first real note may write.
        bridge.markPersisted(locatorString: locator(total: 0), totalProgression: 0, at: start)

        let mid = locator(total: 0.2)
        bridge.note(locatorString: mid, totalProgression: 0.2, at: start.addingTimeInterval(0.5))
        #expect(writes.isEmpty)
        #expect(bridge.locatorForDebouncedWrite(at: start.addingTimeInterval(0.5)) == nil)

        // Window elapsed: latest value is eligible.
        #expect(bridge.locatorForDebouncedWrite(at: start.addingTimeInterval(2.5)) == mid)
    }

    @Test func noteEmitsWhenWindowElapsed() {
        let bridge = persistence()
        let start = Date(timeIntervalSinceReferenceDate: 2_000)
        var writes: [String] = []
        bridge.onDebouncedWrite = { writes.append($0) }
        bridge.markPersisted(locatorString: locator(total: 0.1), totalProgression: 0.1, at: start)

        let next = locator(total: 0.4)
        bridge.note(locatorString: next, totalProgression: 0.4, at: start.addingTimeInterval(2.1))
        #expect(writes == [next])
        #expect(bridge.locatorForFlush() == nil) // already marked persisted
    }

    @Test func progressionNoiseBelowThresholdIsNeverWritten() {
        let bridge = persistence()
        let start = Date(timeIntervalSinceReferenceDate: 3_000)
        var writes: [String] = []
        bridge.onDebouncedWrite = { writes.append($0) }
        bridge.markPersisted(locatorString: locator(total: 0.5), totalProgression: 0.5, at: start)

        // Sub-threshold jitter after the window — still no write.
        let noisy = locator(total: 0.5004)
        bridge.note(locatorString: noisy, totalProgression: 0.5004, at: start.addingTimeInterval(10))
        #expect(writes.isEmpty)
        #expect(bridge.locatorForDebouncedWrite(at: start.addingTimeInterval(10)) == nil)
    }

    @Test func progressionPastThresholdIsWrittenAfterInterval() {
        let bridge = persistence()
        let start = Date(timeIntervalSinceReferenceDate: 4_000)
        var writes: [String] = []
        bridge.onDebouncedWrite = { writes.append($0) }
        bridge.markPersisted(locatorString: locator(total: 0.5), totalProgression: 0.5, at: start)

        let moved = locator(total: 0.52)
        bridge.note(locatorString: moved, totalProgression: 0.52, at: start.addingTimeInterval(2.5))
        #expect(writes == [moved])
    }

    // MARK: Flush

    @Test func flushBypassesTheDebounceWindow() {
        let bridge = persistence()
        let start = Date(timeIntervalSinceReferenceDate: 5_000)
        bridge.markPersisted(locatorString: locator(total: 0), totalProgression: 0, at: start)

        let mid = locator(total: 0.42)
        bridge.record(locatorString: mid, totalProgression: 0.42)
        // Window still open for debounced writes…
        #expect(bridge.locatorForDebouncedWrite(at: start.addingTimeInterval(0.2)) == nil)
        // …but flush always returns the latest.
        #expect(bridge.locatorForFlush() == mid)
        bridge.markPersisted(locatorString: mid, totalProgression: 0.42, at: start.addingTimeInterval(0.2))
        #expect(bridge.locatorForFlush() == nil)
    }

    @Test func flushIsNilWhenNothingChanged() {
        let bridge = persistence()
        let s = locator(total: 0.3)
        bridge.seed(persistedLocatorString: s)
        bridge.markPersisted(locatorString: s, totalProgression: 0.3)
        #expect(bridge.locatorForFlush() == nil)
        #expect(bridge.hasSessionPosition)
    }

    @Test func emptyLocatorIsIgnored() {
        let bridge = persistence()
        bridge.note(locatorString: "", totalProgression: 0.5)
        #expect(bridge.latestLocatorString == nil)
        #expect(bridge.locatorForFlush() == nil)
    }

    // MARK: Seed

    @Test func seedPreventsRewriteOfIdenticalOpenLocator() {
        let bridge = persistence()
        var writes: [String] = []
        bridge.onDebouncedWrite = { writes.append($0) }
        let s = locator(total: 0.25)
        bridge.seed(persistedLocatorString: s)
        // Same string + same progression after open should not write (no prior persist time
        // means interval is open, but progression vs lastPersistedProgression is nil/nil —
        // after seed, lastPersistedProgression is nil so string equality gates).
        bridge.record(locatorString: s, totalProgression: 0.25)
        // Without a prior markPersisted progression, string equality: same as seed → no change
        // once we also mark progression. Simulate post-open baseline fully:
        bridge.markPersisted(locatorString: s, totalProgression: 0.25, at: Date())
        bridge.note(locatorString: s, totalProgression: 0.25, at: Date().addingTimeInterval(5))
        #expect(writes.isEmpty)
    }

    @Test func firstDifferentLocatorAfterSeedCanWrite() {
        // Known risk: seed() clears lastPersistedProgression, so the first post-open
        // note only has progression on the "latest" side. isMeaningfullyChanged must
        // fall through to string inequality (not require a progression delta against
        // a nil baseline) so the first real move after open still persists.
        let bridge = persistence()
        let start = Date(timeIntervalSinceReferenceDate: 8_000)
        var writes: [String] = []
        bridge.onDebouncedWrite = { writes.append($0) }
        let opened = locator(total: 0.25)
        bridge.seed(persistedLocatorString: opened)

        let moved = locator(total: 0.40)
        // No prior markPersisted — seed leaves lastPersistAt nil so the interval is open.
        bridge.note(locatorString: moved, totalProgression: 0.40, at: start)
        #expect(writes == [moved])
        #expect(bridge.locatorForFlush() == nil)
    }

    @Test func identicalStringAfterSeedDoesNotWriteEvenWithProgression() {
        // Counterpart to firstDifferentLocatorAfterSeedCanWrite: replaying the
        // open locator (common on the first locationDidChange) must stay quiet.
        let bridge = persistence()
        var writes: [String] = []
        bridge.onDebouncedWrite = { writes.append($0) }
        let opened = locator(total: 0.25)
        bridge.seed(persistedLocatorString: opened)
        bridge.note(locatorString: opened, totalProgression: 0.25, at: Date())
        #expect(writes.isEmpty)
        #expect(bridge.locatorForFlush() == nil)
    }

    // MARK: SavedWork stamp split

    @Test func debouncedLocatorDoesNotThrashLastReadDateOrLastModified() {
        let work = SavedWork(title: "T", author: "A")
        let opened = Date(timeIntervalSince1970: 1_000)
        work.markProgressModified(opened)
        let lastRead = work.lastReadDate
        let lastMod = work.lastModifiedAt

        let later = Date(timeIntervalSince1970: 1_100)
        work.applyDebouncedReadiumLocator(locator(total: 0.6), at: later)

        #expect(work.readiumLocator == locator(total: 0.6))
        #expect(work.progressModifiedAt == later)
        #expect(work.lastReadDate == lastRead)
        #expect(work.lastModifiedAt == lastMod)
    }

    @Test func fullProgressStampUpdatesShelfAndSyncFields() {
        let work = SavedWork(title: "T", author: "A")
        let t = Date(timeIntervalSince1970: 2_000)
        work.markProgressModified(t)
        #expect(work.lastReadDate == t)
        #expect(work.progressModifiedAt == t)
        #expect(work.lastModifiedAt == t)
    }

    // MARK: Trailing-write gating

    @Test func noiseDoesNotArmATrailingWrite() async {
        // A noise-only note after a real persist must not schedule a trailing
        // emit (and must leave the last-persisted baseline alone).
        let bridge = persistence()
        let start = Date(timeIntervalSinceReferenceDate: 6_000)
        var writes: [String] = []
        bridge.onDebouncedWrite = { writes.append($0) }
        bridge.markPersisted(locatorString: locator(total: 0.5), totalProgression: 0.5, at: start)

        bridge.note(locatorString: locator(total: 0.5004), totalProgression: 0.5004,
                    at: start.addingTimeInterval(0.1))
        // Wait past the debounce window; noise must still not emit.
        try? await Task.sleep(nanoseconds: 2_200_000_000)
        #expect(writes.isEmpty)
    }

    @Test func meaningfulChangeInsideWindowArmsTrailingWrite() async {
        let bridge = persistence()
        let start = Date(timeIntervalSinceReferenceDate: 7_000)
        var writes: [String] = []
        bridge.onDebouncedWrite = { writes.append($0) }
        bridge.markPersisted(locatorString: locator(total: 0.1), totalProgression: 0.1, at: start)

        let moved = locator(total: 0.35)
        bridge.note(locatorString: moved, totalProgression: 0.35, at: start.addingTimeInterval(0.2))
        #expect(writes.isEmpty) // still inside window

        // The trailing write is delivered by a real ~2 s timer. Poll for it
        // rather than sleeping a fixed 2.2 s and asserting once: a loaded
        // machine can delay that timer past any single fixed sleep (this failed
        // exactly that way while a device build ran alongside it, then passed
        // in isolation). What's under test is "a meaningful change eventually
        // arms a trailing write" — not that it lands inside a 2.2 s budget.
        let deadline = Date().addingTimeInterval(10)
        while writes.isEmpty, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(writes == [moved])
    }

    // MARK: Per-work EPUB digest/version guard (T-613)

    @Test func epubWriteGuardDropsStaleCopyWritesAndAllowsCurrentCopyWrites() {
        let work = SavedWork(title: "WIP", author: "Writer")
        work.epubDigest = "digest-v1"
        let staleSession = WorkEPUBWriteGuard(for: work)
        #expect(staleSession.allowsWrite(to: work))

        // Digest change (Update Download / sync replacement) invalidates the open session.
        work.epubDigest = "digest-v2"
        #expect(!staleSession.allowsWrite(to: work))

        // A session opened on the updated copy can write.
        let currentSession = WorkEPUBWriteGuard(for: work)
        #expect(currentSession.allowsWrite(to: work))

        // An un-backfilled empty-digest row still writes after a digest backfill of the
        // same file, and stops once `noteEPUBChanged` records a file replacement.
        let legacyWork = SavedWork(title: "Legacy", author: "Writer")
        #expect(legacyWork.epubDigest.isEmpty)
        let legacySession = WorkEPUBWriteGuard(for: legacyWork)
        legacyWork.epubDigest = "backfilled-same-file"
        #expect(legacySession.allowsWrite(to: legacyWork))
        WorkEPUBWriteGuard.noteEPUBChanged(for: legacyWork.id)
        #expect(!legacySession.allowsWrite(to: legacyWork))
        #expect(WorkEPUBWriteGuard(for: legacyWork).allowsWrite(to: legacyWork))
    }

    @Test func macReaderBridgeIgnoresStaleWriteAfterEPUBChangeAndWritesCurrentCopy() {
        let lengthsOld: [Int?] = [1024, 1024]
        let lengthsNew: [Int?] = [1024, 1024, 2048]
        let work = SavedWork(title: "Mac WIP", author: "Writer")
        work.epubDigest = "digest-v1"

        let oldBridge = ReaderProgressBridge()
        oldBridge.bindEPUB(for: work)
        oldBridge.seed(spine: 1, fraction: 0.2)
        #expect(oldBridge.persist(oldBridge.beginChapter(spine: 1), to: work, resourceLengths: lengthsOld))
        oldBridge.recordProgress(0.6)
        #expect(oldBridge.persist(0.6, to: work, resourceLengths: lengthsOld))
        #expect(work.legacyReaderProgress == 0.8)

        // Simulate Update Download landing a longer EPUB and recomputing the percent to 0.4.
        work.epubDigest = "digest-v2"
        work.legacyReaderProgress = 0.4
        let updatedStamp = Date(timeIntervalSince1970: 5_000)
        work.markProgressModified(updatedStamp)

        oldBridge.recordProgress(0.9)
        #expect(!oldBridge.persist(0.9, to: work, resourceLengths: lengthsOld, at: updatedStamp.addingTimeInterval(10)))
        #expect(work.legacyReaderProgress == 0.4)
        #expect(work.lastScrollFraction == 0.6)
        #expect(work.progressModifiedAt == updatedStamp)

        // A reader opened on the updated EPUB writes normally.
        let newBridge = ReaderProgressBridge()
        newBridge.bindEPUB(for: work)
        newBridge.seed(spine: 1, fraction: 0.6)
        #expect(newBridge.persist(newBridge.beginChapter(spine: 1), to: work, resourceLengths: lengthsNew))
        newBridge.recordProgress(0.8)
        #expect(newBridge.persist(0.8, to: work, resourceLengths: lengthsNew))
        #expect(work.legacyReaderProgress == WorkReadingPosition.publicationProgress(
            spineIndex: 1, chapterFraction: 0.8, resourceLengths: lengthsNew
        ))
    }
}
