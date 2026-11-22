package com.harkstar.sample

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.TextView

/** Where a notification's `sample://offer` link opens: the library opens it, with no code in the app. */
class OfferActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(TextView(this).apply { text = getString(R.string.offer) })
        show(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        show(intent)
    }

    private fun show(intent: Intent) {
        android.util.Log.d("HarkstarSample", "offer opened from ${intent.data}")
    }
}
