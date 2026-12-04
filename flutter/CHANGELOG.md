## 0.2.0

- `Harkstar.anonymousId()`: this install's anonymous id, for your server to address an install
  nobody has signed in on — a guest: mute its categories, send to it, export or erase what it did.
  Asked in order with every other call, so right after `reset()` it is the new id.

## 0.1.0

- First release: events, identity, push notifications and their opens, over the native Android and
  iOS libraries at the same version.
- Consent first: `StartOptedOut` (Info.plist) and `com.harkstar.sdk.START_OPTED_OUT`
  (AndroidManifest) keep the library opted out until the app calls `optIn()` or `optOut()`.
- The iOS privacy manifest declares what the library collects: User ID, Device ID, Product
  Interaction and Other Diagnostic Data — the first three also for the developer's advertising or
  marketing, since campaigns are built from them.
