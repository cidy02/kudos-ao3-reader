#if os(iOS)
import AVFoundation
import Foundation
import OSLog
import os
import ReadiumNavigator
import ReadiumShared

#if canImport(FluidAudio)
import FluidAudio
#else
// Deliberately loud. This engine is the ONLY fallback for the Core ML path:
// the libBNNS fault it covers (FluidAudio #817) is a SIGSEGV, so nothing can
// catch it at runtime. Silently compiling this file away leaves Kokoro users
// dropping straight to Apple TTS. (FluidAudio supplies the text frontend.)
#error("FluidAudio is not linked; the ONNX Kokoro engine needs its English frontend")
#endif

/// Offline Kokoro v1.0 TTS via ONNX Runtime, playing through `AVAudioEngine`.
///
/// Text → Misaki IPA through FluidAudio's `KokoroAneEnglishTextFrontend`
/// (NeMo-style normalisation, the Misaki lexicon, the reader's pronunciation
/// overrides, BART G2P for unknown words — no eSpeak), IPA → Kokoro token ids
/// through `vocab.json`, then one ONNX Runtime run of `kokoro-v1.0(.int8).onnx`
/// per sentence with the voice's style row (`KudosKokoroOnnx.c`, ONNX Runtime's
/// C API). Playback, chunking, pause, energy and highlighting are unchanged
/// from the sherpa-onnx engine this replaced.
@MainActor
public final class OnnxKokoroTTSService: TTSService {

    public private(set) var status: TTSServiceStatus = .stopped {
        didSet { onStatusChange?(status) }
    }

    public private(set) var spokenText: String = "" {
        didSet { onSpokenTextChange?(spokenText) }
    }

    public private(set) var speechEnergy: Double = 0
    public private(set) var speechEnergySeed: Double = 0

    public var availableVoices: [TTSVoice]

    public var onStatusChange: ((TTSServiceStatus) -> Void)?
    public var onSpokenTextChange: ((String) -> Void)?
    public var onSpeechEnergyPulse: ((Double, Double) -> Void)?
    public var onSpeechSpectrum: ((SpeechSpectrum) -> Void)?
    public var onAudible: ((Locator) -> Void)?
    public var onSpokenRange: ((Locator) -> Void)?

    private var activeTask: Task<Void, Never>?
    private var playbackGeneration: UInt64 = 0
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var playerAttached = false
    private var playbackFormat: AVAudioFormat?
    private var hasScheduledPlayback = false
    private var playbackStartedAt: Date?
    private var pauseWaiters: [CheckedContinuation<Void, Never>] = []
    private var speechEnergyTask: Task<Void, Never>?
    private var speechEnergyEnvelopes: [SpeechEnergyEnvelope] = []
    private var speechEnergyWaiter: CheckedContinuation<SpeechEnergyEnvelope?, Never>?

    private var kokoro: OnnxKokoroEngine?
    /// Revision of the pronunciation overrides last handed to the frontend.
    private var lexiconRevision: String?
    private let pronunciations = KokoroPronunciationStore()
    private let guessedWords = CoreMLKokoroTTSService.GuessedWordCollector()
    private let modelDirectory: URL
    private let modelPack: KokoroModelPack
    private let executionProvider: KokoroExecutionProvider
    private nonisolated static let synthesisQueue = DispatchQueue(
        label: "com.cidy02.Kudos.tts.synthesis",
        qos: .userInitiated
    )
    private static let requiredFollowingAudioSeconds = 1.5

    private var currentSpeed: Float = 1.0
    private var currentVoice = "af_heart"

    /// Preserves the ordinary Int8/CPU construction path for callers which
    /// do not need the Settings-driven benchmark configuration.
    public convenience init(modelDirectory: URL) {
        self.init(
            modelDirectory: modelDirectory,
            modelPack: .int8V10,
            executionProvider: .cpu
        )
    }

    init(
        modelDirectory: URL,
        modelPack: KokoroModelPack,
        executionProvider: KokoroExecutionProvider
    ) {
        self.modelDirectory = modelDirectory
        self.modelPack = modelPack
        self.executionProvider = executionProvider
        availableVoices = KokoroVoiceCatalog.installedVoices(
            in: modelDirectory.appendingPathComponent(
                KokoroRuntimeFingerprint.voicesDirectoryName,
                isDirectory: true
            )
        )
        currentVoice = KokoroVoiceCatalog.defaultIdentifier(among: availableVoices)
        attachPlayerNodeIfNeeded()
    }

