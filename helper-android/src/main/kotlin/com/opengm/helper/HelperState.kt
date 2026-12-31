package com.opengm.helper

import android.content.Context
import org.json.JSONObject
import java.io.File
import java.security.SecureRandom
import android.util.Base64

/** Live state read from the screen, plus the settings and coaching data synced from a phone or Open Manager. */
object HelperState {
    private val lock = Any()
    private val listeners = mutableListOf<(JSONObject) -> Unit>()
    private lateinit var app: Context

    @Volatile var pairingToken: String = ""
        private set
    @Volatile var encryptedOnly = false
        private set
    fun requireEncryption(required: Boolean) {
        encryptedOnly = required
        prefs().edit().putBoolean("encrypted_only", required).apply()
        if (required) HelperForegroundService.closeOriginalConnections()
    }
    @Volatile var observed = Observation()
        private set
    @Volatile var observedAt = 0L
        private set
    private var weightOnSince = 0L
    private var lastSet: Observation? = null

    /** Exercise id or name -> note. */
    private val notes = HashMap<String, String>()
    /** Exercise id -> name, so notes stored by id match the title on screen. */
    private val names = HashMap<String, String>()
    /** Lower-case exercise name -> card data (accessories, cable position, bench angle, last sets, trend). */
    private val contexts = HashMap<String, JSONObject>()

    @Volatile var overlayConfig = OverlayConfig()
        private set
    @Volatile var autoExtraWeight = AutoExtraWeightConfig()
        private set

    /** Auto Skip Rest stays as it was left, also after the Gym Monster restarts. */
    @Volatile var autoSkipRest = false
        private set
    fun saveAutoSkipRest(on: Boolean) {
        prefs().edit().putBoolean("auto_skip_rest", on).apply()
        autoSkipRest = on
    }

    private fun prefs() = app.getSharedPreferences("opengm_helper", Context.MODE_PRIVATE)

    fun init(context: Context) = synchronized(lock) {
        if (::app.isInitialized) return@synchronized
        app = context.applicationContext
        encryptedOnly = prefs().getBoolean("encrypted_only", false)
        autoSkipRest = prefs().getBoolean("auto_skip_rest", false)
        pairingToken = prefs().getString("pairing_token", null)?.takeIf { it.isNotBlank() } ?: newToken()
        read("notes.json")?.let { fill(notes, it) }
        read("names.json")?.let { fill(names, it) }
        read("contexts.json")?.let { o -> for (k in o.keys()) o.optJSONObject(k)?.let { contexts[k] = it } }
        read("overlays.json")?.let { overlayConfig = OverlayConfig.fromJson(it) }
        read("auto-extra-weight.json")?.let { autoExtraWeight = AutoExtraWeightConfig.fromJson(it) }
    }

    private fun read(name: String): JSONObject? = runCatching { JSONObject(File(app.filesDir, name).readText()) }.getOrNull()
    private fun write(name: String, o: JSONObject) {
        val tmp = File(app.filesDir, "$name.tmp")
        tmp.writeText(o.toString())
        tmp.renameTo(File(app.filesDir, name))
    }
    private fun fill(map: MutableMap<String, String>, o: JSONObject) { for (k in o.keys()) map[k] = o.optString(k).take(500) }

    fun setToken(token: String) {
        prefs().edit().putString("pairing_token", token).apply()
        pairingToken = token
    }

