package com.gindausd.max

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import kotlinx.coroutines.flow.MutableStateFlow

// Private PendingIntent target. An external intent to the launcher cannot start a microphone.
class TalkActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            AppEvents.request.value = AppEvents.Request(intent.action == AppEvents.REVIEW)
            startActivity(Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            })
        }
        finish()
    }
}

object AppEvents {
    const val REVIEW = "com.gindausd.max.REVIEW_BRAIN"
    data class Request(val review: Boolean, val created: Long = SystemClock.elapsedRealtime()) {
        fun current() = SystemClock.elapsedRealtime() - created in 0..30_000L
    }
    val request = MutableStateFlow<Request?>(null)
    val listen = MutableStateFlow<Request?>(null)
}
