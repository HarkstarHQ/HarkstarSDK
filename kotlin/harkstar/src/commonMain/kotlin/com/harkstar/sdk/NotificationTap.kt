package com.harkstar.sdk

/**
 * A notification tap, recognised from the extras an app was opened with.
 *
 * When a notification Firebase displayed is tapped, Android opens the app with the message's data as
 * extras, alongside Firebase's own (`google.message_id`, `google.sent_time`, `from`, …). The library's
 * own notifications, shown while the app is in the foreground, carry the same shape, so one path
 * handles both.
 */
internal object NotificationTap {
    private const val MESSAGE_ID = "google.message_id"
    private val firebaseKeys = setOf("from", "collapse_key")

    /** The FCM data map and message id, or null when these extras are not a notification tap. */
    fun parse(extras: Map<String, String>): Pair<Map<String, String>, String>? {
        val messageId = extras[MESSAGE_ID] ?: return null
        val data = extras.filterKeys { key ->
            !key.startsWith("google.") && !key.startsWith("gcm.") && key !in firebaseKeys
        }
        return data to messageId
    }

    /** The extras the library's own notifications carry, so their taps parse the same way. */
    fun extras(data: Map<String, String>, messageId: String): Map<String, String> = data + (MESSAGE_ID to messageId)
}
