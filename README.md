# Shonket client libraries

Send events from your app to [Shonket](https://shonket.com), register devices for push
notifications, and see what each campaign led to.

| Platform | Directory | Status |
|---|---|---|
| Android (Kotlin) | [`android/`](android) | not started |
| iOS (Swift) | [`ios/`](ios) | not started |
| React Native | [`react-native/`](react-native) | not started |
| Flutter | [`flutter/`](flutter) | not started |
| Kotlin Multiplatform | [`kmp/`](kmp) | not started |

Every library follows one [contract](spec/contract.md), and passes one set of
[conformance scenarios](conformance) against a fake server that answers exactly as the real one
does. The choices the contract makes that the server does not force are in
[`spec/decisions.md`](spec/decisions.md).

## Developing

```
node conformance/runner/run.mjs        # the scenarios, against the reference client
node conformance/server/server.mjs     # the fake server, for a library's own tests
```

Node 20 or later; nothing to install.

All libraries release together, at one version number. The Swift package's manifest lives at the
repository root, which is where Swift Package Manager looks for it — an app adds it as
`https://github.com/ShonketHQ/shonket-sdk`.

## License

[MIT](LICENSE).
