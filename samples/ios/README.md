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
  holds, for an iOS app with the bundle id `com.harkstar.sample`.

A real push needs Firebase to hold an APNs key, which only a paid Apple developer team can create,
and the app signed by that team (set it under Signing & Capabilities). The Simulator receives real
pushes on an Apple-silicon Mac; no iPhone is needed.

## Launch arguments

For the UI tests, and for trying the library beside an app's own code:

| Argument | Does |
|---|---|
| `-ownDelegate` | sets the app's own notification delegate after Harkstar's, as many apps do |
| `-routeLinks` | sets `Harkstar.onDeeplink`, as a React Native or Flutter router would |
