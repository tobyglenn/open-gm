import com.opengm.voice.HelperReading
import org.json.JSONObject

/** When the phone may update the helper: never while the weight is on or not known. */
fun runHelperReading(): Int {
    var checks = 0; var failures = 0
    fun test(ok: Boolean, name: String) { checks++; if (!ok) { failures++; println("FAIL helper reading: $name") } }
    fun reading(state: String, version: String = "1.4.8") = HelperReading(
        JSONObject("""{"version":"$version","capabilities":{"accessibility":true,"touch":false,"remote_care":true,"self_care":true}}"""), JSONObject(state))
    test(reading("""{"weight_on":false,"page":"lift"}""").safeToUpdate, "weight known to be off")
    test(!reading("""{"weight_on":true,"page":"home"}""").safeToUpdate, "never with the weight on")
    test(!reading("""{"weight_on":null,"page":"lift"}""").safeToUpdate, "not known is not off")
    test(!reading("{}").safeToUpdate, "nothing known")
    test(reading("""{"weight_on":null,"page":"home"}""").safeToUpdate, "the home page has no weight")
    test(reading("{}").olderThan("1.4.10") && !reading("{}").olderThan("1.4.8") && !reading("{}").olderThan("1.4.7"), "only a newer helper is an update")
    test(!reading("{}").olderThan(null) && !reading("{}", "").olderThan("1.4.9"), "nothing to compare")
    test(HelperReading.compare("1.5", "1.5.0") == 0 && HelperReading.compare("2.0", "1.9.9") > 0, "version order")
    reading("{}").let { test(it.screenControl && !it.touch && !it.bluetooth && it.canOpen && it.selfCare, "abilities") }
    println("helper reading: ${checks - failures}/$checks passed")
    return failures
}
