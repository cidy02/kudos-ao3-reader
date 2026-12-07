import Foundation
import Testing
@testable import Kudos

/// Pins AO3's tag-autocomplete contract, which is what keeps the tag names this
/// app sends in AO3's own casing.
///
/// That is not cosmetic. otwarchive looks a tag name up in the DB
/// case-insensitively but computes its "missing" set with a case-*sensitive* Ruby
/// array difference (`taggable_query.rb`), so a wrongly-cased name is treated as
/// both found *and* missing and picks up two filters instead of one — measured on
/// a 92,495-work corpus, `Time Travel` excludes to 89,855 while `time travel`
/// excludes to 89,741. The app never hits that path because every tag in the filter
/// panel comes from these endpoints (`TagSelectField` has no free-text entry), so
/// these constants are load-bearing: a wrong path segment 404s into an empty
/// suggestion list, which looks like "AO3 has no such tag" rather than a failure.
///
/// Every endpoint below was verified live against archiveofourown.org on
/// 2026-08-06.
struct TagAutocompleteTests {
    private func query(_ url: URL) throws -> [String: String] {
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return (components.queryItems ?? []).reduce(into: [:]) { $0[$1.name] = $1.value }
    }

    @Test func everyTagKindHitsItsOwnLiveAO3Endpoint() throws {
        let expected: [(AO3TagKind, String)] = [
            (.fandom, "/autocomplete/fandom"),
            (.character, "/autocomplete/character"),
            (.relationship, "/autocomplete/relationship"),
            (.freeform, "/autocomplete/freeform"),
            (.tag, "/autocomplete/tag")
        ]
        for (kind, path) in expected {
            let url = try #require(AO3Client.autocompleteURL(kind: kind, term: "time"))
            #expect(url.path == path)
            #expect(url.host == "archiveofourown.org")
            #expect(url.scheme == "https")
        }
    }

    @Test func theSearchTermUsesAO3sOwnParameterName() throws {
        let url = try #require(AO3Client.autocompleteURL(kind: .freeform, term: "time travel"))
        // `term`, not `q`/`query`: AO3 ignores an unknown parameter and answers with
        // an unfiltered list, so this typo would not error, it would just suggest
        // the wrong tags.
        #expect(try query(url) == ["term": "time travel"])
    }

    @Test func aBlankTermMakesNoRequest() {
        // nil rather than a URL: the picker calls this on every keystroke, and a
        // request per empty field would spend paced AO3 slots for nothing.
        #expect(AO3Client.autocompleteURL(kind: .fandom, term: "") == nil)
        #expect(AO3Client.autocompleteURL(kind: .fandom, term: "   ") == nil)
        #expect(AO3Client.autocompleteURL(kind: .fandom, term: "\n\t") == nil)
    }

    @Test func surroundingWhitespaceIsTrimmedRatherThanSent() throws {
        let url = try #require(AO3Client.autocompleteURL(kind: .character, term: "  naruto  "))
        #expect(try query(url) == ["term": "naruto"])
    }

