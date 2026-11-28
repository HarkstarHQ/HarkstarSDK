// swift-tools-version: 6.0
//
// The Harkstar library for iOS. The manifest sits at the repository's root because Swift Package
// Manager only resolves a package whose manifest is there (ADR-0028); the sources are under ios/.
//
// HarkstarCore is the contract's logic, with no UIKit and no Firebase, so its conformance scenarios
// run with `swift test` on a Mac. Harkstar is the iOS layer apps add; HarkstarNotificationService is
// what an app's notification service extension adds, for images.
import PackageDescription

let package = Package(
    name: "Harkstar",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "Harkstar", targets: ["Harkstar"]),
        .library(name: "HarkstarNotificationService", targets: ["HarkstarNotificationService"]),
    ],
    dependencies: [
        // A wide range, so the app's own Firebase is the one used, never a second copy (ADR-0028).
        .package(url: "https://github.com/firebase/firebase-ios-sdk.git", "11.0.0"..<"14.0.0"),
    ],
    targets: [
        .target(name: "HarkstarCore", path: "ios/Sources/HarkstarCore"),
        .target(
            name: "Harkstar",
            dependencies: [
                "HarkstarCore",
                .product(name: "FirebaseCore", package: "firebase-ios-sdk"),
                .product(name: "FirebaseInstallations", package: "firebase-ios-sdk"),
                .product(name: "FirebaseMessaging", package: "firebase-ios-sdk"),
            ],
            path: "ios/Sources/Harkstar",
            // What the library collects, for the app's privacy report: the one manifest, which the React
            // Native and Flutter packages take from their copies of these sources.
            resources: [.process("PrivacyInfo.xcprivacy")]
        ),
        .target(
            name: "HarkstarNotificationService",
            path: "ios/Sources/HarkstarNotificationService",
            resources: [.process("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(name: "HarkstarCoreTests", dependencies: ["HarkstarCore"], path: "ios/Tests/HarkstarCoreTests"),
    ]
)
