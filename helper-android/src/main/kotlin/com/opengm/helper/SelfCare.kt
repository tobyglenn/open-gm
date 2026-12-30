package com.opengm.helper

import android.content.Context
import android.os.SystemClock
import com.opengm.adb.AdbConnection
import com.opengm.adb.AdbPairing
import com.opengm.adb.DebugDoor
import com.opengm.adb.HelperShell
import com.opengm.adb.NotPairedException
import java.net.NetworkInterface
import java.security.SecureRandom

/**
 * Brings touch control back after a restart without a computer. While the part that a computer started is running, the
 * helper has Android pair it with its own machine. From then on it can open Wireless debugging for a moment, connect to
 * itself, start that part again and close Wireless debugging. It runs only that one fixed command.
 */
object SelfCare {
    private const val KEY = "opengm-helper"
    private lateinit var app: Context
    private var worker: Thread? = null
    @Volatile var note: String? = null
        private set

    private fun prefs() = app.getSharedPreferences("opengm_care", Context.MODE_PRIVATE)
    var enrolled: Boolean
        get() = ::app.isInitialized && prefs().getBoolean("enrolled", false)
        private set(v) { prefs().edit().putBoolean("enrolled", v).commit() }
    /** After too many failures it leaves the job to a computer or phone, until one of them has started touch control. */
    @Volatile private var gaveUp = false
    val able get() = enrolled && !gaveUp
    private fun connected() = prefs().edit().putLong("connected", System.currentTimeMillis()).commit()

    @Synchronized fun start(c: Context) {
        app = c.applicationContext
        if (worker?.isAlive == true) return
        worker = Thread({ run() }, "opengm-care").apply { isDaemon = true; start() }
    }
    @Synchronized fun stop() { worker?.interrupt(); worker = null }

    private fun run() {
        var failures = 0
        try {
            Thread.sleep(5_000)  // after a restart, Wi-Fi and screen control need a moment
            while (true) {
                if (gaveUp && TouchClient.ready()) { gaveUp = false; failures = 0 }
                val job = if (!gaveUp && WirelessDebugging.available(app) && SpeedianceAccessibilityService.instance != null) next() else null
                if (job != null) {
                    val problem = attempt(job)
                    if (problem == null) failures = 0 else if (problem != BUSY) failures++
                }
                val pause = CarePlan.wait(failures)
                if (pause == null) gaveUp = true
                Thread.sleep(pause ?: 60_000)
            }
        } catch (_: InterruptedException) {}
    }

    private fun next(): CarePlan.Job? = CarePlan.job(TouchClient.ready(), SpeedianceAccessibilityService.instance?.canTouch() == true, enrolled,
        System.currentTimeMillis() - prefs().getLong("connected", 0), HelperState.toJson().opt("weight_on") as? Boolean)

    const val BUSY = "Another device is setting up this Gym Monster."

    /** Null when it worked, otherwise what went wrong. Also used by the "start touch control" request from a paired device. */
    @Synchronized fun attempt(job: CarePlan.Job): String? {
        // It may have waited here while someone else did the same job.
        if (job == CarePlan.Job.TOUCH && TouchClient.ready() || job == CarePlan.Job.ENROL && enrolled) return null
        when (WirelessDebugging.claim(app)) {
            WirelessDebugging.Claim.OPEN -> {}
            WirelessDebugging.Claim.BUSY -> return said(job, BUSY)
            WirelessDebugging.Claim.NOT_ALLOWED -> return said(job, "Install the helper from Open GM once, so it may do this.")
            WirelessDebugging.Claim.REFUSED -> return said(job, "Android did not let the helper open Wireless debugging.")
        }
        var later = false
        note = try {
            when (job) {
                CarePlan.Job.ENROL -> { enrol(); connect { } }
                CarePlan.Job.TOUCH -> connect { c ->
                    val r = c.shell(HelperShell.START_TOUCH)
                    if (!r.ok) throw IllegalStateException("Touch control did not start. ${r.out}")
                    if ((1..12).none { SystemClock.sleep(500); TouchClient.ready() }) throw IllegalStateException("Touch control did not start.")
                }
                CarePlan.Job.KEEP -> connect { }
            }
            null
        } catch (e: NotPairedException) { enrolled = false; "Connect Open GM on a computer or Android phone once more."
        } catch (e: Later) { later = true; null
        } catch (e: InterruptedException) { throw e
        } catch (e: Exception) { e.message ?: e.javaClass.simpleName
        } finally { WirelessDebugging.release(app) }
        return said(job, if (later) BUSY else note)
    }
    private fun said(job: CarePlan.Job, problem: String?): String? {
        if (problem != BUSY) note = problem
        android.util.Log.i("OpenGMCare", "$job: ${problem ?: "done"}")
        return problem
    }

    private fun mine(host: String) = runCatching {
        NetworkInterface.getNetworkInterfaces().toList().any { n -> n.inetAddresses.toList().any { it.hostAddress == host } }
    }.getOrDefault(false)

    /** Not a failure: a person is pairing something with this machine right now. */
    private class Later : Exception()

    /** Has the shell part ask Android to accept a new device under a random name and password, and answers as that device. */
    private fun enrol() {
        val random = SecureRandom()
        fun word(n: Int) = String(CharArray(n) { LETTERS[random.nextInt(LETTERS.length)] })
        val name = "opengm-" + word(10)
        val password = word(24)
        DebugDoor.Finder(app, DebugDoor.PAIR).use { finder ->
            // Android's system process can crash when a second pairing starts while a box with a code is still open.
            if (finder.until(4_000) { f -> f.takeIf { mine(it.host) } } != null) throw Later()
            if (!TouchClient.say("pair $name $password")) throw IllegalStateException("Android did not start pairing.")
            try {
                finder.until(20_000) { f ->
                    if (f.name != name) null else { AdbPairing.pair("127.0.0.1", f.port, password, DebugDoor.key(KEY)); true }
                } ?: throw IllegalStateException("Android did not announce pairing.")
            } finally { TouchClient.say("unpair") }
        }
        enrolled = true
    }

    private fun connect(use: (AdbConnection) -> Unit) {
        var refused: NotPairedException? = null
        val c = DebugDoor.Finder(app, DebugDoor.CONNECT).use { finder ->
            finder.until(25_000) { f ->
                if (!mine(f.host)) null
                else try { AdbConnection("127.0.0.1", f.port, DebugDoor.key(KEY), 6_000) } catch (e: NotPairedException) { refused = e; throw e } catch (e: java.io.IOException) { null }
            }
        } ?: throw refused ?: IllegalStateException("Wireless debugging did not open. If this machine asks about debugging on this network, choose Always allow.")
        c.use(use)
        connected()
    }

    private const val LETTERS = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
}
