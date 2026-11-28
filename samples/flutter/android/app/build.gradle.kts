import groovy.json.JsonSlurper

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

// Against the conformance fake server on this Mac by default; against a real Harkstar when
// ../harkstar.local.json (ignored by git) says so — see the sample's README. HARKSTAR_FAKE_SERVER=1
// keeps to the fake server even then; scripts/check-flutter.sh sets it.
@Suppress("UNCHECKED_CAST")
val local = rootProject.file("../harkstar.local.json").takeIf { it.exists() }
    ?.let { JsonSlurper().parse(it) as Map<String, Any?> } ?: emptyMap()
val fake = System.getenv("HARKSTAR_FAKE_SERVER") == "1" || local["endpoint"] == null

android {
    namespace = "com.harkstar.harkstar_sample"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = local["bundleId"] as String? ?: "com.harkstar.sample"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // The emulator reaches this Mac at 10.0.2.2, over plain HTTP.
        manifestPlaceholders["harkstarApiKey"] = if (fake) "pk_live_sample" else local["apiKey"] as String
        manifestPlaceholders["harkstarEndpoint"] = if (fake) "http://10.0.2.2:4747" else local["endpoint"] as String
        manifestPlaceholders["cleartext"] = fake.toString()
        // HARKSTAR_INSTALLATION_ID=1: Firebase registers the app by its installation id, not a token
        // (firebase-messaging 25.1 and later) — to try that mode against a real Harkstar.
        manifestPlaceholders["installationId"] = (System.getenv("HARKSTAR_INSTALLATION_ID") == "1").toString()
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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
