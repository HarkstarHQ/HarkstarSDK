# The iOS sample

A small SwiftUI app using the library from this repository (a local package, `../..`): sign in as
alice, buy, sign out, and see notifications shown, tapped and opened. Its notification service
extension is Harkstar's, for images.

## Against the fake server, in the Simulator

Needs no Firebase project and no Apple account.

```
node conformance/server/server.mjs --port 4747      # from the repository root
open samples/ios/HarkstarSample.xcodeproj            # and run HarkstarSample on an iPhone simulator
```

The sample sends to `http://localhost:4747`. Send it a notification shaped as Firebase delivers one:

```
xcrun simctl push booted com.harkstar.sample notification.apns
```

```json
{
  "aps": { "alert": { "title": "Harkstar test", "body": "Hello" }, "mutable-content": 1 },
  "gcm.message_id": "1700000000000001",
  "campaign_id": "cmp_sample",
  "deeplink": "harkstarsample://promo"
}
```

Tap **Ask permission to notify** first: iOS shows nothing without it. Give each notification its own
`gcm.message_id` — the library counts an open once, and remembers recent ones across launches.

`scripts/check-ios.sh` does all of this unattended: its UI tests (`HarkstarSampleUITests`) tap the
banners while the script sends notifications, and then it asks the fake server what it heard.

## Against a real Harkstar and Firebase

Put two files in `samples/ios/HarkstarSample/` — both ignored by git:

- `Harkstar.plist`, with `APIKey` (a publishable key, `pk_live_…`) and `Endpoint` (your ingest
  address, e.g. `https://ingest.harkstar.com`);
- `GoogleService-Info.plist`, from the Firebase project whose service account the Harkstar project
  holds, for its iOS app.

If that Firebase app's bundle id is not `com.harkstar.sample`, or the sample is to be signed by your
team, say so in `samples/ios/Local.xcconfig` — also ignored by git — which `Sample.xcconfig` reads:

```
HARKSTAR_BUNDLE_ID = com.example.staging
DEVELOPMENT_TEAM = ABCDE12345
```

A real push needs Firebase to hold an APNs key, which only a paid Apple developer team can create.
The Simulator receives real pushes on an Apple-silicon Mac; no iPhone is needed. The key need reach
no further than the sample: Sandbox only, and topic-specific to its bundle id.

To see a real push end to end, run the opt-in UI test `RealPushTests`, as its comment says: it signs
in as alice and waits fifteen minutes for a notification titled "iOS real push", which you send to
alice from Harkstar; then photographs it — as a banner, and held open with its image — and taps it.

## Launch arguments

For the UI tests, and for trying the library beside an app's own code:

| Argument | Does |
|---|---|
| `-fakeServer` | ignores `Harkstar.plist` and sends to the fake server; the UI tests always pass it |
| `-ownDelegate` | sets the app's own notification delegate after Harkstar's, as many apps do |
| `-routeLinks` | sets `Harkstar.onDeeplink`, as a React Native or Flutter router would |
