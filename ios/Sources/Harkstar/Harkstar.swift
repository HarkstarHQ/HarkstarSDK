#if os(iOS)
// HARKSTAR_NO_FIREBASE: built without Firebase, for a bridge whose framework brings Firebase its own
// way — React Native, whose React Native Firebase cannot share it — and hands the token over through
// setPushToken. Everything else is the same library.
#if !HARKSTAR_NO_FIREBASE
import FirebaseCore
import FirebaseInstallations
import FirebaseMessaging
#endif
import Foundation
import UIKit
import UserNotifications
// HARKSTAR_ONE_MODULE: compiled into one module with HarkstarCore — Flutter's package, whose Swift
// package builds the copied sources as a single target.
#if SWIFT_PACKAGE && !HARKSTAR_ONE_MODULE
import HarkstarCore
#endif

/// Harkstar for iOS.
///
/// ```swift
/// func application(_ application: UIApplication,
///                  didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
///     FirebaseApp.configure()
///     Harkstar.initialize(apiKey: "pk_live_…")
///     return true
/// }
/// ```
///
/// Firebase Messaging must be set up in the app first, from Firebase's own guide; the library then
/// picks up the push token, notices notification taps and shows notifications that arrive while the
/// app is open, by itself. It never asks the person for permission to notify: the app chooses that
/// moment, with `UNUserNotificationCenter.requestAuthorization`.
///
/// Every call returns at once, from any thread, and never throws or crashes for a failure inside the
/// library — that is logged instead. Its time is taken when it is made, and its properties copied
/// then; the work runs on one serial queue, in call order. Calls made before `initialize` wait for it.
@objc(Harkstar)
public final class Harkstar: NSObject {
    /// `libraryVersion` in Objective-C: `version` is NSObject's own.
    @objc(libraryVersion) public static let version = "0.2.0"

    static let runtime = Runtime()

    override private init() {}

    // — configuration —

    /// Where a tapped notification's deeplink goes. Unset, the library opens a link in one of the app's
    /// own URL schemes (`CFBundleURLTypes`), which reaches the app's `onOpenURL` — and no other: an
    /// `https` link could open in another app that claims it, so the app routes those itself, here. Set,
    /// the library opens nothing and hands every link here, on the main thread — what a SwiftUI
    /// navigation stack, React Native or Flutter router needs. Either way the link is untrusted input:
    /// check it as you would any URL from outside (contract §8).
    @objc public static var onDeeplink: (@MainActor @Sendable (URL) -> Void)? {
        get { runtime.onDeeplink }
        set { runtime.onDeeplink = newValue }
    }

    /// Whether a notification arriving while the app is open is shown, as it would be in the
    /// background. On by default; switch it off and on at any time — off while a chat or a checkout is
    /// on screen, say. One not shown is not opened, counted or shown later. Off, it wins over the app's
    /// own notification delegate, which still hears the notification arrive but cannot show it.
    @objc public static var showForegroundNotifications: Bool {
        get { runtime.showForeground }
        set { runtime.showForeground = newValue }
    }

    /// For a library built on this one, in a framework where Firebase's messages are not only
    /// Harkstar's — React Native's, beside React Native Firebase. On:
    /// - the library acts only on messages the server marked as Harkstar's (`harkstar: "1"`, contract
    ///   §8): their display while the app is open, their taps and deeplinks. The app's own are left
    ///   to the app;
    /// - for those, the library's own answer on showing them while the app is open stands
    ///   (`showForegroundNotifications`), whatever the delegates after it answer — React Native
    ///   Firebase's and `expo-notifications'` say "show nothing" unless JavaScript configures them.
    ///   They still hear each one arrive.
    /// Off — the default, and what a native app wants — every Firebase notification is the library's
    /// to count, and the app's own delegate decides how it shows. Set before `initialize`; not for apps.
    @objc public static var sharesFirebaseWithApp: Bool {
        get { runtime.sharesFirebase }
        set { runtime.sharesFirebase = newValue }
    }

