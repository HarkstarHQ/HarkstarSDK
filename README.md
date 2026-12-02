# Harkstar client libraries

Send events from your app to [Harkstar](https://harkstar.com), register devices for push
notifications, and see what each campaign led to.

**Guides and the API reference are at [harkstar.com/docs](https://harkstar.com/docs).** Each
library's README is a short quick start that links there.

| Platform | Directory | Status |
|---|---|---|
| Android (Kotlin) | [`kotlin/`](kotlin) | built and reviewed — passes every conformance scenario; a real push proven |
| Kotlin Multiplatform | [`kotlin/`](kotlin) — the same common code | not started |
| iOS (Swift) | [`ios/`](ios) | built and reviewed — passes every conformance scenario; a real push proven |
| React Native | [`react-native/`](react-native) | built and reviewed, over the Android and iOS libraries; a real push proven on both |
| Flutter | [`flutter/`](flutter) | built and reviewed, over the Android and iOS libraries; a real push proven on both |

Every library follows one [contract](spec/contract.md), and passes one set of
[conformance scenarios](conformance) against a fake server that answers exactly as the real one
does. The choices the contract makes that the server does not force are in
[`spec/decisions.md`](spec/decisions.md).

## Developing

```
node conformance/runner/run.mjs        # the scenarios, against the reference client
node conformance/server/server.mjs     # the fake server, for a library's own tests
cd kotlin && ./gradlew :harkstar:jvmTest  # the scenarios, against the Android library's core
scripts/check-ios.sh                   # the iOS library, and its sample on the Simulator
scripts/check-react-native.sh          # the React Native library, its sample on both platforms
scripts/check-flutter.sh               # the Flutter package, its sample on both platforms
scripts/version.sh                     # the one version number, in every place it is written
```

Node 20 or later for the conformance tools; JDK 17 for the Kotlin library.

All libraries release together, at one version number. The Swift package's manifest lives at the
repository root, which is where Swift Package Manager looks for it — an app adds it as
`https://github.com/HarkstarHQ/HarkstarSDK`. How to release, and what to do when a release fails:
[`RELEASING.md`](RELEASING.md).

## License

[MIT](LICENSE).
