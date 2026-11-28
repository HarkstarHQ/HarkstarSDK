package com.harkstar.harkstar_sample

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * The checks' stand-in for a notification Firebase shows while the app is in the background
 * (scripts/check-flutter.sh): posted by the app itself, its tap going straight to the launcher
 * activity with the message in its extras, as Firebase's does — so a tap that brings the app back is
 * sent as the app, which on Android 15 and later is what the library counts. No fake server can make
 * Firebase send one. Enabled only in a build for the fake server; the check sends the broadcast.
 */
class FirebaseShapedNotification : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val tap = intent.getStringExtra("tap") ?: return
        val link = intent.getStringExtra("link") ?: return
        val notifications = context.getSystemService(NotificationManager::class.java)
        notifications.createNotificationChannel(
            NotificationChannel(CHANNEL, "The checks' Firebase-shaped notifications", NotificationManager.IMPORTANCE_HIGH),
        )
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName)!!.apply {
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra("google.message_id", "$tap-${System.currentTimeMillis()}")
            putExtra("harkstar", "1")
            putExtra("campaign_id", "cmp_sample")
            putExtra("deeplink", "$link?campaign_id=cmp_sample&tap=$tap")
        }
        val pending = PendingIntent.getActivity(
            context, tap.hashCode(), open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        notifications.notify(
            tap.hashCode(),
            Notification.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle("Firebase-shaped")
                .setContentText("Direct $tap")
                .setContentIntent(pending)
                .setAutoCancel(true)
                .build(),
        )
    }

    private companion object {
        const val CHANNEL = "firebase_shaped"
    }
}