    /// For a library built on this one — React Native's, Flutter's: the name and version its events
    /// report as `context.library` (contract §5), in place of `harkstar-ios`. Called before
    /// `initialize`; not for apps.
    @objc(setLibraryName:version:)
    public static func setLibrary(name: String, version: String) {
        runtime.library = LibraryInfo(name: name, version: version)
    }

    /// Starts the library. Call once, in `application(_:didFinishLaunchingWithOptions:)`, after
    /// `FirebaseApp.configure()` — before it returns, so a tap that launched the app is noticed. Times
    /// are in seconds.
    ///
    /// - Parameter startOptedOut: for consent first: until the person chooses — `optIn()` or
    ///   `optOut()` — the library behaves as opted out, and sends and queues nothing, not even the
    ///   device's details at start. Their choice is saved and wins over this setting at every later
    ///   launch.
    /// - Parameter autoNotifications: on by default: the library notices taps and shows notifications
    ///   in the foreground itself, passing everything on to the app's own notification delegate. Off,
    ///   the app's delegate calls `presentationOptions(for:)` and `handleNotificationResponse(_:)`.
    ///
    /// Nothing is sent before `application(_:didFinishLaunchingWithOptions:)` returns, so an
    /// `optOut()` called there, after this, is heard before anything goes.
    ///
    /// A secret key (`sk_…`) is refused — anyone can read a key out of an app — and stops a debug
    /// build there and then, so it is found before it ships.
    @objc public static func initialize(
        apiKey: String,
        endpoint: String = "https://ingest.harkstar.com",
        flushAt: Int = 20,
        flushInterval: Int = 10,
        maxQueueSize: Int = 10000,
        requestTimeout: Int = 30,
        debug: Bool = false,
        startOptedOut: Bool = false,
        autoNotifications: Bool = true
    ) {
        let config = Configuration(
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            endpoint: endpoint.hasSuffix("/") ? String(endpoint.dropLast()) : endpoint,
            flushAt: min(max(1, flushAt), 10000),
            flushIntervalSeconds: min(max(1, flushInterval), 86400),
            maxQueueSize: min(max(1, maxQueueSize), 1_000_000),
            requestTimeoutSeconds: min(max(1, requestTimeout), 600),
            startOptedOut: startOptedOut
        )
        if config.apiKey.hasPrefix("sk_") {
            let message = SecretKeyError().description
            AppleLog(verbose: true).warn(message)
            assertionFailure(message)
            return
        }
        runtime.initialize(config, debug: debug, autoNotifications: autoNotifications)
    }

    // — the contract's calls: §3 —

    /// Records an event: a purchase, a sign-up, anything. Names starting with `$` are the library's.
    @objc(trackEvent:properties:)
    public static func track(_ event: String, properties: [String: Any] = [:]) {
        let at = SystemClock().nowMillis()
        let properties = JSONValue.object(from: properties)
        runtime.submit { $0.track(event, properties: properties, at: at) }
    }

    /// Records a screen view.
    @objc(screen:properties:)
    public static func screen(_ name: String, properties: [String: Any] = [:]) {
        let at = SystemClock().nowMillis()
        let properties = JSONValue.object(from: properties)
        runtime.submit { $0.screen(name, properties: properties, at: at) }
    }

    /// Says who signed in, and sets traits on them (`plan: "pro"`) — segment filters and message
    /// variables like `{plan}`. Call it at every launch while someone is signed in. `userHash` is the
    /// app server's HMAC of the user id, for a project that verifies identities (contract §7).
    @objc(identify:traits:userHash:)
    public static func identify(_ userId: String, traits: [String: Any] = [:], userHash: String? = nil) {
        let at = SystemClock().nowMillis()
        let traits = JSONValue.object(from: traits)
        runtime.submit { $0.identify(userId, traits: traits, userHash: userHash, at: at) }
    }

    /// Signs the user out of this device, so their campaigns stop reaching it (contract §9).
    @objc public static func reset() {
        let at = SystemClock().nowMillis()
        runtime.submit { $0.reset(at: at) }
    }

    /// Sends what is queued now.
    @objc public static func flush() {
        runtime.submit { _ in true }
    }

