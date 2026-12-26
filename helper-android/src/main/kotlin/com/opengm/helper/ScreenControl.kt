package com.opengm.helper

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings

/**
 * Turns screen control on without Android's accessibility page, and keeps its shortcut off: the shortcut is a floating
 * button that switches the helper on or off with every tap. Both need WRITE_SECURE_SETTINGS, which only the person
 * installing the helper can give (OpenGM on the Mac does it while installing). Without it nothing here has any effect.
 */
object ScreenControl {
    private const val SERVICES = "enabled_accessibility_services"
    private val SHORTCUTS = listOf("accessibility_button_targets", "accessibility_shortcut_target_service", "accessibility_qs_targets")

    fun allowed(c: Context) = c.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED

    private fun me(c: Context) = ComponentName(c, SpeedianceAccessibilityService::class.java)
    private fun list(c: Context, key: String) = Settings.Secure.getString(c.contentResolver, key).orEmpty().split(':').filter { it.isNotBlank() }
    private fun isMe(c: Context, entry: String) = ComponentName.unflattenFromString(entry) == me(c)

    /** Only ever called from the button on the helper's own screen, so switching it off by hand is respected. */
    fun turnOn(c: Context): Boolean = allowed(c) && runCatching {
        val others = list(c, SERVICES).filterNot { isMe(c, it) }
        Settings.Secure.putString(c.contentResolver, SERVICES, (others + me(c).flattenToString()).joinToString(":"))
        Settings.Secure.putInt(c.contentResolver, "accessibility_enabled", 1)
    }.getOrDefault(false)

    fun removeShortcut(c: Context) {
        if (!allowed(c)) return
        for (key in SHORTCUTS) runCatching {
            val now = list(c, key)
            val kept = now.filterNot { isMe(c, it) }
            if (kept.size != now.size) Settings.Secure.putString(c.contentResolver, key, kept.joinToString(":"))
        }
    }

    fun watchShortcut(c: Context): ContentObserver {
        val o = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) = removeShortcut(c)
        }
        SHORTCUTS.forEach { key -> runCatching { c.contentResolver.registerContentObserver(Settings.Secure.getUriFor(key), false, o) } }
        removeShortcut(c)
        return o
    }
}
