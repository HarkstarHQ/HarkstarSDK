# Harkstar for Android

Send events from your Android app to [Harkstar](https://harkstar.com), identify the people using it,
and receive and measure Harkstar's push notifications.

## Requirements

- Android 7.0 (API 24) or later, with the app compiled against API 34 or later.
- Kotlin 2.0 or later, if the app is written in Kotlin. Java apps work too.
- Firebase Cloud Messaging set up in the app. Harkstar sends notifications through your own Firebase
  project, and uses your app's copy of Firebase Messaging (24.0.0 or later).

## Install

From Maven Central, in your app module's `build.gradle.kts`:

```kotlin
dependencies {
    implementation("com.harkstar:harkstar:0.1.0")
}
```

## Quick start

Start the library in your `Application`, with your project's publishable key:

```kotlin
import android.app.Application
import com.harkstar.sdk.Harkstar

class App : Application() {
    override fun onCreate() {
        super.onCreate()
        Harkstar.initialize(this, apiKey = "pk_live_…")
    }
}
```

Then record what people do, and who they are once they sign in:

```kotlin
Harkstar.track("add_to_cart", mapOf("sku" to "SKU-1042", "price" to 450))
Harkstar.identify(userId = "user_42", traits = mapOf("email" to "alice@example.com"))
Harkstar.reset() // on sign-out
```

## Documentation

- [Get started](https://harkstar.com/docs/android)
- [Track events](https://harkstar.com/docs/android/events)
- [Identify users](https://harkstar.com/docs/android/users)
- [Push notifications](https://harkstar.com/docs/android/push)
- [Deeplinks](https://harkstar.com/docs/android/deeplinks)
- [Privacy and consent](https://harkstar.com/docs/android/privacy)
- [Configuration](https://harkstar.com/docs/android/configuration)
- [Troubleshooting](https://harkstar.com/docs/android/troubleshooting)
- [API reference](https://harkstar.com/docs/api)

## Developing

The library's logic is Kotlin Multiplatform common code, written to the
[client library contract](../spec/contract.md); Android supplies the network, disk, clock and device.
The engine must be called from one serial dispatcher, as the `Harkstar` object does.

```
./gradlew :harkstar:jvmTest       # every conformance scenario, and the unit tests; needs Node 20+
./gradlew :lintcheck:lintDebug    # Android lint over the library's sources; fails on any API above 24
./gradlew :sample:installDebug    # the sample app, on a running emulator
```

The sample talks to the conformance suite's fake server: run
`node conformance/server/server.mjs --port 4747` from the repository root first, and
`adb reverse tcp:4747 tcp:4747` once the emulator is up.
