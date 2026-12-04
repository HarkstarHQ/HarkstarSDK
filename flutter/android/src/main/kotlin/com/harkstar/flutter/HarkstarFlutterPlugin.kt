package com.harkstar.flutter

import android.content.Context
import android.content.Intent
import com.harkstar.sdk.Harkstar
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The Dart package's calls, on the Android library — which [HarkstarInitProvider] started before
 * any Dart ran. One of these per Flutter engine: FlutterFire starts a second engine for background
 * messages, and the library is one for both, so nothing here is started twice.
 */
class HarkstarFlutterPlugin :
    FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler, ActivityAware {
    private lateinit var context: Context
    private var channel: MethodChannel? = null
    private var deeplinks: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private var activity: ActivityPluginBinding? = null

    /**
     * A notification tap that brings the app back arrives as a new intent, which the library reads as
     * the activity resumes only if someone made it the activity's intent. `FlutterActivity` does not;
     * FlutterFire does, but only for messages it received itself — not a Harkstar notification the
     * library showed while the app was open (found by scripts/check-flutter.sh, 2026-11-28). So it is
     * handed over here; a tap seen twice is counted once.
     */
    private val newIntents = io.flutter.plugin.common.PluginRegistry.NewIntentListener { intent: Intent ->
        // The activity too: on Android 15 and later the library asks it who sent the intent, which
        // it can say only now, inside onNewIntent — Flutter calls this listener from there.
        activity?.activity?.let { Harkstar.handleNewIntent(it, intent) }
        false
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding
        binding.addOnNewIntentListener(newIntents)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activity?.removeOnNewIntentListener(newIntents)
        activity = null
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "harkstar_flutter").also { it.setMethodCallHandler(this) }
        deeplinks = EventChannel(binding.binaryMessenger, "harkstar_flutter/deeplinks").also { it.setStreamHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        deeplinks?.setStreamHandler(null)
        Deeplinks.cancel(sink)
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "track" -> Harkstar.track(call.string("event") ?: return result.missing("event"), call.values("properties"))
            "screen" -> Harkstar.screen(call.string("name") ?: return result.missing("name"), call.values("properties"))
            "identify" -> Harkstar.identify(
                call.string("userId") ?: return result.missing("userId"),
                call.values("traits"),
                call.string("userHash"),
            )
            "reset" -> Harkstar.reset()
            "flush" -> Harkstar.flush()
            // Answered when the library has it — in order with the calls before it.
            "anonymousId" -> return Harkstar.anonymousId { result.success(it) }
            "optOut" -> Harkstar.optOut()
            "optIn" -> Harkstar.optIn()
            "setPushToken" -> Harkstar.setPushToken(call.string("token") ?: return result.missing("token"))
            "setShowForegroundNotifications" -> Harkstar.showForegroundNotifications = call.argument<Boolean>("show") ?: true
            "showNotification" -> showNotification(call)
            else -> return result.notImplemented()
        }
        result.success(null)
    }

    /** A notification to show as one arriving while the app is open — the sample's checks' entry
     *  (Dart's `showForegroundMessage`); real ones are shown by [HarkstarMessageReceiver]. */
    private fun showNotification(call: MethodCall) {
        val messageId = call.string("messageId") ?: return
        val data = (call.argument<Map<*, *>>("data") ?: emptyMap<Any, Any>())
            .mapNotNull { (key, value) -> if (key is String && value is String) key to value else null }
            .toMap()
        Harkstar.showNotification(
            context, messageId, call.string("title"), call.string("body"), data,
            call.string("imageUrl"), call.string("channelId"), call.string("color"),
        )
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        Deeplinks.listen(events)
    }

    override fun onCancel(arguments: Any?) {
        Deeplinks.cancel(sink)
        sink = null
    }

    private fun MethodCall.string(key: String): String? = argument<Any?>(key) as? String

    /** Properties and traits: string keys; whole numbers as Longs, as every other library sends them. */
    private fun MethodCall.values(key: String): Map<String, Any?> =
        (argument<Map<*, *>>(key) ?: emptyMap<Any, Any>()).entries
            .filter { it.key is String }
            .associate { (it.key as String) to value(it.value) }

    private fun value(value: Any?): Any? = when (value) {
        is Int -> value.toLong()
        is Map<*, *> -> value.entries.filter { it.key is String }.associate { (it.key as String) to value(it.value) }
        is List<*> -> value.map(::value)
        else -> value
    }

    private fun MethodChannel.Result.missing(key: String) = error("bad_arguments", "$key is required", null)
}
