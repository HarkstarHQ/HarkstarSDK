package com.harkstar.reactnative

import android.util.Log

/**
 * Deeplinks of tapped notifications, held until JavaScript takes them: the tap that launched the app
 * arrives before any JavaScript runs. Then each goes to the live module as an `onDeeplink` event.
 */
internal object Deeplinks {
    private val held = mutableListOf<String>()
    private var live: HarkstarModule? = null
    private var warned = false

    fun receive(url: String) {
        val module = synchronized(this) {
            live ?: run {
                held += url
                if (!warned) {
                    warned = true
                    Log.i("Harkstar", "a notification's deeplink is held for JavaScript: import " +
                        "@harkstar/react-native and add Harkstar.onDeeplink(...) to route it.")
                }
                null
            }
        }
        module?.deliver(url)
    }

    /** The held links, once; from now on links go to [module]. */
    fun take(module: HarkstarModule): List<String> = synchronized(this) {
        live = module
        held.toList().also { held.clear() }
    }

    fun release(module: HarkstarModule) = synchronized(this) {
        if (live === module) live = null
    }
}
