// The Harkstar library for Android and Kotlin Multiplatform apps. The contract's logic lives in
// commonMain; each platform supplies its network, disk, clock and device (ADR-0028 in the server's
// repository). The `jvm` target exists to run the conformance scenarios on any machine.
plugins {
    // Published to Maven Central at release (Phase 17g); until then `publishToMavenLocal`, for the
    // React Native module, which depends on it.
    `maven-publish`
    id("com.android.kotlin.multiplatform.library")
    kotlin("multiplatform")
    kotlin("plugin.serialization")
}

group = "com.harkstar"
version = "0.1.0"

kotlin {
    jvmToolchain(17)
    // Only what is marked public is: everything else stays free to change.
    explicitApi()
    // Usable from apps on Kotlin 2.0 and later. A compiler reads metadata up to one version newer than
    // itself, so the library is written as Kotlin 2.1, and asks for a standard library no newer. The
    // compiler's warning that 2.1 is deprecated is the price of that, and is silenced.
    compilerOptions {
        apiVersion.set(org.jetbrains.kotlin.gradle.dsl.KotlinVersion.KOTLIN_2_1)
        languageVersion.set(org.jetbrains.kotlin.gradle.dsl.KotlinVersion.KOTLIN_2_1)
        freeCompilerArgs.add("-Xsuppress-version-warnings")
    }
    coreLibrariesVersion = "2.1.21"
    jvm()
    android {
        namespace = "com.harkstar.sdk"
        compileSdk = 37
        minSdk = 24
        // What an app must compile against to use the library: what its dependencies need (androidx
        // core 1.12: 34), not this build's own compileSdk, which the plugin would otherwise demand —
        // shutting out every app still on 36, React Native 0.82's template among them.
        aarMetadata {
            minCompileSdk = 34
        }
        optimization {
            consumerKeepRules.apply {
                publish = true
                file("consumer-rules.pro")
            }
        }
    }

    sourceSets {
        // Floors, not pins: the oldest versions that work, so an app on older ones is not forced up.
        commonMain.dependencies {
            implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
            implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.8.1")
        }
        commonTest.dependencies {
            implementation(kotlin("test"))
        }
        // The JDK's networking, files and text, which Android has too: compiled for both.
        jvmMain { kotlin.srcDir("src/jvmSharedMain/kotlin") }
        androidMain {
            kotlin.srcDir("src/jvmSharedMain/kotlin")
            dependencies {
                // Firebase Messaging is a prerequisite the app sets up itself (ADR-0028). Declared at
                // an old version as a floor: Gradle resolves to the newest any part of the app asks
                // for, so the app's own Firebase — or its BOM — is the one used, never a second copy.
                implementation("com.google.firebase:firebase-messaging:24.0.0")
                implementation("androidx.lifecycle:lifecycle-process:2.6.2")
                implementation("androidx.core:core:1.12.0")
                implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
            }
        }
    }
}

// The conformance scenarios run against the fake server, which needs Node.
tasks.named<Test>("jvmTest") {
    systemProperty("harkstar.conformance", rootProject.projectDir.resolve("../conformance").absolutePath)
    // `-Dharkstar.scenario=reset` on the command line reaches Gradle, not the test JVM: pass it on.
    System.getProperty("harkstar.scenario")?.let { systemProperty("harkstar.scenario", it) }
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
