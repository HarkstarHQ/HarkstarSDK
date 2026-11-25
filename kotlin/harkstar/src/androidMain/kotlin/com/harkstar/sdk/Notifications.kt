package com.harkstar.sdk

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.drawable.AdaptiveIconDrawable
import android.os.Build
import android.os.Bundle
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

/**
 * Shows a notification that arrived while the app was in the foreground — as Firebase would have
 * shown it in the background, from the same settings: the message's channel, colour and image, or the
 * app's Firebase defaults.
 */
internal object Notifications {
    // Firebase's own fallback channel, so an app ends up with one such channel, not two.
    private const val FALLBACK_CHANNEL = "fcm_fallback_notification_channel"
    private const val FALLBACK_CHANNEL_NAME = "Misc"
    private const val META = "com.google.firebase.messaging."
    // A notification's picture is drawn at most a screen wide; decoded larger, it only costs memory.
    private const val MAX_IMAGE_SIDE = 1024
    // A megabyte of PNG can declare 30,000 pixels square; sampling bounds the memory, not the work
    // of decompressing every row. Larger than this is not a notification picture: left out.
    private const val MAX_IMAGE_PIXELS = 40_000_000L

    fun show(
        context: Context,
        title: String?,
        body: String?,
        channelId: String?,
        color: String?,
        image: String?,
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
        val text = builder.build()
        // As Firebase shows it: the picture expanded, and as a thumbnail beside the text until then.
        // Without one — none sent, or it could not be fetched in time — the text alone, as before.
        val withPicture = picture(image)?.let { bitmap ->
            try {
                builder
                    .setLargeIcon(bitmap)
                    .setStyle(NotificationCompat.BigPictureStyle().bigPicture(bitmap).bigLargeIcon(null as Bitmap?))
                    .build()
            } catch (e: Exception) {
                null
            } catch (e: OutOfMemoryError) {
                // The thumbnail is a scaled copy: no memory for it, and the text alone is shown.
                null
            }
        }
        // If the system refuses the one with a picture, the text alone; if it refuses that too — a
        // permission withdrawn meanwhile, the system restarting — the notification is lost, the app
        // is not.
        if (withPicture == null || !post(manager, messageId, withPicture)) post(manager, messageId, text)
    }

    private fun post(manager: NotificationManagerCompat, messageId: String, notification: android.app.Notification): Boolean =
        try {
            // Checked in show(). Declared by Firebase Messaging's own manifest, merged into the
            // app's — which lint, looking at the library alone, does not see.
            @SuppressLint("MissingPermission")
            manager.notify(messageId.hashCode(), notification)
            true
        } catch (e: Exception) {
            Harkstar.warn("could not show a notification: $e")
            false
        } catch (e: OutOfMemoryError) {
            Harkstar.warn("could not show a notification: $e")
            false
        }

    /**
     * The message's image, fetched and decoded within [ImageFetch]'s deadline, no larger than it can
     * be shown.
     */
    private fun picture(url: String?): Bitmap? = ImageFetch.fetch(url) { bytes -> decode(bytes) }

    private fun decode(bytes: ByteArray): Bitmap? = try {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val width = bounds.outWidth.toLong()
        val height = bounds.outHeight.toLong()
        if (width <= 0 || height <= 0 || width * height > MAX_IMAGE_PIXELS) {
            null
        } else {
            var sample = 1
            while (bounds.outWidth / sample > MAX_IMAGE_SIDE || bounds.outHeight / sample > MAX_IMAGE_SIDE) {
                sample *= 2
            }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
        }
    } catch (e: Exception) {
        // Not an image Android can decode: shown without it.
        null
    } catch (e: OutOfMemoryError) {
        // No memory to decode it in: shown without it, rather than taking the app down.
        null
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
