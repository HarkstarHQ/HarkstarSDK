package com.harkstar.reactnative

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Bundle
import android.util.Log
import com.harkstar.sdk.DeeplinkHandler
import com.harkstar.sdk.Harkstar
import com.harkstar.sdk.SecretKeyException

/**
 * Starts the library as the app's process starts — before JavaScript, so the tap that launched the
 * app is counted as in a native app — from the `com.harkstar.sdk.*` metadata in AndroidManifest,
 * which the Expo config plugin writes. Serves no content.
 */
internal class HarkstarInitProvider : ContentProvider() {
    override fun onCreate(): Boolean {
        val context = context ?: return false
        // Firebase's messages here are not only Harkstar's: the library acts only on server-marked
        // ones. Set first, so it holds however the library ends up started.
        Harkstar.sharesFirebaseWithApp = true
        val meta = metadata(context)
        val apiKey = meta?.get("$PREFIX.API_KEY")?.toString()?.trim()
        if (apiKey.isNullOrEmpty()) {
            Log.w(TAG, "not started: AndroidManifest has no $PREFIX.API_KEY metadata. Add the " +
                "@harkstar/react-native config plugin with your publishable key, or the metadata by hand.")
            return false
        }
        Harkstar.setLibrary("harkstar-react-native", BuildConfig.HARKSTAR_REACT_NATIVE_VERSION)
        try {
            Harkstar.initialize(
                context = context,
                apiKey = apiKey,
                endpoint = meta.get("$PREFIX.ENDPOINT")?.toString()?.trim()?.takeIf { it.isNotEmpty() }
                    ?: "https://ingest.harkstar.com",
                flushAt = meta.int("FLUSH_AT", 20),
                flushInterval = meta.int("FLUSH_INTERVAL", 10),
                maxQueueSize = meta.int("MAX_QUEUE_SIZE", 10_000),
                requestTimeout = meta.int("REQUEST_TIMEOUT", 30),
                debug = meta.bool("DEBUG"),
                startOptedOut = meta.bool("START_OPTED_OUT"),
            )
        } catch (e: SecretKeyException) {
            Log.e(TAG, e.message ?: "a secret key cannot be used in an app")
            return false
        }
        // In React Native the app's router takes the link: the library never opens it itself.
        Harkstar.onDeeplink = DeeplinkHandler { link -> Deeplinks.receive(link.toString()) }
        return true
    }

    @Suppress("DEPRECATION")
    private fun metadata(context: Context): Bundle? = try {
        context.packageManager.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA).metaData
    } catch (e: PackageManager.NameNotFoundException) {
        null
    }

    // Manifest metadata arrives typed as it looks — Integer, Float, Boolean, String. One that is not a
    // whole number is said, not silently replaced.
    @Suppress("DEPRECATION")
    private fun Bundle.int(name: String, fallback: Int): Int {
        val value = get("$PREFIX.$name") ?: return fallback
        return value.toString().toIntOrNull() ?: fallback.also {
            Log.w(TAG, "$PREFIX.$name is \"$value\", not a whole number: $fallback is used")
        }
    }

    @Suppress("DEPRECATION")
    private fun Bundle.bool(name: String): Boolean {
        val value = get("$PREFIX.$name") ?: return false
        return when (value.toString().lowercase()) {
            "true" -> true
            "false" -> false
            else -> false.also { Log.w(TAG, "$PREFIX.$name is \"$value\", not true or false: false is used") }
        }
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, args: Array<out String>?, sort: String?): Cursor? = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, args: Array<out String>?): Int = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<out String>?): Int = 0

    private companion object {
        const val PREFIX = "com.harkstar.sdk"
        const val TAG = "Harkstar"
    }
}
