// Android lint over the library's own code, which the Kotlin Multiplatform library plugin cannot run:
// the same sources compiled as an ordinary Android library — common, JVM-shared and Android — with
// the library's minSdk, so a call to an API newer than Android 7.0 fails the build. Never published.
// Its one difference: the `graphemeCount` expect/actual pair, replaced by a plain function.
plugins {
    id("com.android.library")
    kotlin("plugin.serialization")
}

val library = rootProject.file("harkstar/src")

android {
    namespace = "com.harkstar.sdk.lintcheck"
    compileSdk = 37
    defaultConfig {
        minSdk = 24
    }
    sourceSets["main"].apply {
        kotlin.directories += listOf(
            library.resolve("commonMain/kotlin").path,
            library.resolve("jvmSharedMain/kotlin").path,
            library.resolve("androidMain/kotlin").path,
        )
        manifest.srcFile(library.resolve("androidMain/AndroidManifest.xml"))
    }
    lint {
        abortOnError = true
        warningsAsErrors = true
        checkReleaseBuilds = false
        // The dependency versions are the library's floors, old on purpose (see the library's build).
        disable += setOf("GradleDependency", "NewerVersionAvailable")
    }
}

// The expect/actual pair, left out in favour of this module's plain function.
tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
    exclude("com/harkstar/sdk/Graphemes.kt", "com/harkstar/sdk/Graphemes.jvmShared.kt")
}

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    implementation("com.google.firebase:firebase-messaging:24.0.0")
    implementation("androidx.lifecycle:lifecycle-process:2.6.2")
    implementation("androidx.core:core:1.12.0")
}
