package com.harkstar.reactnative

import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReadableArray
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.bridge.ReadableType
import com.facebook.react.bridge.WritableArray
import com.harkstar.sdk.Harkstar

/** The React Native module `Harkstar`: the Android library's calls, for JavaScript. */
internal class HarkstarModule(context: ReactApplicationContext) : NativeHarkstarSpec(context) {
    override fun getName(): String = NAME

    override fun track(event: String, properties: ReadableMap) = Harkstar.track(event, properties.values())

    override fun screen(name: String, properties: ReadableMap) = Harkstar.screen(name, properties.values())

    override fun identify(userId: String, traits: ReadableMap, userHash: String?) =
        Harkstar.identify(userId, traits.values(), userHash)

    override fun reset() = Harkstar.reset()

    override fun flush() = Harkstar.flush()

    override fun optOut() = Harkstar.optOut()

    override fun optIn() = Harkstar.optIn()

    override fun setPushToken(token: String) = Harkstar.setPushToken(token)

    override fun setShowForegroundNotifications(show: Boolean) {
        Harkstar.showForegroundNotifications = show
    }

    override fun showNotification(message: ReadableMap) {
        val messageId = message.string("messageId") ?: return
        val data = message.getMap("data")?.toHashMap().orEmpty()
            .mapNotNull { (key, value) -> (value as? String)?.let { key to it } }
            .toMap()
        Harkstar.showNotification(
            context = reactApplicationContext,
            messageId = messageId,
            title = message.string("title"),
            body = message.string("body"),
            data = data,
            imageUrl = message.string("imageUrl"),
            channelId = message.string("channelId"),
            color = message.string("color"),
        )
    }

    override fun takeDeeplinks(): WritableArray = Arguments.fromList(Deeplinks.take(this))

    override fun libraryVersion(): String = BuildConfig.HARKSTAR_REACT_NATIVE_VERSION

    fun deliver(url: String) = emitOnDeeplink(url)

    override fun invalidate() {
        Deeplinks.release(this)
        super.invalidate()
    }

    private fun ReadableMap.string(key: String): String? =
        if (hasKey(key) && getType(key) == ReadableType.String) getString(key) else null

    companion object {
        const val NAME = "Harkstar"
    }
}

/**
 * JavaScript has one kind of number. A whole one is sent as an integer — `12` in JavaScript is what a
 * native app means by `12`, not `12.0` — so the same event has the same property types from every
 * platform; a fractional one stays a double.
 */
internal fun ReadableMap.values(): Map<String, Any?> {
    val result = LinkedHashMap<String, Any?>()
    val keys = keySetIterator()
    while (keys.hasNextKey()) {
        val key = keys.nextKey()
        result[key] = when (getType(key)) {
            ReadableType.Null -> null
            ReadableType.Boolean -> getBoolean(key)
            ReadableType.Number -> number(getDouble(key))
            ReadableType.String -> getString(key)
            ReadableType.Map -> getMap(key)?.values()
            ReadableType.Array -> getArray(key)?.values()
        }
    }
    return result
}

internal fun ReadableArray.values(): List<Any?> = (0 until size()).map { index ->
    when (getType(index)) {
        ReadableType.Null -> null
        ReadableType.Boolean -> getBoolean(index)
        ReadableType.Number -> number(getDouble(index))
        ReadableType.String -> getString(index)
        ReadableType.Map -> getMap(index)?.values()
        ReadableType.Array -> getArray(index)?.values()
    }
}

// Whole and within the range a double holds exactly (2^53): an integer.
private fun number(value: Double): Any =
    if (value % 1.0 == 0.0 && kotlin.math.abs(value) <= 9_007_199_254_740_992.0) value.toLong() else value
