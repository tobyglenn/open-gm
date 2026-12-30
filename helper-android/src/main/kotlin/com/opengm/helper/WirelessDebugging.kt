package com.opengm.helper

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings

/**
 * Opens Android's Wireless debugging for a moment when the paired computer asks, or the helper itself needs it, to update this app or start touch
 * control again after a restart, without anyone going to the Gym Monster's settings. This only opens the door: Android still
 * lets in nothing but computers paired by hand, and still asks on a Wi-Fi network nobody has allowed.
 * What the person switched on is left alone; only what this switched on is switched off again.
 */
object WirelessDebugging {
    private const val SETTING = "adb_wifi_enabled"
    private const val OURS = "opened_debugging"
    private const val LIMIT_MS = 3 * 60_000L
    private val main = Handler(Looper.getMainLooper())
    private var timer: Runnable? = null

    private fun prefs(c: Context) = c.getSharedPreferences("opengm_debugging", Context.MODE_PRIVATE)

    fun available(c: Context) = Build.VERSION.SDK_INT >= 30 && ScreenControl.allowed(c)
    fun isOn(c: Context) = Settings.Global.getInt(c.contentResolver, SETTING, 0) == 1
    private fun put(c: Context, on: Boolean) =
        runCatching { Settings.Global.putInt(c.contentResolver, SETTING, if (on) 1 else 0) }.getOrDefault(false)

    /** One at a time: closing it for one would cut off the other. A computer or phone that never says it is done loses its turn. */
    private var user: String? = null
    private var since = 0L
    @Synchronized private fun take(who: String): Boolean {
        if (user != null && user != who && android.os.SystemClock.elapsedRealtime() - since < LIMIT_MS) return false
        user = who
        since = android.os.SystemClock.elapsedRealtime()
        return true
    }
    enum class Claim { OPEN, BUSY, NOT_ALLOWED, REFUSED }
    /** For the helper itself. Being busy is not a failure, the others are. */
    @Synchronized fun claim(c: Context): Claim = when {
        !available(c) -> Claim.NOT_ALLOWED
        !take("helper") -> Claim.BUSY
        open(c) -> Claim.OPEN
        else -> { user = null; Claim.REFUSED }
    }
    @Synchronized fun release(c: Context) { close(c); user = null }
    /** For a paired computer or phone. */
    @Synchronized fun lend(c: Context): Boolean = available(c) && take("device") && (open(c) || run { user = null; false })
    @Synchronized fun giveBack(c: Context) { if (user == "helper") return; close(c); user = null }

    @Synchronized private fun open(c: Context): Boolean {
        if (!available(c)) return false
        if (!isOn(c)) {
            prefs(c).edit().putBoolean(OURS, true).commit()
            if (!put(c, true)) { prefs(c).edit().remove(OURS).commit(); return false }
        }
        if (prefs(c).getBoolean(OURS, false)) closeLater(c)
        return true
    }

    @Synchronized private fun close(c: Context) {
        timer?.let { main.removeCallbacks(it) }
        timer = null
        if (!prefs(c).getBoolean(OURS, false)) return
        if (!isOn(c) || put(c, false)) prefs(c).edit().remove(OURS).commit()
    }

    /** An update ends this app while the door is open, so the new one has to remember to shut it. */
    @Synchronized fun resume(c: Context) { if (prefs(c).getBoolean(OURS, false)) closeLater(c) }

    private fun closeLater(c: Context) {
        timer?.let { main.removeCallbacks(it) }
        val app = c.applicationContext
        timer = Runnable { close(app) }.also { main.postDelayed(it, LIMIT_MS) }
    }
}