    @discardableResult
    public func speak(units: [TTSSpeechUnit]) async throws -> Bool {
        resetPlayback(notifyStopped: false)
        let generation = playbackGeneration

        // One sentence per model run. Supplying complete sentence units
        // preserves punctuation/prosody and avoids handing the model a short
        // paragraph that can end mid-thought.
        let chunks = TTSSpeechUnit.sentenceChunks(from: units)
        guard !chunks.isEmpty else { return false }

        // Creating the ONNX session takes long enough on a cold start (and twice
        // that after a failed provider) to freeze transport and reader dismissal if
        // it ran on the main actor, so it runs on `synthesisQueue`.
        #if DEBUG
        // A test that supplies samples never loads the pack or the audio graph.
        // The playback loop below is still the production one, including the
        // per-chunk speed read.
        let seamed = testSynthesize != nil
        #else
        let seamed = false
        #endif
        let loadedEngine: OnnxKokoroEngine?
        if seamed {
            loadedEngine = nil
        } else {
            let loaded = await loadEngineIfNeeded()
            // Stop, reader close or a newer `speak` landed during the load: do not
            // touch the audio session or the engine for a request nobody owns.
            guard !Task.isCancelled, playbackGeneration == generation else { return false }
            guard loaded, let kokoro else {
                Log.tts.error("Kokoro engine unavailable — model missing or failed to load")
                status = .unavailable
                return false
            }

            // The reader's pronunciation overrides can change between calls; the
            // frontend rebuilds its word map only when they actually did.
            let (lexicon, revision) = pronunciations.resolved()
            if revision != lexiconRevision {
                await kokoro.frontend.setCustomLexicon(lexicon)
                lexiconRevision = revision
                guard !Task.isCancelled, playbackGeneration == generation else { return false }
            }
            loadedEngine = kokoro
        }

        let sampleRate = OnnxKokoroEngine.sampleRate
        if !seamed {
            try activateAudioSession()
            configureEngineGraph(sampleRate: sampleRate)

            do {
                try engine.start()
            } catch {
                Log.tts.error("AVAudioEngine.start failed: \(error.localizedDescription, privacy: .public)")
                status = .unavailable
                throw error
            }
        }

        status = .playing
        let voice = currentVoice
        #if DEBUG
        let testSamples = testSynthesize
        #endif

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // Speed is an argument because this nested function is nonisolated: under
            // the project's default actor isolation it does not inherit the task, so
            // it cannot read `currentSpeed`. Each call site below reads the property
            // on this main-actor loop, at dispatch, the way the Core ML loop reads it
            // per utterance. A rate change mid-chapter then reaches the next sentence
            // (and its pause, which `enqueue` scales by the same live speed).
            func synthesis(speed: Float) -> SynthesisRequest {
                #if DEBUG
                SynthesisRequest(
                    engine: loadedEngine,
                    voice: voice,
                    speed: speed,
                    sampleRate: sampleRate,
                    testSamples: testSamples
                )
                #else
                SynthesisRequest(
                    engine: loadedEngine,
                    voice: voice,
                    speed: speed,
                    sampleRate: sampleRate
                )
                #endif
            }
            var primed: [GeneratedTextChunk] = []
            var nextStartIndex = 0
            var sourceExhausted = false

            // Keep enough generated PCM *after* the currently playing buffer
            // to cover a slow following inference. This is deliberately a
            // bounded in-memory audio cache: normally 1.5 seconds of following
            // audio, not an unbounded chapter cache. A sentence can overshoot
            // the target because sentence boundaries remain intact.
            while !Task.isCancelled,
                  self.playbackGeneration == generation,
                  KokoroPlaybackAnalysis.needsMoreQueuedAudio(
                    queuedAudioSeconds: primed.map {
                        Double($0.generated.samples.count) / sampleRate
                    },
                    requiredFollowingAudioSeconds: Self.requiredFollowingAudioSeconds
                  ) {
                await self.waitWhilePaused()
                guard !Task.isCancelled, self.playbackGeneration == generation, self.status != .stopped else { return }

                guard let next = await Self.generateNextAudibleChunk(
                    request: synthesis(speed: self.currentSpeed),
                    chunks: chunks,
                    startingAt: nextStartIndex
                ) else {
                    sourceExhausted = true
                    break
                }
                primed.append(next)
                nextStartIndex = next.index + 1
            }

            guard !Task.isCancelled, self.playbackGeneration == generation else { return }
            guard !primed.isEmpty else {
                self.failStartup()
                return
            }

            // Queue the first audio *before* announcing it. The controller moves the
            // page and saves the reading position on the announcement, so a buffer
            // that cannot be queued must fail the start with nothing committed.
            // Nothing plays yet (the player node is started below), so a paused
            // skip can still hold the whole initial lead for Resume.
            var queued: [(chunk: GeneratedTextChunk, playback: ScheduledPlayback)] = []
            for chunk in primed {
                guard let playback = self.enqueue(
                    unit: chunk.unit,
                    samples: chunk.generated.samples,
                    energyEnvelope: chunk.generated.energyEnvelope,
                    seed: Double.random(in: 0...1),
                    startsPlayback: false,
                    allowsPaused: true
                ) else {
                    self.failStartup()
                    return
                }
                queued.append((chunk, playback))
            }

            // Hold the whole queued lead while paused. Nothing is announced here: the
            // reader moves when the energy pump (below) reaches this unit, i.e. once
            // the player node is really playing it (`onAudible`).
            await self.waitWhilePaused()
            guard !Task.isCancelled, self.playbackGeneration == generation, self.status == .playing else { return }

            self.startPlayerIfNeeded()
            let followingAudioSeconds = queued.dropFirst()
                .map { $0.playback.audioSeconds }
                .reduce(0, +)
            let primingMessage = (
                "Kokoro playback primed with \(queued.count) PCM buffers; "
                    + "followingAudio=\(followingAudioSeconds)s"
            )
            Log.tts.debug("\(primingMessage, privacy: .public)")

            while !Task.isCancelled, self.playbackGeneration == generation {
                await self.waitWhilePaused()
                guard !Task.isCancelled, self.playbackGeneration == generation, self.status != .stopped else { return }

                if !sourceExhausted,
                   KokoroPlaybackAnalysis.needsMoreQueuedAudio(
                    queuedAudioSeconds: queued.map { $0.playback.audioSeconds },
                    requiredFollowingAudioSeconds: Self.requiredFollowingAudioSeconds
                   ) {
                    guard let next = await Self.generateNextAudibleChunk(
                        request: synthesis(speed: self.currentSpeed),
                        chunks: chunks,
                        startingAt: nextStartIndex
                    ) else {
                        sourceExhausted = true
                        continue
                    }
                    nextStartIndex = next.index + 1

                    await self.waitWhilePaused()
                    guard !Task.isCancelled, self.playbackGeneration == generation, self.status == .playing else {
                        return
                    }
                    guard let playback = self.enqueue(
                        unit: next.unit,
                        samples: next.generated.samples,
                        energyEnvelope: next.generated.energyEnvelope,
                        seed: Double.random(in: 0...1)
                    ) else {
                        Log.tts.error("Kokoro could not enqueue a generated audio buffer")
                        await self.waitForPlaybackDrain()
                        break
                    }
                    queued.append((next, playback))
                    continue
                }

                guard !queued.isEmpty else { break }
                let oldest = queued.removeFirst()
                await self.waitUntilConsumed(oldest.playback)
                guard !Task.isCancelled, self.playbackGeneration == generation, self.status != .stopped else { return }

                if sourceExhausted, queued.isEmpty {
                    await self.waitForPlaybackDrain()
                    break
                }
            }

            guard !Task.isCancelled, self.playbackGeneration == generation else { return }
            self.finishNaturally()
        }
        return true
    }

    public func pause() {
        guard status == .playing else { return }
        playerNode.pause()
        status = .paused
    }

    public func resume() {
        guard status == .paused else { return }
        if !engine.isRunning {
            do {
                try restartAudioEngine()
            } catch {
                // An interruption or route change stopped the engine and it cannot
                // come back: publishing `.playing` over a dead node would show Pause
                // with no audio and a queue that never drains. End it instead.
                Log.tts.error("Kokoro resume failed: \(error.localizedDescription, privacy: .public)")
                resetPlayback(notifyStopped: false)
                status = .unavailable
                return
            }
        }
        status = .playing
        startPlayerIfNeeded()
        resumePauseWaiters()
    }

    private func restartAudioEngine() throws {
        #if DEBUG
        if let testRestartEngine { try testRestartEngine(); return }
        #endif
        try engine.start()
    }

    #if DEBUG
    var testRestartEngine: (() throws -> Void)?
    /// Puts a fresh (never-spoken) service into `.paused` so `resume()` can be driven.
    func pauseForTests() {
        status = .paused
    }
    /// Replaces the ONNX run. The float is the speed the chunk was dispatched
    /// with (`request.speed`, the same value `synthesize` receives). Nil in the app.
    var testSynthesize: (@Sendable (_ speed: Float, _ text: String) async -> [Float])?
    #endif

    public func stop() {
        resetPlayback(notifyStopped: true)
        guessedWords.flush()
    }

    public func setVoice(id: String) {
        // A sherpa-onnx speaker number ("3") is rewritten to its v1.0 voice
        // before it gets here (`ReaderSpeechController.applyPreferences` and
        // `TTSDownloadManager.init` call
        // `ReaderSpeechPreferences.migrateLegacySherpaVoiceIdentifier()`).
        if availableVoices.contains(where: { $0.identifier == id }) {
            currentVoice = id
        }
    }

    public func setRate(_ rate: Float) {
        currentSpeed = max(0.5, min(2.0, rate))
    }

    public func setPitch(_: Float) {
        // Kokoro has no pitch control.
    }

    // MARK: - Engine

    /// Shared by overlapping `speak` calls so a second request waits for the load
    /// already running instead of building a second session.
    private var loadTask: Task<OnnxKokoroEngine?, Never>?

    /// Loads the model off the main actor (the ONNX session on
    /// `synthesisQueue`). The result is kept even when the request that asked
    /// for it was superseded meanwhile (it is the engine's cache, not that
    /// request's playback); the caller re-checks its own generation before
    /// using it.
    private func loadEngineIfNeeded() async -> Bool {
        if kokoro != nil { return true }

        let task: Task<OnnxKokoroEngine?, Never>
        if let existing = loadTask {
            task = existing
        } else {
            let directory = modelDirectory
            let pack = modelPack
            let provider = executionProvider
            let collector = guessedWords
            task = Task.detached(priority: .userInitiated) {
                await OnnxKokoroEngine.load(
                    modelDirectory: directory,
                    modelPack: pack,
                    executionProvider: provider,
                    queue: Self.synthesisQueue,
                    onGuessedWord: { collector.add($0) }
                )
            }
            loadTask = task
        }
        let loaded = await task.value
        if loadTask == task { loadTask = nil }
        if kokoro != nil { return true }
        guard let loaded else { return false }

        kokoro = loaded
        lexiconRevision = nil
        let loadMessage: String
        if loaded.usedProvider == executionProvider {
            loadMessage = "Kokoro loaded \(modelPack.rawValue); "
                + "provider-request=\(executionProvider.rawValue)"
        } else {
            loadMessage = "Kokoro loaded \(modelPack.rawValue); "
                + "provider-request=\(executionProvider.rawValue); "
                + "provider-retry=\(loaded.usedProvider.rawValue)"
        }
        Log.tts.info("\(loadMessage, privacy: .public)")
        return true
    }

    private func attachPlayerNodeIfNeeded() {
        guard !playerAttached else { return }
        engine.attach(playerNode)
        playerAttached = true
    }

    private func configureEngineGraph(sampleRate: Double) {
        attachPlayerNodeIfNeeded()
        engine.disconnectNodeOutput(playerNode)
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        )
        playbackFormat = format
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
    }

    private func activateAudioSession() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playback,
            mode: .spokenAudio,
            policy: .longFormAudio,
            options: []
        )
        try session.setActive(true)
        #endif
    }

    private nonisolated struct GeneratedChunk: Sendable {
        let samples: [Float]
        let energyEnvelope: [Double]

        static let empty = GeneratedChunk(samples: [], energyEnvelope: [])
    }

    private nonisolated struct SynthesisRequest: Sendable {
        /// Nil only for the test seam, which never loads a session. The app
        /// always passes the engine `speak` just loaded.
        let engine: OnnxKokoroEngine?
        let voice: String
        let speed: Float
        let sampleRate: Double
        #if DEBUG
        let testSamples: (@Sendable (_ speed: Float, _ text: String) async -> [Float])?
        #endif
    }

    private struct GeneratedTextChunk: Sendable {
        let index: Int
        let unit: TTSSpeechUnit
        let generated: GeneratedChunk
    }

    private struct SpeechEnergyEnvelope: Sendable {
        let levels: [Double]
        let seed: Double
        let unit: TTSSpeechUnit
    }

    private struct ScheduledPlayback {
        let consumption: AsyncStream<Void>
        let scheduledAt: Date
        let audioSeconds: Double
    }

    /// Schedules a buffer immediately and exposes its data-consumed event. The
    /// event is intentionally used only to bound lookahead, never as audible
    /// playback completion.
    private func enqueue(
        unit: TTSSpeechUnit,
        samples: [Float],
        energyEnvelope: [Double],
        seed: Double,
        startsPlayback: Bool = true,
        allowsPaused: Bool = false
    ) -> ScheduledPlayback? {
        guard status == .playing || (allowsPaused && status == .paused), !Task.isCancelled else {
            return nil
        }
        guard let format = playbackFormat else { return nil }

        // Structural silence, appended to the clip itself.
        //
        // Clips queue back to back, so the only gap between them was
        // whatever the generation boundary happened to cost — a chapter break
        // and a mid-sentence split sounded identical, and the pause sliders
        // in Developer Settings did nothing on this engine. Zero samples are
        // the whole mechanism: no scheduling change, and `nil` (an unclassified
        // unit) pads nothing, so any caller that predates this is unaffected.
        // Divided by speed for the same reason `KokoroPauseAssembler` does it:
        // the model compresses the *speech* at 1.5x but a fixed-second pause
        // stays put, so gaps ran ~50% long at high rates and short at low.
        // A pause is a fraction of the surrounding speech, not a duration.
        let silenceScale = Double(max(0.1, currentSpeed))
        let silenceFrames = Int(
            (unit.pauseAfter?.pauseSeconds ?? 0) / silenceScale * format.sampleRate
        )
        // Trimmed before the pause is appended, for the same reason the Core ML
        // assembler does it: otherwise the structural gap stacks on whatever
        // edge silence the model already emitted, and an ellipsis at a
        // paragraph end runs roughly twice as long as asked. A clip with no
        // trailing silence comes back unchanged.
        let speech = KokoroPauseAssembler.trimEdgeSilence(
            samples: samples, sampleRate: format.sampleRate
        )
        let totalFrames = speech.count + max(0, silenceFrames)
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(totalFrames)
        ) else { return nil }

        buffer.frameLength = AVAudioFrameCount(totalFrames)
        guard let dest = buffer.floatChannelData?[0] else { return nil }
        speech.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            dest.update(from: base, count: speech.count)
        }
        if totalFrames > speech.count {
            dest.advanced(by: speech.count)
                .update(repeating: 0, count: totalFrames - speech.count)
        }

        let playerNode = playerNode
        let scheduledAt = Date()
        // Counts the silence: this figure feeds the queue floor, which asks
        // how much wall-clock audio is scheduled ahead, not how much of it is
        // speech.
        let audioSeconds = Double(totalFrames) / format.sampleRate
        var streamContinuation: AsyncStream<Void>.Continuation?
        let consumption = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) {
            streamContinuation = $0
        }
        guard let streamContinuation else { return nil }

        playerNode.scheduleBuffer(buffer) {
            streamContinuation.yield()
            streamContinuation.finish()
        }
        hasScheduledPlayback = true
        enqueueSpeechEnergy(
            energyEnvelope,
            seed: seed,
            unit: unit
        )
        if startsPlayback {
            startPlayerIfNeeded()
        }
        return ScheduledPlayback(
            consumption: consumption,
            scheduledAt: scheduledAt,
            audioSeconds: audioSeconds
        )
    }

    private func startPlayerIfNeeded() {
        guard hasScheduledPlayback, !playerNode.isPlaying, status == .playing, engine.isRunning else { return }
        if playbackStartedAt == nil {
            playbackStartedAt = Date()
        }
        playerNode.play()
        startSpeechEnergyPulsesIfNeeded()
    }

    private func waitUntilConsumed(_ playback: ScheduledPlayback) async {
        var iterator = playback.consumption.makeAsyncIterator()
        _ = await iterator.next()
        let playerElapsed = playbackStartedAt.map { Date().timeIntervalSince($0) }
        let diagnosticMessage = "Kokoro buffer data-consumed; "
            + "queuedFor=\(Date().timeIntervalSince(playback.scheduledAt))s, "
            + "sincePlayerStart=\(playerElapsed ?? -1)s, audio=\(playback.audioSeconds)s"
        Log.tts.debug("\(diagnosticMessage, privacy: .public)")
    }

    /// The default scheduling callback above can fire before a buffer is audible.
    /// A one-frame silent marker waits for the tail of the final real buffer
    /// without making every refill wait for `.dataPlayedBack`.
    private func waitForPlaybackDrain() async {
        await waitWhilePaused()
        guard status == .playing, !Task.isCancelled else { return }
        guard let format = playbackFormat,
              let marker = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1)
        else { return }

        marker.frameLength = 1
        marker.floatChannelData?[0][0] = 0

        let playerNode = playerNode
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            playerNode.scheduleBuffer(
                marker,
                completionCallbackType: .dataPlayedBack
            ) { _ in
                continuation.resume()
            }
        }
    }

    private func waitWhilePaused() async {
        while status == .paused, !Task.isCancelled {
            await withCheckedContinuation { pauseWaiters.append($0) }
        }
    }

    private func resumePauseWaiters() {
        let waiters = pauseWaiters
        pauseWaiters = []
        waiters.forEach { $0.resume() }
    }

    private func resetPlayback(notifyStopped: Bool) {
        playbackGeneration &+= 1
        activeTask?.cancel()
        activeTask = nil
        stopSpeechEnergyPulses()
        playerNode.stop()
        hasScheduledPlayback = false
        playbackStartedAt = nil
        if engine.isRunning {
            engine.stop()
        }
        resumePauseWaiters()
        spokenText = ""
        speechEnergy = 0
        speechEnergySeed = 0
        if notifyStopped, status != .unavailable {
            status = .stopped
        }
    }

    /// The first audio could not be produced or queued. Nothing was announced, so
    /// the controller sees a plain zero-audio stop (paused or not) and moves on or
    /// reports it; it must never be left holding a paused/playing engine with no
    /// audio behind it.
    private func failStartup() {
        guard !Task.isCancelled else { return }
        activeTask = nil
        stopSpeechEnergyPulses()
        playerNode.stop()
        hasScheduledPlayback = false
        playbackStartedAt = nil
        if engine.isRunning {
            engine.stop()
        }
        resumePauseWaiters()
        spokenText = ""
        speechEnergy = 0
        speechEnergySeed = 0
        if status == .playing || status == .paused {
            status = .stopped
        }
    }

    private func finishNaturally() {
        guard !Task.isCancelled else { return }
        activeTask = nil
        stopSpeechEnergyPulses()
        playerNode.stop()
        hasScheduledPlayback = false
        playbackStartedAt = nil
        if engine.isRunning {
            engine.stop()
        }
        spokenText = ""
        speechEnergy = 0
        speechEnergySeed = 0
        if status == .playing {
            status = .stopped
        }
    }
}

