import com.opengm.adb.*
import java.io.File
import java.security.KeyStore
import java.security.PrivateKey
import java.security.cert.X509Certificate

private fun check(ok: Boolean, what: String) { if (!ok) { System.err.println("FAILED: $what"); kotlin.system.exitProcess(1) }; println("ok: $what") }
private fun load(p12: String) = KeyStore.getInstance("PKCS12").run {
    File(p12).inputStream().use { load(it, "opengm".toCharArray()) }
    AdbKey(getKey("adb", "opengm".toCharArray()) as PrivateKey, getCertificate("adb") as X509Certificate, "opengm-test")
}

/** Against a real Android: AdbLiveTest key.p12 pair PORT CODE | connect PORT [APK] | stranger PORT */
fun main(a: Array<String>) {
    val key = load(a[0])
    val port = a[2].toInt()
    when (a[1]) {
        "pair" -> { AdbPairing.pair("127.0.0.1", port, a[3], key); println("ok: paired") }
        "wrong" -> check(runCatching { AdbPairing.pair("127.0.0.1", port, a[3], key) }.exceptionOrNull() is WrongCodeException, "a wrong code is refused as such")
        "stranger" -> check(runCatching { AdbConnection("127.0.0.1", port, key).close() }.exceptionOrNull().also { println(it) } is NotPairedException, "an unpaired key is refused")
        "connect" -> AdbConnection("127.0.0.1", port, key).use { c ->
            println(c.banner.take(80))
            check(c.shell("id -u").let { it.ok && it.out == "2000" }, "commands run as the shell user")
            check(c.shell("echo no >&2; exit 7").let { it.code == 7 && it.out == "no" }, "exit code and error text")
            check(c.shell("seq 1 60000").out.lines().size == 60000, "long output arrives whole")
            check(c.shell("true").let { it.ok && it.out == "" }, "a command without output")
            if (a.size > 3) File(a[3]).let { f ->
                val r = f.inputStream().use { c.install(it, f.length()) }
                check(r.ok, "install: ${r.out}")
                check(!c.install("not an app".byteInputStream(), 10).ok, "a broken file does not install")
                check(c.shell("pm list packages com.opengm.helper").out.contains("com.opengm.helper"), "the helper is there")
            }
        }
    }
}
