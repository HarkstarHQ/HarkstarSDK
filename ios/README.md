# Harkstar for iOS

Send events from your iOS app to [Harkstar](https://harkstar.com), identify the people using it,
and receive and measure Harkstar's push notifications.

## Requirements

- iOS 15.0 or later.
- Xcode 16 or later (Swift tools 6.0).
- Firebase Cloud Messaging set up in the app, with Firebase 11 to 13. Harkstar sends notifications
  through your own Firebase project and uses your app's copy of Firebase.

## Install

In Xcode, choose **File → Add Package Dependencies**, enter
`https://github.com/HarkstarHQ/HarkstarSDK`, and add the `Harkstar` product to your app target.
The second product, `HarkstarNotificationService`, is for a notification service extension, to show
images in notifications.

## Quick start

Start the library in your app delegate, after Firebase, with your project's publishable key:

```swift
import FirebaseCore
import Harkstar
import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        FirebaseApp.configure()
        Harkstar.initialize(apiKey: "pk_live_…")
        return true
    }
}
```

Then record what people do, and who they are once they sign in:

```swift
Harkstar.track("purchase", properties: ["amount": 1250, "currency": "BDT"])
Harkstar.identify("user_42", traits: ["email": "alice@example.com"])
Harkstar.reset() // on sign-out
```

A SwiftUI app also passes the APNs token to Firebase; see
[Get started](https://harkstar.com/docs/ios).

## Documentation

- [Get started](https://harkstar.com/docs/ios)
- [Track events](https://harkstar.com/docs/ios/events)
- [Identify users](https://harkstar.com/docs/ios/users)
- [Push notifications](https://harkstar.com/docs/ios/push)
- [Deeplinks](https://harkstar.com/docs/ios/deeplinks)
- [Privacy and consent](https://harkstar.com/docs/ios/privacy)
- [Configuration](https://harkstar.com/docs/ios/configuration)
- [Troubleshooting](https://harkstar.com/docs/ios/troubleshooting)
- [API reference](https://harkstar.com/docs/api)

## Developing

The package's manifest is `Package.swift` at the repository root, where Swift Package Manager looks
for it; the sources are here. `HarkstarCore` is the
[client library contract](../spec/contract.md) with no UIKit and no Firebase, which is what lets
`swift test` run it on a Mac.

```
swift test                     # every conformance scenario and the unit tests, on this Mac; needs Node 20+
scripts/check-ios.sh --quick   # that, and the library built for the iOS Simulator
scripts/check-ios.sh           # all of it, and the sample's notification tests on a Simulator
```

The sample app is in [`samples/ios`](../samples/ios).
