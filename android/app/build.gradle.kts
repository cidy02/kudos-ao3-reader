import java.util.Properties
import java.util.zip.ZipFile
import java.util.zip.ZipInputStream
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.compose.compiler)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.ksp)
}

// Release signing: local-only, never committed (see android/.gitignore). Every
// published release APK must use the SAME key or Android refuses to install
// it as an update over an existing install — see keystore.properties.example.
val keystorePropertiesFile = rootProject.file("keystore.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) load(keystorePropertiesFile.inputStream())
}

// Short git SHA for bug-report correlation (mirrors iOS Info.plist GitCommitSHA).
// Evaluated once at configuration via providers.exec — not a per-task shell-out.
// Empty string when git is missing, not a repo, or output isn't a plausible SHA
// (source tarball / CI without .git must still configure and build cleanly).
val gitCommitSha: String = try {
    val exec = providers.exec {
        commandLine("git", "rev-parse", "--short=7", "HEAD")
        // android/ lives inside the git worktree; git walks up to find .git.
        workingDir(rootProject.rootDir)
        isIgnoreExitValue = true
    }
    val exit = exec.result.get().exitValue
    val text = exec.standardOutput.asText.get().trim()
    if (exit == 0 && text.matches(Regex("[0-9a-fA-F]{4,40}"))) text else ""
} catch (_: Exception) {
    ""
}

// Opt-in, as iOS's Scripts/build-unsigned-ipa.sh writes its branch: About names a non-main branch only
// on a build made with -Pkudos.branchBuild, never on a plain debug or release build (A89: a release built
// from a local branch named it to everyone who installed it, and every debug shot gained a difference).
val gitBranch: String = if (!providers.gradleProperty("kudos.branchBuild").isPresent) "" else try {
    val result = providers.exec {
        commandLine("git", "branch", "--show-current")
        workingDir(rootProject.rootDir)
        isIgnoreExitValue = true
    }
    if (result.result.get().exitValue == 0) result.standardOutput.asText.get().trim() else ""
} catch (_: Exception) { "" }

// KOKORO-ENGINE: Kokoro v1.0 on ONNX Runtime instead of sherpa-onnx, off unless built with
// -Pkudos.kokoroV1=true (KokoroEngineSwitch). Only one of the two native runtimes can be packaged:
// both ship lib/<abi>/libonnxruntime.so, and each JNI library binds to its own copy by versioned
// symbol. So the default build packages sherpa-onnx and compiles against ONNX Runtime's API only;
// a v1 build packages ONNX Runtime and compiles against sherpa-onnx's classes only (the jar
// Scripts/fetch-sherpa-onnx.sh extracts), and never loads them.
val kokoroV1: Boolean = providers.gradleProperty("kudos.kokoroV1").orNull == "true"

