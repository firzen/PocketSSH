package com.example.pocketssh

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.os.SystemClock
import java.util.UUID

/** Keep only a random ownership marker while waiting to expire a copied key. */
internal object SyncKeyClipboard {
    private const val MARKER = "com.example.pocketssh.clip"
    private val handler = Handler(Looper.getMainLooper())
    private var marker: String? = null
    private var expiresAt = 0L

    fun copy(context: Context, value: String) {
        val app = context.applicationContext
        val id = UUID.randomUUID().toString()
        val clip = ClipData.newPlainText("PocketSSH", value)
        clip.description.extras = PersistableBundle().apply {
            putBoolean("android.content.extra.IS_SENSITIVE", true)
            putString(MARKER, id)
        }
        app.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        marker = id
        expiresAt = SystemClock.elapsedRealtime() + 30_000
        handler.postDelayed({ clearExpired(app) }, 30_000)
    }

    // Android may deny clipboard access in the background. Retry when a window regains focus.
    fun clearExpired(context: Context) {
        val id = marker ?: return
        if (SystemClock.elapsedRealtime() < expiresAt) return
        val clipboard = context.getSystemService(ClipboardManager::class.java)
        try {
            val description = clipboard.primaryClipDescription ?: return
            if (description.extras?.getString(MARKER) == id) {
                if (Build.VERSION.SDK_INT >= 28) clipboard.clearPrimaryClip()
                else clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
            }
            marker = null
        } catch (_: SecurityException) {
            // Access will be retried on focus.
        }
    }
}
