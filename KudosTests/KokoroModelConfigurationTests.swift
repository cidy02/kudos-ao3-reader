#if os(iOS)
import Foundation
import Testing
@testable import Kudos

@Suite("Kokoro model configuration")
struct KokoroModelConfigurationTests {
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
        #expect(KokoroRuntimeFingerprint.hasCompleteSupportFiles(in: temporaryRoot))
    }

    @Test func legacySherpaPacksAreRemovedAndNewPacksKept() throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: temporaryRoot) }
        let names = KokoroModelPack.legacySherpaDirectoryNames
            + KokoroModelPack.allCases.map(\.modelDirectoryName)
        for name in names {
            let directory = temporaryRoot.appendingPathComponent(name)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: directory.appendingPathComponent("file"))
        }

        #expect(TTSDownloadManager.removeLegacySherpaPacks(in: temporaryRoot))
        for name in KokoroModelPack.legacySherpaDirectoryNames {
            #expect(!fileManager.fileExists(atPath: temporaryRoot.appendingPathComponent(name).path))
        }
        for pack in KokoroModelPack.allCases {
            #expect(fileManager.fileExists(
                atPath: temporaryRoot.appendingPathComponent(pack.modelDirectoryName).path
            ))
        }
        #expect(!TTSDownloadManager.removeLegacySherpaPacks(in: temporaryRoot))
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
