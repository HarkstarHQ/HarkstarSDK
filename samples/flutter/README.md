# The Flutter sample

A Flutter app using `harkstar_flutter` from this repository (`../../flutter`, by path): sign in as
alice, buy, sign out, and see notifications shown, tapped, and their deeplinks reach the app's router
— `Harkstar.deeplinks` — on iOS and Android. Beside it: FlutterFire's `firebase_messaging`.

## What it needs

- FlutterFire's two files, both ignored by git: `android/app/google-services.json` and
  `ios/Runner/GoogleService-Info.plist`, for one Firebase project's Android and iOS apps.
- Their bundle id, and for a real push the Apple team, in `harkstar.local.json` here (ignored too):

  ```json
  { "bundleId": "com.example.staging", "appleTeamId": "ABCDE12345" }
  ```

  Without the file the bundle id is `com.harkstar.sample`. On iOS, `./configure-ios.sh` writes it
  into `ios/Flutter/Harkstar.local.xcconfig` (ignored); run it after changing the file.
- The Android library in the local Maven repository, until its first release:
  `cd ../../kotlin && ./gradlew :harkstar:publishToMavenLocal`.
- The iOS library's sources copied into the package: `../../scripts/sync-flutter.sh`.

## Against the fake server

```
node ../../conformance/server/server.mjs --port 4747 --host 0.0.0.0   # in one terminal
HARKSTAR_FAKE_SERVER=1 ./configure-ios.sh && flutter run              # iOS Simulator
HARKSTAR_FAKE_SERVER=1 flutter run                                    # Android emulator
```

The iOS app sends to `http://localhost:4747`, the Android emulator's to `http://10.0.2.2:4747` — this
Mac. `scripts/check-flutter.sh` does all of it unattended, on both platforms, and asks the fake
server what it heard: every event from `harkstar-flutter`, the push token, one open per tap.

## Against a real Harkstar

Add `apiKey` (a publishable key) and `endpoint` (your ingest address) to `harkstar.local.json`, run
`./configure-ios.sh`, and build again. `HARKSTAR_INSTALLATION_ID=1 flutter build apk` makes an Android
build that registers with Firebase by its installation id rather than a token. A real push on iOS needs your APNs key in the Firebase project
and the app signed by your team (`appleTeamId`); the Simulator receives real pushes on an
Apple-silicon Mac.
