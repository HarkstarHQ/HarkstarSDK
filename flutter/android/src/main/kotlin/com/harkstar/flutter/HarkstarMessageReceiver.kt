package com.harkstar.flutter

import android.app.ActivityManager
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Process
import android.util.Log
import com.google.firebase.messaging.RemoteMessage
import com.harkstar.sdk.Harkstar

/**
 * Firebase's message broadcast, heard natively — as FlutterFire's own receiver hears it — so that a
 * Harkstar notification arriving while the app is open is shown, as the library's own messaging
 * service shows one. That service is removed (AndroidManifest): Android hands Firebase's messages to
 * one service, FlutterFire's. Every receiver hears the broadcast.
 *
 * Not from Dart's `onMessage`, the first design: that needed Dart to have wired it, after Firebase
 * was set up, and FlutterFire hands a message to every engine listening — a background handler's
 * too — so it showed twice, or not at all (review, 2026-11-28).
 *
 * Shown exactly when Firebase does not show it itself: Firebase shows a notification unless the
 * screen is unlocked and the app's process is in the foreground, and this is its test, word for
 * word — not the activities' lifecycle, which lags it on the way out and on a cold start (second
 * review). The library shows only the server-marked ones, and nothing while switched off.
 */
class HarkstarMessageReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        try {
            val extras = intent.extras ?: return
            // Firebase's own "show nothing" flag, which it never shows either.
            if (extras.getString("gcm.n.noui") == "1") return
            if (!firebaseLeavesItToTheApp(context)) return
            val message = RemoteMessage(extras)
            val notification = message.notification ?: return
            val messageId = message.messageId ?: return
            if (message.data["harkstar"] != "1") return
            Harkstar.showNotification(
                context.applicationContext, messageId, notification.title, notification.body, message.data,
                notification.imageUrl?.toString(), notification.channelId, notification.color,
            )
        } catch (e: RuntimeException) {
            // An exported receiver: a broadcast it cannot read is not worth the app.
            Log.w("Harkstar", "could not read a Firebase message: $e")
        }
    }

    /** Firebase's test for showing a notification itself, inverted: unlocked, and in the foreground. */
    private fun firebaseLeavesItToTheApp(context: Context): Boolean {
        val keyguard = context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (keyguard?.isKeyguardLocked == true) return false
        val activities = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return false
        val pid = Process.myPid()
        return activities.runningAppProcesses.orEmpty().any {
            it.pid == pid && it.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
        }
    }
}