    @Test func autocompleteResponsesYieldAO3sCanonicalTagNames() throws {
        // A real response body, copied verbatim from
        // /autocomplete/fandom?term=time on 2026-08-06.
        let body = Data("""
        [{"id":"Once Upon a Time (TV)","name":"Once Upon a Time (TV)"},
         {"id":"Wheel of Time - Robert Jordan","name":"Wheel of Time - Robert Jordan"}]
        """.utf8)
        #expect(try AO3Client.parseAutocomplete(body) == [
            "Once Upon a Time (TV)", "Wheel of Time - Robert Jordan"
        ])
    }

    @Test func theNameFieldIsTakenNotTheID() throws {
        // AO3 sends the same string in both fields today. If that ever diverges,
        // `name` is the label a user picked and the one the search must send back —
        // this pins which field we read rather than relying on them matching.
        let body = Data(#"[{"id":"12345","name":"Time Travel"}]"#.utf8)
        #expect(try AO3Client.parseAutocomplete(body) == ["Time Travel"])
    }

    @Test func anEmptyAutocompleteResponseIsNotAnError() throws {
        // AO3 answers an unmatched term with `[]`. The picker shows "No tags found",
        // which is a different state from a failed request.
        #expect(try AO3Client.parseAutocomplete(Data("[]".utf8)).isEmpty)
    }

    @Test func aMalformedAutocompleteResponseThrows() {
        // Maintenance pages and Cloudflare interstitials are HTML, not JSON. This
        // must surface as an error the picker can show, never as "no tags found".
        #expect(throws: (any Error).self) {
            try AO3Client.parseAutocomplete(Data("<html>maintenance</html>".utf8))
        }
    }

    @Test func tagNamesNeedingEscapingSurviveTheRoundTrip() throws {
        // Real AO3 tags carry slashes, ampersands and quotes ("Rape/Non-Con",
        // "Steve Rogers & Tony Stark"). URLComponents must percent-encode them into
        // the query rather than letting them split it.
        let url = try #require(AO3Client.autocompleteURL(kind: .relationship, term: "Steve & Tony/Bucky"))
        #expect(try query(url) == ["term": "Steve & Tony/Bucky"])
    }

    // MARK: - Fandom-scoped autocomplete (T-665, otwarchive@212662125a)

    @Test func singleFandomScopesCharacterAndRelationshipEndpoints() throws {
        let characterURL = try #require(
            AO3Client.autocompleteURL(kind: .character, term: "ki", fandoms: ["Star Trek"])
        )
        #expect(characterURL.path == "/autocomplete/character_in_fandom")
        #expect(characterURL.host == "archiveofourown.org")
        #expect(try query(characterURL) == ["term": "ki", "fandom": "Star Trek"])

        let relationshipURL = try #require(
            AO3Client.autocompleteURL(kind: .relationship, term: "sp", fandoms: ["Star Trek"])
        )
        #expect(relationshipURL.path == "/autocomplete/relationship_in_fandom")
        #expect(try query(relationshipURL) == ["term": "sp", "fandom": "Star Trek"])
    }

    @Test func twoFandomsWithSpacesAmpersandSlashAndPlusEncodeSafely() throws {
        let fandoms = ["Dungeons & Dragons", "Fate/stay night"]
        let url = try #require(
            AO3Client.autocompleteURL(kind: .character, term: "ar", fandoms: fandoms)
        )
        #expect(url.path == "/autocomplete/character_in_fandom")
        // Verify `&` and space are percent-encoded in the raw query so `&` never
        // splits `fandom` into an extra parameter.
        let rawQuery = try #require(url.query)
        #expect(rawQuery.contains("Dungeons%20%26%20Dragons"))
        #expect(rawQuery.contains("Fate/stay%20night"))
        #expect(try query(url) == [
            "term": "ar",
            "fandom": "Dungeons & Dragons,Fate/stay night"
        ])

        // Plus signs must be `%2B` so Rack/Rails does not decode them as spaces.
        let plusURL = try #require(
            AO3Client.autocompleteURL(kind: .relationship, term: "a+b", fandoms: ["Love+Plus", "  Love+plus  "])
        )
        let plusRaw = try #require(plusURL.query)
        #expect(plusRaw.contains("term=a%2Bb"))
        #expect(plusRaw.contains("fandom=Love%2BPlus"))
        #expect(try query(plusURL) == ["term": "a+b", "fandom": "Love+Plus"])
    }

    @Test func unscopedFallbackWhenNoFandomChosenOrKindHasNoScopedRoute() throws {
        // Empty or blank-only fandoms fall back to the unscoped route with no `fandom` param.
        for emptyFandoms in [[], ["", "   ", "\n"]] {
            let charURL = try #require(
                AO3Client.autocompleteURL(kind: .character, term: "ki", fandoms: emptyFandoms)
            )
            #expect(charURL.path == "/autocomplete/character")
            #expect(try query(charURL) == ["term": "ki"])

            let relURL = try #require(
                AO3Client.autocompleteURL(kind: .relationship, term: "sp", fandoms: emptyFandoms)
            )
            #expect(relURL.path == "/autocomplete/relationship")
            #expect(try query(relURL) == ["term": "sp"])
        }

        // Fandom, Freeform, and Tag have no `*_in_fandom` route in otwarchive, so they
        // stay unscoped even when fandoms are selected in the filter panel.
        for (kind, path) in [
            (AO3TagKind.fandom, "/autocomplete/fandom"),
            (.freeform, "/autocomplete/freeform"),
            (.tag, "/autocomplete/tag")
        ] {
            let url = try #require(
                AO3Client.autocompleteURL(kind: kind, term: "fl", fandoms: ["Star Trek"])
            )
            #expect(url.path == path)
            #expect(try query(url) == ["term": "fl"])
        }
    }
}

