package com.harkstar.reactnative

import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.bridge.ReadableType
import com.facebook.react.bridge.WritableArray
import com.harkstar.sdk.Harkstar
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.util.concurrent.Executors

/** The React Native module `Harkstar`: the Android library's calls, for JavaScript. */
internal class HarkstarModule(context: ReactApplicationContext) : NativeHarkstarSpec(context) {
    override fun getName(): String = NAME

    override fun track(event: String, propertiesJson: String) = Harkstar.track(event, parseObject(propertiesJson))

    override fun screen(name: String, propertiesJson: String) = Harkstar.screen(name, parseObject(propertiesJson))

    override fun identify(userId: String, traitsJson: String, userHash: String?) =
        Harkstar.identify(userId, parseObject(traitsJson), userHash)

    override fun reset() = Harkstar.reset()

    override fun flush() = Harkstar.flush()

    override fun optOut() = Harkstar.optOut()

    override fun optIn() = Harkstar.optIn()

    override fun setPushToken(token: String) = Harkstar.setPushToken(token)
    override fun installationIdRegistered(installationId: String) = Harkstar.installationIdRegistered(installationId)

    override fun setShowForegroundNotifications(show: Boolean) {
        Harkstar.showForegroundNotifications = show
    }

    override fun showNotification(message: ReadableMap) {
        val messageId = message.string("messageId") ?: return
        val data = message.getMap("data")?.toHashMap().orEmpty()
            .mapNotNull { (key, value) -> (value as? String)?.let { key to it } }
            .toMap()
        val title = message.string("title")
        val body = message.string("body")
        val imageUrl = message.string("imageUrl")
        val channelId = message.string("channelId")
        val color = message.string("color")
        // Fetching the image takes up to five seconds: not on React Native's native-modules thread,
        // which every module's calls share. The switch is read as the message arrives, and again as it
        // is shown: switched off in between — a chat opened while an earlier image loaded — it is not
        // shown, as the switch says.
        if (!Harkstar.showForegroundNotifications) return
        notifications.execute {
            Harkstar.showNotification(reactApplicationContext, messageId, title, body, data, imageUrl, channelId, color)
        }
    }

    override fun takeDeeplinks(): WritableArray = Arguments.fromList(Deeplinks.take(this))

    override fun libraryVersion(): String = BuildConfig.HARKSTAR_REACT_NATIVE_VERSION

    override fun anonymousId(promise: Promise) = Harkstar.anonymousId { promise.resolve(it) }

    fun deliver(url: String) = emitOnDeeplink(url)

    override fun invalidate() {
        Deeplinks.release(this)
        super.invalidate()
    }

    private fun ReadableMap.string(key: String): String? =
        if (hasKey(key) && getType(key) == ReadableType.String) getString(key) else null

    companion object {
        const val NAME = "Harkstar"

        // One at a time, in the order they arrived: one thread for the whole app, not per module.
        private val notifications = Executors.newSingleThreadExecutor { task ->
            Thread(task, "harkstar-notifications").apply { isDaemon = true }
        }
    }
}

/**
 * Properties and traits, from the JSON text JavaScript sends: a null stays null, 12 an integer and
 * 12.5 a double — as written, so the same event has the same property types from every platform.
 * Anything but a JSON object is no properties.
 */
internal fun parseObject(json: String): Map<String, Any?> = try {
    JSONObject(json).values()
} catch (e: JSONException) {
    android.util.Log.w("Harkstar", "properties could not be read, and were left out: ${e.message}")
    emptyMap()
}

private fun JSONObject.values(): Map<String, Any?> {
    val result = LinkedHashMap<String, Any?>()
    for (key in keys()) result[key] = value(opt(key))
    return result
}

private fun JSONArray.values(): List<Any?> = (0 until length()).map { value(opt(it)) }

private fun value(value: Any?): Any? = when (value) {
    null, JSONObject.NULL -> null
    is JSONObject -> value.values()
    is JSONArray -> value.values()
    // org.json reads a whole number as an Integer, or a Long when it is larger.
    is Int -> value.toLong()
    else -> value
}
