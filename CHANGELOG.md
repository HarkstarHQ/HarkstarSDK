# Changelog

Every Harkstar library is released together, at one version: Android (`com.harkstar:harkstar` on
Maven Central), iOS (this repository, through Swift Package Manager), React Native
(`@harkstar/react-native` on npm) and Flutter (`harkstar_flutter` on pub.dev, whose own changelog is
[`flutter/CHANGELOG.md`](flutter/CHANGELOG.md)). Guides: https://harkstar.com/docs.

## 0.2.0

- **`anonymousId`**, on every platform: this install's anonymous id, for your server to address an
  install nobody has signed in on — a guest. With it, your server can mute a guest's notification
  categories, send to one guest, and export or erase what a guest did. Asked in order with every
  other call, so right after `reset()` it is the new id. Android: `Harkstar.anonymousId { id -> }`
  (`AnonymousIdCallback` from Java). iOS: `await Harkstar.anonymousId()`, or
  `anonymousIdWithCompletion:` from Objective-C. React Native: `await Harkstar.anonymousId()`.
  Flutter: `await Harkstar.anonymousId()`. Campaigns reach guests without it: see
  https://harkstar.com/docs/concepts/push#guests.

## 0.1.0

The first release.

- **Events and people.** `track`, `screen`, `identify` with traits and identity verification,
  `reset`. Batched, stored on the device until sent, and retried with backoff; a retried batch is
  never counted twice.
- **Push notifications.** The device's Firebase token (or installation id) is reported to Harkstar;
  campaign notifications are shown, with images, also while the app is open; a tap is counted as an
  open of its campaign, and its deeplink is opened — or handed to your router in React Native and
  Flutter.
- **Consent first.** `startOptedOut` keeps the library from sending or queuing anything until the
  app calls `optIn()`; the person's answer is kept across launches. `optOut()` stops collection and
  discards what is queued.
- **Signing out stops the previous person's notifications.** `reset()` — or `identify()` with a
  different person — moves the device away from them on Harkstar, even while opted out, with a
  message carrying only the push token.
- **iOS privacy manifest** for App Store privacy reports.
- Requirements: Android 7.0 (API 24) with Firebase Messaging 24+; iOS 15 with Firebase 11–13; React
  Native 0.83 (iOS 15.1); Flutter 3.27 with FlutterFire 16 or 17.
