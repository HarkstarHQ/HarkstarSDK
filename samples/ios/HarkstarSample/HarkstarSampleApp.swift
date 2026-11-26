import FirebaseCore
import Harkstar
import SwiftUI
import UserNotifications

/// The iOS sample: sign in, buy, sign out, and see notifications arrive and open.
///
/// It talks to the conformance fake server on this Mac (`node conformance/server/server.mjs --port
/// 4747`) unless `Harkstar.plist` in this folder names a real server and key; and to Firebase only if
/// `GoogleService-Info.plist` is here. Both files stay out of the repository.
///
/// Two launch arguments, for the UI tests that check how the library lives beside an app's own code:
/// `-ownDelegate` sets the app's own notification delegate after Harkstar is initialised, as many apps
/// do; `-routeLinks` sets `Harkstar.onDeeplink`, as a React Native or Flutter router would.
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
        if Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil {
            FirebaseApp.configure()
        }
        let config = Bundle.main.url(forResource: "Harkstar", withExtension: "plist")
            .flatMap { NSDictionary(contentsOf: $0) as? [String: Any] } ?? [:]
        Harkstar.initialize(
            apiKey: config["APIKey"] as? String ?? "pk_live_sample",
            endpoint: config["Endpoint"] as? String ?? "http://localhost:4747",
            flushInterval: 2,
            debug: true
        )

        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-routeLinks") {
            Harkstar.onDeeplink = { url in SampleModel.shared.opened("routed \(url.absoluteString)") }
        }
        if arguments.contains("-ownDelegate") {
            // Set after Harkstar, as an app following Firebase's guide does: the library wraps it again.
            UNUserNotificationCenter.current().delegate = self
        }
        return true
    }

    // The app's own delegate, when it has one: it still hears every tap and decides what shows.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let title = response.notification.request.content.title
        DispatchQueue.main.async { SampleModel.shared.appDelegateSaw("app delegate saw \(title)") }
        completionHandler()
    }
}

@MainActor
final class SampleModel: ObservableObject {
    static let shared = SampleModel()
    @Published var lastLink = "no deeplink yet"
    @Published var delegateNote = "app delegate saw nothing"
    @Published var signedIn: String?

    func opened(_ text: String) { lastLink = text }
    func appDelegateSaw(_ text: String) { delegateNote = text }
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
                }
            }
            .navigationTitle("Harkstar \(Harkstar.version)")
        }
    }
}
