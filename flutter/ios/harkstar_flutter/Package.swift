// swift-tools-version: 5.9
// Flutter's Swift Package Manager build of the package (Flutter 3.44's default). The iOS library's
// sources are copied in (../../scripts/sync-flutter.sh) and compiled into this one module: a package
// cannot take files from outside itself, and depending on the iOS library's own package would put a
// module named `Harkstar` beside this one, `harkstar_flutter` — and `harkstar`, the name first chosen,
// collided with it on a case-insensitive disk.
import PackageDescription

let package = Package(
    name: "harkstar_flutter",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "harkstar-flutter", targets: ["harkstar_flutter"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        // A wide range, so the app's own Firebase — FlutterFire's, which pins one version — is the one
        // used, never a second copy (ADR-0028).
        .package(url: "https://github.com/firebase/firebase-ios-sdk", "11.0.0"..<"14.0.0"),
    ],
    targets: [
        // Starts the library as launch finishes, before Flutter registers its plugins (which a
        // scene-based app does only after launch) — so the tap that launched the app is counted.
        .target(
            name: "harkstar_flutter_launch",
            dependencies: []
        ),
        .target(
            name: "harkstar_flutter",
            dependencies: [
                "harkstar_flutter_launch",
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "FirebaseCore", package: "firebase-ios-sdk"),
                .product(name: "FirebaseInstallations", package: "firebase-ios-sdk"),
                .product(name: "FirebaseMessaging", package: "firebase-ios-sdk"),
            ],
            // The iOS library's privacy manifest, copied in with its sources: one manifest for both.
            resources: [
                .process("native/Harkstar/PrivacyInfo.xcprivacy")
            ],
            swiftSettings: [
                .define("HARKSTAR_ONE_MODULE")
            ]
        ),
    ]
)