android {
    namespace = "io.github.cidy02.kudos"
    compileSdk = 37

    defaultConfig {
        applicationId = "io.github.cidy02.kudos"
        minSdk = 26
        targetSdk = 37
        versionCode = 9
        versionName = "0.2.1"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // Escaped for a Java string literal inside generated BuildConfig.
        buildConfigField("String", "GIT_COMMIT_SHA", "\"${gitCommitSha.replace("\"", "\\\"")}\"")
        buildConfigField("String", "GIT_BRANCH", "\"${gitBranch.replace("\\", "\\\\").replace("\"", "\\\"")}\"")
        buildConfigField("boolean", "KOKORO_V1", kokoroV1.toString())
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        // A-567 P1 device benchmarks only: -PkudosAppIdSuffix=.bench installs beside, never over, the real app.
        // Unset (the default) changes nothing.
        (project.findProperty("kudosAppIdSuffix") as String?)?.let { suffix ->
            getByName("debug") { applicationIdSuffix = suffix }
        }
        release {
            if (keystorePropertiesFile.exists()) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    buildFeatures {
        compose = true
        // BuildConfig.VERSION_NAME is the single source of truth AppUpdateRepository
        // compares against GitHub releases — do not duplicate the version elsewhere.
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Readium 3.x declares it requires core library desugaring (independent of minSdk).
        isCoreLibraryDesugaringEnabled = true
    }

    testOptions {
        unitTests.isIncludeAndroidResources = true
    }

    // Print every lint finding to the build log too: the CI's report artifact is not always
    // reachable, and lint's own summary names only the first error.
    lint {
        textReport = true
        textOutput = File("stdout")
    }

    packaging {
        // READ-1 removed MuPDF (AGPL-3.0). A checkout that once ran the old
        // build-mupdf.sh still has the library in src/main/jniLibs, which would be
        // packaged unused; never ship it.
        jniLibs.excludes += "**/libkudosmupdf.so"
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(platform(libs.androidx.compose.bom))
    androidTestImplementation(platform(libs.androidx.compose.bom))

    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.biometric)
    implementation(libs.androidx.security.crypto)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.core)
    implementation(libs.androidx.compose.material.icons.extended)
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.tooling.preview)
    // The launch screen on every supported API level (SHELL-10).
    implementation(libs.androidx.core.splashscreen)
    implementation(libs.androidx.datastore.preferences)
    implementation(libs.androidx.documentfile)
    implementation(libs.androidx.fragment.ktx)
    implementation(libs.androidx.work)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.room.ktx)
    implementation(libs.androidx.room.runtime)
    // Serves the Rich Text editor page from assets/editor/ (writing/rich/RichEditorAssets.kt).
    implementation(libs.androidx.webkit)
    implementation(libs.kotlinx.coroutines.core)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.jsoup)
    implementation(libs.okhttp)
    implementation(libs.commons.compress)
    implementation(libs.tink.android)
    // QR **generation only** for the keysync pairing sheet (Android shows its
    // pubkey; iOS scans — see PairingKeyCodec doc comment). zxing:core is the
    // dependency-free (zero transitive deps) writer+reader-only "core" jar —
    // deliberately not zxing-android-embedded or any camera/scanning artifact.
    implementation(libs.zxing.core)
    // PDF import's text engine (READ-1; replaced AGPL MuPDF). Apache-2.0, checked in the
    // artifact's POM. Bouncy Castle is left out: PdfBox needs it only for certificate-
    // encrypted PDFs (PublicKeySecurityHandler), which import then refuses as unreadable;
    // password-encrypted ones use the platform's own crypto. It would add megabytes of
    // dex to an unminified APK for that one case.
    implementation(libs.pdfbox.android) {
        exclude(group = "org.bouncycastle")
    }
    implementation(libs.coil.compose)
    implementation(libs.coil.network.okhttp)
    implementation(libs.readium.shared)
    implementation(libs.readium.streamer)
    implementation(libs.readium.navigator)
    if (kokoroV1) {
        implementation(libs.onnxruntime.android)
        compileOnly(files("libs/sherpa-onnx-1.13.6-classes.jar"))
    } else {
        implementation(files("libs/sherpa-onnx-1.13.6.aar"))
        compileOnly(libs.onnxruntime.android)
    }
    coreLibraryDesugaring(libs.desugar.jdk.libs)

    ksp(libs.androidx.room.compiler)
    debugImplementation(libs.androidx.compose.ui.tooling)
    androidTestImplementation(libs.androidx.compose.ui.test.junit4)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.okhttp.mockwebserver)
    testImplementation(libs.androidx.room.testing)
    testImplementation(libs.androidx.navigation.testing)
    testImplementation(libs.androidx.test.core)
    testImplementation(libs.androidx.test.ext.junit)
    testImplementation(libs.junit)
    testImplementation(libs.robolectric)
    testImplementation(platform(libs.androidx.compose.bom))
    testImplementation(libs.androidx.compose.ui.test.junit4)
}

