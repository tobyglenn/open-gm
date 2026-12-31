import com.opengm.voice.*
import org.json.JSONObject
import java.net.SocketTimeoutException

/** Plain JVM checks for the wire format and release-safety invariants. */
private object BluetoothOff : Transport {
    override val name = "Bluetooth"
    override fun available() = false
    override fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int, current: () -> Boolean): JSONObject = throw java.io.IOException("off")
}

fun runTransportTests(): Int {
    var failed = 0
    var count = 0
    fun test(ok: Boolean, label: String) {
        count++
        if (!ok) { failed++; println("FAIL $label") }
    }

    val pin = "a".repeat(64)
    val proofHash = "1".repeat(64)
    val descriptor = JSONObject().put("pin", pin).put("port", 8766).put("version", 1)
        .put("proof", "63d1508ec61a982a84219c54c1bdc74d5c37b256eaaa6c5c03fa7ef9b7d1444c")
    test(SecureTransport.verifyHelper(descriptor, 8765, "sample-helper") == pin, "helper descriptor")
    for ((key, value) in listOf("pin" to pin.uppercase(), "pin" to "f".repeat(64), "proof" to proofHash,
        "version" to 2, "version" to "1", "port" to "8766", "port" to 8765, "port" to 8766.5)) {
        test(runCatching {
            SecureTransport.verifyHelper(JSONObject(descriptor.toString()).put(key, value), 8765, "sample-helper")
        }.isFailure, "malformed helper $key")
    }
    test(runCatching { SecureTransport.verifyHelper(descriptor, 8765, "other-token") }.isFailure, "invalid helper key")
    test(SecureTransport.approvalCode(pin, "approval", proofHash) == "082E E983", "Mac pairing code")
    test(trustedAdvertisement("2", "192.168.2.10", 8855, pin), "secure manager announcement")
    test(!trustedAdvertisement("1", "192.168.2.10", 8855, pin), "legacy manager announcement")
    test(!trustedAdvertisement("2", "127.0.0.1", 8855, pin), "loopback advertisement")
    test(!trustedAdvertisement("2", "192.168.2.10", 0, pin), "invalid port")
    test(!trustedAdvertisement("2", "192.168.2.10", 8855, ""), "missing pin")
    val base = "https://192.168.2.10:8855"
    val wrapped = "opengm1.$pin.sample.manager"
    val fresh = Pairing.manual(Pairing(), "", 8765, "", base, wrapped)
    test(fresh.problem() == null && fresh.managerPin == pin && fresh.managerToken == "sample.manager", "unwrapped manual token")
    val saved = Pairing.from(fresh.json())
    val edit = Pairing.manual(saved, "", 8765, "", base, "")
    test(edit.managerPin == pin && edit.managerToken == fresh.managerToken, "pin persists after edit")
    test(Pairing.manual(saved, "", 8765, "", "https://other.example", "").problem() != null, "cannot reuse token with new host")
    test(Pairing.manual(saved, "", 8765, "", "https://other.example", wrapped).problem() != null, "cannot move paired token")
    test(Pairing.manual(saved, "", 8765, "", base, "opengm1.bad.value").problem() != null, "bad wrapped token")
    test(Pairing.from(fresh.json().put("manager_url", "http://192.168.2.10:8855")).problem() != null, "legacy saved URL")
    val nearby = Pairing.nearby(JSONObject().put("manager_token", "sample.manager"), "192.168.2.10", 8855, pin, "Mac")
    test(!nearby.hasHelper && nearby.problem() == null && nearby.managerPin == pin && nearby.managerUrl == base, "nearby manager-only")
    test(runCatching {
        Pairing.nearby(JSONObject().put("manager_token", wrapped), "192.168.2.10", 8855, proofHash, "Mac")
    }.isFailure, "claim cannot substitute manager certificate")
    test(Pairing("10.0.0.4", 65535, "sample").problem() != null, "next TLS port must exist")
    val original = Pairing.from(JSONObject().put("helper_host", "127.0.0.1").put("helper_token", "fixture"))
    test(original.helperEncrypted && original.helperPort == 8765 && Pairing().helperEncrypted, "a new pairing is encrypted")
    test(Pairing.from(JSONObject().put("helper_host", "127.0.0.1").put("helper_token", "fixture").put("helper_encrypted", false)).helperEncrypted,
        "a pairing saved under the old default, or sent by a computer, becomes encrypted")
    val secure = Pairing.from(original.withEncryption(true).json())
    test(secure.helperEncrypted && secure.json().getBoolean("helper_encrypted"), "encrypted pairing survives a round trip")
    test(!Pairing.from(secure.withEncryption(false).json()).helperEncrypted, "explicit original mode persists")
    test(Pairing.manual(secure, "127.0.0.1", 8765, "", "", "").helperEncrypted, "editing a pairing preserves mode")
    test(Pairing.nearby(JSONObject().put("manager_token", "fixture").put("helper_encrypted", true),
        "192.168.2.10", 8855, pin, "Mac").helperEncrypted, "nearby handoff carries mode")
    test(runCatching { Pairing.from(secure.json().put("helper_encrypted", "true")) }.isFailure,
        "malformed encryption flag never downgrades")
    test(runCatching { Pairing.from(secure.json().put("original_wifi", "true")) }.isFailure, "malformed original choice is refused")
    // A helper too old for encryption, with Original Wi-Fi chosen: controls work, and notes are not sent at all.
    val lines = java.util.Collections.synchronizedList(mutableListOf<String>())
    java.net.ServerSocket(0, 5, java.net.InetAddress.getByName("127.0.0.1")).use { listener ->
        Thread {
            while (!listener.isClosed) runCatching {
                listener.accept().use { s ->
                    val reader = s.getInputStream().bufferedReader()
                    lines.add(reader.readLine().orEmpty())
                    var size = 0
                    while (true) { val l = reader.readLine() ?: break; if (l.isEmpty()) break
                        if (l.startsWith("Content-Length", true)) size = l.substringAfter(':').trim().toInt() }
                    repeat(size) { reader.read() }
                    val ok = "/opengm-tls" !in lines.last()
                    val body = "{\"ok\":$ok}"
                    s.getOutputStream().write("HTTP/1.1 ${if (ok) 200 else 404} x\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n$body".toByteArray())
                }
            }
        }.apply { isDaemon = true }.start()
        val link = LinkRouter(WifiTransport(Pairing("127.0.0.1", listener.localPort, "fixture-code", helperEncrypted = false)), BluetoothOff, DemoTransport())
        test(link.command("add_weight").optBoolean("ok") && link.active == "Wi-Fi", "Original Wi-Fi still carries controls")
        val refused = listOf("/notes", "/exercise-context").all { runCatching { link.sendPersonal(it, JSONObject().put("notes", "private")) }.isFailure }
        test(refused && lines.none { "/notes" in it || "/exercise-context" in it } && lines.count { "/opengm-tls" in it } == 2,
            "notes never travel unencrypted, even with Original Wi-Fi")
        test(link.active == "Wi-Fi", "refused notes do not disturb the control link")
    }
    val originalHelper = SecureTransport.Helper("127.0.0.1", 8765, "fixture", false)
    for (path in listOf("/state", "/command", "/notes", "/exercise-context", "/overlays", "/audio.pcm", "/mirror.mjpeg")) {
        val conn = originalHelper.open(path, 1000) { true }
        test(conn.url.toString() == "http://127.0.0.1:8765$path" && conn.getRequestProperty("X-GM-Token") == "fixture" &&
            conn.getRequestProperty("Authorization") == null && !conn.instanceFollowRedirects, "original helper $path")
        originalHelper.release(conn)
    }
    originalHelper.close()
    test(runCatching { originalHelper.open("/state", 1000) { true } }.isFailure, "old mode cannot open another connection")
    test(runCatching { SecureTransport.Helper("example.com", 8765, "sample", false).open("/state", 1000) { true } }.isFailure,
        "original mode is local only")
    val fixture = JSONObject("""{"draft_id":"fixture01","name":"Workout","unit":"lbs","summary":"Ready","warnings":["Check weights"],
        "exercises":[{"preset_id":-1,"name":"Custom row","sets":[{"reps":8,"weight":17.5,"unit":"reps","rest":30},
        {"reps":45,"weight":10,"unit":"sec","rest":20}]}]}""")
    val draft = WorkoutDraft.parse(fixture)
    val rows = draft.exercises.single().second
    test(draft.id == "fixture01" && draft.warnings == listOf("Check weights") && rows.size == 2 &&
        rows.first().contains("8 reps  ·  17.5 lbs  ·  30 s rest") && rows.last().contains("45 sec"), "custom set preview")
    for ((key, value) in listOf("unit" to "lb", "weight" to -1, "reps" to 0, "rest" to "bad")) {
        val invalid = JSONObject(fixture.toString())
        invalid.getJSONArray("exercises").getJSONObject(0).getJSONArray("sets").getJSONObject(0).put(key, value)
        test(runCatching { WorkoutDraft.parse(invalid) }.isFailure, "invalid $key blocks saving")
    }
    test(runCatching { WorkoutDraft.parse(fixture.put("draft_id", "")) }.isFailure, "missing draft id blocks saving")
    var backupWrites = 0
    fun fake(timeout: Boolean) = object : Transport {
        override val name = "fixture"
        override fun available() = true
        override fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int, current: () -> Boolean): JSONObject {
            if (timeout) throw SocketTimeoutException("No answer")
            if (method != "GET") backupWrites++
            return JSONObject().put("test", true)
        }
    }
    val router = LinkRouter(fake(true), fake(false), DemoTransport())
    test(runCatching { router.command("add_weight") }.isFailure && backupWrites == 0, "no replay on timeout")
    test(router.state().optBoolean("test"), "read-only fallback remains available")
    println("transport and workout preview: ${count - failed}/$count passed")
    return failed
}
