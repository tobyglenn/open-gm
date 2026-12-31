package com.opengm.voice

import android.app.AlertDialog
import android.content.ClipboardManager
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import org.json.JSONArray
import org.json.JSONObject

/** The workouts page: the list, the editor and files. */
class HubWorkouts(private val ui: HubActivity) {
    private val hub get() = ui.hub
    private var draft: HubDraft? = null
    private var kept = ""      // how the draft was when it was opened or last saved
    private var adding = false
    private var limit = 60
    var saving = false; private set
    val editing get() = draft != null
    val changed get() = draft?.let { it.print() != kept } == true
    fun closeDraft(): Boolean { val had = changed; draft = null; adding = false; return had }
    private fun start(d: HubDraft, saved: String = d.print()) { draft = d; kept = saved; adding = false; ui.top() }

    fun load() = ui.work { hub.load("account"); if (hub.connected) hub.load("workouts"); if (editing) hub.load(LIBRARY, "exercises/mine") }
    fun draw() { val d = draft; if (d == null) list() else if (adding) library(d) else editor(d) }

    private fun list() = with(ui) {
        val all = hub["workouts"]["workouts"].list
        if (hub.loaded("account") && !hub.connected) return@with signInCard("Sign in to Speediance to build workouts and save them to your account.")
        if (hub.connected) {
            content.addView(label("${all.size} of 50 workouts", 14f, if (all.size >= 50) amber else textMuted).apply { setPadding(0, 0, 0, dp(8)) })
            content.addView(fullButton("New workout", green, bg) { begin(HubDraft()) })
            content.addView(sectionRow(small("Import") { chooseImport() }, small("Export all") { exportAll(all) }))
        }
        if (hub.loaded("workouts") && all.isEmpty()) section(null) { addView(dim("No workouts yet. Build one, or ask Coach to plan your week.")); addView(fullButton("Ask Coach", surfaceAlt, textPrimary) { go("plan") }) }
        for (w in all) section(w["name"].text) {
            val code = w["code"].text; val name = w["name"].text; val n = w["exercises"].int
            addView(dim("$n exercise${if (n == 1) "" else "s"}, about ${w["minutes"].count} min"))
            addView(sectionRow(small("Edit", greenDark) { var d: HubDraft? = null; work({ d?.let(::begin) }) { d = hub.open(code) } }, small("Look") { preview(code, name) }, small("Plan it") { go("calendar") }, small("More") { more(w, code, name) }))
        }
    }
    private fun begin(d: HubDraft, saved: String = d.print()) { start(d, saved); ui.work { hub.load(LIBRARY, "exercises/mine") } }

    fun preview(code: String, name: String) {
        var w = J(null)
        ui.work({ val rows = w["exercises"].list
            AlertDialog.Builder(ui).setTitle(name).setMessage(if (rows.isEmpty()) "No exercises in this workout." else rows.mapIndexed { i, e -> "${i + 1}. ${e["name"].text.ifEmpty { "Exercise" }}" + e["sets"].list.size.let { if (it > 0) ", $it set${if (it == 1) "" else "s"}" else "" } }.joinToString("\n")).setPositiveButton("Done", null).show()
        }) { w = hub.api("workouts/${HubClient.escape(code)}") }
    }

    private fun more(w: J, code: String, name: String) = with(ui) {
        AlertDialog.Builder(this).setTitle(name).setItems(arrayOf("Keep a copy in the archive", "Export to a file", "Share with the community", "Delete")) { _, i ->
            when (i) {
                0 -> work({ say("$name is in the archive.") }) { hub.api("workouts/archive/from-speediance", "POST", JSONObject().put("code", code)) }
                1 -> { var file = ""; work({ save("$name.json", "application/json", file) }) { file = file(code).toString(2) } }
                2 -> { pick("share", "w:$code"); type("share-title", name); go("community") }
                else -> ask("Delete $name from your Speediance account? This cannot be undone.", "Delete") {
                    work({ say("$name deleted."); load() }) { if (!hub.api("workouts/${w["id"].long}", "DELETE")["deleted"].bool) throw HubError("Deletion was not confirmed. Refresh your workouts.") }
                }
            }
        }.show()
    }
    private fun file(code: String): JSONObject { val one = hub.api("workouts/${HubClient.escape(code)}"); return HubDraft(null, one["name"].text, hub.items(one["exercises"].list, one["unit"].text).toMutableList()).file(hub.unit) }
    private fun exportAll(all: List<J>) { if (all.isEmpty()) return ui.say("There are no workouts to export.", true); var text = ""; ui.work({ ui.save("Open GM workouts.json", "application/json", text) }) { text = JSONArray(all.map { file(it["code"].text) }).toString(2) } }

