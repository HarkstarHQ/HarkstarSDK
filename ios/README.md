# Harkstar for iOS

One Swift package, written in Swift. Its logic — the [contract](../spec/contract.md) — is the same as
the Android library's, and passes the same conformance scenarios; iOS supplies the network, disk,
clock, device and notifications. The package's manifest is `Package.swift` at the repository's root,
since Swift Package Manager resolves a package only from there; the sources are here.

| Product | For |
|---|---|
| `Harkstar` | the app |
| `HarkstarNotificationService` | the app's notification service extension, for images |

## Using it in an iOS app

Requires iOS 15 or later, and Xcode 16 or later.

**1. Set up Firebase Messaging first**, following Firebase's guide:
https://firebase.google.com/docs/cloud-messaging/ios/client — Harkstar sends notifications through
your Firebase project, iOS included: upload your APNs key to Firebase (Project settings → Cloud
Messaging), add `GoogleService-Info.plist`, and turn on the **Push Notifications** capability and the
**Remote notifications** background mode. The library uses the app's own Firebase — Firebase 11 to 13
— and does not bring a copy.

**2. Add the package** in Xcode — File → Add Package Dependencies — with this repository's URL, and
the `Harkstar` product to the app target.

**3. Start the library** in your app delegate, after Firebase:

```swift
import FirebaseCore
import Harkstar

func application(_ application: UIApplication,
                 didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    FirebaseApp.configure()
    Harkstar.initialize(apiKey: "pk_live_…")   // a publishable key
    return true
}
```

A SwiftUI app adds an app delegate with `@UIApplicationDelegateAdaptor`. Call `initialize` before
`didFinishLaunching` returns, so a tap that launched the app is noticed.

**A SwiftUI app, or one with Firebase's swizzling off, hands Firebase the APNs token**, as Firebase's
guide says — Firebase's swizzling does not reach a SwiftUI app's delegate, and without the APNs token
Firebase issues no FCM token, so Harkstar has nothing to send to:

```swift
import FirebaseMessaging

func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    Messaging.messaging().apnsToken = deviceToken
}
```

Firebase also asks such an app to set `FirebaseAppDelegateProxyEnabled` to `NO` in Info.plist. A
UIKit app with swizzling on needs neither.

**4. Use it:**

```swift
Harkstar.track("add_to_cart", properties: ["sku": "X1", "price": 12.5])
Harkstar.identify("user_123", traits: ["plan": "pro"])   // on sign-in, and at every launch
Harkstar.reset()                                         // on sign-out
```

Every call returns at once, from any thread, and never throws: a failure inside the library is
logged. The library gets the push token from Firebase, shows notifications that arrive while the app
is open, and notices when one is tapped — with no more code.

**Notification permission.** Your app asks, when it chooses — after onboarding, say:

```swift
UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
```

The library never asks. It registers for remote notifications itself, which needs no permission.

**Images.** iOS shows a notification's image only through a notification service extension. In Xcode,
add a target — File → New → Target → Notification Service Extension — give it the
`HarkstarNotificationService` product, and make its class Harkstar's:

```swift
import HarkstarNotificationService

class NotificationService: HarkstarNotificationService {}
```

An image is fetched over https only, within five seconds, at most a megabyte — as on Android; one
that cannot be is left out, and the notification shown without it.

**While the app is open.** A Harkstar notification is shown as it would be in the background. To
hide them on some screens — a chat, a checkout — switch it off and on again:

```swift
Harkstar.showForegroundNotifications = false
```

Switched off, it wins over your own notification delegate, if you have one: a Harkstar notification
is not shown, whatever your delegate would have said. Switched on, your delegate decides.

**Deeplinks.** A tapped notification's deeplink opens within your app when it is in one of the
app's own URL schemes (`CFBundleURLTypes`), reaching your `onOpenURL` or `application(_:open:)`. An
`https` link is not opened by the library — iOS would give it to whichever app claims its domain, or
Safari — and a warning says so. To route links yourself, `https` ones included — which a SwiftUI
navigation stack, React Native or Flutter wants:

