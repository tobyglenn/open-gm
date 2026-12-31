import com.opengm.voice.CommandParser
import com.opengm.voice.UtteranceSegmenter
import com.opengm.voice.VoiceGuard
import com.opengm.voice.VoiceprintModel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Runs contracts/voice-test-vectors.json against the Android parser on a plain JVM. */
fun runParserVectors(repo: File): Int {
    val parser = CommandParser(JSONObject(File(repo, "contracts/voice-commands.json").readText()))
    val vectors = JSONObject(File(repo, "contracts/voice-test-vectors.json").readText()).getJSONArray("vectors")
    var failures = 0
    for (i in 0 until vectors.length()) {
        val vec = vectors.getJSONObject(i)
        val o = vec.getJSONObject("options")
        val custom = o.optJSONObject("custom_phrases")?.let { c -> c.keys().asSequence().associateWith { c.getString(it) } }.orEmpty()
        val got = parser.parse(
            vec.getString("utterance"), vec.getString("mode"), o.optBoolean("wake_word_enabled", false),
            bandKeyword = o.optString("band_keyword", "band"), customPhrases = custom,
            ringMode = o.optBoolean("ring_mode", false),
            predefinedGuided = o.optBoolean("predefined_guided", true), guidedPilates = o.optBoolean("guided_pilates", true)
        ).actions
        val expect = vec.getJSONArray("expect")
        var ok = got.size == expect.length()
        for (j in 0 until minOf(got.size, expect.length())) {
            val e = expect.getJSONObject(j)
            if (got[j].action != e.getString("action")) ok = false
            val p = e.getJSONObject("params")
            for (k in p.keys()) {
                val want = p.get(k)
                val have = got[j].params[k]
                ok = ok && when (want) {
                    is Number -> (have as? Number)?.toDouble() == want.toDouble()
                    is JSONArray -> have == (0 until want.length()).map { want.getString(it) }
                    else -> have == want
                }
            }
        }
        if (!ok) { failures++; println("FAIL ${vec.getString("mode")}: '${vec.getString("utterance")}' got $got want $expect") }
    }
    println("parser vectors: ${vectors.length() - failures}/${vectors.length()} passed")
    return failures
}

fun readWav(file: File): FloatArray {
    val b = file.readBytes()
    val at = String(b, Charsets.ISO_8859_1).indexOf("data") + 8
    return FloatArray((b.size - at) / 2) { ((b[at + it * 2].toInt() and 0xff) or (b[at + it * 2 + 1].toInt() shl 8)).toShort() / 32768f }
}

/** Reference features, plus one enrolled voice against others when [voices] holds rendered WAV files. */
fun runVoiceGuard(repo: File, voices: File): Int {
    var failures = 0
    fun check(ok: Boolean, what: String) { if (!ok) { failures++; println("FAIL $what") } }
    val json = JSONObject(File(repo, "contracts/voiceprint-model.json").readText())
    val model = VoiceprintModel(json)
    val tone = FloatArray(16000) { i ->
        val t = i / 16000.0
        (0.3 * Math.sin(2 * Math.PI * 140 * t) + 0.1 * Math.sin(2 * Math.PI * 1200 * t) * Math.sin(2 * Math.PI * 3 * t)).toFloat()
    }
    val want = json.getJSONArray("fixture_embedding")
    val got = model.embed(tone)!!
    check(got.indices.all { Math.abs(got[it] - want.getDouble(it)) < 0.002 }, "embedding differs from reference")
    val guard = VoiceGuard(model).apply { enabled = true }
    val mine = (0..2).map { readWav(File(voices, "Samantha-$it.wav")) }
    check(!guard.enroll("phone", mine.take(1), 0.003), "single recording accepted")
    check(guard.enroll("phone", mine, 0.003), "enrollment refused")
    val own = guard.verify("add_weight", "phone", readWav(File(voices, "Samantha-3.wav")))
    check(own.allowed, "owner rejected $own")
    for (other in listOf("Daniel", "Moira", "Rishi")) {
        val r = guard.verify("add_weight", "phone", readWav(File(voices, "$other-3.wav")))
        check(!r.allowed && r.reason == "speaker_mismatch", "$other accepted $r")
    }
    check(guard.verify("turn_off", "phone", null).allowed, "turn off blocked")
    check(guard.verify("turn_on", "phone", null).reason == "audio_unavailable", "missing audio allowed")
    val copy = VoiceGuard(model).apply { importProfiles(guard.exportProfiles()); enabled = true }
    check(copy.verify("add_weight", "phone", readWav(File(voices, "Samantha-3.wav"))).allowed, "profile did not survive export")

    val room = { n: Int -> FloatArray(n) { ((Math.random() - 0.5) * 0.004).toFloat() } }
    val stream = room(16000) + readWav(File(voices, "Samantha-3.wav")) + room(24000) + readWav(File(voices, "Daniel-3.wav")) + room(24000)
    val seg = UtteranceSegmenter()
    var n = 0
    for (s in stream.indices step 1024) n += seg.push(stream.copyOfRange(s, minOf(stream.size, s + 1024))).size
    check(n == 2 && !seg.speaking, "segmenter returned $n utterances")
    println("voice guard: ${if (failures == 0) "passed" else "$failures failures"}")
    return failures
}

fun main(args: Array<String>) {
    val repo = File(args[0])
    val failures = runParserVectors(repo) + runVoiceGuard(repo, File(args[1])) + runLinks() + runPolicyTests(repo, File(args[1])) + runTransportTests() + runHelperReading() + runMachineScenes(repo) + runHubData(args.getOrNull(2)?.toIntOrNull()?.takeIf { it > 0 }) + runStick(repo, args.getOrNull(3)?.toIntOrNull())
    if (failures > 0) kotlin.system.exitProcess(1)
}