private extension OnnxKokoroTTSService {

    private func enqueueSpeechEnergy(
        _ envelope: [Double],
        seed: Double,
        unit: TTSSpeechUnit
    ) {
        // Even a clip with no energy windows is queued: this pump is what announces a
        // unit as audible, so skipping it would leave that unit uncommitted.
        let nextEnvelope = SpeechEnergyEnvelope(
            levels: envelope,
            seed: seed,
            unit: unit
        )
        if let waiter = speechEnergyWaiter {
            speechEnergyWaiter = nil
            waiter.resume(returning: nextEnvelope)
        } else {
            speechEnergyEnvelopes.append(nextEnvelope)
        }

        startSpeechEnergyPulsesIfNeeded()
    }

    private func startSpeechEnergyPulsesIfNeeded() {
        guard speechEnergyTask == nil, playerNode.isPlaying else { return }
        let reportedOutputLatency = engine.outputNode.presentationLatency
        let outputLatency = reportedOutputLatency.isFinite
            ? max(0, reportedOutputLatency)
            : 0
        speechEnergyTask = Task { @MainActor [weak self] in
            if outputLatency > 0 {
                try? await Task.sleep(nanoseconds: UInt64(outputLatency * 1_000_000_000))
            }
            while let self, !Task.isCancelled {
                guard let envelope = await self.nextSpeechEnergyEnvelope() else { return }
                await self.waitWhilePaused()
                guard !Task.isCancelled, self.status == .playing else { return }

                self.spokenText = envelope.unit.text
                if let locator = envelope.unit.locator {
                    self.onAudible?(locator)
                    self.onSpokenRange?(locator)
                }
                self.speechEnergySeed = envelope.seed

                for energy in envelope.levels {
                    guard !Task.isCancelled else { return }
                    await self.waitWhilePaused()
                    guard !Task.isCancelled, self.status == .playing else { return }

                    self.speechEnergy = energy
                    self.onSpeechEnergyPulse?(energy, envelope.seed)
                    try? await Task.sleep(nanoseconds: 33_333_333)
                }
            }
        }
    }

