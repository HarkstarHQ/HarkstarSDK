package com.harkstar.reactnative

import android.content.Intent
import com.harkstar.sdk.Harkstar

/** For the app's `MainActivity`, which the Expo config plugin edits — or, without Expo, the app. */
object HarkstarReactNative {
    /**
     * Called from `MainActivity.onNewIntent`, with its intent. A notification tap that brings the app
     * back — running in the background, or killed with its screen still in recents — arrives there,
     * and React Native's activity keeps it from the library: it hands it to React Native, which drops
     * it while JavaScript is still loading. Passed on here, the tap is counted and its link held for
     * `Harkstar.onDeeplink`.
     */
    @JvmStatic
    fun onNewIntent(intent: Intent?) = Harkstar.handleNewIntent(intent)
}
