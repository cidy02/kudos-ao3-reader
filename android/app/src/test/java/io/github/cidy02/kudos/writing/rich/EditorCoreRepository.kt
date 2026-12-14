package io.github.cidy02.kudos.writing.rich

import java.io.File

/**
 * The repository's own editor-core files, read in place (never copied into test resources), so Android's tests check
 * the same bytes iOS's tests and editor-core's JS tests check. Found by walking up from the Gradle module to the
 * repository root, as WRITE-2's `AO3WordCounterGoldenTests` finds the word-count goldens.
 */
internal object EditorCoreRepository {
    val root: File by lazy {
        var candidate: File? = File(System.getProperty("user.dir")).absoluteFile
        while (candidate != null) {
            if (File(candidate, "editor-core/test/bridge-fixtures/bridge.json").isFile &&
                File(candidate, "kudos-ao3-reader/Resources/EditorCore").isDirectory
            ) return@lazy candidate
            candidate = candidate.parentFile
        }
        error("editor-core/ and kudos-ao3-reader/Resources/EditorCore/ not found above ${System.getProperty("user.dir")}")
    }

    /** The committed bundle the `copyEditorCoreBundle` Gradle task packages as `assets/editor/`. */
    val bundleDirectory: File get() = File(root, "kudos-ao3-reader/Resources/EditorCore")

    val sourceNotice: File get() = File(root, "editor-core/NOTICE")

    val packageJson: File get() = File(root, "editor-core/package.json")

    val bridgeFixtures: File get() = File(root, "editor-core/test/bridge-fixtures/bridge.json")

    fun bundleFile(name: String): File = File(bundleDirectory, name)
}
