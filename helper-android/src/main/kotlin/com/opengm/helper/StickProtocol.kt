package com.opengm.helper

import org.json.JSONArray
import org.json.JSONObject
import java.security.SecureRandom

/** One physically approved USB attachment. No credentials or arbitrary JSON cross this link. */
internal class StickProtocol {
    private val random = SecureRandom()
    private fun nonce() = random.nextLong().toULong().toString(16).padStart(16, '0')
    @Volatile private var session = nonce()
    @Volatile var standby = false
        private set
    private var tick = 0L
    private var consumed = 0L
    private data class Beat(val expires: Long, val weight: Boolean?)
    private val beats = mutableMapOf<Long, Beat>()
    val audio = StickAudio()
    private val line = StringBuilder()
    private var discard = false

    // Diagnostics are deliberately separate from DO. Never execute a phrase, store audio
    // or retain a transcript. Only the current attachment can supply a reading.
    private data class Heard(val phrase: String, val at: Long)
    private data class Ready(val peak: Int, val registered: Int, val total: Int, val cycles: Int, val at: Long)
    @Volatile private var heard: Heard? = null
    @Volatile private var ready: Ready? = null
    // The Stick's own count of how its USB link has fared. Numbers only.
    @Volatile private var link: List<Int>? = null
    @Volatile private var battery: Pair<Int, Boolean>? = null
    @Volatile private var software: String? = null
    private var supply: Int? = null  // millivolts at the Stick's USB socket

    // Edges invalidate USB heartbeats, partial frames and pending commands
    // even for a sleep/wake cycle shorter than one heartbeat.
    @Synchronized fun updateStandby(value: Boolean) {
        if (value == standby) return
        audio.standby(value)
        session = nonce()
        standby = value
        beats.clear()
        heard = null
        ready = null
        discard = discard || line.isNotEmpty()
        line.clear()
    }

    fun current(request: Request) = !standby && !audio.microphoneBoard && request.session == session

    @Synchronized fun diagnostics(now: Long): JSONObject {
        val h = heard?.takeIf { now - it.at in 0L until 12000L }
        val r = ready?.takeIf { now - it.at in 0L until 3500L }
        return JSONObject().put("connected", true).put("mic", audio.available(now)).put("standby", standby)
            .put("peak", r?.peak ?: JSONObject.NULL)
            .put("registered", r?.registered ?: JSONObject.NULL)
            .put("total", r?.total ?: JSONObject.NULL)
            .put("cycles", r?.cycles ?: JSONObject.NULL)
            .put("heard", h?.phrase ?: JSONObject.NULL)
            .put("battery", battery?.let { JSONObject().put("percent", it.first).put("charging", it.second) } ?: JSONObject.NULL)
            .put("supply_mv", supply ?: JSONObject.NULL)
            .put("software", software ?: JSONObject.NULL)
            .put("link", link?.let { JSONObject().put("reconnects", it[0]).put("restarts", it[1])
                .put("power_losses", it[2]).put("battery_mv", it[3]).put("started_by", it[4]) } ?: JSONObject.NULL)
            .put("age_ms", h?.let { now - it.at } ?: JSONObject.NULL)
    }

    @Synchronized fun powerHeartbeat(now: Long, weight: Boolean?): String =
        heartbeat(now, weight) + (if (standby) "STANDBY 1\n" else "STANDBY 0\n")

    @Synchronized fun heartbeat(now: Long, weight: Boolean?): String {
        if (heard?.let { now - it.at >= 12000 } == true) heard = null
        beats.entries.removeAll { it.value.expires < now }
        tick++
        if (!standby) beats[tick] = Beat(now + 2000, weight)
        val status = when (if (standby) null else weight) { true -> "on"; false -> "off"; null -> "?" }
        return "GM1 $session $tick $status\n"
    }

