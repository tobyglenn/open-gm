import com.opengm.voice.*
import org.json.JSONObject
import java.io.File
import java.net.InetSocketAddress
import com.sun.net.httpserver.HttpServer
import java.util.zip.ZipFile

fun runPolicyTests(repo: File, work: File): Int {
    var failures = 0
    var checks = 0
    fun test(ok: Boolean, name: String) {
        checks++
        if (!ok) { failures++; println("FAIL $name") }
    }
    for (url in listOf("https://manager.example/opengm", "https://192.168.1.2:5001", "https://10.0.2.2:5678/manager",
        "https://172.16.0.1", "https://[fd00::1]:5001", "https://localhost:5001", "https://gym.local", "https://gym.home.arpa")) {
        test(AddressPolicy.valid(url), "allowed destination $url")
    }
    for (url in listOf("http://127.0.0.1:5001", "http://192.168.1.2:5001", "http://example.org", "ftp://localhost", "https://key@manager.example", "https://host/a?token=bad",
        "http://192.168.0.1.attacker.example", "http://192.168.1.300", "http://172.32.1.1", "http://10.0.0.1:0",
        "http://0x7f000001", "http://010.0.0.1", "192.168.0.1", "https://host/#fragment",
        "https://host/../unsafe", "https://host/%2f", "http://[2001:db8::1]", "http://[fc::1]")) {
        test(!AddressPolicy.valid(url), "refused destination $url")
    }
    test(AddressPolicy.request("https://manager.example/opengm/api/v1/calendar?month=2026-12"), "calendar query")
    test(!AddressPolicy.request("https://manager.example/api/v1/calendar?month=2026-13"), "reject invalid calendar date")
    for (path in listOf("history/analytics?weeks=12", "library?limit=2000&hidden=1", "exercises/prefs?notes_only=1", "community?kind=all&sort=new&q=leg%20day"))
        test(AddressPolicy.request("https://192.168.1.5:5002/api/v1/$path"), "a page's own filter: $path")
    for (bad in listOf("https://192.168.1.5/api/v1/x?token=abc", "https://192.168.1.5/api/v1/x?a=1&token=abc", "https://192.168.1.5/x?a=1", "http://192.168.1.5/api/v1/x?a=1", "https://192.168.1.5/api/v1/x?a=1#b", "https://192.168.1.5/api/v1/x?a=//evil"))
        test(!AddressPolicy.request(bad), "refused $bad")
    test(!AddressPolicy.request("https://manager.example/api/v1/calendar?month=2026-12&extra=1"), "reject extra manager parameters")
    val today = java.time.LocalDate.of(2028, 3, 1)
    val february = DemoData.month(java.time.YearMonth.of(2028, 2), today).getJSONObject("days")
    test(february.has("2028-02-29") && !february.has("2028-03-01"), "calendar month and leap day")
    val session = DemoData.detail("sample0", today)
    test(session.getInt("volume") == 2400 && session.getJSONArray("exercises").length() == 2, "demo session detail")
    val savedWorkouts = DemoData.workouts().getJSONArray("workouts")
    test(savedWorkouts.length() == 3 && (0 until savedWorkouts.length()).all {
        val workout = savedWorkouts.getJSONObject(it)
        val detail = DemoData.detail(workout.getString("code"), today)
        detail.getString("title") == workout.getString("name") && detail.getJSONArray("exercises").length() == 2
    }, "saved workouts open their own exercises")
    val p = Pairing.from(JSONObject().put("host", "192.168.1.12").put("helper_host", "192.168.1.8")
        .put("helper_port", 8765).put("helper_token", "demo-only").put("manager_port", 5021).put("manager_token", "example")
        .put("manager_pin", "1".repeat(64)))
    test(p.problem() == null && p.managerUrl == "https://192.168.1.12:5021", "Mac handoff and dynamic port")
    val saved = Pairing.from(p.json())
    test(saved.managerUrl == p.managerUrl && saved.helperHost == p.helperHost && saved.managerToken == p.managerToken, "pairing round trip")
    test(Pairing(helperToken = "bluetooth-only").problem() == null, "Bluetooth-only pairing")
    test(Pairing(managerUrl = "https://manager.example", managerToken = "demo-only").problem() == null, "manager-only pairing")
    test(Pairing(helperHost = "192.168.1.2", helperToken = "token\r\nbad").problem() != null, "invalid pairing code")
    test(Pairing(managerUrl = "https://manager.example").problem() != null, "missing API token")

    val link = Shortcut.parse("opengm://action/turn_on", null, null) as? Shortcut.Actions
    test(link?.list?.singleOrNull()?.action == "turn_on", "shortcut resolves to action for review")
    test(Shortcut.parse("opengm://say?command=add%205%20pounds", null, null) == Shortcut.Speech("add 5 pounds"), "spoken shortcut")
    test(Shortcut.parse(null, null, "listen") is Shortcut.Listen, "Assistant listen feature")
    for (bad in listOf("bad://action/turn_on", "opengm:opaque", "opengm://action/turn_on/turn_off", "opengm://say?command=s%0Atop",
        "opengm://action/other", "opengm://say?command=turn%20on&command=turn%20off", "opengm://user@action/listen")) {
        test(Shortcut.parse(bad, null, null) == null, "unsafe shortcut $bad")
    }
    val parser = CommandParser(JSONObject(File(repo, "contracts/voice-commands.json").readText()))
    test(!parser.parse("Fred turn on", wakeWordEnabled = true, wakeWord = "river").matched, "custom wake word supersedes default")
    test(parser.parse("hey river turn on", wakeWordEnabled = true, wakeWord = "river").matched, "custom wake word recognized")
    test(parser.parse("stop", customPhrases = mapOf("stop" to "turn on")).actions.singleOrNull()?.action == "turn_off", "stop remains reserved")
    test(!parser.parse("add " + "9".repeat(400) + " pounds").matched, "invalid amount")

    val off = JSONObject().put("weight_on", false).put("controller_ready", true)
    val previous = JSONObject().put("ok", true).put("confirmed", true)
    test(activationProblem(off, null, 10) == null, "fresh off reading")
    test(!canActivate(JSONObject(off.toString()).put("timestamp_ms", 10900L).put("observed_at_ms", 2990L)), "stale reading")
    test(!canActivate(JSONObject(off.toString()).put("observed_at_ms", JSONObject.NULL)), "unavailable screen")
    test(canActivate(JSONObject(off.toString()).put("timestamp_ms", 10900L).put("observed_at_ms", 10899L)), "verified recent reading")
    test(activationProblem(off, previous, 5001) != null, "expired command")
    test(activationProblem(JSONObject(), previous, 200) != null, "unknown resistance")
    test(!canActivate(null) && !canActivate(JSONObject().put("weight_on", true)), "never activate without positive evidence")
    test(!canActivate(JSONObject().put("weight_on", false).put("controller_ready", false)), "controller off")
    test(!canContinueChain(previous.put("reason", "nearest")) && activationProblem(off, previous, 100) != null, "nearest weight stops chain")
    test(!canContinueChain(previous.put("reason", "pressed").put("confirmed", JSONObject.NULL)), "unconfirmed stops chain")

    val demo = DemoTransport()
    val router = LinkRouter(demo, demo, demo).apply { demoMode = true }
    router.command("turn_on")
    test(!router.command("add_weight").optBoolean("ok"), "demo mirrors resistance lock")
    router.command("turn_off")
    router.request("PUT", "/overlays", JSONObject().put("stats_bar", false))
    test(!router.request("GET", "/overlays").optBoolean("stats_bar", true), "demo overlay settings persist")
    router.close()
    test(runCatching { router.command("turn_on") }.isFailure, "closed route refuses commands")
    test(DemoData.dashboard().getJSONObject("today").getInt("volume") == 2400 && DemoData.health().getJSONObject("readiness").getInt("score") == 82, "local demo data")
    test(DemoData.coach("I missed a workout").contains("missed"), "local sample reply")

    val debug = FieldDebugRecorder(File(work, "debug"))
    test(debug.addClip(FloatArray(80)) == null, "no recording before opt-in")
    debug.start()
    debug.addClip(FloatArray(80))
    debug.discard()
    test(!debug.isRecording && !debug.hasExports(), "discard leaves no recording")
    debug.start()
    val archive = debug.stopAndExportZip(JSONObject().put("app_version", "test"))!!
    ZipFile(archive).use { zip ->
        test(JSONObject(zip.getInputStream(zip.getEntry("manifest.json")).reader().readText()).getString("app_version") == "test", "current debug version")
    }
    debug.deleteExports()
    test(!debug.hasExports() && !archive.exists(), "delete exports")

    var redirected = false
    val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    server.createContext("/original") { request ->
        request.responseHeaders.set("Location", "/other")
        request.sendResponseHeaders(302, -1)
        request.close()
    }
    server.createContext("/other") { request ->
        redirected = true
        request.sendResponseHeaders(200, -1)
        request.close()
    }
    server.start()
    try {
        val url = "http://127.0.0.1:${server.address.port}/original"
        test(runCatching { managerCall("GET", url, null, "demo-only", "") }.isFailure && !redirected, "no token forwarding to redirects")
        test(runCatching { managerCall("POST", url, JSONObject(), "demo-only", "") { false } }.isFailure, "cancelled manager write")
        val wifi = WifiTransport(Pairing("127.0.0.1", server.address.port, "demo-only"))
        test(runCatching { wifi.request("GET", "/original", null, 1000) }.isFailure && !redirected, "no helper redirect")
    } finally { server.stop(0) }
    // As Google's speech service sent it on a Motorola Razr: the sentence in parts, then an empty final result.
    val spoken = SpokenText()
    listOf("Add", "Add five", "Add five pound", " Add five pounds").forEach { spoken.partial(listOf(it)) }
    test(spoken.finished(null) == listOf("Add five pounds"), "last partial when the final result is empty")
    test(spoken.finished(null).isEmpty(), "a partial counts once")
    spoken.partial(listOf("Turn the weight on"))
    test(spoken.finished(listOf("turn the weight off", "")) == listOf("turn the weight off"), "a real final result wins")
    spoken.partial(listOf("Turn the weight on")); spoken.reset()
    test(spoken.finished(emptyList()).isEmpty(), "nothing is kept after an error")
    spoken.partial(listOf("Add five")); spoken.partial(listOf(" ")); spoken.partial(null)
    test(spoken.finished(listOf(null)) == listOf("Add five"), "blank partials do not erase the words")

    println("safety, pairing and privacy: ${checks - failures}/$checks passed")
    return failures
}
