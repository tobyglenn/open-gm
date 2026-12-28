package com.opengm.voice

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/** Keeps the microphone open with the screen off, with a notification to stop it or flag a missed command. */
class HotMicService : Service() {
    private lateinit var remote: Remote
    private var wake: PowerManager.WakeLock? = null
    private var started = false
    private var activeRequest = 0

    override fun onCreate() {
        super.onCreate()
        remote = Remote.get(this)
        (getSystemService(NOTIFICATION_SERVICE) as NotificationManager)
            .createNotificationChannel(NotificationChannel(CHANNEL, "Voice control", NotificationManager.IMPORTANCE_LOW))
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP || intent == null) { stopSelf(); return START_NOT_STICKY }
        if (intent.action == MISSED) {
            if (started && remote.debug.isRecording) {
                remote.debug.addMarker("missed", "from notification")
                remote.say("Marked a missed command.")
            } else if (!started) stopSelf()
            return START_NOT_STICKY
        }
        if (!remote.currentRequest(intent.getIntExtra("request", -1))) {
            if (!started) stopSelf()
            return START_NOT_STICKY
        }
        try {
            if (Build.VERSION.SDK_INT >= 30) startForeground(7, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE) else startForeground(7, notification())
        } catch (e: Exception) {  // Android only lets the microphone start while the app is open
            remote.say("Open the app to start listening.", false)
            stopSelf()
            return START_NOT_STICKY
        }
        if (wake == null) wake = (getSystemService(POWER_SERVICE) as PowerManager).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "opengm:hotmic").apply { acquire(4 * 3600_000L) }
        activeRequest = intent.getIntExtra("request", -1)
        started = remote.engine.startHotMic()
        if (started) remote.say("Listening") else stopSelf()
        return START_NOT_STICKY
    }

    private fun notification(): Notification {
        fun service(action: String) = PendingIntent.getService(this, action.hashCode(), Intent(this, HotMicService::class.java).setAction(action), PendingIntent.FLAG_IMMUTABLE)
        fun button(text: String, action: String) = Notification.Action.Builder(Icon.createWithResource(this, android.R.drawable.ic_btn_speak_now), text, service(action)).build()
        val recording = remote.debug.isRecording
        val title = if (remote.demoMode) "Demo · Listening for commands" else "Listening for commands"
        return Notification.Builder(this, CHANNEL).setContentTitle(title)
            .setContentText(if (recording) "Field Debug is saving audio on this phone." else "Speech stays on this phone.")
            .setSmallIcon(android.R.drawable.ic_btn_speak_now).setOngoing(true)
            .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            .addAction(button("Stop", STOP)).apply {
                if (recording) addAction(button("Missed command", MISSED))
            }.build()
    }

    override fun onDestroy() {
        if (started && remote.currentRequest(activeRequest) && remote.engine.isListening) {
            remote.engine.stopHotMic()
            remote.say("Microphone off")
        }
        wake?.takeIf { it.isHeld }?.release()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        private const val CHANNEL = "hot_mic"
        const val STOP = "stop"
        const val MISSED = "missed"
    }
}
