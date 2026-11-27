import FirebaseCore
import FirebaseMessaging
import Harkstar
import SwiftUI
import UserNotifications

/// The iOS sample: sign in, buy, sign out, and see notifications arrive and open.
///
/// It talks to the conformance fake server on this Mac (`node conformance/server/server.mjs --port
/// 4747`) unless `Harkstar.plist` in this folder names a real server and key; and to Firebase only if
/// `GoogleService-Info.plist` is here. Both files stay out of the repository.
///
/// Launch arguments, for the UI tests that check how the library lives beside an app's own code:
/// `-ownDelegate` sets the app's own notification delegate after Harkstar is initialised, as many apps
/// do; `-delegateFirst` sets it before; `-wrapper` then puts a delegate in front that wraps whatever
/// was there and passes calls back to it, as firebase_messaging does; `-routeLinks` sets
/// `Harkstar.onDeeplink`, as a React Native or Flutter router would.
@main
struct HarkstarSampleApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = SampleModel.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                // Where the library sends a deeplink in one of the app's URL schemes.
                .onOpenURL { model.opened("opened \($0.absoluteString)") }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        if Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil {
            FirebaseApp.configure()
        }
        if arguments.contains("-delegateFirst") {
            UNUserNotificationCenter.current().delegate = self
        }
        // `-fakeServer`, which the UI tests pass, keeps to the fake server even with Harkstar.plist here.
        let config = arguments.contains("-fakeServer") ? [:] : Bundle.main.url(forResource: "Harkstar", withExtension: "plist")
            .flatMap { NSDictionary(contentsOf: $0) as? [String: Any] } ?? [:]
        Harkstar.initialize(
            apiKey: config["APIKey"] as? String ?? "pk_live_sample",
            endpoint: config["Endpoint"] as? String ?? "http://localhost:4747",
            flushInterval: 2,
            debug: true
        )

        if arguments.contains("-routeLinks") {
            Harkstar.onDeeplink = { url in SampleModel.shared.opened("routed \(url.absoluteString)") }
        }
        if arguments.contains("-ownDelegate") {
            // Set after Harkstar, as an app following Firebase's guide does: the library wraps it again.
            UNUserNotificationCenter.current().delegate = self
        }
        if arguments.contains("-wrapper") {
            // In the rest of didFinishLaunching, as a plugin's own launch hook does.
            let wrapper = WrappingDelegate(wrapping: UNUserNotificationCenter.current().delegate)
            self.wrapper = wrapper
            UNUserNotificationCenter.current().delegate = wrapper
        }
        return true
    }

    private var wrapper: WrappingDelegate?

    // Firebase turns the APNs token into the FCM token Harkstar sends. In a SwiftUI app the app hands it
    // over, as Firebase's guide says — Firebase's swizzling does not reach a SwiftUI app's delegate. A
    // UIKit app with swizzling on needs neither this nor `FirebaseAppDelegateProxyEnabled`.
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        // Without GoogleService-Info.plist there is no Firebase, and Messaging would fail.
        if FirebaseApp.app() != nil { Messaging.messaging().apnsToken = deviceToken }
    }

    // The app's own delegate, when it has one: it still hears every notification and tap, and decides
    // what shows — unless Harkstar's switch is off. It counts what it hears, for the UI tests.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { SampleModel.shared.appDelegateHeard() }
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.identifier
        let title = response.notification.request.content.title
        DispatchQueue.main.async { SampleModel.shared.appDelegateTapped(id, title) }
        completionHandler()
    }
}

/// A delegate that wraps whatever was there and passes every call back to it — what firebase_messaging
/// and some other plugins do. It notes that it saw a tap.
final class WrappingDelegate: NSObject, UNUserNotificationCenterDelegate {
    private weak var original: UNUserNotificationCenterDelegate?

    init(wrapping original: UNUserNotificationCenterDelegate?) { self.original = original }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if let original, original.responds(to: #selector(userNotificationCenter(_:willPresent:withCompletionHandler:))) {
            original.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: completionHandler)
        } else {
            completionHandler([])
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.identifier
        DispatchQueue.main.async { SampleModel.shared.wrapperTapped(id) }
        if let original, original.responds(to: #selector(userNotificationCenter(_:didReceive:withCompletionHandler:))) {
            original.userNotificationCenter?(center, didReceive: response, withCompletionHandler: completionHandler)
        } else {
            completionHandler()
        }
    }
}

@MainActor
final class SampleModel: ObservableObject {
    static let shared = SampleModel()
    @Published var lastLink = "no deeplink yet"
    @Published var delegateNote = "app delegate saw nothing"
    @Published var heardNote = "app delegate heard 0"
    @Published var signedIn: String?

    // How many times each delegate heard each tap: once each, or the chain is wrong.
    private var appTaps: [String: Int] = [:]
    private var wrapperTaps: [String: Int] = [:]
    private var heard = 0

    func opened(_ text: String) { lastLink = text }

    func appDelegateHeard() {
        heard += 1
        heardNote = "app delegate heard \(heard)"
    }

    func appDelegateTapped(_ id: String, _ title: String) {
        appTaps[id, default: 0] += 1
        let wrapper = wrapperTaps[id].map { ", wrapper \($0)×" } ?? ""
        delegateNote = "app delegate saw \(title) \(appTaps[id]!)×\(wrapper)"
    }

    func wrapperTapped(_ id: String) { wrapperTaps[id, default: 0] += 1 }
}

struct ContentView: View {
    @EnvironmentObject private var model: SampleModel
    @State private var showInForeground = true

    var body: some View {
        NavigationView {
            List {
                Section("Who") {
                    Text(model.signedIn.map { "Signed in as \($0)" } ?? "Signed out")
                    Button("Sign in as alice") {
                        Harkstar.identify("alice", traits: ["plan": "pro", "email": "alice@example.com"])
                        model.signedIn = "alice"
                    }
                    .accessibilityIdentifier("signIn")
                    Button("Sign out") {
                        Harkstar.reset()
                        model.signedIn = nil
                    }
                    .accessibilityIdentifier("signOut")
                }
                Section("Events") {
                    Button("Buy") { Harkstar.track("purchase", properties: ["amount": 12, "currency": "BDT"]) }
                        .accessibilityIdentifier("buy")
                    Button("Send now") { Harkstar.flush() }
                }
                Section("Notifications") {
                    Button("Ask permission to notify") {
                        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
                    }
                    .accessibilityIdentifier("askPermission")
                    Toggle("Show while the app is open", isOn: $showInForeground)
                        .onChange(of: showInForeground) { Harkstar.showForegroundNotifications = $0 }
                        .accessibilityIdentifier("showForeground")
                    Text(model.lastLink).accessibilityIdentifier("lastLink")
                    Text(model.delegateNote).accessibilityIdentifier("delegateNote")
                    Text(model.heardNote).accessibilityIdentifier("heardNote")
                }
            }
            .navigationTitle("Harkstar \(Harkstar.version)")
        }
    }
}
