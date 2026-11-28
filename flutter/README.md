# Harkstar for Flutter

Send events from your Flutter app to [Harkstar](https://harkstar.com), identify the people using it,
and receive and measure Harkstar's push notifications, through Harkstar's native Android and iOS
libraries.

## Requirements

- Flutter 3.27 or later (Dart 3.6).
- FlutterFire's `firebase_core` 4 or 5 and `firebase_messaging` 16 or 17 (17 needs Flutter 3.44),
  with Cloud Messaging set up.
- Android 7.0 (API 24) or later, with Kotlin 2.0 or later in the app's Gradle.
- iOS 15.0 or later. The package builds through CocoaPods on any supported Flutter, and through
  Swift Package Manager from Flutter 3.44.

## Install

```bash
flutter pub add harkstar_flutter
```

## Quick start

The library starts natively, before any Dart runs, from your project's publishable key in the app's
settings. iOS, in `ios/Runner/Info.plist`:

```xml
<key>Harkstar</key>
<dict>
    <key>APIKey</key>
    <string>pk_live_…</string>
</dict>
```

Android, inside `<application>` in `android/app/src/main/AndroidManifest.xml`:

```xml
<meta-data android:name="com.harkstar.sdk.API_KEY" android:value="pk_live_…" />
```

Initialize Firebase before the first Harkstar call, then record what people do, and who they are once
they sign in:

```dart
import 'package:harkstar_flutter/harkstar_flutter.dart';

Harkstar.track('purchase', {'amount': 1250, 'currency': 'BDT'});
Harkstar.identify('user_42', traits: {'email': 'alice@example.com'});
Harkstar.reset(); // on sign-out
```

## Documentation

- [Get started](https://harkstar.com/docs/flutter)
- [Track events](https://harkstar.com/docs/flutter/events)
- [Identify users](https://harkstar.com/docs/flutter/users)
- [Push notifications](https://harkstar.com/docs/flutter/push)
- [Deeplinks](https://harkstar.com/docs/flutter/deeplinks)
- [Privacy and consent](https://harkstar.com/docs/flutter/privacy)
- [Configuration](https://harkstar.com/docs/flutter/configuration)
- [Troubleshooting](https://harkstar.com/docs/flutter/troubleshooting)
- [API reference](https://harkstar.com/docs/api)

## Developing

```
scripts/sync-flutter.sh        # copies ios/Sources into the package, for SwiftPM and CocoaPods
scripts/check-flutter.sh       # Dart tests, then the sample on the iOS Simulator and an Android emulator
```

Run `scripts/sync-flutter.sh` before `flutter pub publish`: the copied sources are not committed, but
are published. The sample is in `samples/flutter` in the
[repository](https://github.com/HarkstarHQ/HarkstarSDK).
