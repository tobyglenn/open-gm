package com.opengm.helper

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.net.Inet4Address
import java.net.NetworkInterface

/** The public launcher can show setup but cannot replace an existing pairing. */
class HelperLauncherActivity : SetupActivity()

open class SetupActivity : Activity() {
    private lateinit var info: TextView
    private var message = ""
    private val main = Handler(Looper.getMainLooper())
    private val poll = object : Runnable { override fun run() { refresh(); main.postDelayed(this, 1000) } }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        HelperState.init(this)
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(48, 48, 48, 48) }
        info = TextView(this).apply { textSize = 18f; setTextIsSelectable(true) }
        root.addView(info)
        root.addView(android.widget.CheckBox(this).apply {
            text = "Require encrypted Wi-Fi"
            isChecked = HelperState.encryptedOnly
            setOnCheckedChangeListener { _, checked -> HelperState.requireEncryption(checked) }
        })
        root.addView(TextView(this).apply {
            text = "Off allows original Wi-Fi. Use only a trusted network. The pairing code and workout data can be read in transit. Turn on encryption on each device first."
        })
        root.addView(button("1. Turn on screen control") {
            if (!ScreenControl.turnOn(this)) startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        })
        root.addView(button("2. Allow Bluetooth and audio") { requestPermissions(wanted(), 1) })
        root.addView(button("3. Start mirror & audio") {
            val m = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            @Suppress("DEPRECATION") startActivityForResult(m.createScreenCaptureIntent(), CAPTURE)
        })
        root.addView(TextView(this).apply {
            text = "Plug the StickS3 into this machine. Allow USB access for your own Stick if Android asks. For Mac recognition, keep Open GM running on your paired Mac. Microphone audio travels over encrypted Wi-Fi. Voice pauses in standby and reconnects when the machine wakes up. Unplug it to stop voice control. Keep the physical stop control in reach."
        })
        root.addView(button("4. Back to Speediance") {
            // The machine has no Home button, and Settings is often what lies behind this page.
            val speediance = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                .setClassName("com.speediance.faraday", "com.speediance.faraday.MainActivity").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            runCatching { startActivity(speediance) }.onFailure { moveTaskToBack(true) }
            val app = applicationContext
            Thread { TouchClient.wakeIfDark(app) }.start()
        })
        root.addView(button("Allow overlays without screen control") {
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        })
        root.addView(button("Make a new pairing code") { HelperState.newToken(); message = "Pair your phone again with the new code."; refresh() })
        root.addView(button("Stop helper") { stopService(Intent(this, HelperForegroundService::class.java)) })
        setContentView(ScrollView(this).apply { addView(root) })
        startHelper(intent)
    }

    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); startHelper(intent) }
    override fun onResume() { super.onResume(); main.post(poll) }
    override fun onPause() { main.removeCallbacks(poll); super.onPause() }

    private fun startHelper(from: Intent?) {
        val i = Intent(this, HelperForegroundService::class.java)
        // Only the permission-protected activity accepts provisioning from the desktop over ADB.
        if (javaClass == SetupActivity::class.java)
            from?.getStringExtra(HelperForegroundService.EXTRA_TOKEN)?.let { i.putExtra(HelperForegroundService.EXTRA_TOKEN, it) }
        startForegroundService(i)
    }

    private fun wanted() = buildList {
        add(Manifest.permission.RECORD_AUDIO)  // Android requires this to capture another app's sound
        addAll(BleLink.PERMISSIONS)
        if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
    }.toTypedArray()

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) { startHelper(null) }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        if (code != CAPTURE) return
        message = if (result == RESULT_OK && data != null) {
            startForegroundService(Intent(this, HelperForegroundService::class.java).putExtra(HelperForegroundService.EXTRA_GRANT, data)); ""
        } else "Screen capture was not allowed, so mirror and audio stay off."
    }

    private fun button(label: String, onClick: () -> Unit) = Button(this).apply { text = label; textSize = 18f; isAllCaps = false; setOnClickListener { onClick() } }

    private fun address(): String = runCatching {
        NetworkInterface.getNetworkInterfaces().toList().filter { it.isUp && !it.isLoopback }
            .flatMap { it.inetAddresses.toList() }.first { it is Inet4Address }.hostAddress
    }.getOrNull() ?: "not on Wi-Fi"

    private fun refresh() {
        val link = HelperForegroundService.stick
        val mic = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        info.text = listOf(
            "Address: ${address()}  port ${LocalHttpServer.PORT}",
            "Pairing code: ${HelperState.pairingToken}",
            "",
            "Wi-Fi: " + (HelperForegroundService.serverProblem ?: if (HelperForegroundService.running) "ready" else "stopped"),
            "Screen control: " + if (SpeedianceAccessibilityService.instance != null) "on" else "off (step 1)",
            "After a restart: " + (if (SelfCare.enrolled) "touch control comes back by itself" else "touch control needs your computer or Android phone") + (SelfCare.note?.let { " ($it)" } ?: ""),
            "Bluetooth: " + if (BleLink.active) "ready" else BleLink.problem ?: "starting",
            "StickS3: " + (link?.status ?: "helper stopped"),
            "Mirror: " + if (MediaBridge.mirrorActive) "on" else HelperForegroundService.captureProblem ?: "off (step 3)",
            "Audio: " + if (MediaBridge.audioActive) "on" else if (mic) "off (step 3)" else "needs permission (step 2)",
            message
        ).joinToString("\n")
    }

    private companion object { const val CAPTURE = 4001 }
}
