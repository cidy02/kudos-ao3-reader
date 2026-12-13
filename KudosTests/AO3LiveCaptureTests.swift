import Foundation
import XCTest
@testable import Kudos

/// **Network test (T-686). Skipped unless `KUDOS_AO3_CAPTURE` names pages**, so normal runs,
/// the gate and CI never touch the network. Run it with the wrapper, which builds into its own
/// DerivedData and runs only this test:
///
///     Scripts/ao3-capture.sh work-123 https://archiveofourown.org/works/123
///
/// Each page is fetched signed out through `AO3Client.fixtureCapturePage` (shared request slot,
/// pacing, maintenance hold, `feature=fixture-capture` User-Agent) and saved unmodified to
/// `~/Kudos_App/ao3-captures/<name>.html` with a provenance sidecar `<name>.json`. Captures are
/// local reference material: never edited, never committed (owner, 2026-12-12). An XCTest case
/// rather than a Swift Testing one so the skip is thrown by `requireRequest`, which
/// `AO3CaptureToolTests` can call directly.
final class AO3LiveCaptureTests: XCTestCase {
    /// The capture asked for in `environment`, or `XCTSkip` when none was.
    static func requireRequest(environment: [String: String]) throws -> AO3FixtureCaptureRequest {
        guard let request = try AO3FixtureCaptureRequest(environment: environment) else {
            throw XCTSkip(
                "Set KUDOS_AO3_CAPTURE (TEST_RUNNER_KUDOS_AO3_CAPTURE for xcodebuild) to capture AO3 pages, "
                    + "or run Scripts/ao3-capture.sh."
            )
        }
        return request
    }

    func testCaptureRequestedPages() async throws {
        let request = try Self.requireRequest(environment: ProcessInfo.processInfo.environment)
        let plan = try AO3FixtureCapturePlan(
            request: request,
            repositoryRoot: AO3FixtureCapturePlan.repositoryRoot,
            now: Date()
        )
        // Signed out: a fresh ephemeral session with no Keychain session and no shared cookies.
        let client = AO3Client(session: URLSession(configuration: AO3Client.makeAnonymousSessionConfiguration()))
        let runner = AO3FixtureCaptureRunner(
            client: client,
            pins: AO3OtwarchivePins.load(repositoryRoot: AO3FixtureCapturePlan.repositoryRoot)
        )
        let report = await runner.run(plan)
        for saved in report.saved {
            // Scripts/ao3-capture.sh prints these lines.
            print("AO3_CAPTURE_SAVED \(saved.htmlURL.path) \(saved.sidecarURL.path)")
        }
        if let stop = report.stop {
            XCTFail(stop.message)
        }
    }
}
