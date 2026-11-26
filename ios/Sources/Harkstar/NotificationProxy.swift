#if os(iOS)
import Foundation
import UserNotifications

/// The library's notification delegate, standing in front of whatever the app set.
///
/// iOS has one `UNUserNotificationCenter` delegate, and an app, Firebase's guide, `firebase_messaging`
/// and Expo all set their own. So the library never simply takes the slot: it wraps what is there and
/// passes every call on to it, and puts itself back in front if something sets another later. The
/// app's own delegate keeps working as before; the library also notices taps, and decides what shows
/// while the app is open when nothing else does, or when `showForegroundNotifications` is off.
///
/// **Delegates that wrap each other.** Each delegate that was ever in front of the library is kept,
/// newest first. A call goes to the newest; if that one is itself a wrapper of the library — as
/// `firebase_messaging` is, when it set itself in front and kept the library as the one it passes on to
/// — the call comes back here, and goes on to the next older one, and so on. So an app's delegate X,
/// then the library, then a wrapper W of the library, then the library again in front: a call goes
/// library → W → library → X, and nobody is skipped or visited twice. A delegate that replaced the
/// library without passing calls on is the newest and answers; those before it hear nothing, as they
/// would without the library.
///
/// With `autoNotifications: false` the library installs none of this, and the app forwards with
/// `Harkstar.presentationOptions(for:)` and `Harkstar.handleNotificationResponse(_:)`.
@MainActor
final class NotificationProxy: NSObject, UNUserNotificationCenterDelegate {
    /// Weakly held: the delegate slot itself is weak, and this must not keep alive what the app let go.
    private final class Weak {
        weak var delegate: UNUserNotificationCenterDelegate?
        init(_ delegate: UNUserNotificationCenterDelegate) { self.delegate = delegate }
    }

    /// Every delegate that was in front of the library, newest first.
    private var chain: [Weak] = []
    /// For each call being passed along — keyed by which call and which notification — how far into
    /// `chain` it has got. A call that comes back here, at once or later, goes on from there. Removed
    /// when the call's completion handler runs.
    private var reached: [String: Int] = [:]
    private var installed = false

    /// Puts the library in front of the current delegate, unless it already is. Returns whether it had
    /// been installed before and was replaced since — which the facade logs.
    @discardableResult
    func install(on center: UNUserNotificationCenter = .current()) -> Bool {
        if center.delegate === self { return false }
        let replaced = installed
        chain.removeAll { $0.delegate == nil }
        if let current = center.delegate, !chain.contains(where: { $0.delegate === current }) {
            chain.insert(Weak(current), at: 0)
        }
        center.delegate = self
        installed = true
        return replaced
    }

    /// The next delegate in the chain that answers `selector`, from where the call `key` has got to —
    /// and moves past it, so a call that comes back goes on beyond it.
    private func next(_ key: String, responding selector: Selector) -> UNUserNotificationCenterDelegate? {
        var at = reached[key] ?? 0
        defer { reached[key] = at }
        while at < chain.count {
            let candidate = chain[at].delegate
            at += 1
            if let candidate, candidate.responds(to: selector) { return candidate }
        }
        return nil
    }

    /// Starts following the call `key`, unless it is one coming back round. Returns whether it is new.
    private func begin(_ key: String) -> Bool {
        if reached[key] != nil { return false }
        // A delegate that never calls its completion handler would leave its call here for ever.
        if reached.count > 64 { reached.removeAll() }
        reached[key] = 0
        return true
    }

    private func finish(_ key: String) { reached[key] = nil }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        let done = UncheckedSendable(completionHandler)
        let notification = UncheckedSendable(notification)
        let center = UncheckedSendable(center)
        MainActor.assumeIsolated {
            let key = "present:" + notification.value.request.identifier
            let new = begin(key)
            // Switched off, a Harkstar notification is not shown — whatever another delegate would say:
            // the switch is the app's own, and it is what the app asked for.
            if new, !Harkstar.runtime.showForeground, NotificationTap.parse(notification.value.request.content.userInfo) != nil {
                finish(key)
                done.value([])
                return
            }
            let finishing: @Sendable (UNNotificationPresentationOptions) -> Void = { [weak self] options in
                if new { DispatchQueue.main.async { MainActor.assumeIsolated { self?.finish(key) } } }
                done.value(options)
            }
            // Otherwise the app's delegates decide how their notifications look, if they say.
            let selector = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:))
            if let delegate = next(key, responding: selector) {
                delegate.userNotificationCenter?(center.value, willPresent: notification.value, withCompletionHandler: finishing)
                return
            }
            finishing(Harkstar.presentationOptions(for: notification.value))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let done = UncheckedSendable(completionHandler)
        let response = UncheckedSendable(response)
        let center = UncheckedSendable(center)
        MainActor.assumeIsolated {
            let key = "tap:" + response.value.notification.request.identifier + ":" + response.value.actionIdentifier
            let new = begin(key)
            // Counted on the way in: a call coming back round is the same tap.
            if new { Harkstar.handleNotificationResponse(response.value) }
            let finishing: @Sendable () -> Void = { [weak self] in
                if new { DispatchQueue.main.async { MainActor.assumeIsolated { self?.finish(key) } } }
                done.value()
            }
            let selector = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:))
            if let delegate = next(key, responding: selector) {
                delegate.userNotificationCenter?(center.value, didReceive: response.value, withCompletionHandler: finishing)
                return
            }
            finishing()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
        let notification = UncheckedSendable(notification)
        let center = UncheckedSendable(center)
        MainActor.assumeIsolated {
            // No completion handler to say when it is done: followed while it is being passed along.
            let key = "settings:" + (notification.value?.request.identifier ?? "")
            let new = begin(key)
            defer { if new { finish(key) } }
            let selector = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:openSettingsFor:))
            next(key, responding: selector)?.userNotificationCenter?(center.value, openSettingsFor: notification.value)
        }
    }
}

/// UIKit's objects and completion handlers cross from iOS's call into the main actor here, on the main
/// thread they arrived on; Swift cannot see that, so it is said once, here.
struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
#endif