```swift
Harkstar.onDeeplink = { url in … }   // on the main thread; the library then opens nothing
```

The library opens the link even when your own notification delegate also hears the tap; if your
delegate already routes the `deeplink` key, set `onDeeplink` to stop the library opening it too.

Treat the `url` as untrusted input, as you would a link from a web page.

**If your app has its own notification delegate.** iOS has one `UNUserNotificationCenter` delegate.
The library does not take it from you: it stands in front of whatever delegate is there — yours, or
`firebase_messaging`'s, or Expo's — and passes every call on to it. A delegate set after
`initialize` is wrapped too: one set later in `didFinishLaunching` before the tap that launched the
app arrives, one set later still within a few seconds while the app is open.

Who hears a call: the newest delegate the library wrapped, and, if that one passes calls on to the
one before it — as `firebase_messaging` does — each before it in turn, once each. A delegate that
replaced yours without passing calls on is the only one that hears them, as it would be without the
library; set yours again and it is first again. Your delegate decides how notifications look while
the app is open (unless `showForegroundNotifications` is off — it still hears them arrive); the
library also counts taps and opens their deeplinks (see Deeplinks).

To keep the library out of the delegate altogether, start it with `autoNotifications: false`, and
forward from yours:

```swift
func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler(Harkstar.presentationOptions(for: notification))
}

func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                            withCompletionHandler completionHandler: @escaping () -> Void) {
    Harkstar.handleNotificationResponse(response)
    completionHandler()
}
```

**If your app takes Firebase's token itself**, through `Messaging.messaging().delegate`, nothing
changes: the library reads the token without the delegate.

**Registering by installation id.** An app that sets `FirebaseMessagingInstallationIdEnabled` in
Info.plist (Firebase 12.16 and later) has no FCM token: Firebase registers it by its installation id
instead. The library follows the app's choice — it registers the app with Firebase, and reports the
installation id once Firebase has registered it. Nothing to wire.

**Settings.** `initialize` also takes `endpoint`, `flushAt`, `flushInterval`, `maxQueueSize`,
`requestTimeout` (seconds), `debug` and `autoNotifications`. With `debug` on, the library logs what it
sends; problems you need to know about — a revoked key, Firebase not set up, dropped events — are
logged whether or not it is on. Filter Console.app on the subsystem `com.harkstar.sdk`.

**From Objective-C.** Everything is visible, with every argument spelled out — Objective-C has no
defaults: `[Harkstar initializeWithApiKey:endpoint:flushAt:flushInterval:maxQueueSize:requestTimeout:debug:autoNotifications:]`,
`[Harkstar trackEvent:properties:]`, `[Harkstar identify:traits:userHash:]`, and
`Harkstar.libraryVersion` — `version` is NSObject's own.

**Storage.** The queue and the library's state live in `Library/Application Support/harkstar`,
excluded from iCloud backups and device-to-device moves, so two phones never share one device record.
An app launched in the background before the phone is first unlocked after a restart cannot read
them yet; the library then waits — calls queued in memory — and starts when the phone is unlocked.

## Developing

```
swift test                     # every conformance scenario and the unit tests, on this Mac; needs Node 20+
scripts/check-ios.sh --quick   # that, and the library built for the iOS Simulator
scripts/check-ios.sh           # all of it, and the sample's notification tests on a Simulator
```

`HarkstarCore` is the contract, with no UIKit and no Firebase, which is what lets `swift test` run it
on a Mac with a clock the scenarios control. Each call makes its changes at once, under one lock, and
says whether a flush is due; sending is a separate `async` flush, one at a time. The `Harkstar` facade
makes the calls from one serial queue in the order the app made them.

The sample app is in [`samples/ios`](../samples/ios).
