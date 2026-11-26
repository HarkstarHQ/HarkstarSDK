package com.harkstar.sdk

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/**
 * Firebase's token, and the notifications that arrive while the app is in the foreground.
 *
 * Firebase shows a notification itself when the app is in the background, and the library notices
 * its tap when the app opens. In the foreground Firebase shows nothing and calls this instead, so the
 * library shows it, and notices its tap through [NotificationOpenActivity].
 *
 * Declared in the library's manifest. Android delivers Firebase's messages to one service only, and
 * an app's own manifest wins: an app with its own `FirebaseMessagingService` either extends this
 * class, calling `super` in both methods, or forwards to [Harkstar.setPushToken] and shows its own
 * notifications. The integration guide has both.
 */
public open class HarkstarMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        Harkstar.setPushToken(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        try {
            show(message)
        } catch (e: Exception) {
            // Runs in Firebase's service: anything thrown here would crash the app.
            Harkstar.warn("could not show a notification: $e")
        }
    }

    private fun show(message: RemoteMessage) {
        if (!Harkstar.showForegroundNotifications) return
        val notification = message.notification ?: return
        val messageId = message.messageId ?: return
        Notifications.show(
            context = this,
            title = notification.title,
            body = notification.body,
            channelId = notification.channelId,
            color = notification.color,
            image = notification.imageUrl?.toString(),
            data = message.data,
            messageId = messageId,
        )
    }
}
