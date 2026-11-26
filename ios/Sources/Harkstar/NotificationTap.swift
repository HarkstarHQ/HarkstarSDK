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

    /// The FCM data map and message id; nil when this is not a Firebase notification.
    static func parse(_ userInfo: [AnyHashable: Any]) -> (data: [String: String], messageId: String)? {
        guard let messageId = userInfo[messageIdKey].map({ "\($0)" }) else { return nil }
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
