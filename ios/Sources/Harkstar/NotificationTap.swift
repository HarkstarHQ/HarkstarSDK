#if os(iOS)
import Foundation

/// A Firebase notification, recognised from what iOS hands over with it.
///
/// A notification Firebase delivered carries its message id as `gcm.message_id`, beside the data map
/// the server sent (`campaign_id`, `deeplink`) and keys of Apple's and Firebase's own: `aps`, `gcm.…`,
/// `google.…`, `fcm_options`, `from`, `collapse_key`. Those are left out, so the data map is what the
/// server put in it — contract §8.
enum NotificationTap {
    static let messageIdKey = "gcm.message_id"
    private static let firebaseKeys: Set<String> = ["aps", "from", "collapse_key", "fcm_options"]

    /// The server's mark on every message it sends (`harkstar: "1"`, contract §8).
    static let markerKey = "harkstar"

    /// The FCM data map and message id; nil when this is not a Firebase notification — or, in a
    /// library that shares Firebase with the app's own messages (`sharesFirebaseWithApp`), not a
    /// Harkstar one: those are the app's, and the library leaves them alone.
    static func parse(_ userInfo: [AnyHashable: Any]) -> (data: [String: String], messageId: String)? {
        guard let messageId = userInfo[messageIdKey].map({ "\($0)" }) else { return nil }
        if Harkstar.runtime.sharesFirebase, userInfo[markerKey] as? String != "1" { return nil }
        return (data(userInfo), messageId)
    }

    /// Just the data map: the server's keys, as strings — FCM's data values always are.
    static func data(_ userInfo: [AnyHashable: Any]) -> [String: String] {
        var data: [String: String] = [:]
        for (key, value) in userInfo {
            guard let key = key as? String else { continue }
            if firebaseKeys.contains(key) || key.hasPrefix("gcm.") || key.hasPrefix("google.") { continue }
            data[key] = value as? String ?? "\(value)"
        }
        return data
    }
}
#endif
