package com.opengm.voice

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Base64
import org.json.JSONObject

/**
 * OpenGM on a Mac hands the pairing over when it installs the app over USB. The manifest lets only the
 * Android shell (adb) send this, so another app on the phone cannot point it at a different machine.
 */
class PairingReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val o = runCatching { JSONObject(String(Base64.decode(intent.getStringExtra("pairing").orEmpty(), Base64.URL_SAFE), Charsets.UTF_8)) }.getOrNull()
        if (o == null || o.optString("helper_host").isEmpty()) { resultData = "unreadable"; return }
        Remote.get(context).adopt(o)
        resultData = "paired"
    }
}