    private fun chooseImport() = AlertDialog.Builder(ui).setTitle("Import workouts").setItems(arrayOf("From a file", "From the clipboard")) { _, i ->
        if (i == 0) ui.openFile(::import) else import((ui.getSystemService(ClipboardManager::class.java).primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(ui) ?: "").toString())
    }.show()
    private fun import(text: String) {
        val all = try { HubDraft.read(text) } catch (e: HubError) { return ui.say(e.message!!, true) }
        fun made(w: J) = HubDraft(null, w["name"].text.ifEmpty { "Custom workout" }, hub.items(w["exercises"].list, w["unit"].text).toMutableList())
        if (all.size == 1) { var d: HubDraft? = null; ui.work({ d?.let { begin(it, "") } }) { hub.refreshAccount(); d = made(all[0]) }; return }
        if (all.size + hub["workouts"]["workouts"].list.size > 50) return ui.say("These workouts would exceed Speediance’s limit of 50. Import fewer workouts or archive some first.", true)
        ui.ask("Add these ${all.size} workouts to your Speediance account?", "Add ${all.size} workouts") {
            ui.work({ ui.say("Added ${all.size} workouts.") }) {
                var n = 0
                try { for (w in all) { val d = made(w); if (d.unavailable) throw HubError("Import this workout on its own to review unavailable exercises."); hub.save(d); n++ } }
                catch (e: Exception) { throw HubError("Added $n of ${all.size}. ${all.getOrElse(n) { all.last() }["name"].text}: ${e.message}") }
                finally { runCatching { hub.load("workouts") } }
            }
        }
    }

    // The editor

    private fun save(d: HubDraft) {
        if (saving || d.items.isEmpty() || !changed) return
        if (d.unavailable) return ui.say("Remove the exercises that are no longer in Speediance’s library first.", true)
        saving = true; val sent = d.print(); var id = 0L
        ui.work({ if (draft === d) { d.id = id; kept = sent; if (!changed) draft = null }; ui.say("${d.name.ifBlank { "Custom workout" }} saved to Speediance."); load() }) {
            try { id = hub.save(d) } finally { ui.runOnUiThread { saving = false } }
        }
    }

    private fun editor(d: HubDraft) = with(ui) {
        type("workout-name", d.name)
        val facts = label(d.facts(hub.unit), 14f, textMuted).apply { setPadding(0, 0, 0, dp(10)) }
        val save = fullButton(if (saving) "Saving…" else "Save to Speediance", green, bg) { save(d) }
        fun touched() { facts.text = d.facts(hub.unit); save.isEnabled = changed && !saving && d.items.isNotEmpty() && !d.unavailable; save.alpha = if (save.isEnabled) 1f else 0.5f }
        content.addView(labeled("Workout name", field("workout-name", "Workout name") { d.name = it; touched() })); content.addView(facts)
        if (d.unavailable) content.addView(label("This workout has exercises that are no longer in Speediance’s library. Remove them before saving.", 14f, amber).apply { setPadding(0, 0, 0, dp(10)) })
        if (d.items.isEmpty()) section("Add your first exercise") { addView(dim("Tap Add exercises below. Each one starts with three sets at the weight Speediance suggests.")) }
        d.items.forEachIndexed { i, x -> exercise(d, i, x, ::touched) }
        if (d.items.isNotEmpty()) section("Sets per muscle") { addView(ranked(d.items.groupBy { it.muscle.ifEmpty { "Other" } }.map { (m, xs) -> m to xs.sumOf { if (it.oneSide) (it.sets.size + 1) / 2 else it.sets.size }.toDouble() }.sortedByDescending { it.second })) }
        footer.addView(columns(fullButton("Add exercises", surfaceAlt, textPrimary) { adding = true; limit = 60; draw(); top() }, save)); touched()
    }