    private func nextSpeechEnergyEnvelope() async -> SpeechEnergyEnvelope? {
        if !speechEnergyEnvelopes.isEmpty {
            return speechEnergyEnvelopes.removeFirst()
        }

        return await withCheckedContinuation { speechEnergyWaiter = $0 }
    }

    private func stopSpeechEnergyPulses() {
        speechEnergyTask?.cancel()
        speechEnergyTask = nil
        speechEnergyEnvelopes = []
        let waiter = speechEnergyWaiter
        speechEnergyWaiter = nil
        waiter?.resume(returning: nil)
    }

    private static func generateChunk(
        request: SynthesisRequest,
        text: String
    ) async -> GeneratedChunk {
        let cancellation = KokoroSynthesisCancellation()
        return await withTaskCancellationHandler {
            #if DEBUG
            // Same `request.speed` the ONNX run below is given. A once-per-chapter
            // capture shows up here as a stale float on the second chunk.
            if let testSamples = request.testSamples {
                guard !cancellation.isCancelled else { return .empty }
                let samples = await testSamples(request.speed, text)
                guard !cancellation.isCancelled else { return .empty }
                return GeneratedChunk(samples: samples, energyEnvelope: [])
            }
            #endif
            guard let engine = request.engine else { return .empty }
            let startedAt = Date()
            // Text → IPA → token ids, split where one run would be too long.
            let pieces = await engine.tokenPieces(for: text)
            guard !cancellation.isCancelled, !pieces.isEmpty else { return .empty }

            // Synthesis and the per-chunk analysis (diagnostics, energy
            // envelope, debug string) all run on the synthesis queue; only
            // the finished, Sendable `GeneratedChunk` comes back here.
            let generated: GeneratedChunk = await withCheckedContinuation { continuation in
                synthesisQueue.async {
                    var samples: [Float] = []
                    for (offset, tokens) in pieces.enumerated() {
                        guard !cancellation.isCancelled else {
                            continuation.resume(returning: .empty)
                            return
                        }
                        let audio: [Float]
                        do {
                            audio = try engine.synthesize(
                                tokens: tokens,
                                voice: request.voice,
                                speed: request.speed
                            )
                        } catch {
                            Log.tts.error(
                                "Kokoro ONNX run failed: \(error.localizedDescription, privacy: .public)"
                            )
                            continuation.resume(returning: .empty)
                            return
                        }
                        // A sentence too long for one run is spoken in parts,
                        // joined by the short mid-sentence pause.
                        if offset < pieces.count - 1 {
                            samples.append(contentsOf: KokoroPauseAssembler.assemble(
                                samples: audio,
                                sampleRate: request.sampleRate,
                                pauseAfter: .continuation,
                                speed: request.speed
                            ))
                        } else {
                            samples.append(contentsOf: audio)
                        }
                    }
                    guard !cancellation.isCancelled else {
                        continuation.resume(returning: .empty)
                        return
                    }

                    let synthesisSeconds = Date().timeIntervalSince(startedAt)
                    let diagnostics = KokoroPlaybackAnalysis.sampleDiagnostics(samples: samples)
                    let audioSeconds = request.sampleRate > 0
                        ? Double(samples.count) / request.sampleRate
                        : 0
                    let energyEnvelope = KokoroPlaybackAnalysis.waveformEnergyEnvelope(
                        samples: samples,
                        sampleRate: request.sampleRate
                    )
                    let diagnosticMessage = (
                        "Kokoro chunk generated \(samples.count) frames in \(synthesisSeconds)s; "
                            + "audio=\(audioSeconds)s, min=\(diagnostics.minimum), "
                            + "max=\(diagnostics.maximum), peak=\(diagnostics.peak), "
                            + "edgesRMS=\(diagnostics.leadingEdgeRMS)->\(diagnostics.trailingEdgeRMS), "
                            + "outOfRange=\(diagnostics.outOfRange), nonFinite=\(diagnostics.nonFinite)"
                    )
                    Log.tts.debug("\(diagnosticMessage, privacy: .public)")
                    continuation.resume(returning: GeneratedChunk(
                        samples: samples,
                        energyEnvelope: energyEnvelope
                    ))
                }
            }
            guard !cancellation.isCancelled else { return .empty }
            return generated
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func generateNextAudibleChunk(
        request: SynthesisRequest,
        chunks: [TTSSpeechUnit],
        startingAt: Int
    ) async -> GeneratedTextChunk? {
        guard !Task.isCancelled, startingAt < chunks.count else { return nil }

        for index in startingAt..<chunks.count {
            guard !Task.isCancelled else { return nil }
            let unit = chunks[index]
            let generated = await generateChunk(request: request, text: unit.text)
            guard !Task.isCancelled else { return nil }
            if !generated.samples.isEmpty {
                return GeneratedTextChunk(index: index, unit: unit, generated: generated)
            }
        }
        return nil
    }
}

/// One loaded Kokoro v1.0 runtime: the ONNX Runtime session, the token table,
/// the voices, and the English text frontend.
///
/// The session and the voice cache are touched only on the synthesis queue
/// (`synthesize`), one call at a time; the frontend is an actor. That is the
/// whole reason for `@unchecked Sendable`.
nonisolated final class OnnxKokoroEngine: @unchecked Sendable {
    static let sampleRate = 24_000.0
    /// Rows in a voice's style table (`[510, 1, 256]` float32).
    static let styleRows = 510
    static let styleWidth = 256
    /// The pack's G2P files, copied into FluidAudio's G2P cache directory.
    static let g2pFileNames = ["G2PEncoder.mlmodelc", "G2PDecoder.mlmodelc", "g2p_vocab.json"]

    let usedProvider: KokoroExecutionProvider
    let frontend: KokoroAneEnglishTextFrontend
    private let handle: OpaquePointer
    private let vocab: KokoroAneVocab
    private let voicesDirectory: URL
    private var styles: [String: [Float]] = [:]

    private init(
        handle: OpaquePointer,
        usedProvider: KokoroExecutionProvider,
        vocab: KokoroAneVocab,
        frontend: KokoroAneEnglishTextFrontend,
        voicesDirectory: URL
    ) {
        self.handle = handle
        self.usedProvider = usedProvider
        self.vocab = vocab
        self.frontend = frontend
        self.voicesDirectory = voicesDirectory
    }

    deinit {
        KudosKokoroOnnxDestroy(handle)
    }

    // MARK: Loading

    /// Builds the runtime, or nil when the pack is incomplete or ONNX Runtime
    /// cannot open the model. The session is created on `queue`.
    static func load(
        modelDirectory: URL,
        modelPack: KokoroModelPack,
        executionProvider: KokoroExecutionProvider,
        queue: DispatchQueue,
        onGuessedWord: @escaping @Sendable (String) -> Void
    ) async -> OnnxKokoroEngine? {
        guard KudosKokoroOnnxIsAvailable() != 0 else {
            Log.tts.error("Kokoro ONNX engine unavailable: ONNX Runtime is not linked")
            return nil
        }
        let modelURL = modelDirectory.appendingPathComponent(modelPack.modelFileName)
        guard KokoroRuntimeFingerprint.isCompleteRuntime(
            modelFileName: modelPack.modelFileName,
            in: modelDirectory
        ) else {
            Log.tts.error("Kokoro ONNX engine unavailable: pack files missing")
            return nil
        }

        let vocab: KokoroAneVocab
        do {
            vocab = try KokoroAneVocab.load(from: modelDirectory.appendingPathComponent("vocab.json"))
        } catch {
            Log.tts.error("Kokoro vocab failed to load: \(error.localizedDescription, privacy: .public)")
            return nil
        }

        let session: OnnxSession? =
            await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: createSession(
                        modelPath: modelURL.path,
                        executionProvider: executionProvider
                    ))
                }
            }
        guard let session else { return nil }