    /// This install's anonymous id, given to `completion` on the main thread — for your server to
    /// address the install while nobody is signed in on it, a guest: mute its categories, send to it,
    /// export or erase what it did. Asked in order with every other call, so right after `reset()` it
    /// is the new id, and before `initialize` it waits for it. `nil` when the library is not running:
    /// its start failed, or the call was dropped because too many were waiting for `initialize`.
    /// Nothing is sent: pass it to your own server.
    @objc(anonymousIdWithCompletion:)
    public static func anonymousId(_ completion: @escaping @MainActor @Sendable (String?) -> Void) {
        let answer: @Sendable (String?) -> Void = { id in
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(id) } }
        }
        runtime.submit({ engine in
            answer(engine.anonymousId)
            return false
        }, onDrop: { answer(nil) })
    }

    /// This install's anonymous id — `anonymousId(_:)`, awaited.
    public static func anonymousId() async -> String? {
        await withCheckedContinuation { continuation in
            anonymousId { continuation.resume(returning: $0) }
        }
    }

    /// Stops all sending and discards what is queued, remembered across launches — for consent. To send
    /// nothing before the person has chosen, start with `startOptedOut` rather than calling this. One
    /// exception: a `reset()` while opted out sends one message carrying only the push token, so the
    /// person signing out stops getting notifications on this device.
    @objc public static func optOut() {
        runtime.submit {
            $0.optOut()
            return false
        }
    }

    /// Resumes sending, and reports the device again — signed in or out, as the app last left it — so
    /// its notifications work. Remembered across launches, over `startOptedOut`.
    @objc public static func optIn() {
        let at = SystemClock().nowMillis()
        runtime.submit { $0.optIn(at: at) }
    }

    /// Hands the library the device's FCM token. It gets the token from Firebase itself; call this only
    /// if the app takes Firebase's token some other way and wants to be sure.
    @objc public static func setPushToken(_ token: String) {
        let at = SystemClock().nowMillis()
        runtime.submit { $0.setPushToken(token, at: at) }
    }

    /// Firebase has registered the app by its installation id, and this is the id. The library does
    /// this itself; call it only from Firebase's own handling — a bridge's, or an app's that took
    /// registration over. Unlike `setPushToken`, reported even when unchanged, once a process: the
    /// server may have asked FCM about the id before Firebase had registered it again.
    @objc public static func installationIdRegistered(_ id: String) {
        let at = SystemClock().nowMillis()
        runtime.submit { $0.installationIdRegistered(id, at: at) }
    }

    /// A notification was tapped: its `userInfo`, and its FCM message id (`gcm.message_id`, which an
    /// app's own handling may have taken out). Counts the open once and ties what the person does next
    /// to the campaign. Returns the deeplink, which this call does not open — the app routes it. The
    /// library calls this itself unless `autoNotifications` is off.
    @discardableResult
    @objc(handleNotificationOpened:messageId:)
    public static func handleNotificationOpened(_ data: [AnyHashable: Any], messageId: String?) -> String? {
        let at = SystemClock().nowMillis()
        let map = NotificationTap.data(data)
        let id = messageId ?? data[NotificationTap.messageIdKey].map { "\($0)" }
        runtime.submit { $0.handleNotificationOpened(map, messageId: id, at: at).flush }
        return map["deeplink"]
    }

    // — forwarding, for an app with its own notification delegate and `autoNotifications: false` —

    /// What to show for a notification arriving while the app is open, for the app's
    /// `userNotificationCenter(_:willPresent:withCompletionHandler:)` to return: a Firebase notification
    /// as it would look in the background, unless `showForegroundNotifications` is off; nothing for any
    /// other.
    @objc public static func presentationOptions(for notification: UNNotification) -> UNNotificationPresentationOptions {
        guard runtime.showForeground, NotificationTap.parse(notification.request.content.userInfo) != nil else { return [] }
        return [.banner, .list, .sound, .badge]
    }

    /// For the app's `userNotificationCenter(_:didReceive:withCompletionHandler:)`: counts a tap on a
    /// Firebase notification once, and takes the person to its deeplink (see `onDeeplink`).
    @MainActor
    @objc public static func handleNotificationResponse(_ response: UNNotificationResponse) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let tap = NotificationTap.parse(response.notification.request.content.userInfo) else { return }
        let at = SystemClock().nowMillis()
        runtime.opened(tap.data, messageId: tap.messageId, at: at)
    }
}

