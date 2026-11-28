# The React Native sample

An Expo app using `@harkstar/react-native` from this repository (`../../react-native`, linked):
sign in as alice, buy, sign out, and see notifications shown, tapped, and their deeplinks reach the
app's router — `Harkstar.onDeeplink` — on iOS and Android. Beside it, as in many Expo apps: React
Native Firebase and `expo-notifications`.

## What it needs

- React Native Firebase's two files here, both ignored by git: `GoogleService-Info.plist` and
  `google-services.json`, for one Firebase project's iOS and Android apps.
- Their bundle id, and for a real push the Apple team, in `harkstar.local.json` (ignored too):

  ```json
  { "bundleId": "com.example.staging", "appleTeamId": "ABCDE12345" }
  ```

  Without the file the bundle id is `com.harkstar.sample`.
- The Android library in the local Maven repository, until its first release:
  `cd ../../kotlin && ./gradlew :harkstar:publishToMavenLocal`.
- The iOS library's sources copied into the package, for its pods: `../../scripts/sync-react-native.sh`.

## Against the fake server

```
node ../../conformance/server/server.mjs --port 4747     # in one terminal
HARKSTAR_FAKE_SERVER=1 npx expo run:ios                  # or run:android
```

The iOS app sends to `http://localhost:4747`, the Android emulator's to `http://10.0.2.2:4747` — this
Mac. `scripts/check-react-native.sh` does all of it unattended, on both platforms, and asks the fake
server what it heard: every event from `harkstar-react-native`, the push token, one open per tap.

## Against a real Harkstar

Add `apiKey` (a publishable key) and `endpoint` (your ingest address) to `harkstar.local.json`, and
`npx expo prebuild --clean` again. A real push on iOS needs your APNs key in the Firebase project and
the app signed by your team (`appleTeamId`); the Simulator receives real pushes on an Apple-silicon
Mac.

The iOS app's images come from its notification service extension, which the config plugin adds as
the `HarkstarNotificationServiceExtension` target.
