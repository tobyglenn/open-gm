package com.opengm.helper

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.IBinder

/** Keeps the Wi-Fi server, Bluetooth link, overlays and screen capture alive. */
class HelperForegroundService : Service() {
    private lateinit var server: LocalHttpServer
    private lateinit var ble: BleLink
    private var shortcutWatch: android.database.ContentObserver? = null
    private lateinit var overlays: SmartOverlayManager
    private val stateListener: (org.json.JSONObject) -> Unit = { overlays.render(it) }

    override fun onCreate() {
        super.onCreate()
        HelperState.init(this)
        goForeground(capturing = false)
        val api = HelperApi(this)
        stick = StickUsbLink(this, api).also { it.start() }
        overlays = SmartOverlayManager(this)
        HelperState.addListener(stateListener)
        overlays.render(HelperState.toJson())
        server = LocalHttpServer(api)
        activeServer = server
        server.start { serverProblem = it }
        ble = BleLink(this, api)
        ble.start()
        shortcutWatch = ScreenControl.watchShortcut(this)
        WirelessDebugging.resume(this)
        SelfCare.start(this)
        running = true
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        intent?.getStringExtra(EXTRA_TOKEN)?.takeIf { it.length >= 8 }?.let { HelperState.setToken(it) }
        ble.start()
        @Suppress("DEPRECATION")
        val grant: Intent? = intent?.getParcelableExtra(EXTRA_GRANT)
        if (grant != null) {
            goForeground(capturing = true)
            val manager = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            runCatching { MediaBridge.start(this, manager.getMediaProjection(Activity.RESULT_OK, grant)!!) { goForeground(capturing = false) } }
                .onFailure { captureProblem = it.message; MediaBridge.stop(); goForeground(capturing = false) }
                .onSuccess { captureProblem = null }
        }
        ScreenControl.removeShortcut(this)  // the permission may have been given after the service started
        overlays.render(HelperState.toJson())
        return START_STICKY
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        MediaBridge.resize(this)
    }

    override fun onDestroy() {
        running = false
        SelfCare.stop()
        stick?.stop()
        stick = null
        HelperState.removeListener(stateListener)
        shortcutWatch?.let { contentResolver.unregisterContentObserver(it) }
        activeServer = null
        server.stop()
        ble.stop()
        overlays.detach()
        MediaBridge.stop()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun goForeground(capturing: Boolean) {
        (getSystemService(NOTIFICATION_SERVICE) as NotificationManager)
            .createNotificationChannel(NotificationChannel(CHANNEL, "Open GM Helper", NotificationManager.IMPORTANCE_LOW))
        val note = Notification.Builder(this, CHANNEL).setContentTitle("Open GM Helper")
            .setContentText(if (capturing) "Sharing this screen with your phone" else "Ready for your phone")
            .setSmallIcon(android.R.drawable.ic_menu_compass).build()
        if (Build.VERSION.SDK_INT < 29) return startForeground(101, note)
        val base = ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        startForeground(101, note, if (capturing) base or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION else base)
    }

    companion object {
        @Volatile internal var stick: StickUsbLink? = null
            private set
        @Volatile private var activeServer: LocalHttpServer? = null
        fun closeOriginalConnections() { activeServer?.closeOriginalConnections() }
        const val EXTRA_TOKEN = "pairing_token"
        const val EXTRA_GRANT = "capture_grant"
        private const val CHANNEL = "opengm_helper"
        @Volatile var running = false
        @Volatile var serverProblem: String? = null
        @Volatile var captureProblem: String? = null
    }
}

/** Starts the helper again after the Gym Monster restarts. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            runCatching { context.startForegroundService(Intent(context, HelperForegroundService::class.java)) }
        }
    }
}
