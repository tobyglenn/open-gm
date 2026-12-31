package com.opengm.voice

import android.content.Context
import android.os.Build
import android.util.Base64
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.security.SecureRandom
import java.util.zip.ZipInputStream

/**
 * Open Manager running inside this app, for a phone with no computer around. It opens no network port: each request goes
 * straight to it. The Speediance session it keeps is locked with a key from the Android Keystore.
 */
object PhoneHub {
    private const val BUNDLE = "hub.zip"
    private var running = false
    @Volatile private var fits: Boolean? = null

    /** Google Play builds and 32-bit phones may not have it. */
    fun available(c: Context): Boolean = fits ?: ("arm64-v8a" in Build.SUPPORTED_64_BIT_ABIS &&
        runCatching { c.assets.open(BUNDLE).close() }.isSuccess).also { fits = it }

    /** One request. The first takes a moment longer, while the Hub starts. Never on the main thread. */
    fun send(c: Context, method: String, path: String, body: JSONObject?, revision: String): Pair<Int, String> {
        start(c.applicationContext)
        val status = IntArray(1)
        val answer = String(call0(method.toByteArray(), path.toByteArray(), body?.toString()?.toByteArray(), revision.toByteArray(), status))
        if (status[0] == 0) throw IOException("The Hub on this phone had a problem. Close the app and open it again.")
        return status[0] to answer
    }

    @Synchronized private fun start(c: Context) {
        if (running) return
        try {
            val home = unpack(c)
            // In this order, because each needs the ones before it.
            for (lib in listOf("crypto_python", "ssl_python", "sqlite3_python", "python3.14", "opengmhub")) System.load(File(home, "lib/lib$lib.so").path)
            val data = File(c.filesDir, "hub").apply { mkdirs() }
            start0(File(home, "python").path.toByteArray(), File(home, "hub").path.toByteArray(), data.path.toByteArray(), key(c).toByteArray())?.let { throw IOException(String(it)) }
            running = true
        } catch (e: Throwable) {   // a library that does not load is an Error, not an Exception
            throw IOException("The Hub on this phone could not start. ${e.message.orEmpty()}".trim())
        }
    }

    /** Python reads real files, so the bundle is opened out once for each version of the app. */
    private fun unpack(c: Context): File {
        val version = c.packageManager.getPackageInfo(c.packageName, 0).lastUpdateTime
        val parent = File(c.noBackupFilesDir, "hub-program")
        val home = File(parent, version.toString())
        if (home.isDirectory) return home
        parent.deleteRecursively()
        val temp = File(parent, "new").apply { mkdirs() }
        val root = temp.canonicalPath + File.separator
        ZipInputStream(c.assets.open(BUNDLE).buffered(1 shl 16)).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                val to = File(temp, entry.name)
                if (!to.canonicalPath.startsWith(root)) throw IOException("The app’s files are damaged. Install it again.")
                if (entry.isDirectory) { to.mkdirs(); continue }
                to.parentFile?.mkdirs()
                to.outputStream().use { zip.copyTo(it) }
                if (to.name.endsWith(".so")) to.setReadOnly()   // Android refuses to run code that could still be changed
            }
        }
        if (!temp.renameTo(home)) throw IOException("There is not enough space for the Hub on this phone.")
        return home
    }

    private fun key(c: Context): String {
        val store = PairingStore(c, "opengm_hub_secure")
        runCatching { store.load() }.getOrNull()?.takeIf { it.length >= 32 }?.let { return it }
        val made = Base64.encodeToString(ByteArray(32).also { SecureRandom().nextBytes(it) }, Base64.NO_WRAP or Base64.URL_SAFE)
        store.save(made)
        return made
    }

    @JvmStatic private external fun start0(home: ByteArray, code: ByteArray, data: ByteArray, key: ByteArray): ByteArray?
    @JvmStatic private external fun call0(method: ByteArray, path: ByteArray, body: ByteArray?, revision: ByteArray, status: IntArray): ByteArray
}