ksp {
    arg("room.schemaLocation", "$projectDir/schemas")
}

// Cross-platform golden backups (docs/android-port/briefs/2x-cross-platform.md): ordinary runs only
// read the committed fixtures; `./gradlew … -Dkudos.writeGolden=true` rewrites Android's export.
tasks.withType<Test>().configureEach {
    System.getProperty("kudos.writeGolden")?.let { systemProperty("kudos.writeGolden", it) }
    // A-567 P1 opt-in harness only: unset in ordinary runs, so the default test heap is unchanged.
    System.getenv("A567_TEST_HEAP")?.let { maxHeapSize = it }
    // Robolectric holds memory across test classes; with about 600 classes in one JVM the default
    // 512 MB heap ran out late in the run (wave 2 run 50209814424). A fresh test JVM every 100
    // classes keeps the default heap, which EmbeddedCoverArtLoader and BackupVersion size their
    // limits from, so the byte-cap tests see the same budget as before.
    forkEvery = 100
    // The agent sessions have no Android SDK and cannot reach the CI report artifact, so a failing
    // test's assertion message and stack trace go to the build log too.
    testLogging {
        events(org.gradle.api.tasks.testing.logging.TestLogEvent.FAILED)
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
        showCauses = true
        showStackTraces = true
    }
}

// The Rich Text editor page (WRITE-3). editor-core's `npm run bundle` builds it and commits it into the
// Apple app's resources (kudos-ao3-reader/Resources/EditorCore/); Android packages the same committed bytes
// as assets/editor/, with editor-core/NOTICE beside them, so the build needs no npm and both apps ship one
// bundle. RichEditorAssets serves the page at https://appassets.androidplatform.net/editor/ and About shows
// the two notices. RichEditorAssetsTest holds the copy's sources to the bridge and schema versions.
abstract class CopyEditorCoreBundle : DefaultTask() {
    @get:InputDirectory
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val bundleDirectory: DirectoryProperty

    @get:InputFile
    @get:PathSensitive(PathSensitivity.NONE)
    abstract val noticeFile: RegularFileProperty

    @get:OutputDirectory
    abstract val outputDirectory: DirectoryProperty

    @TaskAction
    fun copy() {
        val source = bundleDirectory.get().asFile
        val target = outputDirectory.get().asFile.resolve("editor")
        outputDirectory.get().asFile.deleteRecursively()
        target.mkdirs()
        // The files editor-core/scripts/bundle.ts writes (its FILES list), and nothing else.
        for (name in listOf("editor.html", "editor.css", "editor.js", "THIRD-PARTY-NOTICES.txt")) {
            val file = source.resolve(name)
            if (!file.isFile || file.length() == 0L) {
                throw GradleException("editor-core bundle file $name is missing from $source: run `npm run bundle` in editor-core/")
            }
            file.copyTo(target.resolve(name), overwrite = true)
        }
        noticeFile.get().asFile.copyTo(target.resolve("NOTICE"), overwrite = true)
    }
}

val copyEditorCoreBundle by tasks.registering(CopyEditorCoreBundle::class) {
    bundleDirectory.set(rootProject.file("../kudos-ao3-reader/Resources/EditorCore"))
    noticeFile.set(rootProject.file("../editor-core/NOTICE"))
    outputDirectory.set(layout.buildDirectory.dir("generated/editorCoreAssets"))
}

androidComponents {
    onVariants { variant ->
        variant.sources.assets?.addGeneratedSourceDirectory(copyEditorCoreBundle, CopyEditorCoreBundle::outputDirectory)
    }
}