/// The library's running state, behind the facade.
final class Runtime: @unchecked Sendable {
    /// The most calls that wait for `initialize`.
    private static let maxWaiting = 10000

    /// Firebase's notice of a new FCM token. Deprecated in favour of `Messaging.delegate`, but still
    /// posted, and observing it leaves that one slot to the app. Named by its value, which Firebase has
    /// never changed, rather than by its deprecated constant. Should a later Firebase stop posting it,
    /// the token is fetched again each time the app becomes active.
    private static let tokenRefreshed = Notification.Name("com.firebase.messaging.notif.fcm-token-refreshed")

    /// Every call, in order: what the engine does is decided here.
    let queue = DispatchQueue(label: "com.harkstar.sdk", qos: .utility)

    private let lock = NSLock()
    private var _onDeeplink: (@MainActor @Sendable (URL) -> Void)?
    private var _showForeground = true
    private var _sharesFirebase = false
    private var _library = LibraryInfo(name: "harkstar-ios", version: Harkstar.version)
    private var started = false

    // On `queue`.
    private var engine: Engine?
    private var waiting: [(call: @Sendable (Engine) -> Bool, onDrop: (@Sendable () -> Void)?)] = []
    /// The last start failed. A becoming-active retries it (`retryStart`), so calls stay queued for
    /// it as before — but one with a caller waiting on an answer (`onDrop`) is answered instead, at
    /// once: a retry may never succeed (review, 2026-12-04).
    private var failed = false
    private var warnedWaiting = false
    private var ticker: DispatchSourceTimer?
    /// On `queue`: no flush starts until launch has finished — the turn of the main run loop after
    /// `initialize` — and one asked for meanwhile waits for then. Calls the app makes in the rest of
    /// didFinishLaunching are queued behind the start; without this, the start's flush could take its
    /// identify to the network before an `optOut()` made just after `initialize` was heard.
    private var holdingFlushes = true
    private var heldFlush = false
    private var _log = AppleLog(verbose: false)
    /// Read on the main thread and the queue alike, so behind the lock.
    private var log: AppleLog {
        get { locked { _log } }
        set { locked { _log = newValue } }
    }
    private var delegateCheck: Timer?
    private var autoNotifications = false
    // On `queue`: what the engine was started with, to start it again once the store can be read.
    private var startArguments: (config: Configuration, device: AppleDevice, log: AppleLog, inBackground: Bool)?
    // Touched on the main thread only.
    private var unlockObserver: NSObjectProtocol?

    // Touched on the main thread only.
    private var proxy: NotificationProxy?
    // Registration by installation id, under way, and when it last succeeded. Firebase posts its
    // token notice while it registers, and that notice brings the library back here: without these,
    // each registration started the next, until the app ran out of stack.
    private var registering = false
    private var registration = 0
    private var warnedInstallationId = false
    private var tokenAsksWithoutFirebase = 0
    private var warnedNoFirebase = false
    private var registeredAt: Date?
    private var observers: [NSObjectProtocol] = []

    var onDeeplink: (@MainActor @Sendable (URL) -> Void)? {
        get { locked { _onDeeplink } }
        set { locked { _onDeeplink = newValue } }
    }

    var showForeground: Bool {
        get { locked { _showForeground } }
        set { locked { _showForeground = newValue } }
    }

    var sharesFirebase: Bool {
        get { locked { _sharesFirebase } }
        set { locked { _sharesFirebase = newValue } }
    }

    /// What events report as `context.library`: this library, or one built on it.
    var library: LibraryInfo {
        get { locked { _library } }
        set { locked { _library = newValue } }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // — starting —

    func initialize(_ config: Configuration, debug: Bool, autoNotifications: Bool) {
        let first: Bool = locked {
            defer { started = true }
            return !started
        }
        guard first else { return }
        let log = AppleLog(verbose: debug)
        self.log = log
        // The app's state at launch, and UIKit, are the main thread's. Usually this is it — called from
        // didFinishLaunching — and the engine is made before any call that follows.
        if Thread.isMainThread {
            MainActor.assumeIsolated { startOnMain(config, log, autoNotifications) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.startOnMain(config, log, autoNotifications) } }
        }
    }