    private fun exercise(d: HubDraft, i: Int, x: WorkoutItem, touched: () -> Unit) = with(ui) { section(x.name) {
        addView(dim(listOfNotNull(x.muscle.ifEmpty { null }, x.cable?.let { "cable at " + if (it == 10) "platform" else if (it == 0) "the top" else "position $it" }, if (x.oneSide) "one side at a time" else null).joinToString(", ")))
        fun move(to: Int) { d.items.removeAt(i); d.items.add(to.coerceIn(0, d.items.size), x); draw() }
        addView(sectionRow(small("Up") { if (i > 0) move(i - 1) }, small("Down") { if (i < d.items.lastIndex) move(i + 1) }, small("Before") { past(x) }, small("Remove") { d.items.remove(x); draw() }))
        if (x.unavailable) { addView(label("No longer in the Speediance library.", 14f, amber)); return@section }
        if (x.presets.isNotEmpty()) addView(fullButton("${WorkoutItem.PRESETS[x.preset] ?: "Goal"}  ▾", surfaceAlt, textPrimary) { val all = listOf(-1) + x.presets; AlertDialog.Builder(ui).setTitle("Goal").setItems(all.map { WorkoutItem.PRESETS[it] }.toTypedArray()) { _, n -> x.use(all[n], hub.lbs); draw() }.show() })
        if (x.coaches.size > 1) addView(fullButton("Coach ${x.coaches.firstOrNull { it.first == x.coach }?.second ?: ""}  ▾", surfaceAlt, textPrimary) { AlertDialog.Builder(ui).setTitle("Coach").setItems(x.coaches.map { it.second }.toTypedArray()) { _, n -> x.coach = x.coaches[n].first; draw() }.show() })
        val r = x.rules(hub.lbs)
        fun row(vararg v: View) = LinearLayout(ui).apply { gravity = Gravity.CENTER_VERTICAL; v.forEachIndexed { n, one -> addView(one, if (n == 0) LinearLayout.LayoutParams(dp(34), -2) else if (n == v.lastIndex) LinearLayout.LayoutParams(dp(48), dp(48)) else LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(6) }) } }
        fun head(s: String) = label(s, 12f, textMuted)
        addView(row(head("Set"), head(if (x.goal == "sec") "Seconds" else if (x.goal == "kcal") "Calories" else "Reps"), head(if (x.vita) "Level" else if (x.preset != -1) "Rep max" else "Weight (${hub.unit})"), head("Rest (s)"), View(ui)).apply { (getChildAt(4).layoutParams).height = 1 })
        x.sets.forEachIndexed { n, s ->
            val name = x.setName(n); val key = "set-${System.identityHashCode(s)}"; val reps = if (x.unitOf(s) == "sec") 1..3600 else r.reps
            addView(row(label(name, 14f, textMuted), number("$key-reps", "Reps, set $name", s.reps.toDouble(), reps.first.toDouble()..reps.last.toDouble(), 1.0) { s.reps = it.toInt(); touched() },
                number("$key-weight", "Weight, set $name", s.weight, r.weight, r.step) { s.weight = it; touched() }, number("$key-rest", "Rest in seconds, set $name", s.rest.toDouble(), r.rest.first.toDouble()..r.rest.last.toDouble(), 1.0) { s.rest = it.toInt(); touched() },
                chip(when (s.mode) { 2 -> "CH"; 3 -> "EC"; else -> if (x.goal.isEmpty() && s.unit == "sec") "sec" else "•••" }, bg, textMuted) { setMenu(x, n, s) }.apply { contentDescription = "Resistance and more, set $name" }))
        }
        addView(fullButton("Add a set", surfaceAlt, textPrimary) { x.addSet(); draw() })
    } }

    /** The value always stays inside its limits; what you type is tidied when you leave the field. */
    private fun number(key: String, name: String, value: Double, range: ClosedFloatingPointRange<Double>, step: Double, set: (Double) -> Unit): EditText = with(ui) {
        fun shown(v: Double) = if (v == Math.rint(v)) v.toLong().toString() else v.toString()
        var now = value; type(key, shown(value))
        field(key, "", number = true) { t -> J.typed(t)?.let { now = (Math.rint(it / step) * step).coerceIn(range); set(now) } }.apply {
            contentDescription = name; setSelectAllOnFocus(true); setPadding(dp(8), dp(10), dp(8), dp(10)); imeOptions = android.view.inputmethod.EditorInfo.IME_ACTION_DONE
            inputType = InputType.TYPE_CLASS_NUMBER or if (step < 1) InputType.TYPE_NUMBER_FLAG_DECIMAL else 0
            setOnFocusChangeListener { v, on -> if (!on && (v as EditText).text.toString() != shown(now)) v.setText(shown(now)) }
        }
    }

    private fun setMenu(x: WorkoutItem, n: Int, s: WorkoutSet) = with(ui) {
        val all = mutableListOf<Pair<String, () -> Unit>>("Standard resistance" to { s.mode = 1 }, "Chains" to { s.mode = 2 }, "Eccentric" to { s.mode = 3 })
        if (x.goal.isEmpty()) all += (if (s.unit == "sec") "Count reps" else "Count seconds") to { s.unit = if (s.unit == "sec") "reps" else "sec"; if (s.unit == "reps") s.reps = s.reps.coerceIn(x.rules(hub.lbs).reps) }
        if (x.sets.size > x.fewest) all += "Remove this set" to { x.dropSet(n) }
        AlertDialog.Builder(this).setTitle("Set ${x.setName(n)}").setItems(all.map { it.first }.toTypedArray()) { _, i -> all[i].second(); draw() }.show()
    }
    private fun past(x: WorkoutItem) { var r = J(null)
        ui.work({ val rows = r["sessions"].list.takeLast(6).reversed()
            AlertDialog.Builder(ui).setTitle(x.name).setMessage(if (rows.isEmpty()) "Nothing in your synced history yet." else rows.joinToString("\n\n") { "${it["date"].day}\n${setText(it["sets"].list)}" }).setPositiveButton("Done", null).show()
        }) { r = hub.api("history/exercises/${HubClient.escape(x.exerciseId)}") }
    }

    /** Every Speediance exercise, plus your own. It stays open, so several can be added in a row. */
    private fun library(d: HubDraft) = with(ui) {
        val show = value("library", "all"); val muscle = value("muscle", ""); val find = text("library-find"); val everything = hub[LIBRARY]["exercises"].list
        val base = if (show == "mine") hub["exercises/mine"]["exercises"].list else everything.filter { if (show == "hidden") it["hidden"].bool else !it["hidden"].bool && (show != "favorites" || it["favorite"].bool) }
        val found = base.filter { (muscle.isEmpty() || it["muscle"].text == muscle) && (find.isEmpty() || it["name"].text.contains(find, true) || it["muscle"].text.contains(find, true)) }
        content.addView(strong("${d.items.size} in this workout").apply { setPadding(0, 0, 0, dp(8)) })
        content.addView(field("library-find", "Search exercises") { limit = 60; content.removeCallbacks(again); content.postDelayed(again, 250) })
        content.addView(columns(choice("library", "Which exercises", listOf("all" to "All", "favorites" to "Favorites", "mine" to "My own", "hidden" to "Hidden")), choice("muscle", "Muscle", listOf("" to "Every muscle") + everything.map { it["muscle"].text }.filter { it.isNotEmpty() }.distinct().sorted().map { it to it })))
        if (found.isEmpty()) content.addView(dim(if (!hub.loaded(LIBRARY)) "Loading exercises." else when (show) { "favorites" -> "Tap a star to add a favorite."; "mine" -> "You can make your own exercises on the Notes page."; else -> "No exercise matches." }))
        for (e in found.take(limit)) {
            val mine = show == "mine"; val id = (if (mine) e["base_id"] else e["exercise_id"]).text; val name = e["name"].text; val star = e["favorite"].bool
            content.addView(LinearLayout(ui).apply {
                gravity = Gravity.CENTER_VERTICAL; background = rounded(surface, stroke, 12); layoutParams = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(6) }
                addView(LinearLayout(ui).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(14), dp(9), dp(8), dp(9)); minimumHeight = dp(52); gravity = Gravity.CENTER_VERTICAL; isClickable = true; contentDescription = "Add $name"
                    addView(strong(name)); addView(label(e["muscle"].text, 13f, textMuted)); setOnClickListener { add(d, e, id, mine) }
                    if (!mine) setOnLongClickListener { val hidden = e["hidden"].bool; ask(if (hidden) "Show $name in the list again?" else "Hide $name? Find it again under Hidden.", if (hidden) "Show again" else "Hide") { pref(id, name, "hidden", "is_hidden", !hidden) }; true }
                }, LinearLayout.LayoutParams(0, -2, 1f))
                if (!mine) addView(label(if (star) "★" else "☆", 22f, if (star) green else textMuted).apply { gravity = Gravity.CENTER; contentDescription = if (star) "Remove $name from favorites" else "Add $name to favorites"; setOnClickListener { pref(id, name, "favorite", "is_favorite", !star) } }, LinearLayout.LayoutParams(dp(52), dp(52)))
            })
        }
        if (found.size > limit) content.addView(fullButton("Show more", surfaceAlt, textPrimary) { limit += 100; draw() })
        footer.addView(fullButton("Done", green, bg) { adding = false; draw(); top() })
    }
    private val again = Runnable { ui.draw() }
    private fun pref(id: String, name: String, what: String, key: String, on: Boolean) = ui.work { hub.api("exercises/${HubClient.escape(id)}/$what", "POST", JSONObject().put(key, on).put("exercise_name", name)); hub.load(LIBRARY) }
    private fun add(d: HubDraft, e: J, id: String, mine: Boolean) {
        if (ui.busy) return
        if (d.items.size >= 50) return ui.say("Speediance allows 50 exercises in one workout.", true)
        var x: WorkoutItem? = null
        ui.work({ if (draft === d && d.items.size < 50) x?.let { d.items += it; ui.say("${it.name} added.") } }) {
            val f = hub.api("exercises/${HubClient.escape(id)}")
            x = if (mine) WorkoutItem.restored(J(JSONObject().put("exercise_id", id).put("sets", e["sets"].v ?: JSONArray())), f, e["unit"].text, hub.lbs) else WorkoutItem(f).apply { fillStart(hub.lbs, f["weight"].number) }
        }
    }

    private companion object { const val LIBRARY = "library?limit=2000&hidden=1" }
}
