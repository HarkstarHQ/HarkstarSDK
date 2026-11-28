// The Android sample against the fake server, for scripts/check-react-native.sh.
//
// - The emulator reaches this Mac at 10.0.2.2, not localhost: the fake server's address there, over
//   plain http.
// - The checks' Firebase-shaped notification: a receiver the check pokes, which has the app itself
//   post a notification whose tap goes straight to the launcher activity with the message in its
//   extras, as Firebase's does — so a tap that brings the app back is sent as the app, which on
//   Android 15 and later is what the library counts. No fake server can make Firebase send one.
const fs = require('node:fs');
const path = require('node:path');
const { AndroidConfig, withAndroidManifest, withDangerousMod } = require('expo/config-plugins');

const RECEIVER = 'FirebaseShapedNotification';

const source = (pkg) => `package ${pkg}

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Written by plugins/withFakeServerOnAndroid.js: the checks' Firebase-shaped notification. */
class ${RECEIVER} : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val tap = intent.getStringExtra("tap") ?: return
        val link = intent.getStringExtra("link") ?: return
        val notifications = context.getSystemService(NotificationManager::class.java)
        notifications.createNotificationChannel(
            NotificationChannel("firebase_shaped", "The checks' Firebase-shaped notifications", NotificationManager.IMPORTANCE_HIGH),
        )
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName)!!.apply {
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra("google.message_id", "\$tap-\${System.currentTimeMillis()}")
            putExtra("harkstar", "1")
            putExtra("campaign_id", "cmp_sample")
            putExtra("deeplink", "\$link?campaign_id=cmp_sample&tap=\$tap")
        }
        val pending = PendingIntent.getActivity(
            context, tap.hashCode(), open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        notifications.notify(
            tap.hashCode(),
            Notification.Builder(context, "firebase_shaped")
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle("Firebase-shaped")
                .setContentText("Direct \$tap")
                .setContentIntent(pending)
                .setAutoCancel(true)
                .build(),
        )
    }
}
`;

const withManifest = (config) =>
  withAndroidManifest(config, (config) => {
    const application = AndroidConfig.Manifest.getMainApplicationOrThrow(config.modResults);
    AndroidConfig.Manifest.addMetaDataItemToMainApplication(application, 'com.harkstar.sdk.ENDPOINT', 'http://10.0.2.2:4747');
    application.$['android:usesCleartextTraffic'] = 'true';
    application.receiver = (application.receiver ?? []).filter((r) => r.$['android:name'] !== `.${RECEIVER}`);
    // DUMP: held by the shell — `adb shell am broadcast` — and by no app, which could otherwise have
    // this app post a notification as itself (review 2).
    application.receiver.push({
      $: { 'android:name': `.${RECEIVER}`, 'android:exported': 'true', 'android:permission': 'android.permission.DUMP' },
    });
    return config;
  });

const withSource = (config) =>
  withDangerousMod(config, [
    'android',
    (config) => {
      const pkg = config.android.package;
      const dir = path.join(config.modRequest.platformProjectRoot, 'app/src/main/java', ...pkg.split('.'));
      fs.mkdirSync(dir, { recursive: true });
      fs.writeFileSync(path.join(dir, `${RECEIVER}.kt`), source(pkg));
      return config;
    },
  ]);

module.exports = (config) => withSource(withManifest(config));