// MARK: - Scoped client fetch & TagPickerAutocompleteController (T-665)

private final class AutocompleteStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var recordedURLs: [URL] = []
    private static var responseBody = Data("[]".utf8)

    static func reset(body: Data) {
        lock.lock()
        recordedURLs = []
        responseBody = body
        lock.unlock()
    }

    static var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return recordedURLs
    }

    // swiftlint:disable:next static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }

    // swiftlint:disable:next static_over_final_class
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(string: "https://archiveofourown.org/")!
        Self.lock.lock()
        Self.recordedURLs.append(url)
        let body = Self.responseBody
        Self.lock.unlock()
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Deterministic per-invocation gate for testing debounce/cancel without real sleeps.
private actor AutocompleteTestGate {
    private struct Slot {
        var started = false
        var cancelled = false
        var startWaiters: [CheckedContinuation<Void, Never>] = []
        var resumeContinuation: CheckedContinuation<Void, any Error>?
        var pendingResume: Result<Void, any Error>?
    }

    private var slots: [Int: Slot] = [:]
    private var nextIndex = 0
    private(set) var durations: [Duration] = []

    func enter(duration: Duration? = nil) async throws {
        let index = nextIndex
        nextIndex += 1
        if let duration { durations.append(duration) }
        try await withTaskCancellationHandler {
            try await self.suspendSlot(index: index)
        } onCancel: {
            Task { await self.markCancelled(index: index) }
        }
    }

    private func suspendSlot(index: Int) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            var slot = slots[index] ?? Slot()
            slot.started = true
            let waiters = slot.startWaiters
            slot.startWaiters = []
            if slot.cancelled {
                slots[index] = slot
                waiters.forEach { $0.resume() }
                continuation.resume(throwing: CancellationError())
                return
            }
            if let pending = slot.pendingResume {
                slot.pendingResume = nil
                slots[index] = slot
                waiters.forEach { $0.resume() }
                continuation.resume(with: pending)
                return
            }
            slot.resumeContinuation = continuation
            slots[index] = slot
            waiters.forEach { $0.resume() }
        }
    }

    private func markCancelled(index: Int) {
        var slot = slots[index] ?? Slot()
        slot.cancelled = true
        let continuation = slot.resumeContinuation
        slot.resumeContinuation = nil
        slots[index] = slot
        continuation?.resume(throwing: CancellationError())
    }

    func waitUntilStarted(index: Int) async {
        if slots[index]?.started == true { return }
        await withCheckedContinuation { continuation in
            var slot = slots[index] ?? Slot()
            slot.startWaiters.append(continuation)
            slots[index] = slot
        }
    }

    func resume(index: Int) {
        var slot = slots[index] ?? Slot()
        if let continuation = slot.resumeContinuation {
            slot.resumeContinuation = nil
            slots[index] = slot
            continuation.resume()
        } else if !slot.cancelled {
            slot.pendingResume = .success(())
            slots[index] = slot
        }
    }

    var callCount: Int { nextIndex }
}

