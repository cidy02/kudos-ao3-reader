#if os(iOS)
import Foundation
import Testing
@testable import Kudos

/// The playback loop reads `currentSpeed` when it dispatches each chunk
/// (`synthesis(speed:)` in `OnnxKokoroTTSService.speak`). Capturing the rate
/// once per chapter would leave the second sentence at the old speed.
@MainActor
@Suite("ONNX Kokoro per-chunk speed")
struct OnnxKokoroSpeedTests {
    @Test func aRateChangeReachesTheNextChunk() async throws {
        let speeds = SpeedLog()
        let service = OnnxKokoroTTSService(
            modelDirectory: URL(fileURLWithPath: "/nonexistent-kudos-model")
        )
        service.testSynthesize = { speed, _ in
            let count = speeds.append(speed)
            if count == 1 {
                await service.setRate(2)
            }
            return [0.2, -0.2]
        }

        let started = try await service.speak(units: [
            TTSSpeechUnit(text: "The first sentence ends here. The second sentence ends here.")
        ])
        #expect(started)

        let deadline = ContinuousClock.now + .seconds(2)
        while speeds.snapshot.count < 2, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        service.stop()

        #expect(Array(speeds.snapshot.prefix(2)) == [Float(1), 2])
    }
}

private final class SpeedLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Float] = []

    func append(_ speed: Float) -> Int {
        lock.lock()
        defer { lock.unlock() }
        values.append(speed)
        return values.count
    }

    var snapshot: [Float] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
#endif
