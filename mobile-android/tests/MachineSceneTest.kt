import com.opengm.voice.DemoTransport
import com.opengm.voice.MachineScene
import com.opengm.voice.WorkoutProgress
import org.json.JSONObject
import java.io.File

/** Every machine screen has its layout, the same one as on the iPhone. */
fun runMachineScenes(repo: File): Int {
    var checks = 0; var failures = 0
    fun test(ok: Boolean, name: String) { checks++; if (!ok) { failures++; println("FAIL machine scene: $name") } }
    val cases = JSONObject(File(repo, "contracts/machine-scenes.json").readText()).getJSONArray("cases")
    val seen = HashSet<String>()
    for (i in 0 until cases.length()) cases.getJSONObject(i).let { c ->
        seen += c.getString("scene")
        test(MachineScene.of(c.optJSONObject("state")).name.lowercase() == c.getString("scene"), c.toString())
    }
    test(seen == MachineScene.values().map { it.name.lowercase() }.toSet(), "every layout has a case")
    WorkoutProgress(JSONObject("""{"workout":{"exercise":"Seated Row","set":1,"sets":2,"reps":7,"reps_target":13,"volume":5016.5,"calories":157,"seconds":1060}}""")).let {
        test(it.set == 1 && it.sets == 2 && it.reps == 7 && it.target == 13 && it.clock == "17:40" && it.next == null && it.exercise == "Seated Row", "progress")
    }
    test(WorkoutProgress(JSONObject("""{"exercise_name":"Biceps curl","workout":null}""")).let { it.exercise == "Biceps curl" && it.reps == null && it.clock == null }, "an older helper")
    test(WorkoutProgress(null).exercise == null && WorkoutProgress(JSONObject("""{"workout":{"seconds":3725}}""")).clock == "1:02:05", "nothing and an hour")
    val demo = DemoTransport()
    fun scene() = MachineScene.of(demo.request("GET", "/state", null, 1000) { true })
    fun command(a: String) = demo.request("POST", "/command", JSONObject().put("action", a), 1000) { true }
    for ((screen, want) in listOf("home" to MachineScene.HOME, "rest" to MachineScene.REST, "pilates" to MachineScene.PILATES, "rowing" to MachineScene.ROWING, "guided" to MachineScene.WORKOUT, "free_lift" to MachineScene.LIFT)) {
        demo.show(screen); test(scene() == want, "demo $screen: ${scene()}")
    }
    demo.show("rest"); command("end_rest"); test(scene() == MachineScene.LIFT, "demo rest ends")
    command("turn_on"); test(scene() == MachineScene.SET, "demo set")
    println("machine scenes: ${checks - failures}/$checks passed")
    return failures
}
