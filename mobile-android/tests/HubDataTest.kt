import com.opengm.voice.AddressPolicy
import com.opengm.voice.HubClient
import com.opengm.voice.HubDraft
import com.opengm.voice.HubError
import com.opengm.voice.J
import com.opengm.voice.WorkoutItem
import com.opengm.voice.setText
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.time.LocalDate

/** The Hub's pages: reading answers, the workout editor's rules and, when a sample Open Manager runs on [port], every request the pages make. */
fun runHubData(port: Int?): Int {
    var checks = 0; var failures = 0
    fun test(ok: Boolean, name: String) { checks++; if (!ok) { failures++; println("FAIL hub: $name") } }
    fun refused(name: String, block: () -> Unit) = test(runCatching(block).exceptionOrNull() is HubError, name)

    val j = J.parse("""{"a":null,"n":1240.0,"w":42.5,"list":[{"b":true},{"b":1}],"day":"2026-12-26T01:07","s":"12"}""")
    test(!j["a"].exists && j["a"].text == "" && !j["none"]["deeper"][3].exists && j["n"].text == "1240" && j["w"].text == "42.5", "missing values")
    test(j["list"].list.all { it["b"].bool } && j["day"].day == "Dec 26" && j["s"].int == 12 && j["w"].short.contains("42"), "values")
    test(!J.parse("nonsense").exists && !J.parse("").exists && J.typed("7,5") == 7.5 && J.typed("x") == null && J.typed("NaN") == null, "bad text")
    test(setText(J.parse("""[{"reps":10,"weight":40},{"side":"L","reps":12,"seconds":20},{"seconds":30}]""").list) == "10 × 40, L 12 in 20 s, 30 s", "sets in words")

    fun item(more: String = "") = WorkoutItem(J.parse("""{"exercise_id":"7","name":"Row","muscle":"Back","presets":[1,5,99],"coaches":[{"id":3,"name":"A"},{"id":4,"name":"B"}],"preferred_variant_id":4$more}"""))
    val row = item().apply { fillStart(false, 41.3) }
    test(row.sets.size == 3 && row.sets[0].weight == 41.5 && row.coach == 4L && row.presets == listOf(1, 5), "three sets at the suggested weight")
    row.use(5, false); test(row.sets.all { it.weight == 7.0 && it.reps == 6 && it.rest == 90 } && row.rules(false).reps == 2..8, "a goal brings its own sets")
    val side = item(""","one_side_at_a_time":true""").apply { fillStart(true, 500.0) }
    test(side.sets.size == 6 && side.sets[0].weight == 110.0 && side.setName(3) == "2 R", "one side at a time")
    side.addSet(); test(side.sets.size == 8, "adds a pair"); side.dropSet(3); test(side.sets.size == 6, "drops a pair")
    repeat(9) { side.dropSet(0) }; test(side.sets.size == 2, "keeps the last pair")
    test(item(""","goal":"sec"""").apply { fillStart(false, 0.0) }.sets.all { it.unit == "sec" && it.reps == 30 }, "timed sets")
    test(item(""","vita":true""").apply { fillStart(false, 60.0) }.sets[0].weight == 10.0, "levels stop at ten")
    test(WorkoutItem.convert(20.0, "kg", true) == 44.0 && WorkoutItem.convert(45.0, "lbs", false) == 20.5 && WorkoutItem.convert(20.0, "", true) == 20.0, "units")

    val facts = J.parse("""{"exercise_id":"7","name":"Row","one_side_at_a_time":true}""")
    fun restore(e: String, unit: String = "kg") = WorkoutItem.restored(J.parse(e), facts, unit, false)
    test(restore("""{"id":7,"sets":[{"reps":10,"weight":20}]}""").sets.size == 2 && restore("""{"id":7,"both_sides_listed":true,"sets":[{"reps":10,"weight":20}]}""").sets.size == 1, "both sides once")
    for ((name, e) in listOf("no reps" to """{"sets":[{"weight":20}]}""", "too heavy" to """{"sets":[{"reps":5,"weight":900}]}""", "half a rep" to """{"sets":[{"reps":5.5}]}""", "no sets" to "{}", "a bad preset" to """{"preset_id":"x","sets":[{"reps":5}]}"""))
        refused(name) { restore(e) }
    refused("other units") { restore("""{"sets":[{"reps":5}]}""", "stone") }
    val draft = HubDraft(null, "Pull", mutableListOf(item().apply { fillStart(false, 40.0) }))
    val file = HubDraft.read(draft.file("kg").toString())
    test(WorkoutItem.restored(file[0]["exercises"][0], facts, file[0]["unit"].text, false).sets.map { it.weight } == listOf(40.0, 40.0, 40.0), "a file opens as it was saved")
    refused("not a workout") { HubDraft.read("""{"name":"x"}""") }; refused("empty text") { HubDraft.read("") }
    val before = draft.print(); test(draft.print() == before, "an unchanged draft"); draft.items[0].sets[0].reps = 11; test(draft.print() != before, "a changed draft")

    var signedIn = "a"; val sent = mutableListOf<Pair<String, String>>(); var switched = 0
    val hub = HubClient { method, path, _, revision -> sent += "$method $path" to revision
        when { path.endsWith("/account") -> 200 to """{"connected":true,"unit":"kg","session_revision":"$signedIn"}"""; signedIn == "b" && revision == "a" -> 409 to """{"error":"changed"}"""; path.endsWith("/bad") -> 200 to "<html>"; else -> 200 to "{}" } }.apply { onSessionChange = { switched++ } }
    hub.api("food", "POST"); test(sent.map { it.first } == listOf("GET /api/v1/account", "POST /api/v1/food") && sent[1].second == "a", "a change names its account")
    signedIn = "b"; refused("another account") { hub.api("food", "POST") }; test(switched == 1 && hub["account"]["session_revision"].text == "b", "notices the new account")
    refused("a web page") { hub.api("bad") }
    val stuck = HubClient { _, path, _, _ -> 200 to if (path.endsWith("/account")) """{"connected":true,"unit":"kg"}""" else """{"read":1,"remaining":5}""" }
    refused("a sync that stands still") { stuck.sync {} }

    if (port != null) try { live(port, ::test) } catch (e: Exception) { test(false, "the sample computer: $e at ${e.stackTrace.firstOrNull { "HubDataTest" in it.fileName.orEmpty() }}") }
    println("hub: ${checks - failures}/$checks passed" + if (port == null) " (no sample computer)" else "")
    return failures
}

private fun live(port: Int, test: (Boolean, String) -> Unit) {
    val hub = HubClient { method, path, body, revision ->
        if (!AddressPolicy.request("https://192.168.1.5:5002$path")) throw HubError("The phone refuses to ask for $path")
        val c = URL("http://127.0.0.1:$port$path").openConnection() as HttpURLConnection
        c.requestMethod = method; c.setRequestProperty("Authorization", "Bearer demo-manager")
        if (revision.isNotEmpty()) c.setRequestProperty("X-OpenGM-Session", revision)
        if (body != null) { c.doOutput = true; c.setRequestProperty("Content-Type", "application/json"); c.outputStream.use { it.write(body.toString().toByteArray()) } }
        c.responseCode to (if (c.responseCode < 400) c.inputStream else c.errorStream).bufferedReader().readText()
    }
    val today = LocalDate.now()
    hub.refreshAccount()
    if (!hub.connected) {
        test(runCatching { hub.signIn("phone@example.com", "wrong", "Global") }.exceptionOrNull()?.message == "Wrong password", "says why signing in failed")
        hub.signIn("phone@example.com", "demo", "Global")
    }
    test(hub.connected, "signs in to the sample Speediance")
    hub.sync {}; hub.load("dashboard", "health/summary", "activities", "coach", "coach/chat", "helper/config", "exercises/prefs?notes_only=1", "exercises/mine", "workouts/archive", "workouts", "history/analytics?weeks=12", "history/sessions")
    test(hub["history/sessions"]["sessions"].list.isNotEmpty() && hub["history/analytics?weeks=12"]["weeks"].list.size >= 12 && hub["history/analytics?weeks=12"]["records"].list.isNotEmpty(), "progress")
    test(J.date(hub["history/analytics?weeks=12"]["heatmap"]["start"].text) != null, "training days")
    hub["history/analytics?weeks=12"]["records"][0]["exercise_id"].text.let { test(hub.api("history/exercises/$it")["sessions"].list.isNotEmpty(), "one exercise") }
    hub["history/sessions"]["sessions"].list.first { it["source"].text == "speediance" }.let { test(hub.api("history/sessions/${it["id"].text}")["exercises"].list.isNotEmpty(), "one session") }

    hub.api("activities", "POST", JSONObject().put("title", "Test run").put("activity_type", "run").put("duration_min", 30).put("distance_m", 5000).put("calories", 300).put("activity_date", today.minusDays(1).toString()))
    hub.load("activities"); val run = hub["activities"]["activities"].list.first { it["title"].text == "Test run" }
    test(run["activity_date"].text.startsWith(today.minusDays(1).toString()) && run["distance_m"].number == 5000.0, "an activity on its own day: ${run["activity_date"].text}")
    hub.api("activities/${run["id"].long}", "DELETE")
    hub.api("health/metrics", "POST", JSONObject().put("metric_key", "resting_hr").put("value", 52).put("unit", "")); hub.load("health/summary")
    test(hub["health/summary"]["series"]["resting_hr"].list.last()[1].number == 52.0, "a measurement")

    hub.loadLibrary(); test(hub.library.size > 5, "the library"); hub.load("library?limit=2000&hidden=1")
    val id = hub["library?limit=2000&hidden=1"]["exercises"][0]["exercise_id"].text; val name = hub["library?limit=2000&hidden=1"]["exercises"][0]["name"].text
    val f = hub.api("exercises/$id"); val d = HubDraft(null, "Phone test", mutableListOf(WorkoutItem(f).apply { fillStart(hub.lbs, f["weight"].number) }))
    d.id = hub.save(d); hub.load("workouts"); val mine = hub["workouts"]["workouts"].list.first { it["name"].text == "Phone test" }; val code = mine["code"].text
    val opened = hub.open(code); test(opened.items.single().sets.map { it.body().toString() } == d.items.single().sets.map { it.body().toString() }, "opens as it was saved")
    opened.items[0].addSet(); hub.save(opened); test(hub.open(code).items[0].sets.size == opened.items[0].sets.size, "saves a change")

    fun plan(b: JSONObject) = hub.api("calendar", "POST", b)["saved"].bool
    fun booked(day: LocalDate) = hub.api("calendar?month=${day.toString().take(7)}")["days"][day.toString()]["planned"].list.any { it["code"].text == code && it["yours"].bool }
    val first = today.plusDays(2); val second = today.plusDays(3)
    test(plan(JSONObject().put("date", first.toString()).put("code", code).put("scheduled", true)) && booked(first), "plans a day")
    test(plan(JSONObject().put("date", second.toString()).put("code", code).put("scheduled", true).put("from_date", first.toString())) && booked(second) && !booked(first), "moves it")
    test(plan(JSONObject().put("date", second.toString()).put("code", code).put("scheduled", false)) && !booked(second), "takes it off")

    hub.api("workouts/archive/from-speediance", "POST", JSONObject().put("code", code)); hub.load("workouts/archive"); val kept = hub["workouts/archive"]["workouts"].list.first { it["name"].text == "Phone test" }["id"].long
    test(hub.api("workouts/${mine["id"].long}", "DELETE")["deleted"].bool, "deletes a workout"); hub.api("workouts/archive/$kept/push", "POST")
    hub.api("exercises/$id/note", "PUT", JSONObject().put("exercise_name", name).put("note", "Slow")); hub.load("exercises/prefs?notes_only=1")
    test(hub["exercises/prefs?notes_only=1"]["items"].list.any { it["note"].text == "Slow" }, "a note")
    hub.api("exercises/$id/favorite", "POST", JSONObject().put("is_favorite", true).put("exercise_name", name)); hub.api("exercises/$id/hidden", "POST", JSONObject().put("is_hidden", false).put("exercise_name", name))
    hub.load("library?limit=2000&hidden=1"); test(hub["library?limit=2000&hidden=1"]["exercises"].list.first { it["exercise_id"].text == id }["favorite"].bool, "a favorite")
    hub.api("exercises/mine", "POST", JSONObject().put("name", "My row").put("base_id", hub.exerciseId(name)).put("cues", "Slow").put("sets", JSONArray(listOf(JSONObject().put("reps", 8).put("weight", 20).put("rest", 60))))); hub.load("exercises/mine")
    val own = hub["exercises/mine"]["exercises"].list.first { it["name"].text == "My row" }
    test(WorkoutItem.restored(J(JSONObject().put("exercise_id", id).put("sets", own["sets"].v)), f, own["unit"].text, hub.lbs).sets[0].reps == 8, "my own exercise in a workout")

    hub.api("community", "POST", JSONObject().put("kind", "workout").put("title", "Shared test").put("description", "").put("author", "").put("tags", JSONArray(listOf("back"))).put("archive_id", kept))
    val shared = hub.api("community?q=Shared%20test&kind=workout&sort=new&mine=1")["items"][0]
    test(shared["mine"].bool && hub.api("community/${shared["id"].long}")["payload"]["exercises"].list.isNotEmpty() && hub.api("community/${shared["id"].long}/copy", "POST", JSONObject()).exists, "community")
    hub.api("community/${shared["id"].long}", "DELETE"); hub.api("workouts/archive/$kept", "DELETE")

    val food = hub.api("nutrition/describe", "POST", JSONObject().put("text", "2 eggs and toast")).v as JSONObject
    hub.api("nutrition/entries", "POST", food.put("entry_date", today.toString())); val eaten = hub.api("nutrition/entries?date=$today")
    test(eaten["totals"]["calories"].number > 0 && eaten["targets"]["protein_g"].number > 0, "food"); hub.api("nutrition/entries/${eaten["entries"][0]["id"].long}", "DELETE")
    test(hub.api("coach/chat", "POST", JSONObject().put("message", "Plan next week, 3 days, 45 minutes")).exists && hub.api("coach")["plan"]["sessions"].list.isNotEmpty(), "a plan")
    test(hub.api("coach/plan/save", "POST")["saved"].int > 0, "saves the plan")
    hub.api("coach/memory", "PUT", JSONObject().put("goal", "strength").put("minutes", 40).put("avoid", JSONArray(listOf("burpee"))).put("days", JSONArray(listOf(0, 2))).put("blocked_days", JSONArray(listOf(6))).put("injuries", JSONArray(listOf("knee"))))
    hub.api("coach")["memory"].let { test(it["goal"].text == "strength" && it["days"].texts == listOf("0", "2") && it["injuries"].texts == listOf("knee"), "what the coach remembers") }
    hub.api("coach/chat", "DELETE")
    for (path in listOf("exports/sets.csv", "exports/history.csv", "exports/workouts.csv", "exports/nutrition.csv", "exports/garmin.tcx", "exports/home-assistant", "calendar.ics", "openapi.json")) test(hub.download(path).isNotEmpty(), path)
    test(hub.api("voice/parse", "POST", JSONObject().put("utterance", "turn on").put("mode", "free_lift").put("wake_word_enabled", false)).let { (if (it["actions"].exists) it["actions"] else it["commands"]).list.isNotEmpty() }, "checks a voice command")
}
