// A minimal app using the library: for trying it on a device or emulator against the fake server —
// or, with the two files below, against a real Harkstar server with real pushes.
//
//   harkstar.properties    `endpoint=https://ingest.example.com` and `apiKey=…`, from the project's
//                          settings, and `applicationId=…` if the Firebase app was registered under
//                          another package name. Without it: the fake server, and a made-up key.
//   google-services.json   from the Firebase project whose service account the Harkstar project
//                          holds. Without it: no Firebase, so no token and no real push.
//
// Both are kept out of the repository (.gitignore): one holds a key, the other names a project.
import java.util.Properties

plugins {
    id("com.android.application")
}

if (file("google-services.json").exists()) apply(plugin = "com.google.gms.google-services")

val server = Properties().apply {
    file("harkstar.properties").takeIf { it.exists() }?.inputStream()?.use { load(it) }
}

fun quoted(value: String) = "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

android {
    namespace = "com.harkstar.sample"
    compileSdk = 37

    defaultConfig {
        applicationId = server.getProperty("applicationId", "com.harkstar.sample")
        minSdk = 24
        targetSdk = 37
        versionCode = 1
        versionName = "1.0.0"
        // The fake server on the machine running the emulator, through `adb reverse tcp:4747 tcp:4747`
        // — which Android 17's local-network protection does not stand in the way of, as 10.0.2.2
        // does for an app targeting it. A real app leaves endpoint unset.
        buildConfigField("String", "HARKSTAR_ENDPOINT", quoted(server.getProperty("endpoint", "http://127.0.0.1:4747")))
        buildConfigField("String", "HARKSTAR_API_KEY", quoted(server.getProperty("apiKey", "pk_live_sample")))
    }

    buildFeatures {
        buildConfig = true
    }

    // The library's own code is linted by :lintcheck: this lint does not reach into it.
    lint {
        abortOnError = true
    }
}

dependencies {
    implementation(project(":harkstar"))
}
