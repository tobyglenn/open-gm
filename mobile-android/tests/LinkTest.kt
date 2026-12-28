import com.opengm.voice.*
import org.json.JSONObject
import java.io.IOException

private class FakeLink(override val name: String) : Transport {
    var up = true
    var loseReply = false
    var usable = true
    val ran = ArrayList<String>()
    override fun available() = usable
    override fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int, current: () -> Boolean): JSONObject {
        if (!up) throw IOException("$name down")
        ran += body?.optString("command_id").orEmpty()
        if (loseReply) throw IOException("$name reply lost")
        return JSONObject().put("ok", true).put("via", name)
    }
}

fun runLinks(): Int {
    var failures = 0
    fun check(ok: Boolean, what: String) { if (!ok) { failures++; println("FAIL $what") } }
    val wifi = FakeLink("Wi-Fi")
    val ble = FakeLink("Bluetooth")
    val r = LinkRouter(wifi, ble, DemoTransport())
    fun via() = r.command("turn_on").optString("via")
    check(via() == "Wi-Fi", "hybrid starts on Wi-Fi")
    wifi.up = false
    check(via() == "Bluetooth" && r.active == "Bluetooth", "falls back to Bluetooth")
    wifi.up = true
    check(via() == "Bluetooth", "stays on the working link")
    ble.up = false
    check(via() == "Wi-Fi", "and back when Bluetooth drops")
    r.mode = "bluetooth"
    check(via() == "Wi-Fi", "Bluetooth mode has a Wi-Fi backup")
    ble.up = true
    check(via() == "Bluetooth", "Bluetooth mode prefers Bluetooth")
    ble.loseReply = true
    ble.ran.clear(); wifi.ran.clear()
    check(via() == "Wi-Fi" && ble.ran.last() == wifi.ran.last() && ble.ran.last().isNotEmpty(), "a retry keeps the same command id")
    ble.usable = false; wifi.up = false
    check(runCatching { r.command("turn_on") }.isFailure && r.active == null, "both down is an error")
    r.mode = "wifi"; ble.usable = true; ble.loseReply = false
    check(runCatching { r.command("turn_on") }.isFailure, "Wi-Fi only never uses Bluetooth")

    r.demoMode = true
    fun w() = r.state().optDouble("weight_value")
    r.command("set_weight", mapOf("weight" to 40, "unit" to "lbs"))
    r.command("add_weight", mapOf("delta" to 10, "unit" to "lbs"))
    check(w() == 50.0, "demo weight ${w()}")
    check(!r.command("set_extra_weight", mapOf("weight" to 5)).optBoolean("ok"), "demo refuses extra weight in standard mode")
    r.command("add_band", mapOf("bands" to listOf("yellow", "blue")))
    check(r.state().getJSONArray("pilates_bands").length() == 2, "demo bands")
    println("links: ${if (failures == 0) "passed" else "$failures failures"}")
    return failures
}