    @MainActor
    private func startOnMain(_ config: Configuration, _ log: AppleLog, _ autoNotifications: Bool) {
        // A launch to deliver a silent notification or a background fetch is not a start (contract §7):
        // the start comes when the person first opens the app.
        let inBackground = UIApplication.shared.applicationState == .background
        let device = AppleDevice.current()
        queue.async { self.startEngine(config, device, log, inBackground: inBackground) }
        // The next turn of the main run loop: didFinishLaunching has returned, and every call it made
        // after initialize is on the queue, ahead of this.
        DispatchQueue.main.async { self.queue.async { self.releaseFlushes() } }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [unowned self] _ in
            self.queue.async { self.run { $0.foreground() } }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [unowned self] _ in
            MainActor.assumeIsolated { self.wentToBackground() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [unowned self] _ in
            MainActor.assumeIsolated { self.becameActive() }
        })
        observers.append(center.addObserver(forName: Self.tokenRefreshed, object: nil, queue: .main) { [unowned self] _ in
            MainActor.assumeIsolated { self.fetchToken() }
        })

        if autoNotifications {
            let proxy = NotificationProxy()
            self.proxy = proxy
            proxy.install()
            // An app that sets its own delegate after this, in the rest of didFinishLaunching, is
            // wrapped again before iOS hands over the tap that launched it; one set later — after a
            // sign-in, say — within a few seconds.
            DispatchQueue.main.async { MainActor.assumeIsolated { self.reinstall() } }
            self.autoNotifications = true
            startDelegateCheck()
        }
        // No prompt: registering for remote notifications needs no permission, and gives Firebase the
        // APNs token it turns into an FCM token. Whether anything is shown is the person's choice, asked
        // when the app decides.
        UIApplication.shared.registerForRemoteNotifications()
        DispatchQueue.main.async { MainActor.assumeIsolated { self.fetchToken() } }
    }

    /// On `queue`. `locksAreFailures`: the system says the phone's files are not locked, so a store
    /// that answers "locked" is unreadable for another reason, and is treated as damaged.
    private func startEngine(_ config: Configuration, _ device: AppleDevice, _ log: AppleLog, inBackground: Bool,
                             locksAreFailures: Bool = false) {
        if engine != nil { return }
        startArguments = (config, device, log, inBackground)
        let store = FileStorage(directory: FileStorage.defaultDirectory())
        do {
            let engine = try Engine(
                config: config,
                device: device,
                library: library,
                transport: URLSessionTransport(),
                storage: locksAreFailures ? LocksAsFailures(store) : store,
                clock: SystemClock(),
                ids: RandomIds(),
                random: SystemRandomness(),
                log: log
            )
            self.engine = engine
            failed = false
            var flush = engine.start(inBackground: inBackground)
            // Calls made before starting, in the order made, ahead of every call after — and all of
            // them applied before anything is flushed, so an `optOut()` that was waiting stops the
            // start's identify (the retried start after a "locked" store runs once the flush hold is
            // already released).
            let pending = waiting
            waiting = []
            for item in pending where item.call(engine) { flush = true }
            flushIf(flush, engine)
            startTicker(engine)
        } catch is StorageUnavailable {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.storeLocked() } }
        } catch {
            log.warn("could not start: \(error)")
            // Those with a caller waiting on an answer are told now; the rest wait for a retry.
            failed = true
            let answered = waiting.filter { $0.onDrop != nil }
            waiting.removeAll { $0.onDrop != nil }
            for item in answered { item.onDrop?() }
        }
    }

    /// The store answered "locked". Asked of the system whether the phone's files really are: if they
    /// are — a launch before the first unlock after a restart — the start waits for the unlock, calls
    /// queued in memory meanwhile, rather than starting afresh and later saving over the person and the
    /// queue. If they are not, the file is unreadable for some other reason, and waiting would wait for
    /// ever: the library starts afresh, as for a damaged store, and says so.
    @MainActor
    private func storeLocked() {
        if UIApplication.shared.isProtectedDataAvailable {
            log.warn("the library's store cannot be read though the phone is unlocked; starting afresh")
            queue.async { if let a = self.startArguments { self.startEngine(a.config, a.device, a.log, inBackground: a.inBackground, locksAreFailures: true) } }
            return
        }
        log.warn("the library's store is locked until the phone is unlocked; calls are kept until then")
        if unlockObserver == nil {
            unlockObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: nil
            ) { [unowned self] _ in
                MainActor.assumeIsolated { self.unlocked() }
            }
        }
        // Unlocked between the store answering and the notice being watched for: not waited for.
        if UIApplication.shared.isProtectedDataAvailable { unlocked() }
    }

    /// Tries the start again, once the phone is unlocked — and on every return to the app meanwhile, in
    /// case the unlock notice never reached a suspended app.
    @MainActor
    private func unlocked() {
        if let observer = unlockObserver {
            NotificationCenter.default.removeObserver(observer)
            unlockObserver = nil
        }
        retryStart()
    }

    /// Starts the engine, if it is waiting to.
    private func retryStart() {
        queue.async {
            guard self.engine == nil, let a = self.startArguments else { return }
            self.startEngine(a.config, a.device, a.log, inBackground: a.inBackground)
        }
    }

    /// While the app is open, puts the notification delegate back in front every few seconds, should
    /// the app have set another — after a sign-in, say. Stopped in the background.
    @MainActor
    private func startDelegateCheck() {
        guard autoNotifications, delegateCheck == nil else { return }
        let timer = Timer(timeInterval: 3, repeats: true) { [unowned self] _ in
            MainActor.assumeIsolated { self.reinstall() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        delegateCheck = timer
    }

    /// The engine's clock: every second, while the app runs, it says whether something is due.
    private func startTicker(_ engine: Engine) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(250))
        timer.setEventHandler { [unowned self] in self.flushIf(engine.tick(), engine) }
        timer.resume()
        ticker = timer
    }

    // — calls —

    /// Runs `call` against the engine, on the queue, in the order calls were made; then flushes if it
    /// asks. Before `initialize`, it waits.
    /// `onDrop` runs instead if the call never will: dropped because too many are waiting for
    /// `initialize`, or because the start failed.
    func submit(_ call: @escaping @Sendable (Engine) -> Bool, onDrop: (@Sendable () -> Void)? = nil) {
        queue.async { self.run(call, onDrop) }
    }

    /// On `queue`.
    private func run(_ call: @escaping @Sendable (Engine) -> Bool, _ onDrop: (@Sendable () -> Void)? = nil) {
        guard let engine else {
            if failed, let onDrop {
                onDrop()
            } else if waiting.count < Self.maxWaiting {
                waiting.append((call, onDrop))
            } else {
                onDrop?()
                if !warnedWaiting {
                    warnedWaiting = true
                    log.warn("calls are being dropped: \(Self.maxWaiting) are waiting for Harkstar.initialize")
                }
            }
            return
        }
        flushIf(call(engine), engine)
    }

    /// On `queue`.
    private func flushIf(_ due: Bool, _ engine: Engine) {
        guard due else { return }
        if holdingFlushes {
            heldFlush = true
            return
        }
        Task.detached(priority: .utility) { await engine.flush() }
    }

    /// On `queue`: launch has finished, and a flush held until now starts — finding nothing to send if
    /// the app opted out meanwhile.
    private func releaseFlushes() {
        holdingFlushes = false
        if heldFlush, let engine {
            heldFlush = false
            flushIf(true, engine)
        }
    }

    // — lifecycle —

    @MainActor
    private func wentToBackground() {
        delegateCheck?.invalidate()
        delegateCheck = nil
        // Inside a background task, so the flush has the time to finish (contract §5).
        let task = BackgroundTask()
        queue.async {
            guard let engine = self.engine else {
                task.end()
                return
            }
            _ = engine.background()
            Task.detached(priority: .utility) {
                await engine.flush()
                task.end()
            }
        }
    }

    @MainActor
    private func becameActive() {
        // The start, if it has not happened: in an app with scenes — every SwiftUI app — the app is in
        // the background while didFinishLaunching runs, so its first start waits for this.
        queue.async { self.run { $0.foreground() } }
        // A start still waiting on a locked store is tried again: the unlock notice may have come while
        // the app was suspended, or not at all.
        retryStart()
        reinstall()
        startDelegateCheck()
        // Firebase may have had no token at start, and the refresh notice may have come before this.
        fetchToken()
    }

    /// Puts the notification delegate back in front, if the app set another since.
    @MainActor
    private func reinstall() {
        guard let proxy else { return }
        if proxy.install() {
            log.debug("the app set its own notification delegate; Harkstar now passes everything on to it")
        }
    }

    // — push —

    @MainActor
    private func fetchToken() {
        #if !HARKSTAR_NO_FIREBASE
        // Messaging cannot be touched before Firebase is configured: it would raise an exception.
        guard FirebaseApp.app() != nil else {
            // A bridge's library starts at launch, before its framework configures Firebase —
            // FlutterFire's does as Flutter registers plugins, later — and asks again as the app
            // becomes active: the first ask is excused there. Still missing then, it is the app's
            // mistake, and said once (reviews, 2026-11-28).
            tokenAsksWithoutFirebase += 1
            if sharesFirebase && tokenAsksWithoutFirebase == 1 {
                log.debug("Firebase is not configured yet; the push token is asked for again as the app becomes active")
            } else if !warnedNoFirebase {
                warnedNoFirebase = true
                log.warn("Firebase is not set up in this app, so it cannot receive Harkstar's notifications. " +
                    "Call FirebaseApp.configure() before Harkstar.initialize: https://firebase.google.com/docs/cloud-messaging/ios/client")
            }
            return
        }
        let messaging = Messaging.messaging()
        // Firebase 12.16 can register an app by its installation id instead of an FCM token, when the
        // app sets FirebaseMessagingInstallationIdEnabled; then there is no token, and the installation
        // id is what Harkstar sends to. Asked by name, since Firebase 11 has no such property.
        if messaging.responds(to: NSSelectorFromString("isInstallationIdEnabled")),
           messaging.value(forKey: "installationIdEnabled") as? Bool == true {
            registerByInstallationId(messaging)
            return
        }
        // Deprecated in Firebase 12.18 alongside the installation-id registration above; still what
        // every Firebase from 11 on gives a token by.
        messaging.token { token, _ in
            // An error is usually no APNs token yet; Firebase posts the refresh notice when it has one.
            if let token, !token.isEmpty { Harkstar.setPushToken(token) }
        }
        #endif
    }

    #if !HARKSTAR_NO_FIREBASE
    /// Registers the app with Firebase by its installation id, and reports that id once Firebase has
    /// registered it — reported earlier, a send to it would fail and the server count the device dead.
    /// Firebase's `register` is asked for by name: the library builds against Firebase from 11, which
    /// has none. It needs the APNs token: until there is one it fails, and is tried again a little
    /// later each time, and whenever the app comes back.
    @MainActor
    private func registerByInstallationId(_ messaging: Messaging, attempt: Int = 0) {
        let register = NSSelectorFromString("registerWithCompletion:")
        guard messaging.responds(to: register) else {
            guard !warnedInstallationId else { return }
            warnedInstallationId = true
            log.warn("This app's Info.plist asks Firebase to register by installation id, but its Firebase " +
                "cannot (12.16 and later can): Harkstar's notifications cannot reach it.")
            return
        }
        guard !registering || attempt > 0 else { return }
        // Registered a moment ago — this is Firebase's notice of it, or the app coming straight back:
        // the id is read again, which is cheap, rather than registered again.
        if attempt == 0, let registeredAt, Date().timeIntervalSince(registeredAt) < 60 {
            reportInstallationId()
            return
        }
        registering = true
        registration += 1
        let this = registration
        // Firebase not answering at all would leave `registering` set for good, and nothing registered
        // again until the app restarts: after a minute it no longer counts as under way.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            MainActor.assumeIsolated { if self.registration == this { self.registering = false } }
        }
        // Sendable, and touching nothing of the main thread's: Firebase calls it on a queue of its own,
        // and a closure made here would otherwise be the main actor's, and stop the app when called
        // anywhere else.
        let completion: @convention(block) @Sendable (Error?) -> Void = { error in
            let failure = error.map { String(describing: $0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Harkstar.runtime.registered(failure: failure, attempt: attempt, generation: this)
                }
            }
        }
        _ = messaging.perform(register, with: completion)
    }

    /// `generation`: the registration this answers. One the watchdog gave up on, answering late,
    /// still counts if it succeeded, but neither retries nor touches the one under way now (second
    /// review, 2026-11-28).
    @MainActor
    private func registered(failure: String?, attempt: Int, generation: Int) {
        let current = generation == registration
        guard let failure else {
            if current { registering = false }
            registeredAt = Date()
            reportInstallationId()
            return
        }
        guard current else { return }
        guard attempt < 6 else {
            registering = false
            log.warn("Firebase could not register this app by its installation id: \(failure)")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(1 << attempt)) {
            MainActor.assumeIsolated {
                // A newer registration began while this one waited: it is the one under way.
                guard self.registration == generation else { return }
                guard FirebaseApp.app() != nil else {
                    self.registering = false
                    return
                }
                self.registerByInstallationId(Messaging.messaging(), attempt: attempt + 1)
            }
        }
    }

    /// The installation id, reported — only once Firebase has registered the app by it.
    @MainActor
    private func reportInstallationId() {
        // Sendable: Firebase may call it on its own queue.
        Installations.installations().installationID { @Sendable id, _ in
            if let id, !id.isEmpty { Harkstar.installationIdRegistered(id) }
        }
    }
    #endif

    // — notification taps —

    /// A tap: counted once, and its deeplink handed over at once — before the open is sent.
    @MainActor
    func opened(_ data: [String: String], messageId: String, at: Int64) {
        let deeplink = data["deeplink"].flatMap(URL.init(string:))
        queue.async {
            // A tap iOS delivers twice — to two delegates, or again after a relaunch — is acted on once.
            if let engine = self.engine, engine.alreadyOpened(messageId) { return }
            self.run { $0.handleNotificationOpened(data, messageId: messageId, at: at).flush }
            if let deeplink {
                DispatchQueue.main.async { MainActor.assumeIsolated { self.open(deeplink) } }
            }
        }
    }

    @MainActor
    private func open(_ url: URL) {
        if let handler = onDeeplink {
            handler(url)
            return
        }
        // Only a link in one of the app's own URL schemes, which iOS hands back to this app. Not https:
        // opened as a universal link it goes to whichever app claims its domain — YouTube's to YouTube —
        // and the contract says never another app (§8).
        let scheme = url.scheme?.lowercased() ?? ""
        if ownSchemes().contains(scheme) {
            UIApplication.shared.open(url)
        } else {
            log.warn("deeplink \(url) is in no URL scheme of this app, so it was not opened; set Harkstar.onDeeplink to route it")
        }
    }

    /// The URL schemes the app registers in its Info.plist.
    private func ownSchemes() -> Set<String> {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return Set(types.flatMap { ($0["CFBundleURLSchemes"] as? [String] ?? []).map { $0.lowercased() } })
    }
}

/// Time for a flush after the app leaves the screen: begun now, ended once, from any thread.
private final class BackgroundTask: @unchecked Sendable {
    private let lock = NSLock()
    private var id = UIBackgroundTaskIdentifier.invalid

    @MainActor
    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "Harkstar flush") { [weak self] in self?.end() }
    }

    /// Ends the task, once. On the main thread at once — the expiration handler must end it before it
    /// returns, or iOS ends the app — and otherwise on the main thread as soon as it can.
    func end() {
        lock.lock()
        let ending = id
        id = .invalid
        lock.unlock()
        guard ending != .invalid else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { UIApplication.shared.endBackgroundTask(ending) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { UIApplication.shared.endBackgroundTask(ending) } }
        }
    }
}
#endif
