package com.harkstar.sdk

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Where a tap on one of the library's own notifications goes. It counts the open, opens the app as
 * its launcher icon would — the screen the person left, or the start of the app — and closes, never
 * shown.
 *
 * Without it the tap would go to the app's launch intent, and Android delivers that to a task already
 * running by bringing it to the front, without the notification's extras: the open would go unseen.
 */
internal class NotificationOpenActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            val extras = intent?.extras
            if (extras != null) {
                val strings = extras.keySet().mapNotNull { key -> extras.getString(key)?.let { key to it } }.toMap()
                NotificationTap.parse(strings)?.let { (data, messageId) -> Harkstar.opened(data, messageId) }
            }
            packageManager.getLaunchIntentForPackage(packageName)?.let { launch ->
                // The same extras an app sees after a tap on a notification Firebase showed.
                extras?.let(launch::putExtras)
                launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
                startActivity(launch)
            }
        } catch (e: Exception) {
            Harkstar.warn("could not open the app from a notification: $e")
        }
        finish()
    }
}
