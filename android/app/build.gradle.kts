import java.util.Properties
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
    implementation(libs.androidx.datastore.preferences)
    implementation(libs.androidx.documentfile)
    implementation(libs.androidx.fragment.ktx)
    implementation(libs.androidx.work)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.room.ktx)
    implementation(libs.androidx.room.runtime)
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
    implementation(files("libs/sherpa-onnx-1.13.6.aar"))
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
}