// Third-party notices audit (docs/android/parity-reviews/NOTICES.md). Opt-in:
// `./gradlew :app:thirdPartyLicenceReport` lists every release runtime dependency (and the
// desugaring library) with the licence its POM declares, following parent POMs; each artifact's
// NOTICE text, non-Apache LICENSE files and fonts; and which native code and phonemizer markers
// the vendored sherpa-onnx AAR carries. Compare its output with res/raw/third_party_notices.txt
// after any dependency change.
val thirdPartyLicenceReport by tasks.registering {
    group = "verification"
    description = "Lists release runtime dependencies with their declared licences and bundled notices."
    val sherpaAar = layout.projectDirectory.file("libs/sherpa-onnx-1.13.6.aar").asFile
    doLast {
        val factory = javax.xml.parsers.DocumentBuilderFactory.newInstance()
        fun pomLicences(pom: File, depth: Int = 0): List<String> {
            val doc = factory.newDocumentBuilder().parse(pom)
            val names = doc.getElementsByTagName("license").let { list ->
                (0 until list.length).map { i ->
                    val element = list.item(i) as org.w3c.dom.Element
                    val name = element.getElementsByTagName("name").item(0)?.textContent?.trim().orEmpty()
                    val url = element.getElementsByTagName("url").item(0)?.textContent?.trim().orEmpty()
                    "$name <$url>"
                }
            }
            if (names.isNotEmpty() || depth >= 4) return names
            val parent = doc.getElementsByTagName("parent").item(0) as? org.w3c.dom.Element ?: return names
            fun field(tag: String) = parent.getElementsByTagName(tag).item(0)?.textContent?.trim().orEmpty()
            val coordinate = "${field("groupId")}:${field("artifactId")}:${field("version")}@pom"
            val parentPom = runCatching {
                configurations.detachedConfiguration(dependencies.create(coordinate)).resolve().firstOrNull()
            }.getOrNull() ?: return listOf("(parent $coordinate unresolved)")
            return pomLicences(parentPom, depth + 1).map { "$it (from parent ${field("artifactId")})" }
        }
        // Printable runs of at least five characters that contain a key (case-sensitive), read
        // as single bytes and as UTF-16BE (font name tables), at most twelve per key.
        fun markers(bytes: ByteArray, keys: List<String>): Map<String, Set<String>> {
            val found = keys.associateWith { linkedSetOf<String>() }
            val current = StringBuilder()
            fun flush() {
                if (current.length >= 5) {
                    val text = current.toString()
                    keys.forEach { key -> if (text.contains(key) && found.getValue(key).size < 12) found.getValue(key).add(text.take(160)) }
                }
                current.setLength(0)
            }
            for (b in bytes) {
                val c = b.toInt() and 0xFF
                if (c in 0x20..0x7E) current.append(c.toChar()) else flush()
            }
            flush()
            for (start in 0..1) {
                var i = start
                while (i + 1 < bytes.size) {
                    val c = bytes[i + 1].toInt() and 0xFF
                    if (bytes[i].toInt() == 0 && c in 0x20..0x7E) current.append(c.toChar()) else flush()
                    i += 2
                }
                flush()
            }
            return found
        }
        fun printMarkers(found: Map<String, Set<String>>) =
            found.forEach { (key, hits) -> if (hits.isNotEmpty()) println("    [$key] ${hits.joinToString(" ;; ")}") }
        val fontKeys = listOf("Copyright", "License", "license", "OFL", "Open Font", "Creative Commons", "Bitstream")
        fun scanZip(input: java.io.InputStream, nested: Boolean = false) {
            ZipInputStream(input).use { zip ->
                generateSequence { zip.nextEntry }.forEach { entry ->
                    val name = entry.name
                    val lower = name.lowercase()
                    val base = lower.substringAfterLast('/')
                    when {
                        entry.isDirectory || lower.endsWith(".class") -> Unit
                        lower.endsWith(".jar") && !nested -> scanZip(zip.readBytes().inputStream(), nested = true)
                        base.contains("notice") || base.contains("license") || base.contains("licence") || base.contains("copying") -> {
                            val text = zip.readBytes().toString(Charsets.UTF_8)
                            val apacheOnly = text.length in 10000..12000 && text.contains("Apache License") && !lower.contains("notice")
                            println("    file $name (${text.length} chars)")
                            if (!apacheOnly) text.lines().take(24).forEach { println("      | $it") }
                        }
                        base.endsWith(".ttf") || base.endsWith(".otf") || base.endsWith(".woff") || base.endsWith(".woff2") -> {
                            println("    font $name")
                            printMarkers(markers(zip.readBytes(), fontKeys))
                        }
                    }
                }
            }
        }
        fun report(configurationName: String) {
            val configuration = configurations.getByName(configurationName)
            val artifacts = configuration.incoming.artifactView { lenient(true) }.artifacts.artifacts
            val filesById = artifacts.groupBy({ it.id.componentIdentifier }, { it.file })
            val modules = configuration.incoming.resolutionResult.allComponents
                .mapNotNull { it.id as? org.gradle.api.artifacts.component.ModuleComponentIdentifier }
                .sortedBy { "${it.group}:${it.module}" }
            val poms = dependencies.createArtifactResolutionQuery()
                .forComponents(modules)
                .withArtifacts(org.gradle.maven.MavenModule::class.java, org.gradle.maven.MavenPomArtifact::class.java)
                .execute().resolvedComponents
                .associate { component ->
                    component.id to component.getArtifacts(org.gradle.maven.MavenPomArtifact::class.java)
                        .filterIsInstance<org.gradle.api.artifacts.result.ResolvedArtifactResult>().firstOrNull()?.file
                }
            println("== KUDOS-LICENCE-REPORT: $configurationName, ${modules.size} modules ==")
            modules.forEach { id ->
                val licences = poms[id]?.let { runCatching { pomLicences(it) }.getOrElse { e -> listOf("(pom unreadable: ${e.message})") } }
                    ?: listOf("(no pom)")
                println("MODULE ${id.group}:${id.module}:${id.version} :: ${licences.joinToString(" | ").ifEmpty { "(no licence in pom)" }}")
                filesById[id].orEmpty().forEach { file ->
                    if (file.extension == "jar" || file.extension == "aar") runCatching { scanZip(file.inputStream()) }
                }
            }
        }
        report("releaseRuntimeClasspath")
        // The desugaring library is dexed into the APK but sits outside the runtime classpath.
        configurations.getByName("coreLibraryDesugaring").dependencies.forEach { dep ->
            val coordinate = "${dep.group}:${dep.name}:${dep.version}"
            val pom = runCatching {
                configurations.detachedConfiguration(dependencies.create("$coordinate@pom")).resolve().firstOrNull()
            }.getOrNull()
            println("MODULE $coordinate (desugaring) :: ${pom?.let { runCatching { pomLicences(it) }.getOrNull() } ?: "(no pom)"}")
            runCatching {
                configurations.detachedConfiguration(dependencies.create(coordinate)).resolve().forEach { scanZip(it.inputStream()) }
            }.onFailure { println("    (jar unresolved: ${it.message})") }
        }
        println("== KUDOS-LICENCE-REPORT: vendored ${sherpaAar.name} (exists=${sherpaAar.exists()}) ==")
        if (sherpaAar.exists()) {
            val keys = listOf("espeak", "eSpeak", "phondata", "phonindex", "intonations", "_dict", "espeak_", "piper_phonemize",
                "cppjieba", "fbank", "ucd", "Copyright", "GNU", "GPL", "Licensed under")
            ZipFile(sherpaAar).use { zip ->
                zip.entries().asSequence().forEach { entry ->
                    println("  entry ${entry.name} ${entry.size}")
                    if (entry.name.endsWith(".so") && entry.name.contains("arm64")) {
                        printMarkers(markers(zip.getInputStream(entry).readBytes(), keys))
                    }
                }
            }
        }
        println("== KUDOS-LICENCE-REPORT end ==")
    }
}
