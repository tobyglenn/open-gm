import com.opengm.voice.HelperReading
import org.json.JSONObject

/** When the phone may update the helper: never while the weight is on or not known. */
fun runHelperReading(): Int {
    var checks = 0; var failures = 0
    fun test(ok: Boolean, name: String) { checks++; if (!ok) { failures++; println("FAIL helper reading: $name") } }
    fun reading(state: String, version: String = "1.0.0", build: String = ""","build":33""") = HelperReading(
        JSONObject("""{"version":"$version"$build,"capabilities":{"accessibility":true,"touch":false,"remote_care":true,"self_care":true}}"""), JSONObject(state))
    test(reading("""{"weight_on":false,"page":"lift"}""").safeToUpdate, "weight known to be off")
    test(!reading("""{"weight_on":true,"page":"home"}""").safeToUpdate, "never with the weight on")
    test(!reading("""{"weight_on":null,"page":"lift"}""").safeToUpdate, "not known is not off")
    test(!reading("{}").safeToUpdate, "nothing known")
    test(reading("""{"weight_on":null,"page":"home"}""").safeToUpdate, "the home page has no weight")
    test(reading("{}").olderThan(34) && !reading("{}").olderThan(33) && !reading("{}").olderThan(32), "only a newer helper is an update")
    test(!reading("{}").olderThan(null) && !reading("{}", "").olderThan(34), "nothing to compare")
    test(reading("{}", "1.4.19", "").olderThan(32), "1.0.0 replaces the test versions numbered above it")
    reading("{}").let { test(it.screenControl && !it.touch && !it.bluetooth && it.canOpen && it.selfCare, "abilities") }
    println("helper reading: ${checks - failures}/$checks passed")
    return failures
}