    fun newToken(): String {
        val bytes = ByteArray(24).also { SecureRandom().nextBytes(it) }
        return Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING).also { setToken(it) }
    }

    /** [replace] drops notes that are not in [incoming]; an empty note always deletes that entry. */
    fun saveNotes(incoming: JSONObject, exerciseNames: JSONObject?, replace: Boolean): Int = synchronized(lock) {
        if (replace) { notes.clear(); names.clear() }
        for (k in incoming.keys()) {
            val v = incoming.optString(k).take(500)
            if (v.isBlank()) notes.remove(k) else notes[k] = v
        }
        exerciseNames?.let { fill(names, it) }
        if (replace || exerciseNames != null) write("names.json", JSONObject(names as Map<*, *>))
        write("notes.json", JSONObject(notes as Map<*, *>))
        notes.size
    }.also { notifyListeners() }

    fun saveContexts(incoming: JSONObject): Int = synchronized(lock) {
        contexts.clear()
        for (k in incoming.keys()) incoming.optJSONObject(k)?.let { contexts[k.trim().lowercase()] = it }
        write("contexts.json", JSONObject(contexts as Map<*, *>))
        contexts.size
    }.also { notifyListeners() }

    fun saveOverlays(o: JSONObject) = synchronized(lock) {
        overlayConfig = OverlayConfig.fromJson(o, overlayConfig)
        write("overlays.json", overlayConfig.toJson())
        notifyListeners()
    }

    fun saveAutoExtraWeight(o: JSONObject) = synchronized(lock) {
        autoExtraWeight = AutoExtraWeightConfig.fromJson(o, autoExtraWeight)
        write("auto-extra-weight.json", autoExtraWeight.toJson())
    }

    /** Titles to look for on screen. */
    fun knownExercises(): Set<String> = synchronized(lock) {
        notes.keys.filter { it.toIntOrNull() == null }.toSet() + names.values +
            contexts.values.mapNotNull { it.optString("name").takeIf { n -> n.isNotBlank() } }
    }

    fun clearObservation() {
        val changed = synchronized(lock) {
            val had = observedAt != 0L
            observed = Observation()
            observedAt = 0L
            weightOnSince = 0L
            lastSet = null
            had
        }
        if (changed) notifyListeners()
    }

    fun update(o: Observation) {
        val changed = synchronized(lock) {
            val now = System.currentTimeMillis()
            observedAt = now
            // Keep showing the exercise while a rest screen hides its title.
            if (o.mode != observed.mode || o.page != observed.page || o.weightOn == null) lastSet = null
            if (o.weightOn == false && o.weight != null) lastSet = o
            val keepTitle = o.exerciseName == null && o.page != "home" && o.mode != null && o.mode == observed.mode
            val next = (if (keepTitle) o.copy(exerciseName = observed.exerciseName) else o).keepWeight(lastSet)
            if (next.weightOn == true && observed.weightOn != true) weightOnSince = now
            if (next.weightOn != true) weightOnSince = 0
            (!next.sameAs(observed)).also { observed = next }
        }
        if (changed) notifyListeners()
    }

    private fun idFor(name: String) = names.entries.firstOrNull { it.value.equals(name, true) }?.key

    fun activeNote(): String = synchronized(lock) {
        val name = observed.exerciseName ?: return ""
        idFor(name)?.let { notes[it] } ?: notes.entries.firstOrNull { it.key.equals(name, true) }?.value ?: ""
    }

    fun activeContext(): JSONObject? = synchronized(lock) { observed.exerciseName?.let { contexts[it.trim().lowercase()] } }

    /** Fields that could not be read from the screen are null. */
    fun toJson(): JSONObject = synchronized(lock) {
        val o = observed
        fun n(v: Any?) = v ?: JSONObject.NULL
        JSONObject()
            .put("page", n(o.page))
            .put("mode", n(o.mode))
            .put("workout", n(o.workout?.toJson()))
            .put("weight_on", n(o.weightOn))
            .put("weight_value", n(o.weight))
            .put("weight_right_value", n(o.weightRight))
            .put("extra_weight_value", n(o.extraWeight))
            .put("unit", n(o.unit))
            .put("implement", n(o.implement))
            .put("resistance_mode", n(o.resistanceMode))
            .put("assistance", n(o.assistance))
            .put("rowing_level", n(o.rowingLevel))
            .put("exercise_id", n(o.exerciseName?.let { idFor(it) }?.toIntOrNull()))
            .put("exercise_name", n(o.exerciseName))
            .put("active_note", activeNote())
            .put("exercise_context", n(activeContext()))
            .put("weight_on_since_ms", if (weightOnSince > 0) weightOnSince else JSONObject.NULL)
            .put("volume", n(o.volume))
            .put("power_watts", n(o.powerWatts))
            .put("calories", n(o.calories))
            .put("observed_at_ms", if (observedAt > 0) observedAt else JSONObject.NULL)
            .put("auto_skip_rest", (SpeedianceAccessibilityService.instance?.autoRest ?: AutoSkipRest { 0 }).toJson(autoSkipRest))
            .put("controller_ready", SpeedianceAccessibilityService.instance != null)
            .put("timestamp_ms", System.currentTimeMillis())
    }

    fun addListener(listener: (JSONObject) -> Unit) { synchronized(lock) { listeners.add(listener) } }
    fun removeListener(listener: (JSONObject) -> Unit) { synchronized(lock) { listeners.remove(listener) } }

    fun notifyListeners() {
        val snapshot = toJson()
        val copy = synchronized(lock) { listeners.toList() }
        copy.forEach { runCatching { it(snapshot) } }
    }
}
