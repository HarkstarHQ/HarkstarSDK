package com.harkstar.sample

import android.app.Application
import com.harkstar.sdk.Harkstar

class SampleApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Harkstar.initialize(this, apiKey = BuildConfig.HARKSTAR_API_KEY, endpoint = BuildConfig.HARKSTAR_ENDPOINT, debug = true)
        // No Harkstar.onDeeplink: the library opens a tapped notification's link itself, in
        // OfferActivity, which handles sample:// links.
    }
}
