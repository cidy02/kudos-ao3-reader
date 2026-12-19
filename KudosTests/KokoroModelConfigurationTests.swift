#if os(iOS)
import Foundation
import Testing
@testable import Kudos

@Suite("Kokoro model configuration")
struct KokoroModelConfigurationTests {
    /// The pronunciation editor converts respellings with whichever pack is installed: an iOS 26 reader with only
    /// the ONNX pack is not told to download the Core ML pack.
    @Test func respellingsUseTheCoreMLPackOrAnInstalledOnnxPack() {
        let int8 = URL(fileURLWithPath: "/packs/int8", isDirectory: true)
        let fp32 = URL(fileURLWithPath: "/packs/fp32", isDirectory: true)
        #expect(KokoroRespellingSource.current(isCoreMLPackInstalled: true, installedOnnxDirectory: { _ in int8 })
            == .coreML)
        #expect(KokoroRespellingSource.current(
            isCoreMLPackInstalled: false,
            installedOnnxDirectory: { $0 == .int8V10 ? int8 : fp32 }
        ) == .onnx(int8))
        #expect(KokoroRespellingSource.current(
            isCoreMLPackInstalled: false,
            installedOnnxDirectory: { $0 == .fp32V10 ? fp32 : nil }
        ) == .onnx(fp32))
        #expect(KokoroRespellingSource.current(isCoreMLPackInstalled: false, installedOnnxDirectory: { _ in nil })
            == nil)
    }

    @Test func unknownPersistedValuesUseSafeDefaults() {
        #expect(KokoroModelPack.resolving(nil) == .int8V10)
        #expect(KokoroModelPack.resolving("removed-pack") == .int8V10)
        #expect(KokoroExecutionProvider.resolving(nil) == .cpu)
        #expect(KokoroExecutionProvider.resolving("ane-only") == .cpu)
        #expect(KokoroExecutionProvider.resolving("coreml") == .coreML)
    }

    /// The sherpa-onnx v0.19 values a reader may still have saved keep their
    /// meaning: FP32 stays FP32, Int8 stays Int8.
    @Test func removedSherpaPackValuesMapToTheirV10Counterparts() {
        #expect(KokoroModelPack.resolving("int8-v0.19") == .int8V10)
        #expect(KokoroModelPack.resolving("fp32-v0.19") == .fp32V10)
        #expect(KokoroModelPack.resolving(KokoroModelPack.fp32V10.rawValue) == .fp32V10)
    }

    @Test func officialFP32AndInt8PacksUseDistinctModelFiles() {
        #expect(KokoroModelPack.int8V10.modelDirectoryName == "kokoro-onnx-v1_0")
        #expect(KokoroModelPack.int8V10.modelFileName == "kokoro-v1.0.int8.onnx")
        #expect(KokoroModelPack.fp32V10.modelDirectoryName == "kokoro-onnx-v1_0-fp32")
        #expect(KokoroModelPack.fp32V10.modelFileName == "kokoro-v1.0.onnx")
        #expect(KokoroModelPack.fp32V10.requiresInt8SupportFiles)
        #expect(!KokoroModelPack.int8V10.requiresInt8SupportFiles)
        #expect(KokoroModelPack.fp32V10.expectedModelByteCount == 325_532_387)
        #expect(
            KokoroModelPack.fp32V10.expectedModelSHA256
                == "7d5df8ecf7d4b1878015a32686053fd0eebe2bc377234608764cc0ef3636a6c5"
        )
        #expect(
            KokoroModelPack.int8V10.expectedArchiveSHA256
                == "537b8151af354dce25fc17dbace1f101e33c58f8a588128877ff4740dd6b6b93"
        )
        #expect(KokoroModelPack.int8V10.downloadByteCount == 119_019_524)
        #expect(
            KokoroModelPack.fp32V10.downloadURL.absoluteString
                == "https://github.com/thewh1teagle/kokoro-onnx/releases/download/"
                    + "model-files-v1.0/kokoro-v1.0.onnx"
        )
        #expect(
            KokoroModelPack.int8V10.downloadURL.absoluteString
                == "https://github.com/cidy02/kudos-ao3-reader/releases/download/"
                    + "kokoro-onnx-v1_0-1/kokoro-onnx-v1_0-int8.zip"
        )
        for pack in KokoroModelPack.allCases {
            #expect(pack.downloadURL.host == "github.com")
            #expect(!KokoroModelPack.legacySherpaDirectoryNames.contains(pack.modelDirectoryName))
        }
        #expect(KokoroModelPack.fp32V10.validationMarkerContents != nil)
        #expect(KokoroModelPack.int8V10.validationMarkerContents == nil)
        #expect(
            KokoroFP32Installer.reservedInstallBytes()
                > KokoroModelPack.fp32V10.expectedModelByteCount
        )
    }

    @Test func runtimeConfigurationTracksBothModelAndProvider() {
        let cpuInt8 = KokoroRuntimeConfiguration(
            modelPack: .int8V10,
            executionProvider: .cpu
        )
        let coreMLInt8 = KokoroRuntimeConfiguration(
            modelPack: .int8V10,
            executionProvider: .coreML
        )
        let cpuFP32 = KokoroRuntimeConfiguration(
            modelPack: .fp32V10,
            executionProvider: .cpu
        )

        #expect(cpuInt8 != coreMLInt8)
        #expect(cpuInt8 != cpuFP32)
        #expect(coreMLInt8.executionProvider.usesCoreML)
        #expect(!KokoroExecutionProvider.cpu.usesCoreML)

        #expect(
            KokoroRuntimeConfiguration.needsEngineReplacement(
                currentKind: .kokoro,
                currentConfiguration: cpuInt8,
                requestedKind: .kokoro,
                requestedConfiguration: coreMLInt8
            )
        )
    }

    @Test func missingFP32FallsBackToInt8OrApple() {
        let requested = KokoroRuntimeConfiguration(
            modelPack: .fp32V10,
            executionProvider: .coreML
        )

        #expect(
            KokoroRuntimeConfiguration.resolved(
                requested: requested,
                isModelDownloaded: { _ in false }
            ) == nil
        )
        #expect(
            KokoroRuntimeConfiguration.resolved(
                requested: requested,
                isModelDownloaded: { $0 == .int8V10 }
            ) == KokoroRuntimeConfiguration(
                modelPack: .int8V10,
                executionProvider: .coreML
            )
        )
        #expect(
            KokoroRuntimeConfiguration.resolved(
                requested: requested,
                isModelDownloaded: { $0 == .fp32V10 }
            ) == requested
        )
    }

    @Test func runtimeFingerprintKeepsOfficialRootFileOrder() throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: temporaryRoot) }
        try fileManager.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)

        for fileName in ["kokoro-v1.0.onnx", "vocab.json", "us_lexicon_cache.json", "g2p_vocab.json"] {
            try Data(fileName.utf8).write(to: temporaryRoot.appendingPathComponent(fileName))
        }
        for (directory, files) in [
            ("voices", ["bf_emma.bin", "af_heart.bin"]),
            ("G2PEncoder.mlmodelc", ["model.mil"]),
            ("G2PDecoder.mlmodelc", ["weights/weight.bin", "model.mil"])
        ] {
            for file in files {
                let url = temporaryRoot.appendingPathComponent(directory).appendingPathComponent(file)
                try fileManager.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Data(file.utf8).write(to: url)
            }
        }

        let paths = try KokoroRuntimeFingerprint.runtimeContentFiles(
            modelFileName: "kokoro-v1.0.onnx",
            in: temporaryRoot
        ).map(\.relativePath)
        // Root files in pack order; every support-directory file after them,
        // sorted together by relative path.
        #expect(paths == [
            "kokoro-v1.0.onnx",
            "vocab.json",
            "us_lexicon_cache.json",
            "g2p_vocab.json",
            "G2PDecoder.mlmodelc/model.mil",
            "G2PDecoder.mlmodelc/weights/weight.bin",
            "G2PEncoder.mlmodelc/model.mil",
            "voices/af_heart.bin",
            "voices/bf_emma.bin"
        ])
        // Two voices of the pinned 28, and G2P bundles missing files: the
        // fingerprint lists what is there, but the tree is not complete.
        #expect(!KokoroRuntimeFingerprint.hasCompleteSupportFiles(in: temporaryRoot))
    }

    @MainActor
    @Test func incompleteInt8PackIsNotReadySoItCanBeRepaired() throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: temporaryRoot) }
        let manager = TTSDownloadManager(modelsRoot: temporaryRoot)
        let directory = manager.modelDirectory(for: .int8V10)
        try KokoroTestSupportTree.write(in: directory)
        let model = directory.appendingPathComponent(KokoroModelPack.int8V10.modelFileName)
        try Data("model".utf8).write(to: model)
        #expect(manager.isModelDownloaded(for: .int8V10))

        let voice = directory.appendingPathComponent("voices/bm_lewis.bin")
        let encoderWeights = directory.appendingPathComponent("G2PEncoder.mlmodelc/weights/weight.bin")
        let damages: [(String, () throws -> Void, () throws -> Void)] = [
            ("a missing voice",
             { try fileManager.removeItem(at: voice) },
             { try Data(count: Int(KokoroRuntimeFingerprint.voiceByteCount)).write(to: voice) }),
            ("a truncated voice",
             { try Data(count: 1_024).write(to: voice) },
             { try Data(count: Int(KokoroRuntimeFingerprint.voiceByteCount)).write(to: voice) }),
            ("missing G2P weights",
             { try fileManager.removeItem(at: encoderWeights) },
             { try Data("w".utf8).write(to: encoderWeights) }),
            ("an empty model",
             { try Data().write(to: model) },
             { try Data("model".utf8).write(to: model) })
        ]
        for (label, damage, repair) in damages {
            try damage()
            #expect(!manager.isModelDownloaded(for: .int8V10), "\(label) must not count as installed")
            #expect(!TTSDownloadManager.hasRequiredFiles(for: .int8V10, in: directory), "\(label)")
            manager.refreshStatus(for: .int8V10)
            #expect(manager.status == .idle, "\(label) must leave the download offered")
            try repair()
            #expect(manager.isModelDownloaded(for: .int8V10), "repaired after \(label)")
        }
    }

    @Test func legacySherpaPacksAreRemovedAndNewPacksKept() throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: temporaryRoot) }
        // Literal names, not the production list: the test must fail if that
        // list ever names the wrong folders.
        let legacy = ["kokoro-int8-en-v0_19", "kokoro-en-v0_19"]
        let kept = ["kokoro-onnx-v1_0", "kokoro-onnx-v1_0-fp32", "kokoro-ane", "kokoro-en-v0_19-notes"]
        for name in legacy + kept {
            let directory = temporaryRoot.appendingPathComponent(name)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: directory.appendingPathComponent("file"))
        }

        #expect(TTSDownloadManager.removeLegacySherpaPacks(in: temporaryRoot))
        let remaining = try fileManager.contentsOfDirectory(atPath: temporaryRoot.path).sorted()
        #expect(remaining == kept.sorted())
        #expect(!TTSDownloadManager.removeLegacySherpaPacks(in: temporaryRoot))
    }

    @Test func iOS27DeviceThatAbandonedCoreMLGetsTheOnnxPath() {
        let iOS27 = KokoroAnePlayback.supportsCoreML(for: OperatingSystemVersion(
            majorVersion: 27, minorVersion: 0, patchVersion: 0
        ))
        let iOS26 = KokoroAnePlayback.supportsCoreML(for: OperatingSystemVersion(
            majorVersion: 26, minorVersion: 4, patchVersion: 0
        ))
        #expect(iOS27 && !iOS26)
        let abandoned = KokoroAneHealth.tier(forStrikes: KokoroAneHealth.abandonThreshold) == .abandonCoreML
        let oneStrike = KokoroAneHealth.tier(forStrikes: 1) == .abandonCoreML
        #expect(abandoned && !oneStrike)
        let int8 = KokoroRuntimeConfiguration(modelPack: .int8V10, executionProvider: .cpu)

        // Upgraded to iOS 27 with the Core ML pack installed, then Core ML
        // crashed twice: playback and Settings both move to ONNX, and Settings
        // offers the Int8 pack (not only the Core ML download).
        #expect(!KokoroEngineChoice.usesCoreMLLine(supportsCoreML: iOS27, hasAbandonedCoreML: abandoned))
        #expect(KokoroEngineChoice.resolve(
            supportsCoreML: iOS27, hasAbandonedCoreML: abandoned,
            isCoreMLPackInstalled: true, onnxConfiguration: int8
        ) == .onnx(int8))
        #expect(KokoroEngineChoice.resolve(
            supportsCoreML: iOS27, hasAbandonedCoreML: abandoned,
            isCoreMLPackInstalled: true, onnxConfiguration: nil
        ) == .unavailable)

        // Still on the Core ML line after one crash.
        #expect(KokoroEngineChoice.usesCoreMLLine(supportsCoreML: iOS27, hasAbandonedCoreML: oneStrike))
        #expect(KokoroEngineChoice.resolve(
            supportsCoreML: iOS27, hasAbandonedCoreML: oneStrike,
            isCoreMLPackInstalled: true, onnxConfiguration: int8
        ) == .coreML)
        // Core ML line without its pack: an installed Int8 pack still plays.
        #expect(KokoroEngineChoice.resolve(
            supportsCoreML: iOS27, hasAbandonedCoreML: false,
            isCoreMLPackInstalled: false, onnxConfiguration: int8
        ) == .onnx(int8))
        // iOS 26 never uses Core ML, even with its marker on disk.
        #expect(!KokoroEngineChoice.usesCoreMLLine(supportsCoreML: iOS26, hasAbandonedCoreML: false))
        #expect(KokoroEngineChoice.resolve(
            supportsCoreML: iOS26, hasAbandonedCoreML: false,
            isCoreMLPackInstalled: true, onnxConfiguration: nil
        ) == .unavailable)
        #expect(KokoroEngineChoice.onnx(int8).onnxConfiguration == int8)
        #expect(!KokoroEngineChoice.unavailable.isAvailable)
    }

    @MainActor
    @Test func onlyARunningOperationCountsAsBusy() {
        let busy: [TTSDownloadManager.Status] = [
            .downloading(progress: 0.5), .extracting, .installing, .verifying, .cancelling
        ]
        let settled: [TTSDownloadManager.Status] = [.idle, .completed, .failed(error: "x")]
        for status in busy {
            #expect(TTSDownloadManager.isOperationActive(status: status, statusPack: .int8V10, for: .int8V10))
            #expect(!TTSDownloadManager.isOperationActive(status: status, statusPack: .fp32V10, for: .int8V10))
            #expect(!TTSDownloadManager.isOperationActive(status: status, statusPack: nil, for: .int8V10))
        }
        for status in settled {
            #expect(!TTSDownloadManager.isOperationActive(status: status, statusPack: .int8V10, for: .int8V10))
        }
    }

    @Test func savedSherpaSpeakerNumbersMapToV10Voices() {
        #expect(KokoroVoiceCatalog.identifier(forLegacySherpaSpeakerID: "0") == "af_heart")
        #expect(KokoroVoiceCatalog.identifier(forLegacySherpaSpeakerID: "3") == "af_sarah")
        #expect(KokoroVoiceCatalog.identifier(forLegacySherpaSpeakerID: "10") == "bm_lewis")
        #expect(KokoroVoiceCatalog.identifier(forLegacySherpaSpeakerID: "11") == nil)
        #expect(KokoroVoiceCatalog.identifier(forLegacySherpaSpeakerID: "-1") == nil)
        #expect(KokoroVoiceCatalog.identifier(forLegacySherpaSpeakerID: "") == nil)
        #expect(KokoroVoiceCatalog.identifier(forLegacySherpaSpeakerID: "af_bella") == nil)
        for identifier in KokoroVoiceCatalog.legacySherpaSpeakerIdentifiers {
            #expect(KokoroVoiceCatalog.voice(forIdentifier: identifier) != nil)
        }
    }

    @Test func staleDownloadCompletionCannotMatchTheCurrentTask() {
        #expect(TTSDownloadManager.isCurrentDownloadTask(
            callbackTaskIdentifier: 41,
            activeTaskIdentifier: 41
        ))
        #expect(!TTSDownloadManager.isCurrentDownloadTask(
            callbackTaskIdentifier: 41,
            activeTaskIdentifier: 42
        ))
        #expect(!TTSDownloadManager.isCurrentDownloadTask(
            callbackTaskIdentifier: 41,
            activeTaskIdentifier: nil
        ))
    }

    @Test func persistedOperationsAreScopedToOneSafeIncomingFile() throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: temporaryRoot) }
        let id = UUID()

        let downloading = KokoroInstallOperation(
            id: id,
            pack: .fp32V10,
            phase: .downloading
        )
        try KokoroInstallOperationStore.write(downloading, in: temporaryRoot)
        #expect(KokoroInstallOperationStore.read(in: temporaryRoot) == downloading)

        let installing = KokoroInstallOperation(
            id: id,
            pack: .fp32V10,
            phase: .installing,
            preservedFileName: ".incoming-\(UUID().uuidString)"
        )
        try KokoroInstallOperationStore.write(installing, in: temporaryRoot)
        #expect(KokoroInstallOperationStore.read(in: temporaryRoot) == installing)

        let unsafe = KokoroInstallOperation(
            id: id,
            pack: .fp32V10,
            phase: .installing,
            preservedFileName: "../outside-model.onnx"
        )
        #expect(!unsafe.isValid)

        KokoroInstallOperationStore.remove(in: temporaryRoot)
        #expect(KokoroInstallOperationStore.read(in: temporaryRoot) == nil)

        let nonDirectoryRoot = temporaryRoot.appendingPathComponent("not-a-directory")
        try Data("file".utf8).write(to: nonDirectoryRoot)
        do {
            try KokoroInstallOperationStore.write(downloading, in: nonDirectoryRoot)
            Issue.record("Persisting beneath a file must fail.")
        } catch {
            // The caller can remove its preserved download and fail closed.
        }
    }

    @MainActor
    @Test func immediateRetryCannotOverwriteAnUnresolvedRelaunchDownload() async throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: temporaryRoot) }
        let operation = KokoroInstallOperation(
            id: UUID(),
            pack: .int8V10,
            phase: .downloading
        )
        try KokoroInstallOperationStore.write(operation, in: temporaryRoot)
        let manager = TTSDownloadManager(modelsRoot: temporaryRoot)

        do {
            try await manager.downloadModel(for: .int8V10)
            Issue.record("A rehydrating download must block an immediate retry.")
        } catch let error as KokoroFP32InstallError {
            #expect(error == .operationInProgress)
        } catch {
            Issue.record("Expected operationInProgress, got \(error)")
        }
        #expect(KokoroInstallOperationStore.read(in: temporaryRoot) == operation)
    }

    @MainActor
    @Test func unverifiedFP32FilesNeverBecomeReady() async throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: temporaryRoot) }
        let manager = TTSDownloadManager(modelsRoot: temporaryRoot)
        let directory = manager.modelDirectory(for: .fp32V10)

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        for fileName in KokoroModelPack.fp32V10.requiredFileNames {
            try Data("not the official pack".utf8).write(
                to: directory.appendingPathComponent(fileName)
            )
        }
        for directoryName in KokoroRuntimeFingerprint.supportDirectoryNames {
            let supportDirectory = directory.appendingPathComponent(directoryName)
            try fileManager.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            try Data("not the official pack".utf8).write(
                to: supportDirectory.appendingPathComponent("af_heart.bin")
            )
        }

        #expect(!manager.isModelDownloaded(for: .fp32V10))
        await manager.verifyDeveloperInstalledModelPack(.fp32V10)
        #expect(!manager.isModelDownloaded(for: .fp32V10))
        guard case .failed = manager.status else {
            Issue.record("An unverified FP32 side-load must fail closed.")
            return
        }
    }

    @MainActor
    @Test func fp32DownloadRequiresInstalledInt8Support() async throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: temporaryRoot) }
        let manager = TTSDownloadManager(modelsRoot: temporaryRoot)

        do {
            try await manager.downloadModel(for: .fp32V10)
            Issue.record("FP32 download must refuse to start without Int8 support files.")
        } catch let error as KokoroFP32InstallError {
            #expect(error == .int8SupportMissing)
        } catch {
            Issue.record("Expected int8SupportMissing, got \(error)")
        }
        #expect(!manager.isModelDownloaded(for: .fp32V10))
        guard case .failed = manager.status else {
            Issue.record("Missing Int8 support must surface as a failed status.")
            return
        }
    }
}
#endif