    // Discard the entire malformed frame, including any otherwise-valid suffix.
    @Synchronized fun receive(bytes: ByteArray, count: Int, now: Long, accept: (Request) -> Unit) {
        for (i in 0 until count) {
            val c = bytes[i].toInt()
            if (c == 10) {
                if (!discard) parse(line.toString(), now)?.let(accept)
                line.clear()
                discard = false
            } else if (c !in 32..126 || line.length >= 888) discard = true
            else if (!discard) line.append(c.toChar())
        }
    }

    private fun parse(raw: String, now: Long): Request? {
        if (raw == "MIC 1" || raw.startsWith("PCM ")) {
            audio.accept(raw, now)
            return null
        }
        if (standby || raw.length > 80) return null
        if (raw.startsWith("VERSION ")) {
            VERSION.matchEntire(raw)?.let { software = it.groupValues[1] }
            return null
        }
        if (raw.startsWith("BATTERY ")) {
            BATTERY.matchEntire(raw)?.let {
                val percent = it.groupValues[1].toInt()
                if (percent <= 100) battery = percent to (it.groupValues[2] == "1")
            }
            return null
        }
        if (raw.startsWith("SUPPLY ")) {
            SUPPLY.matchEntire(raw)?.let { supply = it.groupValues[1].toInt() }
            return null
        }
        if (raw.startsWith("LINK ")) {
            LINK.matchEntire(raw)?.let { link = it.groupValues.drop(1).map(String::toInt) }
            return null
        }
        if (raw.startsWith("HEARD ")) {
            val phrase = raw.substring(6)
            if (phrase.length in 1..48 && PHRASE.matches(phrase)) heard = Heard(phrase, now)
            return null
        }
        if (raw.startsWith("READY ")) {
            val values = READY.matchEntire(raw)?.groupValues ?: return null
            val peak = values[1].toInt()
            val registered = values[2].toInt()
            val total = values[3].toInt()
            val cycles = values[4].toIntOrNull() ?: return null
            if (peak <= 32768 && registered <= total)
                ready = Ready(peak, registered, total, cycles, now)
            return null
        }
        // An audio board can only supply microphone input. Never run its
        // local interpretation, including during a Mac outage or reconnect.
        if (audio.microphoneBoard) return null
        val parts = raw.split(' ')
        if (parts.size != 4 || parts[0] != "DO" || parts[1] != session) return null
        val id = parts[2].toLongOrNull() ?: return null
        val beat = beats[id] ?: return null
        if (id.toString() != parts[2] || id <= consumed || now > beat.expires) return null
        consumed = id
        val verb = parts[3]
        val params = JSONObject()
        val action = when (verb) {
            "turn_off", "pause", "resume", "skip_step", "next_screen", "previous_screen",
            "more_time_15s", "flip_screen", "continue_training", "set_barbell", "set_dumbbell",
            "turn_left", "turn_right", "turn_on" -> verb
            "mode_standard", "mode_chain", "mode_eccentric", "mode_constant_speed" -> {
                params.put("mode", verb.removePrefix("mode_"))
                "set_mode"
            }
            "spotter_low", "spotter_high", "spotter_zero" -> {
                params.put("level", verb.removePrefix("spotter_"))
                "set_assistance"
            }
            "level_up", "level_down" -> {
                params.put("delta", 1)
                if (verb == "level_up") "add_levels" else "remove_levels"
            }
            "bands_clear" -> "remove_all_bands"
            "add_yellow", "remove_yellow", "add_blue", "remove_blue", "add_pink", "remove_pink" -> {
                params.put("bands", JSONArray().put(verb.substringAfter('_')))
                if (verb.startsWith("add_")) "add_band" else "remove_band"
            }
            else -> weightCommand(verb, params)
        }?.takeIf { it in FREE_ACTIONS || beat.weight == false }
        return Request(session, "ACK $session $id ", beat.expires, action, action?.let {
            JSONObject().put("type", "command").put("command_id", "stick-$session-$id")
                .put("action", it).put("params", params).toString()
        })
    }

