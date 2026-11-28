# Harkstar for Android and Kotlin Multiplatform

One Kotlin library. Its logic — the [contract](../spec/contract.md) — is Kotlin Multiplatform common
code; Android supplies the network, disk, clock and device. The same common code will serve Kotlin
Multiplatform apps, compiled into their own Kotlin framework.

## Using it in an Android app

Requires Android 7.0 (API 24) or later, and Kotlin 2.0 or later if the app is written in Kotlin.

**1. Set up Firebase Messaging first**, following Firebase's guide:
https://firebase.google.com/docs/cloud-messaging/android/client — Harkstar sends notifications through
your Firebase project. The library uses the app's own Firebase; it does not bring a copy.

**2. Start the library** in your `Application`:

```kotlin
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        Harkstar.initialize(this, apiKey = "pk_live_…")   // a publishable key
    }
}
```

**3. Use it:**

```kotlin
Harkstar.track("add_to_cart", mapOf("sku" to "X1", "price" to 12.5))
Harkstar.identify(userId = "user_123", traits = mapOf("plan" to "pro"))   // on sign-in, and at every launch
Harkstar.reset()                                                          // on sign-out
```

The library gets the push token from Firebase, shows notifications that arrive while the app is open,
and notices when a notification is tapped — with no more code. In the background Firebase shows a
notification itself; while the app is open the library shows it the same way, with its channel,
colour and image. An image is fetched over https only and made ready within five seconds, at most a
megabyte and three redirects; one that cannot be is left out, and the notification shown without it.
Firebase, in the background, also shows `http://` images where the app allows cleartext — so serve
campaign images over https, and they look the same open or closed.

**While the app is open.** To hide notifications on some screens — a chat, a checkout — switch them
off and on again with `Harkstar.showForegroundNotifications = false`. One not shown is not counted or
shown later.

**Deeplinks.** A tapped notification's deeplink opens in your app with an `ACTION_VIEW` intent —
only in an activity any other app could open itself: exported, and asking no permission. When that
activity is the one already showing, it is handed the link in `onNewIntent` rather than opened twice.
To handle links yourself:

```kotlin
Harkstar.onDeeplink = DeeplinkHandler { uri -> … }            // Java: Harkstar.setOnDeeplink(uri -> …)
```

Treat the `uri` as untrusted input, as you would a link from a web page.

**Taps another app fakes.** Any app on the phone can open yours with extras that look like a
notification tap. On Android 14 and later the library counts a tap only when your app itself started
the activity — as it does for Firebase's notifications. Android does not say who sent the tap
before Android 14, nor for one handed to an already-running `singleTop` or `singleTask` activity;
and an app whose first activity passes its extras on to the next one starts that next one itself.
In those cases a faked open is counted, and its campaign attached to what follows on that phone.
It cannot reach the app's private screens: see Deeplinks.

**Notification permission.** On Android 13 and later your app asks for `POST_NOTIFICATIONS`; the
library never does.

**Settings.** `initialize` also takes `endpoint`, `flushAt`, `flushInterval`, `maxQueueSize`,
`requestTimeout` (seconds) and `debug`. With `debug` on, the library logs what it sends under the tag
`Harkstar`. Problems you need to know about — a revoked key, Firebase not set up, dropped events — are
logged as warnings whether or not it is on.

**If your app has its own `FirebaseMessagingService`.** Android delivers Firebase's token and messages
to one service only, and your manifest's wins. Either:

- **extend the library's**, calling `super` — the library keeps showing notifications that arrive
  while the app is open, and counting their taps:

  ```kotlin
  class MyMessagingService : HarkstarMessagingService() {
      override fun onNewToken(token: String) {
          super.onNewToken(token)
          // yours
      }
      override fun onMessageReceived(message: RemoteMessage) {
          super.onMessageReceived(message)
          // yours
      }
  }
  ```

- **or replace it**, removing the library's in your manifest and forwarding the token:

  ```xml
  <manifest xmlns:android="http://schemas.android.com/apk/res/android"
            xmlns:tools="http://schemas.android.com/tools">
      <application>
          <service android:name="com.harkstar.sdk.HarkstarMessagingService" tools:node="remove" />
      </application>
  </manifest>
  ```

  ```kotlin
  override fun onNewToken(token: String) = Harkstar.setPushToken(token)
  ```

  (and, if the app registers by installation id — below — `onRegistered` the same way).

  Notifications arriving while the app is open are then yours to show — or the library's, as its
  own service would have shown them, image and tap included:

  ```kotlin
  override fun onMessageReceived(message: RemoteMessage) {
      val notification = message.notification ?: return
      Harkstar.showNotification(this, message.messageId ?: return, notification.title, notification.body,
          message.data, notification.imageUrl?.toString(), notification.channelId, notification.color)
  }
  ```

  For taps on notifications you show yourself to count, the tap must open your app with the message's
  data and `google.message_id` as string extras — the library notices those as it does for
  Firebase's own notifications — or call `Harkstar.handleNotificationOpened(message.data,
  message.messageId)` when it is tapped.

**Registering by installation id.** An app whose manifest sets
`firebase_messaging_installation_id_enabled` (firebase-messaging 25.1 and later) has no FCM token:
Firebase registers it by its installation id instead. The library follows the app's choice — it
registers the app with Firebase, and reports the installation id once Firebase has registered it.
Nothing to wire; a service that extends the library's calls `super.onRegistered`.

**Launch modes.** Taps are noticed when an activity is created or resumed, and when a `singleTop` or
`singleTask` activity is handed the tap in `onNewIntent` — for a `ComponentActivity` (every
`AppCompatActivity`) with no code from you. An activity whose `onNewIntent` the library cannot hear —
one that does not call `super` (React Native's `ReactActivity`), or a plain `android.app.Activity` —
passes it on, from `onNewIntent` itself: `Harkstar.handleNewIntent(this, intent)`. A tap handed over
twice is counted once.

**Who sent a tap.** Any app on the phone can open yours with a notification's extras. A tap that
launches the app counts only if your app started it (Android 14 and later); one that brings it back
counts only if your app sent it — as a notification's tap is, Firebase's and Harkstar's alike — on
Android 15 and later, where `onNewIntent` can say who sent the intent. A plain `Activity` that only
calls `setIntent(intent)` in `onNewIntent`, rather than `handleNewIntent`, has its taps noticed as it
resumes, where Android no longer says: they are counted unchecked.

**Keep `androidx.startup`'s `InitializationProvider`.** The library learns when your app comes to
the foreground from `ProcessLifecycleOwner`, which it starts. An app that removes the provider from
its manifest must initialize `ProcessLifecycleInitializer` itself.

**Apps with more than one process.** The library runs in the app's main process only:
`initialize` does nothing in the others, and calls made there are not sent.

## Developing

```
./gradlew :harkstar:jvmTest        # every conformance scenario, and the unit tests; needs Node 20+
./gradlew :lintcheck:lintDebug    # Android lint over the library's sources; fails on any API above 24
./gradlew :sample:installDebug    # the sample app, on a running emulator
```

The sample app talks to the fake server: run `node conformance/server/server.mjs --port 4747` from
the repository root first, and `adb reverse tcp:4747 tcp:4747` once the emulator is up — the sample
connects to `127.0.0.1:4747`, which that forwards to your machine.

The engine must be called from one serial dispatcher: the `Harkstar` object does that. A platform layer
that calls it from more than one thread at once breaks the contract.