private actor RecordedAutocompleteFetches {
    struct Call: Equatable, Sendable {
        let kind: AO3TagKind
        let term: String
        let fandoms: [String]
    }

    private(set) var calls: [Call] = []

    func record(kind: AO3TagKind, term: String, fandoms: [String]) {
        calls.append(Call(kind: kind, term: term, fandoms: fandoms))
    }
}

private actor RecordedPacerWaits {
    private(set) var waits: [TimeInterval] = []
    func record(_ wait: TimeInterval) { waits.append(wait) }
}

@Suite(.serialized)
struct TagAutocompleteBehaviorTests {
    @Test func clientScopedAutocompleteRequestsScopedEndpointPacesAndParsesJSON() async throws {
        let fixture = Data("""
        [{"id":"James T. Kirk","name":"James T. Kirk"},
         {"id":"Nyota Uhura","name":"Nyota Uhura"}]
        """.utf8)
        AutocompleteStubProtocol.reset(body: fixture)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AutocompleteStubProtocol.self]
        let pacerWaits = RecordedPacerWaits()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let client = AO3Client(
            session: URLSession(configuration: config),
            paceSleep: { wait in await pacerWaits.record(wait) },
            clock: { fixedNow }
        )

        let first = try await client.autocompleteTags(
            kind: .character,
            term: "ki",
            fandoms: ["Star Trek"]
        )
        #expect(first == ["James T. Kirk", "Nyota Uhura"])

        // A second immediate request must go through AO3Client's pacer.
        _ = try await client.autocompleteTags(
            kind: .relationship,
            term: "sp",
            fandoms: ["Star Trek", "Star Trek (2009 Reboot)"]
        )

