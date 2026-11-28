package com.harkstar.flutter

import android.util.Log
import io.flutter.plugin.common.EventChannel

/**
 * Deeplinks of tapped notifications, held until Dart listens: the tap that launched the app comes
 * before any Dart runs. Each Flutter engine has its own channel — FlutterFire starts a second one
 * for background messages, which never listens — so a link goes to the engine that listened last.
 * Touched on the main thread only: the library hands links over there, and channels call there.
 */
internal object Deeplinks {
    private val held = mutableListOf<String>()
    private var sink: EventChannel.EventSink? = null
    private var warned = false

    fun receive(url: String) {
        val live = sink
        if (live != null) {
            live.success(url)
            return
        }
        held += url
        if (!warned) {
            warned = true
            Log.i("Harkstar", "a notification's deeplink is held for Dart: listen to " +
                "Harkstar.deeplinks to route it.")
        }
    }

    fun listen(events: EventChannel.EventSink) {
        sink = events
        held.forEach(events::success)
        held.clear()
    }

    fun cancel(events: EventChannel.EventSink?) {
        if (events == null || sink === events) sink = null
    }
}
