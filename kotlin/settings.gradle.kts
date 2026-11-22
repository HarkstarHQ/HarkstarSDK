pluginManagement {
    repositories {
        google()
        gradlePluginPortal()
        mavenCentral()
    }
}

dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "harkstar-kotlin"
include(":harkstar")

// Lint over the library's sources (see its build file).
include(":lintcheck")

// The sample Android app, kept with the samples but built with the library it shows.
include(":sample")
project(":sample").projectDir = file("../samples/android")
