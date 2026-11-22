package com.harkstar.sdk

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.AdaptiveIconDrawable
import android.os.Build
import android.os.Bundle
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

/**
 * Shows a notification that arrived while the app was in the foreground — as Firebase would have
 * shown it in the background, from the same settings: the message's channel and colour, or the
 * app's Firebase defaults.
 */
internal object Notifications {
    // Firebase's own fallback channel, so an app ends up with one such channel, not two.
    private const val FALLBACK_CHANNEL = "fcm_fallback_notification_channel"
    private const val FALLBACK_CHANNEL_NAME = "Misc"
    private const val META = "com.google.firebase.messaging."

    fun show(
        context: Context,
        title: String?,
        body: String?,
        channelId: String?,
        color: String?,
        data: Map<String, String>,
        messageId: String,
    ) {
        val manager = NotificationManagerCompat.from(context)
        // On Android 13 and later the app asks for permission to show notifications; the library
        // never does, and without it there is nothing to show.
        if (!manager.areNotificationsEnabled()) return
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val meta = metaData(context)

        // The tap goes to the library's own activity, which counts it and then opens the app.
        // A data URI of its own makes each message's PendingIntent distinct, whatever its request code.
        val tap = Intent(context, NotificationOpenActivity::class.java)
            .setData(android.net.Uri.fromParts("harkstar", messageId, null))
        NotificationTap.extras(data, messageId).forEach { (key, value) -> tap.putExtra(key, value) }
        val pending = PendingIntent.getActivity(
            context,
            messageId.hashCode(),
            tap,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = NotificationCompat.Builder(context, channel(context, channelId, meta))
            .setSmallIcon(icon(context, meta))
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pending)
        color(context, color, meta)?.let(builder::setColor)
        try {
            // Checked above. Declared by Firebase Messaging's own manifest, merged into the app's —
            // which lint, looking at the library alone, does not see.
            @SuppressLint("MissingPermission")
            manager.notify(messageId.hashCode(), builder.build())
        } catch (e: Exception) {
            // A permission withdrawn meanwhile, the system restarting: the notification is lost,
            // the app is not.
            Harkstar.warn("could not show a notification: $e")
        }
    }

    /** The message's channel if the app created it, then the app's Firebase default, then Firebase's fallback. */
    private fun channel(context: Context, requested: String?, meta: Bundle?): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return FALLBACK_CHANNEL
        val manager = context.getSystemService(NotificationManager::class.java) ?: return FALLBACK_CHANNEL
        val default = meta?.getString(META + "default_notification_channel_id")
        for (candidate in listOfNotNull(requested, default)) {
            if (manager.getNotificationChannel(candidate) != null) return candidate
        }
        if (manager.getNotificationChannel(FALLBACK_CHANNEL) == null) {
            manager.createNotificationChannel(
                NotificationChannel(FALLBACK_CHANNEL, FALLBACK_CHANNEL_NAME, NotificationManager.IMPORTANCE_DEFAULT),
            )
        }
        return FALLBACK_CHANNEL
    }

    /** The icon the app gave Firebase, or the app's own, or Android's generic one — as Firebase picks. */
    private fun icon(context: Context, meta: Bundle?): Int {
        val candidates = listOfNotNull(
            meta?.getInt(META + "default_notification_icon", 0)?.takeIf { it != 0 },
            context.applicationInfo.icon.takeIf { it != 0 },
        )
        return candidates.firstOrNull { usable(context, it) } ?: android.R.drawable.sym_def_app_icon
    }

    // On Android 8.0 an adaptive launcher icon as a notification's small icon crashes the system UI.
    private fun usable(context: Context, icon: Int): Boolean {
        if (Build.VERSION.SDK_INT != Build.VERSION_CODES.O) return true
        return try {
            ContextCompat.getDrawable(context, icon) !is AdaptiveIconDrawable
        } catch (e: Exception) {
            false
        }
    }

    private fun color(context: Context, requested: String?, meta: Bundle?): Int? {
        requested?.let {
            try {
                return Color.parseColor(it)
            } catch (e: IllegalArgumentException) {
                // Not a colour: the default below.
            }
        }
        val resource = meta?.getInt(META + "default_notification_color", 0)?.takeIf { it != 0 } ?: return null
        return try {
            ContextCompat.getColor(context, resource)
        } catch (e: Exception) {
            null
        }
    }

    private fun metaData(context: Context): Bundle? = try {
        context.packageManager.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA).metaData
    } catch (e: PackageManager.NameNotFoundException) {
        null
    }
}
