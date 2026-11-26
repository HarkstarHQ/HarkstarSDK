#if os(iOS)
import Foundation
import UserNotifications

/// The library's notification delegate, standing in front of whatever the app set.
///
/// iOS has one `UNUserNotificationCenter` delegate, and an app, Firebase's guide, `firebase_messaging`
/// and Expo all set their own. So the library never simply takes the slot: it wraps what is there and
/// passes every call on to it, and puts itself back in front if the app sets another later (checked
/// when the app becomes active). The app's own delegate keeps working exactly as before; the library
/// only also notices taps, and shows Firebase notifications in the foreground when nothing else
/// decides.
///
/// **Delegates that wrap each other.** A delegate that itself wraps whatever was there before it —
/// as `firebase_messaging` does — and is then wrapped by this one would hand each call back here, and
/// round again for ever. A call that comes back while one is being passed on is answered here, not
/// passed on again.
///
/// With `autoNotifications: false` the library installs none of this, and the app forwards with
/// `Harkstar.presentationOptions(for:)` and `Harkstar.handleNotificationResponse(_:)`.
@MainActor
final class NotificationProxy: NSObject, UNUserNotificationCenterDelegate {
    /// The app's delegate, passed everything. Weak: the delegate slot itself is weak, and this must
    /// not keep alive what the app let go.
    private weak var previous: UNUserNotificationCenterDelegate?
    private var forwarding = 0
    private var installed = false

    /// Puts the library in front of the current delegate, unless it already is. Returns whether it had
    /// been installed before and replaced since — which the facade logs.
    @discardableResult
    func install(on center: UNUserNotificationCenter = .current()) -> Bool {
        if center.delegate === self { return false }
        let replaced = installed
        previous = center.delegate
        center.delegate = self
        installed = true
        return replaced
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        let done = UncheckedSendable(completionHandler)
        let notification = UncheckedSendable(notification)
        let center = UncheckedSendable(center)
        MainActor.assumeIsolated {
            // The app's delegate decides how its notifications look, if it says anything about it.
            if forwarding == 0, let previous,
               previous.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:))) {
                forwarding += 1
                defer { forwarding -= 1 }
                previous.userNotificationCenter?(center.value, willPresent: notification.value, withCompletionHandler: done.value)
                return
            }
            done.value(Harkstar.presentationOptions(for: notification.value))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let done = UncheckedSendable(completionHandler)
        let response = UncheckedSendable(response)
        let center = UncheckedSendable(center)
        MainActor.assumeIsolated {
            // Counted once however many delegates pass it along: the library remembers recent opens.
            Harkstar.handleNotificationResponse(response.value)
            if forwarding == 0, let previous,
               previous.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:))) {
                forwarding += 1
                defer { forwarding -= 1 }
                previous.userNotificationCenter?(center.value, didReceive: response.value, withCompletionHandler: done.value)
                return
            }
            done.value()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
        let notification = UncheckedSendable(notification)
        let center = UncheckedSendable(center)
        MainActor.assumeIsolated {
            guard forwarding == 0, let previous,
                  previous.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:openSettingsFor:))) else { return }
            forwarding += 1
            defer { forwarding -= 1 }
            previous.userNotificationCenter?(center.value, openSettingsFor: notification.value)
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