        let urls = AutocompleteStubProtocol.urls
        #expect(urls.count == 2)
        #expect(urls[0].path == "/autocomplete/character_in_fandom")
        #expect(urls[1].path == "/autocomplete/relationship_in_fandom")
        let waits = await pacerWaits.waits
        #expect(waits.count == 1)
        #expect(waits[0] >= 0.6)
    }

    @Test @MainActor func pickerEnforcesTwoCharacterFloor() async {
        let sleepGate = AutocompleteTestGate()
        let recorded = RecordedAutocompleteFetches()
        let controller = TagPickerAutocompleteController(
            sleep: { duration in try await sleepGate.enter(duration: duration) },
            fetch: { kind, term, fandoms in
                await recorded.record(kind: kind, term: term, fandoms: fandoms)
                return ["James T. Kirk"]
            }
        )

        for tooShort in ["", "   ", "k", " k ", "\tk\n"] {
            controller.update(query: tooShort, kind: .character, fandoms: ["Star Trek"])
            await controller.waitForIdle()
            #expect(!controller.isSearching)
            #expect(controller.results.isEmpty)
        }
        #expect(await sleepGate.callCount == 0)
        #expect(await recorded.calls.isEmpty)

        // Two trimmed characters pass the floor, wait ≥ 300 ms, and pass fandoms through.
        controller.update(query: "  ki  ", kind: .character, fandoms: ["Star Trek"])
        #expect(controller.isSearching)
        await sleepGate.waitUntilStarted(index: 0)
        let durations = await sleepGate.durations
        #expect(durations == [.milliseconds(300)])
        await sleepGate.resume(index: 0)
        await controller.waitForIdle()

        #expect(!controller.isSearching)
        #expect(controller.results == ["James T. Kirk"])
        #expect(await recorded.calls == [
            .init(kind: .character, term: "ki", fandoms: ["Star Trek"])
        ])

        // Deleting back below 2 characters clears results without fetching.
        controller.update(query: "k", kind: .character, fandoms: ["Star Trek"])
        await controller.waitForIdle()
        #expect(!controller.isSearching)
        #expect(controller.results.isEmpty)
        #expect(await recorded.calls.count == 1)
    }

    @Test @MainActor func pickerDebouncesAndCancelsSupersededTermBeforeFetching() async {
        let sleepGate = AutocompleteTestGate()
        let recorded = RecordedAutocompleteFetches()
        let controller = TagPickerAutocompleteController(
            sleep: { duration in try await sleepGate.enter(duration: duration) },
            fetch: { kind, term, fandoms in
                await recorded.record(kind: kind, term: term, fandoms: fandoms)
                return ["Result for \(term)"]
            }
        )

        controller.update(query: "ki", kind: .character, fandoms: ["Star Trek"])
        await sleepGate.waitUntilStarted(index: 0)
        #expect(await recorded.calls.isEmpty)

        // Term changes before debounce completes: first sleep is cancelled and never fetches.
        controller.update(query: "kir", kind: .character, fandoms: ["Star Trek"])
        await sleepGate.waitUntilStarted(index: 1)
        // Resume both slots: slot 0 is already cancelled (so resuming it cannot hang if
        // cancellation were broken, and instead proves "ki" never reaches `fetch`).
        await sleepGate.resume(index: 0)
        await sleepGate.resume(index: 1)
        await controller.waitForIdle()

        #expect(await recorded.calls == [
            .init(kind: .character, term: "kir", fandoms: ["Star Trek"])
        ])
        #expect(controller.results == ["Result for kir"])
        #expect(!controller.isSearching)
    }

    @Test @MainActor func pickerCancelsInFlightRequestWhenTermChanges() async {
        let fetchGate = AutocompleteTestGate()
        let recorded = RecordedAutocompleteFetches()
        let firstCancelled = RecordedPacerWaits()
        let controller = TagPickerAutocompleteController(
            sleep: { _ in },
            fetch: { kind, term, fandoms in
                await recorded.record(kind: kind, term: term, fandoms: fandoms)
                do {
                    try await fetchGate.enter()
                    if term == "ki", Task.isCancelled {
                        await firstCancelled.record(1)
                    }
                } catch is CancellationError {
                    if term == "ki" {
                        await firstCancelled.record(1)
                    }
                    throw CancellationError()
                }
                return ["Match: \(term)"]
            }
        )

        controller.update(query: "ki", kind: .relationship, fandoms: ["Star Trek", "Star Trek (2009 Reboot)"])
        await fetchGate.waitUntilStarted(index: 0)

        // New term arrives while the first request is in flight.
        controller.update(query: "sp", kind: .relationship, fandoms: ["Star Trek", "Star Trek (2009 Reboot)"])
        await fetchGate.waitUntilStarted(index: 1)
        await fetchGate.resume(index: 0)
        await fetchGate.resume(index: 1)
        await controller.waitForIdle()

        #expect(await firstCancelled.waits == [1])
        #expect(await recorded.calls == [
            .init(kind: .relationship, term: "ki", fandoms: ["Star Trek", "Star Trek (2009 Reboot)"]),
            .init(kind: .relationship, term: "sp", fandoms: ["Star Trek", "Star Trek (2009 Reboot)"])
        ])
        #expect(controller.results == ["Match: sp"])
        #expect(!controller.isSearching)
    }

    @Test @MainActor func pickerCancelStopsPendingSearch() async {
        let sleepGate = AutocompleteTestGate()
        let recorded = RecordedAutocompleteFetches()
        let controller = TagPickerAutocompleteController(
            sleep: { duration in try await sleepGate.enter(duration: duration) },
            fetch: { kind, term, fandoms in
                await recorded.record(kind: kind, term: term, fandoms: fandoms)
                return ["Unexpected"]
            }
        )

        controller.update(query: "ki", kind: .character, fandoms: ["Star Trek"])
        await sleepGate.waitUntilStarted(index: 0)

        controller.cancel()
        await sleepGate.resume(index: 0)
        await controller.waitForIdle()

        #expect(!controller.isSearching)
        #expect(await recorded.calls.isEmpty)
    }
}
