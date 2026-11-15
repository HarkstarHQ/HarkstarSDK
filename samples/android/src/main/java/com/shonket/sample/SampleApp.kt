package com.shonket.sample

import android.app.Application
import com.shonket.sdk.Shonket

class SampleApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Shonket.initialize(this, apiKey = "pk_live_sample", endpoint = BuildConfig.SHONKET_ENDPOINT, debug = true)
        // No Shonket.onDeeplink: the library opens a tapped notification's link itself, in
        // OfferActivity, which handles sample:// links.
    }
}
