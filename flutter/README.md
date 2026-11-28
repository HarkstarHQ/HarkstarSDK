# Harkstar for Flutter

`harkstar_flutter` is a bridge over the [Android](../kotlin) and [iOS](../ios) libraries, which do
the work — the queue, sending, sessions, notifications — exactly as in a native app. Its logic is the
[contract](../spec/contract.md), and it reports itself as `harkstar-flutter`.

Requires Flutter 3.27 or later with FlutterFire's `firebase_messaging` 16 or 17 (17 needs Flutter
3.44), Android 7 (API 24) with Kotlin 2.0 or later in the app's Gradle (the Android library is built
with 2.1), and iOS 15 or later. On iOS it builds through Swift Package Manager from Flutter 3.44, and
through CocoaPods on any version — Flutter before 3.44 uses CocoaPods unless told otherwise, and its
Swift Package Manager support is too early for this package.

## Using it in an app

**1. Set up FlutterFire's Cloud Messaging first**, following its guide:
https://firebase.flutter.dev/docs/messaging/overview — Harkstar sends notifications through your
Firebase project: `firebase_core` and `firebase_messaging`, `flutterfire configure` (your
`google-services.json` and `GoogleService-Info.plist`), and on iOS your APNs key uploaded to Firebase,
the Push Notifications capability and the Remote notifications background mode. Harkstar uses
FlutterFire's Firebase and does not bring a copy.

**2. Add the package**:

```sh
flutter pub add harkstar_flutter
```

**3. Add your publishable key** (`pk_…`; a secret key is refused). iOS, in `ios/Runner/Info.plist`:

```xml
<key>Harkstar</key>
<dict>
  <key>APIKey</key><string>pk_live_…</string>
</dict>
```

Android, in `android/app/src/main/AndroidManifest.xml`'s `<application>`:

```xml
<meta-data android:name="com.harkstar.sdk.API_KEY" android:value="pk_live_…" />
```

The other settings go beside it — `Endpoint`, `Debug`, `FlushAt`, `FlushInterval`, `MaxQueueSize`,
`RequestTimeout` (seconds) on iOS; `com.harkstar.sdk.ENDPOINT`, `DEBUG`, `FLUSH_AT`, … on Android.

**4. Use it**:

```dart
import 'package:harkstar_flutter/harkstar_flutter.dart';

Harkstar.track('add_to_cart', {'sku': 'X1', 'price': 12.5});
Harkstar.identify('user_123', traits: {'plan': 'pro'}); // on sign-in, and at every launch
Harkstar.reset();                                       // on sign-out
```

The library starts natively as the app's process starts, before any Dart, from those settings — so
the notification tap that launched the app is counted, as in a native app. Every call returns at once
and never throws. The push token comes from Firebase; nothing to wire. An app that registers with
Firebase by its installation id (`firebase_messaging_installation_id_enabled` on Android,
`FirebaseMessagingInstallationIdEnabled` on iOS; FlutterFire 17) has no token: the library registers
it and reports the installation id instead, once Firebase has registered it. Call `Firebase.initializeApp()`
before the first Harkstar call, as FlutterFire's guide does anyway: on Android the package takes
FlutterFire's token from then.

**Deeplinks.** Your router takes them. In Flutter the library never opens a link itself: the tap that
launched the app arrives before any Dart runs, so its link is held until you listen, and handed to
the listener; so is any that comes while nothing listens. Listen for the app's whole life — in the
router, or the app's root, after `Firebase.initializeApp()`:

```dart
Harkstar.deeplinks.listen((link) => router.go(link.toString()));
```

Treat `link` as untrusted input, as you would a link from a web page. FlutterFire's
`onMessageOpenedApp` and `getInitialMessage` see Harkstar's taps too: an app that navigates from them
as well skips Harkstar's (`message.data['harkstar'] == '1'`), or it navigates twice.

**While the app is open**, a Harkstar notification is shown as it would be in the background. To hide
them on some screens — a chat, a checkout:

```dart
Harkstar.setShowForegroundNotifications(false);
```

The library acts only on Harkstar's notifications — the server marks each one — and leaves your
app's own Firebase messages to your app: their display, their taps, their links. On iOS its answer
holds for Harkstar's whatever FlutterFire's foreground presentation options say; on Android the
package hears Firebase's message natively, as FlutterFire does, and the library shows Harkstar's —
no Dart needed. An app that
shows foreground messages itself, from `onMessage` (with `flutter_local_notifications`, say), skips
the marked ones (`message.data['harkstar'] == '1'`) or they show twice.

Event properties and traits keep their types: `null` is sent as null, `12` as an integer, `12.5` as a
decimal, on both platforms. A `DateTime` becomes its ISO 8601 text in UTC; anything else Flutter's
channel cannot carry, its `toString()`.

**Notification permission.** Your app asks, when it chooses — FlutterFire's `requestPermission`. The
library never asks.

**Images** on iOS need a notification service extension: in Xcode, add a Notification Service
Extension target to `ios/Runner.xcodeproj`, add this repository's Swift package to it with the product
`HarkstarNotificationService` only, and let its `NotificationService` hand over as the
[iOS guide](../ios/README.md) shows. On Android, nothing to add.

**Start it from the settings, not from native code.** An app does not call the native
`Harkstar.initialize` too — a second start is ignored, and one without the settings would not route
deeplinks to Dart. Nor does an Android app declare the native library's `HarkstarMessagingService`:
in Flutter, FlutterFire's service receives the messages.

## How it fits beside FlutterFire

- **iOS:** the library's sources are compiled into this package's one module, with Firebase from
  FlutterFire's — through Swift Package Manager (Flutter 3.44's default) or CocoaPods alike. So, as in
  a native app, the library takes the push token from Firebase, and registers by installation id when
  the app does. It starts as launch finishes — Flutter registers its plugins only after launch in an
  app with scenes — and stands in front of the notification delegates, FlutterFire's included,
  passing every call on.
- **Android:** Android hands Firebase's messages to one service, and FlutterFire's and the library's
  tie: this package removes the library's. The library fetches the token itself at start, and takes
  FlutterFire's token and refreshes from Dart; a notification that arrives while the app is open is
  heard from Firebase's broadcast, which every receiver gets, and the library shows it. Taps are counted natively; one that brings the app back
  arrives as a new intent, which the package hands to the library — nothing to add to `MainActivity`.
- **Background messages:** FlutterFire runs your background handler in an engine of its own. The
  library is one for the whole app, so nothing in it starts twice; Harkstar's calls work there too.
- **CocoaPods on Xcode 27:** Firebase's dependency pods still declare iOS 9 to 12, which Xcode 27 no
  longer builds; raise them in your Podfile's `post_install`, after `flutter_additional_ios_build_settings(target)`:
  `target.build_configurations.each { |c| c.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0' }`.

## Developing

```
scripts/sync-flutter.sh        # copies ios/Sources into the package, for SwiftPM and CocoaPods
scripts/check-flutter.sh       # Dart tests, then the sample on the iOS Simulator and an Android emulator
```

The sample is in [`samples/flutter`](../samples/flutter). Before `flutter pub publish`, run
`scripts/sync-flutter.sh`: the copied sources are not committed, but are published.
