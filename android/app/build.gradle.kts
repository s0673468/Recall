import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Staging on a compute host must never provision or fall back to a signing key.
// The resulting APK needs the retained identity and preflight before delivery.
val unsignedReleaseArtifact = providers.gradleProperty("recallUnsignedRelease").orNull.let {
    when (it) {
        null, "false" -> false
        "true" -> true
        else -> throw GradleException("recallUnsignedRelease must be true or false")
    }
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasSigningProperties = keystorePropertiesFile.exists()

if (hasSigningProperties && !unsignedReleaseArtifact) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

val signingMode = keystoreProperties.getProperty("signingMode", "private")
val historicalSigningFile = File(
    System.getProperty("user.home"),
    "Library/Application Support/Recall/signing/recall-historical.keystore",
)
val usesHistoricalContinuityKey =
    hasSigningProperties &&
        signingMode == "historicalContinuity" &&
        historicalSigningFile.isFile
val requiredPrivateSigningProperties = listOf(
    "keyAlias",
    "keyPassword",
    "storeFile",
    "storePassword",
)
val usesPrivateReleaseKey =
    hasSigningProperties &&
        signingMode == "private" &&
        requiredPrivateSigningProperties.all {
            !keystoreProperties.getProperty(it).isNullOrBlank()
        } &&
        rootProject.file(keystoreProperties.getProperty("storeFile", "missing")).isFile
val hasReleaseSigning = usesHistoricalContinuityKey || usesPrivateReleaseKey

gradle.taskGraph.whenReady {
    if (!unsignedReleaseArtifact && !hasReleaseSigning &&
        allTasks.any { it.name.contains("Release") }) {
        throw GradleException(
            "Release signing requires android/key.properties. " +
                "Select a complete private keystore or the provisioned " +
                "historicalContinuity mode.",
        )
    }
}

android {
    namespace = "com.german.health_anki_flutter"
    // flutter_secure_storage 11 requires API 37 at compile time. Recall keeps
    // Flutter's target SDK 36 until the Android 17 behavior change is accepted.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.german.health_anki_flutter"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // Single-target Flutter builds still include secondary plugin ABIs.
        // Without libflutter.so those architectures cannot start the app.
        if (providers.gradleProperty("target-platform").orNull == "android-arm64" &&
            !providers.gradleProperty("split-per-abi").orNull.toBoolean()) {
            ndk {
                abiFilters.clear()
                abiFilters.add("arm64-v8a")
            }
        }
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        getByName("debug") {
            if (usesHistoricalContinuityKey) {
                // This is the exact key behind Recall's first Android build.
                // Keeping AGP's built-in debug credentials avoids copying a
                // credential into source or command output; the owner-only
                // keystore file is the continuity identity.
                storeFile = historicalSigningFile
            }
        }
        create("release") {
            if (usesPrivateReleaseKey) {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = rootProject.file(
                    keystoreProperties.getProperty("storeFile"),
                )
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            isDebuggable = false
            signingConfig = when {
                unsignedReleaseArtifact -> null
                usesPrivateReleaseKey -> signingConfigs.getByName("release")
                usesHistoricalContinuityKey -> signingConfigs.getByName("debug")
                else -> null // The task-graph guard refuses an unconfigured release.
            }
        }
    }

    testOptions {
        unitTests.all {
            it.useJUnit()
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    val workManagerVersion = "2.11.2"
    implementation("androidx.work:work-runtime:$workManagerVersion")
    testImplementation("androidx.work:work-testing:$workManagerVersion")
    constraints {
        // Flutter integration_test also brings the runner onto the debug app
        // classpath. AGP requires instrumentation to resolve the same version.
        add("debugImplementation", "androidx.test:runner:1.7.0")
    }
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.16.1")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
}
