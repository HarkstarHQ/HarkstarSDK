// A minimal app using the library: for trying it on a device or emulator against the fake server.
plugins {
    id("com.android.application")
}

android {
    namespace = "com.harkstar.sample"
    compileSdk = 37

    defaultConfig {
        applicationId = "com.harkstar.sample"
        minSdk = 24
        targetSdk = 37
        versionCode = 1
        versionName = "1.0.0"
        // The fake server on the machine running the emulator, through `adb reverse tcp:4747 tcp:4747`
        // — which Android 17's local-network protection does not stand in the way of, as 10.0.2.2
        // does for an app targeting it. A real app leaves endpoint unset.
        buildConfigField("String", "HARKSTAR_ENDPOINT", "\"http://127.0.0.1:4747\"")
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
