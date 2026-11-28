#if os(iOS)
import Foundation
import os
import UIKit
#if SWIFT_PACKAGE && !HARKSTAR_ONE_MODULE
import HarkstarCore
#endif

/// What every event's context says about this iPhone — contract §4.3. The app's version, the system's
/// and the model are read once, at start; the language and time zone for each event, so a phone that
/// changes either while the app is running reports the new one.
struct AppleDevice: Device {
    let appVersion: String
    let osVersion: String
    let model: String

    var platform: String { "ios" }

    /// The person's first preferred language, as a BCP 47 tag: `bn-BD`, as Android reports it.
    var locale: String {
        Locale.preferredLanguages.first ?? Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
    }

    /// An IANA zone name — never an offset, which the server drops (contract §4.3).
    var timezone: String { TimeZone.current.identifier }

    @MainActor
    static func current() -> AppleDevice {
        AppleDevice(
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            osVersion: UIDevice.current.systemVersion,
            model: modelIdentifier()
        )
    }

    /// `iPhone16,2`, not "iPhone": the hardware identifier, which tells two models apart. In the
    /// Simulator, the model it simulates.
    private static func modelIdentifier() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

/// The library's log, in the system's: warnings always, the rest only with `debug` on. Filter
/// Console.app on the subsystem `com.harkstar.sdk`.
struct AppleLog: Log {
    private static let logger = Logger(subsystem: "com.harkstar.sdk", category: "Harkstar")
    let verbose: Bool

    func debug(_ message: String) {
        if verbose { Self.logger.debug("\(message, privacy: .public)") }
    }

    func warn(_ message: String) {
        Self.logger.warning("\(message, privacy: .public)")
    }
}
#endif
