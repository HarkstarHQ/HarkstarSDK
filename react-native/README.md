# Harkstar for React Native

Send events from your React Native app to [Harkstar](https://harkstar.com), identify the people
using it, and receive and measure Harkstar's push notifications, through Harkstar's native Android
and iOS libraries.

## Requirements

- React Native 0.83 or later, with the New Architecture.
- React Native Firebase 26 or later (`@react-native-firebase/app` and
  `@react-native-firebase/messaging`), with Cloud Messaging set up.
- Android 7.0 (API 24) or later; iOS 15.1 or later.
- For Expo: an Expo SDK that uses React Native 0.83 or later, in a development build. Expo Go cannot load the package.

## Install

```bash
npx expo install @harkstar/react-native
```

In a bare React Native app, `npm install @harkstar/react-native`, then `cd ios && pod install`.

## Quick start

The library starts natively, before your JavaScript, from your app's settings. In an Expo app, add
the config plugin to `app.json`, after React Native Firebase's, with your project's publishable key,
then run `npx expo prebuild`:

```json
{
  "expo": {
    "plugins": [
      "@react-native-firebase/app",
      "@react-native-firebase/messaging",
      ["expo-build-properties", { "ios": { "useFrameworks": "dynamic" } }],
      ["@harkstar/react-native", { "apiKey": "pk_live_…" }]
    ]
  }
}
```

A bare app adds the same settings by hand: see
[Expo and bare apps](https://harkstar.com/docs/react-native/expo).

Then import the package in a file that loads as the app starts, and record what people do, and who
they are once they sign in:

```ts
import Harkstar from '@harkstar/react-native';

Harkstar.track('purchase', { amount: 1250, currency: 'BDT' });
Harkstar.identify('user_42', { email: 'alice@example.com' });
Harkstar.reset(); // on sign-out
```

## Documentation

- [Get started](https://harkstar.com/docs/react-native)
- [Expo and bare apps](https://harkstar.com/docs/react-native/expo)
- [Track events](https://harkstar.com/docs/react-native/events)
- [Identify users](https://harkstar.com/docs/react-native/users)
- [Push notifications](https://harkstar.com/docs/react-native/push)
- [Deeplinks](https://harkstar.com/docs/react-native/deeplinks)
- [Privacy and consent](https://harkstar.com/docs/react-native/privacy)
- [Configuration](https://harkstar.com/docs/react-native/configuration)
- [Troubleshooting](https://harkstar.com/docs/react-native/troubleshooting)
- [API reference](https://harkstar.com/docs/api)

## Developing

On iOS the native library is compiled into this package's pod without Firebase: React Native
Firebase brings Firebase through Swift Package Manager, and a second pod depending on it breaks that
build, so the push token comes from React Native Firebase in JavaScript.

```
npm test                                  # the JavaScript layer's tests, with Node 22.6+
scripts/sync-react-native.sh              # copies ios/Sources into ios/native, for the pods
scripts/check-react-native.sh             # the sample on the iOS Simulator and an Android emulator
```

The sample is in `samples/react-native` in the
[repository](https://github.com/HarkstarHQ/HarkstarSDK).
