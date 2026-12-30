package com.opengm.helper

import android.net.LocalServerSocket
import android.net.LocalSocket
import android.net.LocalSocketAddress
import android.os.SystemClock
import android.view.InputDevice
import android.view.InputEvent
import android.view.MotionEvent
import kotlin.math.roundToInt

/**
 * Speediance's Android build leaves out the part that lets an accessibility service touch the screen. This small program
 * does the touching instead. Open GM or the helper starts it over the debugging connection, so it runs with the same rights
 * as "adb shell input", and it ends when the machine restarts. It only listens inside the machine, and only to the helper.
 */
object TouchServer {
    const val NAME = "opengm-touch"
    private const val SHELL = 2000

    @JvmStatic fun main(args: Array<String>) {
        val helper = args.firstOrNull()?.toIntOrNull() ?: return
        runCatching { TouchClient.say("quit") }  // an older one, from before an update
        SystemClock.sleep(200)
        val server = LocalServerSocket(NAME)
        while (true) {
            val s = server.accept()
            val quit = runCatching { s.use { serve(it, helper) } }.getOrDefault(false)
            if (quit) break
        }
        server.close()
        kotlin.system.exitProcess(0)
    }

    /** True when asked to end. */
    private fun serve(s: LocalSocket, helper: Int): Boolean {
        val uid = s.peerCredentials.uid
        if (uid != helper && uid != SHELL) return false
        s.soTimeout = 3000
        val line = s.inputStream.bufferedReader().readLine() ?: return false
        val v = line.split(' ').mapNotNull { it.toFloatOrNull() }
        val answer = when {
            line == "usb" -> usb()
            line == "quit" && uid == SHELL -> "ok"
            line == "ping" -> "ok"
            line.startsWith("pair ") -> if (Pairing.open(line.split(' '))) "ok" else "no"
            line == "unpair" -> if (Pairing.close()) "ok" else "no"
            line == "wake" -> if (Runtime.getRuntime().exec(arrayOf("input", "keyevent", "224")).waitFor() == 0) "ok" else "no"
            v.size == 5 -> if (touch(v[0], v[1], v[2], v[3], v[4].toLong().coerceIn(20, 5000))) "ok" else "no"
            else -> "no"
        }
        s.outputStream.write((answer + "\n").toByteArray())
        s.outputStream.flush()
        return line == "quit" && uid == SHELL
    }

    /** Whether the machine's USB port gives power or takes it. Only reads. Nothing that names the machine or a device is passed on. */
    private fun usb(): String = runCatching {
        val wanted = Regex("(?i)(supported_modes|current_mode|power_role|data_role|connected|host_connected|contaminant_presence_status|usb_data_status|power_transfer_limited|power_brick_status|can_change\\w*|role_combinations)\\s*[=:].*")
        val dump = Runtime.getRuntime().exec(arrayOf("dumpsys", "usb")).inputStream.bufferedReader().readLines().map { it.trim() }.filter { wanted.matches(it) }
        val files = Runtime.getRuntime().exec(arrayOf("sh", "-c", "for f in /sys/class/typec/port*/power_role /sys/class/typec/port*/data_role /sys/class/power_supply/*/type /sys/class/power_supply/*/online /sys/bus/usb/devices/*/bMaxPower; do [ -r \"\$f\" ] && echo \"\$f=\$(cat \$f)\"; done"))
            .inputStream.bufferedReader().readLines()
        (dump + files).map { it.take(160) }.take(80).joinToString("|").ifEmpty { "nothing" }
    }.getOrDefault("no")

    /** Lets the helper become one of its own machine's paired devices, so it can start this program again after a restart. */
    private object Pairing {
        private fun manager(): Any {
            val binder = Class.forName("android.os.ServiceManager").getMethod("getService", String::class.java).invoke(null, "adb")
            return Class.forName("android.debug.IAdbManager\$Stub").getMethod("asInterface", android.os.IBinder::class.java).invoke(null, binder)!!
        }
        fun open(words: List<String>) = words.size == 3 && words[1].matches(Regex("opengm-[A-Za-z0-9]{10}")) && words[2].matches(Regex("[A-Za-z0-9]{24}")) && runCatching {
            val m = manager()
            m.javaClass.getMethod("enablePairingByQrCode", String::class.java, String::class.java).invoke(m, words[1], words[2])
        }.isSuccess
        fun close() = runCatching { manager().let { it.javaClass.getMethod("disablePairing").invoke(it) } }.isSuccess
    }

    private val inject: ((InputEvent) -> Boolean)? by lazy {
        listOf("android.hardware.input.InputManagerGlobal", "android.hardware.input.InputManager").firstNotNullOfOrNull { name ->
            runCatching {
                val c = Class.forName(name)
                val manager = c.getMethod("getInstance").invoke(null)
                val m = c.getMethod("injectInputEvent", InputEvent::class.java, Int::class.javaPrimitiveType)
                val f: (InputEvent) -> Boolean = { m.invoke(manager, it, 2) as Boolean }  // 2: wait until the app has handled it
                f
            }.getOrNull()
        }
    }

    private fun touch(x1: Float, y1: Float, x2: Float, y2: Float, ms: Long): Boolean {
        val send = inject ?: return Runtime.getRuntime().exec(arrayOf("input", "swipe") + listOf(x1, y1, x2, y2).map { it.roundToInt().toString() } + "$ms").waitFor() == 0
        val down = SystemClock.uptimeMillis()
        fun event(action: Int, x: Float, y: Float): Boolean {
            val e = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, x, y, 1f, 1f, 0, 1f, 1f, 0, 0)
            e.source = InputDevice.SOURCE_TOUCHSCREEN
            return try { send(e) } finally { e.recycle() }
        }
        if (!event(MotionEvent.ACTION_DOWN, x1, y1)) return false
        var ok = true
        try {
            while (true) {
                val t = (SystemClock.uptimeMillis() - down).toFloat() / ms
                if (t >= 1) break
                if (x1 != x2 || y1 != y2) ok = event(MotionEvent.ACTION_MOVE, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t) && ok
                SystemClock.sleep(12)
            }
        } finally {
            ok = event(MotionEvent.ACTION_UP, x2, y2) && ok  // never leave a finger down
        }
        return ok
    }
}

/** The helper's end of it. */
object TouchClient {
    fun say(line: String): Boolean = ask(line) == "ok"

    /** The answer, or null when touch control is not running. */
    fun ask(line: String): String? = runCatching {
        LocalSocket().use { s ->
            s.connect(LocalSocketAddress(TouchServer.NAME, LocalSocketAddress.Namespace.ABSTRACT))
            s.soTimeout = 8000
            // Anything else could be listening under this name, so make sure it is the one started over debugging.
            if (android.os.Process.myUid() != 2000 && s.peerCredentials.uid != 2000) return null
            s.outputStream.write((line + "\n").toByteArray())
            s.outputStream.flush()
            s.inputStream.bufferedReader().readLine()
        }
    }.getOrNull()

    fun ready() = say("ping")

    /** When Speediance comes back after a while in the background it sometimes sends itself a power-button press. Undo that. */
    fun wakeIfDark(context: android.content.Context) {
        val power = context.getSystemService(android.os.PowerManager::class.java)
        repeat(10) {
            SystemClock.sleep(300)
            if (!power.isInteractive) { say("wake"); SystemClock.sleep(1500); return }
        }
    }

    fun drag(x1: Float, y1: Float, x2: Float, y2: Float, ms: Long) = say("$x1 $y1 $x2 $y2 $ms")
}
