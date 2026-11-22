package com.harkstar.sample

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import com.harkstar.sdk.Harkstar

/**
 * The library's calls, one button each — and a stand-in for a Harkstar notification, for trying taps
 * on a machine with no Firebase project.
 */
class MainActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val screen = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            // Clear of the status bar, which Android 15 and later draw over an app's content.
            setOnApplyWindowInsetsListener { view, insets ->
                @Suppress("DEPRECATION")
                view.setPadding(0, insets.systemWindowInsetTop, 0, 0)
                insets
            }
        }
        screen.addView(TextView(this).apply { text = getString(R.string.title) })
        fun button(label: String, action: () -> Unit) = screen.addView(Button(this).apply {
            text = label
            setOnClickListener { action() }
        })
        button("Sign in as Alice") { Harkstar.identify("alice", mapOf("plan" to "pro")) }
        button("Sign in as Bob") { Harkstar.identify("bob") }
        button("Sign out") { Harkstar.reset() }
        button("Buy something") { Harkstar.track("purchase", mapOf("amount" to 12.5, "currency" to "BDT")) }
        button("Send now") { Harkstar.flush() }
        button("Post a test notification") { testNotification(firebase = false).let { (id, n) -> notificationManager.notify(id, n) } }
        button("Open the test notification") { testNotification(firebase = false).second.contentIntent.send() }
        button("Post a Firebase-style notification") { testNotification(firebase = true).let { (id, n) -> notificationManager.notify(id, n) } }
        setContentView(screen)

        if (savedInstanceState == null) Harkstar.track("sample_opened", mapOf("source" to "launcher", "n" to 1))
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 1)
    }

    private val notificationManager get() = getSystemService(NotificationManager::class.java)

    /**
     * A Harkstar notification, built by hand only because a real one needs Firebase; an app never
     * does this. As the library shows one that arrives while the app is open, its tap goes to the
     * library's tap activity. As Firebase shows one that arrives in the background ([firebase]), its
     * tap opens the app's launcher activity, with the message's data and id as extras.
     */
    private fun testNotification(firebase: Boolean): Pair<Int, android.app.Notification> {
        val messageId = "0:sample-${if (firebase) "fcm" else "lib"}-${System.currentTimeMillis() / 60_000}"
        val target = if (firebase) {
            packageManager.getLaunchIntentForPackage(packageName)!!
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
        } else {
            Intent().setClassName(this, "com.harkstar.sdk.NotificationOpenActivity")
        }
        val tap = target
            .putExtra("google.message_id", messageId)
            .putExtra("campaign_id", "cmp_sample")
            .putExtra("deeplink", "sample://offer?campaign_id=cmp_sample")
        val pending = PendingIntent.getActivity(this, messageId.hashCode(), tap, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        if (Build.VERSION.SDK_INT >= 26) {
            notificationManager.createNotificationChannel(NotificationChannel("sample", "Sample", NotificationManager.IMPORTANCE_DEFAULT))
        }
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= 26) android.app.Notification.Builder(this, "sample") else android.app.Notification.Builder(this)
        val notification = builder
            .setSmallIcon(android.R.drawable.sym_def_app_icon)
            .setContentTitle("A test offer")
            .setContentText("Tap to open the sample")
            .setAutoCancel(true)
            .setContentIntent(pending)
            .build()
        return messageId.hashCode() to notification
    }
}