        guard let frontend = await makeFrontend(
            vocab: vocab,
            modelDirectory: modelDirectory,
            onGuessedWord: onGuessedWord
        ) else {
            KudosKokoroOnnxDestroy(session.handle)
            return nil
        }

        return OnnxKokoroEngine(
            handle: session.handle,
            usedProvider: session.provider,
            vocab: vocab,
            frontend: frontend,
            voicesDirectory: modelDirectory.appendingPathComponent(
                KokoroRuntimeFingerprint.voicesDirectoryName,
                isDirectory: true
            )
        )
    }

    /// The English text frontend over a pack's lexicon and G2P files: the BART G2P model guesses words no lexicon
    /// knows unless the crash marker turned it off, and with it bracketed by that marker. Nil when even the lexicon
    /// does not load.
    static func makeFrontend(
        vocab: KokoroAneVocab,
        modelDirectory: URL,
        onGuessedWord: (@Sendable (String) -> Void)?
    ) async -> KokoroAneEnglishTextFrontend? {
        let frontend = KokoroAneEnglishTextFrontend(
            vocab: vocab,
            lexiconDirectory: modelDirectory
        )
        await frontend.setNeuralFallbackObserver(onGuessedWord)
        // The crash marker brackets only the BART G2P Core ML steps (loading
        // the models in `prepare()` and guessing each unknown word), not the
        // lexicon work around them.
        await frontend.setNeuralFallbackBracket(
            begin: { KokoroOnnxG2PHealth.begin() },
            end: { KokoroOnnxG2PHealth.end() }
        )
        var neural = !KokoroOnnxG2PHealth.isNeuralG2PDisabled
        if neural {
            do {
                try seedG2PAssets(from: modelDirectory)
            } catch {
                Log.tts.error("Kokoro G2P assets could not be placed: \(error.localizedDescription, privacy: .public)")
                neural = false
            }
        }
        await frontend.setNeuralFallbackEnabled(neural)
        do {
            try await frontend.prepare()
        } catch {
            // The lexicon loaded but the G2P model did not: keep reading,
            // skipping words no lexicon knows, rather than not reading at all.
            Log.tts.error("Kokoro G2P failed to load; lexicon only: \(error.localizedDescription, privacy: .public)")
            await frontend.setNeuralFallbackEnabled(false)
            do {
                try await frontend.prepare()
            } catch {
                Log.tts.error("Kokoro lexicon failed to load: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        return frontend
    }

    /// A frontend for the pronunciation editor's respellings, read from an installed ONNX pack without opening an
    /// ONNX Runtime session. Its guesses are not reported as guessed words: a syllable such as "nee" is not a word
    /// from a book.
    static func loadRespellingFrontend(modelDirectory: URL) async -> KokoroAneEnglishTextFrontend? {
        let vocab: KokoroAneVocab
        do {
            vocab = try KokoroAneVocab.load(from: modelDirectory.appendingPathComponent("vocab.json"))
        } catch {
            Log.tts.error("Kokoro vocab failed to load: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        return await makeFrontend(vocab: vocab, modelDirectory: modelDirectory, onGuessedWord: nil)
    }

    /// Core ML first when asked for, CPU when that fails — as before.
    private static func createSession(
        modelPath: String,
        executionProvider: KokoroExecutionProvider
    ) -> OnnxSession? {
        if let handle = openSession(modelPath: modelPath, useCoreML: executionProvider.usesCoreML) {
            return OnnxSession(handle: handle, provider: executionProvider)
        }
        guard executionProvider.usesCoreML else { return nil }
        Log.tts.error("Kokoro Core ML provider failed to load; retrying CPU")
        guard let handle = openSession(modelPath: modelPath, useCoreML: false) else { return nil }
        return OnnxSession(handle: handle, provider: .cpu)
    }

    /// A just-created session on its way from the synthesis queue to `load`.
    /// `nonisolated`: built on the synthesis queue by `createSession`, and a
    /// nested type does not take its enclosing type's isolation.
    private nonisolated struct OnnxSession: @unchecked Sendable {
        let handle: OpaquePointer
        let provider: KokoroExecutionProvider
    }

    private static func string(fromCString buffer: [CChar]) -> String {
        guard let end = buffer.firstIndex(of: 0) else { return "" }
        return String(decoding: buffer[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func openSession(modelPath: String, useCoreML: Bool) -> OpaquePointer? {
        var message = [CChar](repeating: 0, count: 512)
        let handle = message.withUnsafeMutableBufferPointer { buffer in
            KudosKokoroOnnxCreate(modelPath, 2, useCoreML ? 1 : 0, buffer.baseAddress, buffer.count)
        }
        if handle == nil {
            let text = string(fromCString: message)
            Log.tts.error("Kokoro ONNX session failed: \(text, privacy: .public)")
        }
        return handle
    }

    /// FluidAudio's BART G2P reads its Core ML bundles from one fixed cache
    /// folder. Copies the pack's copies there when they are missing; the Core
    /// ML Kokoro pack, if installed, uses the same folder and the same files.
    private static func seedG2PAssets(from modelDirectory: URL) throws {
        let fileManager = FileManager.default
        let destination = try TtsCacheDirectory.ensure()
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent(Repo.kokoro.folderName, isDirectory: true)
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        for name in g2pFileNames {
            let target = destination.appendingPathComponent(name)
            guard !fileManager.fileExists(atPath: target.path) else { continue }
            let staged = destination.appendingPathComponent(".\(name).incoming-\(UUID().uuidString)")
            try fileManager.copyItem(at: modelDirectory.appendingPathComponent(name), to: staged)
            do {
                try fileManager.moveItem(at: staged, to: target)
            } catch {
                try? fileManager.removeItem(at: staged)
                // Another load placed it first.
                if !fileManager.fileExists(atPath: target.path) { throw error }
            }
        }
    }

    // MARK: Text

    /// Text → Kokoro token ids (with the 0 pad at each end), one array per
    /// model run. A sentence whose IPA passes the split threshold is cut at
    /// sentence, then word, then halfway boundaries — the same ladder the Core
    /// ML engine uses — so no run reaches the model's 510-token cap.
    ///
    /// `@concurrent`: with approachable concurrency a plain nonisolated async
    /// function runs on its caller's actor, and the caller (`generateChunk`)
    /// is on the main actor — this keeps the NLTokenizer splitting off it.
    @concurrent
    func tokenPieces(for text: String) async -> [[Int32]] {
        var queue = [text]
        var pieces: [[Int32]] = []
        while !queue.isEmpty {
            // Stop, skip or a newer `speak`: the caller drops these pieces, so
            // do not phonemize (or guess words with G2P for) the rest.
            guard !Task.isCancelled else { return [] }
            let piece = queue.removeFirst()
            guard piece.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            let ipa: String
            do {
                ipa = try await frontend.phonemes(for: piece)
            } catch is CancellationError {
                return []
            } catch {
                Log.tts.error("Kokoro phonemization failed: \(error.localizedDescription, privacy: .public)")
                continue
            }
            if ipa.count > KokoroPhonemeBudget.splitThreshold, let halves = Self.halves(of: piece) {
                queue.insert(contentsOf: halves, at: 0)
                continue
            }
            guard !ipa.isEmpty,
                  let ids = try? vocab.encode(String(ipa.prefix(KokoroPhonemeBudget.modelLimit))),
                  ids.count > 2
            else {
                continue
            }
            pieces.append(ids)
        }
        return pieces
    }

    private static func halves(of text: String) -> [String]? {
        let sentences = KokoroUtterancePacker.completeSentences(in: text)
        if sentences.count > 1 {
            let mid = max(1, sentences.count / 2)
            return [
                sentences[..<mid].joined(separator: " "),
                sentences[mid...].joined(separator: " ")
            ]
        }
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.count > 1 {
            let mid = max(1, words.count / 2)
            return [
                words[..<mid].joined(separator: " "),
                words[mid...].joined(separator: " ")
            ]
        }
        guard text.count > 1 else { return nil }
        let mid = text.index(text.startIndex, offsetBy: text.count / 2)
        return [String(text[..<mid]), String(text[mid...])]
    }

    // MARK: Synthesis (synthesis queue only)

    /// One ONNX Runtime run. `tokens` already carries the 0 pad at each end.
    func synthesize(tokens: [Int32], voice: String, speed: Float) throws -> [Float] {
        // Style row by phoneme count, pads excluded — the reference rule.
        // Counted after vocab filtering (unknown phonemes dropped), where the
        // reference uses the raw phoneme string's length; the two rarely differ.
        let row = min(max(tokens.count - 2 - 1, 0), Self.styleRows - 1)
        let table = try styleTable(for: voice)
        let style = Array(table[(row * Self.styleWidth)..<((row + 1) * Self.styleWidth)])
        let ids = tokens.map { Int64($0) }

        var outSamples: UnsafeMutablePointer<Float>?
        var outCount = 0
        var message = [CChar](repeating: 0, count: 512)
        let status = ids.withUnsafeBufferPointer { idBuffer in
            style.withUnsafeBufferPointer { styleBuffer in
                message.withUnsafeMutableBufferPointer { messageBuffer in
                    KudosKokoroOnnxRun(
                        handle,
                        idBuffer.baseAddress,
                        idBuffer.count,
                        styleBuffer.baseAddress,
                        styleBuffer.count,
                        speed,
                        &outSamples,
                        &outCount,
                        messageBuffer.baseAddress,
                        messageBuffer.count
                    )
                }
            }
        }
        guard status == 0, let samples = outSamples else {
            throw OnnxKokoroError.runFailed(Self.string(fromCString: message))
        }
        defer { KudosKokoroOnnxFreeSamples(samples) }
        return Array(UnsafeBufferPointer(start: samples, count: outCount))
    }

    /// A voice's `[510 × 256]` float32 table, read once per voice.
    private func styleTable(for voice: String) throws -> [Float] {
        if let cached = styles[voice] { return cached }
        let fallback = KokoroVoiceCatalog.defaultIdentifier(among: [])
        let url = voicesDirectory.appendingPathComponent("\(voice).bin")
        let chosen = FileManager.default.fileExists(atPath: url.path)
            ? url
            : voicesDirectory.appendingPathComponent("\(fallback).bin")
        let data = try Data(contentsOf: chosen)
        let expected = Self.styleRows * Self.styleWidth * MemoryLayout<Float>.size
        guard data.count == expected else {
            throw OnnxKokoroError.invalidVoice(voice)
        }
        var table = [Float](repeating: 0, count: Self.styleRows * Self.styleWidth)
        _ = table.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        styles[voice] = table
        return table
    }
}

nonisolated enum OnnxKokoroError: Error, LocalizedError {
    case runFailed(String)
    case invalidVoice(String)

    var errorDescription: String? {
        switch self {
        case .runFailed(let message): "ONNX Runtime run failed: \(message)"
        case .invalidVoice(let voice): "Kokoro voice \(voice) is not a 510×256 style table."
        }
    }
}

/// Crash guard for the one Core ML model the ONNX engine runs: BART G2P,
/// used only for words no lexicon knows. Same idea as `KokoroAneHealth` — a
/// marker on disk while any G2P model load or guessed word (the frontend's
/// bracket hook) is running; a marker still on disk at the next launch means
/// the process died inside Core ML, which counts as one strike. Two strikes
/// under the same app and OS build switch neural G2P off (unknown words are
/// skipped, every other word still reads). One crash is not enough: a jetsam
/// kill or a force-quit mid-word leaves the same marker.
///
/// Brackets can overlap — an old and a new speak task interleave at their
/// awaits, and the Settings preview engine and the reader engine each have
/// their own frontend — so `begin`/`end` keep a process-wide count: the
/// marker is written when it goes 0 → 1 and removed when it goes 1 → 0.
///
/// The marker holds the `environmentStamp` it was written under, and a strike
/// is charged to that stamp, not to the one the next launch runs under: a
/// crash just before an app or OS update must not count against the new
/// build. The strikes are not permanent either: they lapse when the app or OS
/// build changes — an OS update can fix the fault, and a new app build may
/// carry a fixed model or workaround — and `reset()` (Read Aloud's developer
/// settings) clears them by hand.
nonisolated enum KokoroOnnxG2PHealth: Sendable {
    /// Crashes under one stamp at or above this switch neural G2P off.
    static let disableThreshold = 2

    /// The `environmentStamp` the recorded strikes belong to.
    private static let strikeStampKey = "kokoro.onnx.g2pStrikeStamp"
    /// Crashed launches recorded under `strikeStampKey`'s stamp.
    private static let strikeCountKey = "kokoro.onnx.g2pStrikes"
    /// The one-strike rule's record, from builds before the two-strike rule.
    /// Dropped at the first audit; its stamp is from an older app build.
    private static let legacyDisabledKey = "kokoro.onnx.g2pDisabledForBuild"

    private static var markerURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TTS_Models", isDirectory: true)
            .appendingPathComponent(".kudos-kokoro-onnx-g2p-inflight")
    }

    /// App version and build plus the OS version and build, e.g.
    /// `1.4 (212) | 26.4.0 (23E224)`. Built from the numeric version and
    /// `kern.osversion`, not `operatingSystemVersionString`, which is
    /// localised and so would change with the device language.
    static var environmentStamp: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let systemVersion = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        return "\(version) (\(build)) | \(systemVersion) (\(osBuild))"
    }

    /// The OS build, e.g. `23E224`; `?` if it cannot be read.
    private static var osBuild: String {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return "?" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else { return "?" }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return bytes.isEmpty ? "?" : String(decoding: bytes, as: UTF8.self)
    }

    /// The strike record after one crashed launch whose marker held
    /// `markerStamp`: another strike under the same stamp, or a fresh count
    /// of one under a new stamp. Free of `UserDefaults` and the filesystem.
    static func recordingCrash(
        markerStamp: String,
        strikeStamp: String?,
        strikes: Int
    ) -> (stamp: String, strikes: Int) {
        strikeStamp == markerStamp ? (markerStamp, max(strikes, 0) + 1) : (markerStamp, 1)
    }

    /// The whole switch-off rule, free of `UserDefaults` and the filesystem.
    static func isDisabled(strikeStamp: String?, strikes: Int, currentStamp: String) -> Bool {
        strikeStamp == currentStamp && strikes >= disableThreshold
    }

    /// Runs the audit of the previous launch exactly once per process.
    private static let audited: Bool = {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: legacyDisabledKey)
        if FileManager.default.fileExists(atPath: markerURL.path) {
            // An empty or unreadable marker came from a build that did not
            // record its stamp, so the crash cannot be charged to this one.
            let markerStamp = (try? Data(contentsOf: markerURL))
                .map { String(decoding: $0, as: UTF8.self) }
                .flatMap { $0.isEmpty ? nil : $0 }
            try? FileManager.default.removeItem(at: markerURL)
            if let markerStamp {
                let record = recordingCrash(
                    markerStamp: markerStamp,
                    strikeStamp: defaults.string(forKey: strikeStampKey),
                    strikes: defaults.integer(forKey: strikeCountKey)
                )
                defaults.set(record.stamp, forKey: strikeStampKey)
                defaults.set(record.strikes, forKey: strikeCountKey)
            }
        }
        if let recorded = defaults.string(forKey: strikeStampKey), recorded != environmentStamp {
            // Recorded under another app or OS build: let G2P try again.
            defaults.removeObject(forKey: strikeStampKey)
            defaults.removeObject(forKey: strikeCountKey)
        }
        return true
    }()

    static var isNeuralG2PDisabled: Bool {
        _ = audited
        let defaults = UserDefaults.standard
        return isDisabled(
            strikeStamp: defaults.string(forKey: strikeStampKey),
            strikes: defaults.integer(forKey: strikeCountKey),
            currentStamp: environmentStamp
        )
    }

    /// Crashed launches charged to this app and OS build.
    static var strikes: Int {
        _ = audited
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: strikeStampKey) == environmentStamp else { return 0 }
        return defaults.integer(forKey: strikeCountKey)
    }

    /// Clears the strikes so neural G2P is tried again. Engines already
    /// loaded keep their setting; the next one to load (restarting Read
    /// Aloud, or a new chapter's engine) picks it up. The marker of a bracket
    /// running right now is left alone, so that bracket is still guarded.
    nonisolated static func reset() {
        _ = audited
        UserDefaults.standard.removeObject(forKey: strikeStampKey)
        UserDefaults.standard.removeObject(forKey: strikeCountKey)
        inFlight.withLock { count in
            guard count == 0 else { return }
            try? FileManager.default.removeItem(at: markerURL)
        }
    }

    /// Brackets running now, across every frontend in the process. The file
    /// work happens inside the lock so a write and a removal cannot reorder.
    private static let inFlight = OSAllocatedUnfairLock(initialState: 0)

    static func begin() {
        _ = audited
        // The stamp this bracket runs under, so a crash is charged to it.
        let stamp = Data(environmentStamp.utf8)
        inFlight.withLock { count in
            count += 1
            guard count == 1 else { return }
            try? FileManager.default.createDirectory(
                at: markerURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? stamp.write(to: markerURL, options: .atomic)
        }
    }

    static func end() {
        inFlight.withLock { count in
            guard count > 0 else { return }
            count -= 1
            guard count == 0 else { return }
            try? FileManager.default.removeItem(at: markerURL)
        }
    }
}
/// Turns the pronunciation editor's syllables into phonemes on a device that reads with the ONNX engine (iOS 26, or
/// iOS 27 after the Core ML engine was given up), where the Core ML pack and its manager are not installed. One
/// frontend is kept per pack folder, so typing does not reload the lexicon on every keystroke.
actor KokoroOnnxRespeller {
    static let shared = KokoroOnnxRespeller()

    private var directory: URL?
    private var frontend: KokoroAneEnglishTextFrontend?

    func phonemes(for syllable: String, modelDirectory: URL) async -> String? {
        if directory != modelDirectory || frontend == nil {
            directory = modelDirectory
            frontend = await OnnxKokoroEngine.loadRespellingFrontend(modelDirectory: modelDirectory)
        }
        guard let frontend else { return nil }
        let ipa = try? await frontend.phonemes(for: syllable)
        guard let ipa, !ipa.isEmpty else { return nil }
        return ipa
    }
}

#endif
