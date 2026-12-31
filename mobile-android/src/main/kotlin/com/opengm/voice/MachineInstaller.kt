package com.opengm.voice

import android.content.Context
import com.opengm.adb.AdbConnection
import com.opengm.adb.AdbPairing
import com.opengm.adb.DebugDoor
import com.opengm.adb.HelperShell
import com.opengm.adb.NotPairedException
import java.io.File
import java.io.IOException
import java.net.NetworkInterface
import java.security.SecureRandom

/** Pairs this phone with a Gym Monster and puts Open GM Helper on it, as the Mac app does, without a computer. Call it off the main thread. */
class MachineInstaller(private val app: Context) {
    class Packed(val version: String, val build: Long)
    class Machine(val host: String, val port: Int, val name: String, val helper: Boolean)

    private val key by lazy { DebugDoor.key("opengm-phone") }

    /** The helper that came with this app, or null in a build without one. */
    fun packedHelper(): Packed? = runCatching {
        @Suppress("DEPRECATION") app.packageManager.getPackageArchiveInfo(apk().path, 0)?.takeIf { it.packageName == HelperShell.PACKAGE }?.let { Packed(it.versionName.orEmpty(), it.versionCode.toLong()) }
    }.getOrNull()

    private fun apk(): File {
        val f = File(app.cacheDir, "helper-${app.packageManager.getPackageInfo(app.packageName, 0).lastUpdateTime}.apk")
        if (!f.exists()) {
            val part = File(app.cacheDir, f.name + ".part")
            app.assets.open("open-gm-helper.apk").use { i -> part.outputStream().use { i.copyTo(it) } }
            if (!part.renameTo(f)) throw IOException("Free some space on this phone and try again.")
        }
        return f
    }

    /** A box that was closed stays announced for a while, so every port in [ports] is tried until one is open. It is asked again as the list changes. */
    fun pair(host: String, ports: () -> List<Int>, code: String) {
        check(host)
        repeat(4) { turn ->
            if (turn > 0) Thread.sleep(1500)
            for (port in ports()) {
                try { return AdbPairing.pair(host, port, code, key) }
                catch (_: java.net.ConnectException) {}
                catch (_: java.net.SocketTimeoutException) { throw IOException("The Gym Monster did not answer. Leave the box with the code open.") }
            }
        }
        throw IOException("The code box has closed. Open it again and use the new code.")
    }

    private fun check(host: String) {
        if (!AddressPolicy.local(host)) throw IOException("Use the Gym Monster's own Wi-Fi address, such as 192.168.1.20.")
        val mine = NetworkInterface.getNetworkInterfaces().toList().any { n -> n.inetAddresses.toList().any { it.hostAddress == host } }
        if (mine) throw IOException("That is this phone. The code has to come from the Gym Monster.")
    }

    /** The connection port is announced separately and changes each time Wireless debugging opens. [typed] is used when it was entered by hand. */
    private fun open(host: String, typed: Int?, waitMs: Long = 20_000): Pair<AdbConnection, Int> {
        check(host)
        if (typed != null) return AdbConnection(host, typed, key) to typed
        var last: IOException? = null
        return DebugDoor.Finder(app, DebugDoor.CONNECT).use { finder ->
            finder.until(waitMs) { f ->
                if (f.host != host) null
                else try { AdbConnection(host, f.port, key, 6_000) to f.port } catch (e: NotPairedException) { throw e } catch (e: IOException) { last = e; null }
            }
        } ?: throw last ?: IOException("The Gym Monster did not announce its connection port. Enter the port from the Wireless debugging page by hand.")
    }

    fun find(host: String, typed: Int?): Machine = open(host, typed).let { (c, port) ->
        c.use {
            val name = it.shell("echo \$(getprop ro.product.manufacturer) \$(getprop ro.product.model), Android \$(getprop ro.build.version.release)")
            if (!name.ok) throw IOException("The Gym Monster connected but did not answer.")
            Machine(host, port, name.out, it.shell("pm list packages ${HelperShell.PACKAGE}").out.contains(HelperShell.PACKAGE))
        }
    }

    /** Installs or updates the helper, gives it what it needs, and opens it with [token] as its pairing code. */
    fun install(host: String, typed: Int?, token: String, step: (String) -> Unit) = open(host, typed).first.use { c ->
        val file = apk()
        var shown = -1
        val r = file.inputStream().use { i ->
            c.install(i, file.length()) { sent -> (sent * 100 / file.length()).toInt().let { if (it / 10 != shown) { shown = it / 10; step("Installing Open GM Helper… $it%") } } }
        }
        if (!r.ok) throw IOException(if (r.out.contains("UPDATE_INCOMPATIBLE") || r.out.contains("signatures do not match"))
            "The helper on the Gym Monster comes from someone else, so it was left alone. Update it from where you got it."
            else "The helper did not install. ${r.out.lines().last()}")
        step("Turning on screen control…")
        c.shell("appops set ${HelperShell.PACKAGE} SYSTEM_ALERT_WINDOW allow")
        c.shell("pm grant ${HelperShell.PACKAGE} android.permission.WRITE_SECURE_SETTINGS")
        val screen = c.shell(HelperShell.SCREEN_CONTROL).ok
        val open = c.shell("am start --activity-clear-top -n ${HelperShell.PACKAGE}/.SetupActivity --es pairing_token $token")
        if (!open.ok || open.out.contains("Error")) throw IOException("The helper installed but did not open. Open it on the Gym Monster, then try again.")
        step("Starting touch control…")
        c.shell(HelperShell.START_TOUCH)
        screen
    }

    fun startTouch(host: String, typed: Int?) = open(host, typed).first.use { c ->
        c.shell(HelperShell.START_TOUCH).let { if (!it.ok) throw IOException("Touch control did not start. ${it.out}") }
    }

    companion object {
        fun newCode(): String {
            val letters = "abcdefghijkmnpqrstuvwxyz23456789"
            val random = SecureRandom()
            return String(CharArray(16) { letters[random.nextInt(letters.length)] })
        }
    }
}
