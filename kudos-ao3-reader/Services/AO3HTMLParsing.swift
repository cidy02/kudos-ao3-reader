import Foundation

#if DEBUG
/// Test-only observation hook for verifying that AO3 HTML parses run off the
/// main actor on the cooperative thread pool. Uses `@TaskLocal` so concurrent
/// tasks never race on shared global state and propagation automatically
/// crosses into `@concurrent` calls.
nonisolated enum AO3HTMLParseTelemetry {
    @TaskLocal static var onParse: (@Sendable (_ label: String) -> Void)?
}
#endif

extension AO3Client {
    /// Runs a synchronous AO3 HTML parse on the cooperative thread pool rather
    /// than the caller's actor.
    ///
    /// This target builds with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` and
    /// `SWIFT_APPROACHABLE_CONCURRENCY = YES`, so a plain `nonisolated async`
    /// function inherits the caller's actor (the main actor). `@concurrent` is
    /// what hops off MainActor before SwiftSoup builds the DOM.
    @concurrent
    static func parseOffMainActor<Value: Sendable>(
        label: String,
        _ parse: @Sendable () throws -> Value
    ) async throws -> Value {
        #if DEBUG
        AO3HTMLParseTelemetry.onParse?(label)
        #endif
        return try parse()
    }

    /// Non-throwing variant of `parseOffMainActor(label:_:)`.
    @concurrent
    static func parseOffMainActor<Value: Sendable>(
        label: String,
        _ parse: @Sendable () -> Value
    ) async -> Value {
        #if DEBUG
        AO3HTMLParseTelemetry.onParse?(label)
        #endif
        return parse()
    }
}
