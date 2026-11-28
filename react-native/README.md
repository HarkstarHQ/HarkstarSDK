# Harkstar for React Native

`@harkstar/react-native` is a bridge over the [Android](../kotlin) and [iOS](../ios) libraries, which
do the work — the queue, sending, sessions, notifications — exactly as in a native app. Its logic is
the [contract](../spec/contract.md), and it reports itself as `harkstar-react-native`.

Requires React Native 0.83 or later (the New Architecture), React Native Firebase 26 or later, and
for Expo, SDK 55 or later in a development build — not Expo Go, which cannot load a native library.

## Using it in an app

**1. Set up React Native Firebase's Cloud Messaging first**, following its guide:
https://rnfirebase.io/messaging/usage — Harkstar sends notifications through your Firebase project:
`@react-native-firebase/app` and `@react-native-firebase/messaging`, your `GoogleService-Info.plist`
and `google-services.json`, and on iOS your APNs key uploaded to Firebase and dynamic frameworks
(`expo-build-properties` → `"ios": { "useFrameworks": "dynamic" }` in Expo). Harkstar uses React
Native Firebase's Firebase and does not bring a copy.

**2. Add the package**, and in an Expo app its config plugin, after React Native Firebase's:

```sh
npx expo install @harkstar/react-native
```

```json
"plugins": [
  "@react-native-firebase/app",
  "@react-native-firebase/messaging",
  ["expo-build-properties", { "ios": { "useFrameworks": "dynamic" } }],
  ["@harkstar/react-native", { "apiKey": "pk_live_…" }]
]
```

The key is a publishable one (`pk_…`); the plugin refuses a secret key. It also takes `endpoint`,
`debug`, `flushAt`, `flushInterval`, `maxQueueSize` and `requestTimeout` (seconds). On Android it
also adds an `onNewIntent` to `MainActivity` (see [Without Expo](#without-expo)), or a line to
the one there. Then `npx expo prebuild`,
or your next build.

**3. Use it**, importing it in your app's entry file so it is wired as the app starts:

```ts
import Harkstar from '@harkstar/react-native';

Harkstar.track('add_to_cart', { sku: 'X1', price: 12.5 });
Harkstar.identify('user_123', { plan: 'pro' }); // on sign-in, and at every launch
Harkstar.reset();                                // on sign-out
```

The library starts natively, before your JavaScript, from the settings the plugin wrote — so the
notification tap that launched the app is counted, as in a native app. Every call returns at once and
never throws. The push token comes from React Native Firebase; nothing to wire. An app that registers
with Firebase by its installation id (React Native Firebase 27 and later, with
`messaging_installation_id_enabled`) has no token: the library reports the installation id instead,
once Firebase has registered it.

**Deeplinks.** Your router takes them. In React Native the library never opens a link itself: the tap
that launched the app arrives before any JavaScript runs, so its link is held until you add a
handler, and handed to that one.

```ts
useEffect(() => Harkstar.onDeeplink((url) => router.push(url)), []);
```

Treat `url` as untrusted input, as you would a link from a web page. React Native Firebase's
`onNotificationOpenedApp` and `getInitialNotification` see Harkstar's taps too: an app that navigates
from them as well skips Harkstar's (`data.harkstar === '1'`), or it navigates twice.

**While the app is open**, a Harkstar notification is shown as it would be in the background. To hide
them on some screens — a chat, a checkout:

```ts
Harkstar.setShowForegroundNotifications(false);
```

The library acts only on Harkstar's notifications — the server marks each one — and leaves your
app's own Firebase messages to your app: their display, their taps, their links. On iOS its answer
holds for Harkstar's whatever React Native Firebase's or `expo-notifications`' foreground settings
say; on Android, React Native Firebase receives the message and the library shows it. An app that
shows foreground messages itself, from `onMessage`, skips the marked ones (`data.harkstar === '1'`)
or they show twice.

Event properties and traits are sent as JSON: `null` is sent as null, `12` as an integer, `12.5` as a
decimal, on both platforms. A `Date` becomes its ISO string; what JSON cannot say is left out.

**Notification permission.** Your app asks, when it chooses — React Native Firebase's
`requestPermission`, or `PermissionsAndroid` on Android 13 and later. The library never asks.

**Images** on iOS need a notification service extension. The Expo config plugin adds it; in a bare
app, add the target as the [iOS guide](../ios/README.md) says, with the pod
`HarkstarReactNativeNotificationService` in its Podfile target.

## Without Expo

Add the settings by hand. iOS, in Info.plist:

```xml
<key>Harkstar</key>
<dict>
  <key>APIKey</key><string>pk_live_…</string>
</dict>
```

Android, in `AndroidManifest.xml`'s `<application>`:

```xml
<meta-data android:name="com.harkstar.sdk.API_KEY" android:value="pk_live_…" />
```

(and `Endpoint`, `Debug`, `FlushAt`, … / `com.harkstar.sdk.ENDPOINT`, `DEBUG`, `FLUSH_AT`, … for the
other settings.)

And on Android, in `MainActivity`, pass on the intent a notification tap brings the app back with —
React Native's activity hands it to React Native alone, which drops it while JavaScript loads, so
without this call those taps are neither counted nor routed. In Kotlin, as React Native's template
is (in Java, the same call, with a semicolon); in an `onNewIntent` already there, add the call:

```kotlin
import android.content.Intent
import com.harkstar.reactnative.HarkstarReactNative

override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    HarkstarReactNative.onNewIntent(this, intent)
}
```

The activity goes too: on Android 15 and later the library asks it who sent the intent — which it can
say only inside `onNewIntent` — and counts the tap only if your app did, as a notification's tap is.

**Start it from the settings, not from native code.** The library starts itself from Info.plist and
AndroidManifest; an app does not call the native `Harkstar.initialize` too — a second start is
ignored, and one without the settings would not route deeplinks to JavaScript. Nor does an Android
app declare the native library's `HarkstarMessagingService` in its own manifest, as the Android guide
shows for native apps: in React Native, React Native Firebase's service receives the messages.

## How it fits beside React Native Firebase

- **iOS:** the library is compiled into this package's pod without Firebase. React Native Firebase
  brings Firebase through Swift Package Manager, and a second pod depending on it breaks that build;
  so the token comes from React Native Firebase in JavaScript. The library stands in front of the
  notification delegates — React Native Firebase's, `expo-notifications'` — and passes every call on.
- **Android:** Android hands Firebase's messages to one service, and React Native Firebase's comes
  first, so this package removes the library's. The library fetches the token itself at start, and
  takes React Native Firebase's refreshes; notifications that arrive while the app is open reach
  JavaScript through React Native Firebase, and the library shows them. Taps are counted natively.
  A tap that brings the app back — still running, or killed by Android with its screen kept in
  recents — arrives in `MainActivity.onNewIntent`, which React Native's activity keeps to itself;
  one call there passes it on (the config plugin adds it).

## Developing

```
npm test                                  # the JavaScript layer's tests, with Node 22.6+
scripts/sync-react-native.sh              # copies ios/Sources into ios/native, for the pods
scripts/check-react-native.sh             # the sample on the iOS Simulator and an Android emulator
```

The sample is in [`samples/react-native`](../samples/react-native).