    private fun weightCommand(verb: String, params: JSONObject): String? {
        val prefix = verb.substringBefore('_')
        val n = verb.substringAfter('_').toIntOrNull() ?: return null
        if (verb != "${prefix}_$n") return null
        params.put("unit", "lbs")
        return when {
            prefix in setOf("add", "remove") && n in setOf(1, 2, 5, 10, 15, 20) -> {
                params.put("delta", n)
                "${prefix}_weight"
            }
            prefix == "set" && n in 5..150 && n % 5 == 0 -> {
                params.put("weight", n)
                "set_weight"
            }
            prefix == "extra" && n in 5..30 && n % 5 == 0 -> {
                params.put("weight", n)
                "set_extra_weight"
            }
            else -> null
        }
    }

    private companion object {
        val PHRASE = Regex("[a-z]+(?: [a-z]+)*")
        val VERSION = Regex("VERSION ([0-9]{1,3}\\.[0-9]{1,3})")
        val BATTERY = Regex("BATTERY ([0-9]{1,3}) ([01])")
        val SUPPLY = Regex("SUPPLY ([0-9]{1,5})")
        val LINK = Regex("LINK ([0-9]{1,9}) ([0-9]{1,9}) ([0-9]{1,9}) ([0-9]{1,5}) ([0-9]{1,2})")
        val READY = Regex("READY ([0-9]{1,5}) ([0-9]{1,4})/([0-9]{1,4}) ([0-9]{1,10})")
        val FREE_ACTIONS = setOf("turn_off", "pause", "resume", "skip_step", "next_screen", "previous_screen",
            "more_time_15s", "flip_screen", "continue_training")
    }

    class Request(val session: String, private val prefix: String, val expires: Long, val action: String?, val body: String?) {
        fun permits(state: JSONObject): Boolean {
            if (action == null) return false
            if (action in FREE_ACTIONS) return true  // Executor checks actual state before a release.
            if (state.opt("weight_on") != false || state.optString("page") == "home") return false
            val mode = state.optString("mode")
            return when (action) {
                "add_levels", "remove_levels" -> mode == "rowing"
                "add_band", "remove_band", "remove_all_bands" -> mode == "pilates"
                "set_extra_weight" -> mode in setOf("free_lift", "guided") &&
                    state.optString("resistance_mode") in setOf("chain", "eccentric")
                "set_weight", "add_weight", "remove_weight" -> mode in setOf("free_lift", "guided")
                else -> mode in setOf("free_lift", "guided", "pilates", "rowing")
            }
        }

        fun ack(reply: JSONObject?): String {
            val result = when {
                reply == null || reply.opt("ok") != true -> "fail"
                reply.opt("confirmed") == true -> "ok"
                else -> "check"
            }
            return "$prefix$result\n"
        }
    }
}

/** Give the system USB chooser first chance to grant access. Request at most
 * once per attachment. A late grant can still resume a denied connection. */
internal class StickDetection {
    private var name: String? = null
    private var firstSeen = 0L
    private var tried = false
    private var hadGrant = false
    private var next = 0L
    private var gap = FIRST
    val waiting get() = !tried

    fun clear() { name = null }
    fun granted() { hadGrant = true }
    /** The link works, or the machine has just woken up: start again with short pauses. */
    fun fresh() { gap = FIRST }
    fun woke() { fresh(); next = 0 }

    /** Asked only while nothing is open. A Stick that was open before has lost its link, usually because the machine slept. */
    fun shouldOpen(device: String, allowed: Boolean, now: Long, awake: Boolean = true): Boolean {
        if (device != name) {
            name = device
            firstSeen = now
            tried = false
            hadGrant = false
            next = 0
            gap = FIRST
        }
        if (tried && !allowed) return false  // never ask twice
        if (tried && hadGrant) {
            if (!awake || now < next) return false
            gap = minOf(gap * 2, LONGEST)
        }
        if (!allowed && now - firstSeen < 4500L) return false
        tried = true
        hadGrant = allowed
        next = now + gap
        return true
    }

    private companion object { const val FIRST = 3_000L; const val LONGEST = 30_000L }
}
