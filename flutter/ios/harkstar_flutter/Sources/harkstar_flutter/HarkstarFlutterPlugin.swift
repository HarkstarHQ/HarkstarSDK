import Flutter
import UIKit
#if canImport(harkstar_flutter_launch)
import harkstar_flutter_launch
#endif

/// This package's version: what events report as `context.library`'s. The same as pubspec.yaml's,
/// which the package's tests check.
let harkstarFlutterVersion = "0.2.0"

/// The Dart package's calls, on the iOS library — started as launch finished, before Flutter
/// registered this plugin. One registration per Flutter engine; the library is one for all of them.
@objc(HarkstarFlutterPlugin)
public final class HarkstarFlutterPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    public static func register(with registrar: FlutterPluginRegistrar) {
        HarkstarFlutterLaunchLinked()
        // Started already, at launch — unless this app registers its plugins during launch, before
        // the launch notice; then here, which is as early.
        MainActor.assumeIsolated { start() }
        let instance = HarkstarFlutterPlugin()
        registrar.addMethodCallDelegate(
            instance, channel: FlutterMethodChannel(name: "harkstar_flutter", binaryMessenger: registrar.messenger()))
        FlutterEventChannel(name: "harkstar_flutter/deeplinks", binaryMessenger: registrar.messenger())
            .setStreamHandler(instance)
        // Published, or Flutter never tells it the engine is going away (detachFromEngine).
        registrar.publish(instance)
    }

    /// Called by name from the launch observer (harkstar_flutter_launch), on the main thread.
    @objc public static func startAtLaunch() {
        MainActor.assumeIsolated { start() }
    }

    @MainActor private static var started = false

    /// The settings are the `Harkstar` dictionary in the app's Info.plist.
    @MainActor private static func start() {
        guard !started else { return }
        started = true
        // Firebase's messages here are not only Harkstar's: the library acts only on the
        // server-marked ones, and for those its own answer on showing them while the app is open
        // stands — FlutterFire's delegate shows nothing unless Dart says so.
        Harkstar.sharesFirebaseWithApp = true
        let settings = Bundle.main.object(forInfoDictionaryKey: "Harkstar") as? [String: Any]
        guard let apiKey = (settings?["APIKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.isEmpty
        else {
            NSLog("[Harkstar] not started: Info.plist has no Harkstar > APIKey. Add your publishable key "
                + "to the app's Info.plist (harkstar_flutter's guide shows how).")
            return
        }
        Harkstar.setLibrary(name: "harkstar-flutter", version: harkstarFlutterVersion)
        Harkstar.initialize(
            apiKey: apiKey,
            endpoint: settings?["Endpoint"] as? String ?? "https://ingest.harkstar.com",
            flushAt: integer(settings?["FlushAt"], or: 20),
            flushInterval: integer(settings?["FlushInterval"], or: 10),
            maxQueueSize: integer(settings?["MaxQueueSize"], or: 10000),
            requestTimeout: integer(settings?["RequestTimeout"], or: 30),
            debug: (settings?["Debug"] as? Bool) ?? false,
            startOptedOut: startOptedOut(settings?["StartOptedOut"]),
            autoNotifications: true
        )
        // In Flutter the app's router takes the link: the library never opens it itself.
        Harkstar.onDeeplink = { url in Deeplinks.receive(url.absoluteString) }
    }

    /// A consent setting read wrongly must not mean "send": `<true/>` is the documented form, the
    /// strings React Native's reader accepts are taken too, and anything else unreadable starts opted
    /// out, with a warning — the way Android warns on a value it cannot read.
    private static func startOptedOut(_ value: Any?) -> Bool {
        switch value {
        case nil:
            return false
        case let flag as Bool:
            return flag
        case let text as String:
            switch text.lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: break
            }
        default:
            break
        }
        NSLog("[Harkstar] StartOptedOut in Info.plist is not a boolean; starting opted out")
        return true
    }

    private static func integer(_ value: Any?, or fallback: Int) -> Int {
        (value as? NSNumber)?.intValue ?? (value as? String).flatMap(Int.init) ?? fallback
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        func string(_ key: String) -> String? { args[key] as? String }
        func values(_ key: String) -> [String: Any] { args[key] as? [String: Any] ?? [:] }
        func missing(_ key: String) { result(FlutterError(code: "bad_arguments", message: "\(key) is required", details: nil)) }

        switch call.method {
        case "track":
            guard let event = string("event") else { return missing("event") }
            Harkstar.track(event, properties: values("properties"))
        case "screen":
            guard let name = string("name") else { return missing("name") }
            Harkstar.screen(name, properties: values("properties"))
        case "identify":
            guard let userId = string("userId") else { return missing("userId") }
            Harkstar.identify(userId, traits: values("traits"), userHash: string("userHash"))
        case "reset": Harkstar.reset()
        case "flush": Harkstar.flush()
        case "anonymousId":
            // Answered when the library has it — in order with the calls before it — on the main
            // thread, where Flutter's reply belongs; `nil` if the library is not running.
            let reply = Reply(result)
            return Harkstar.anonymousId { reply.result($0) }
        case "optOut": Harkstar.optOut()
        case "optIn": Harkstar.optIn()
        case "setPushToken":
            guard let token = string("token") else { return missing("token") }
            Harkstar.setPushToken(token)
        case "setShowForegroundNotifications":
            Harkstar.showForegroundNotifications = args["show"] as? Bool ?? true
        case "showNotification":
            // Android's: on iOS the library shows notifications while the app is open itself.
            break
        default:
            return result(FlutterMethodNotImplemented)
        }
        result(nil)
    }

    /// Flutter's reply, carried into the library's main-thread completion: it is called there and
    /// nowhere else, once.
    private final class Reply: @unchecked Sendable {
        let result: FlutterResult
        init(_ result: @escaping FlutterResult) { self.result = result }
    }

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        MainActor.assumeIsolated { Deeplinks.listen(self, events) }
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        MainActor.assumeIsolated { Deeplinks.cancel(self) }
        return nil
    }

    /// An engine going away does not cancel its stream: without this, links would go to its sink, and
    /// nowhere, rather than be held (review, 2026-11-28).
    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        MainActor.assumeIsolated { Deeplinks.cancel(self) }
    }
}

/// Deeplinks of tapped notifications, held until Dart listens: the tap that launched the app comes
/// before any Dart runs. A link goes to the engine that listened last — FlutterFire's background
/// engine never does. On the main thread: the library hands links over there, and channels call there.
@MainActor
enum Deeplinks {
    private static var held: [String] = []
    private static var sink: FlutterEventSink?
    private static var listener: ObjectIdentifier?
    private static var warned = false

    static func receive(_ url: String) {
        if let sink {
            sink(url)
            return
        }
        held.append(url)
        if !warned {
            warned = true
            NSLog("[Harkstar] a notification's deeplink is held for Dart: listen to Harkstar.deeplinks to route it.")
        }
    }

    /// `plugin`: the engine's registration listening — so that only it, cancelling, lets go.
    static func listen(_ plugin: AnyObject, _ events: @escaping FlutterEventSink) {
        sink = events
        listener = ObjectIdentifier(plugin)
        held.forEach { events($0) }
        held.removeAll()
    }

    static func cancel(_ plugin: AnyObject) {
        guard listener == ObjectIdentifier(plugin) else { return }
        sink = nil
        listener = nil
    }
}
