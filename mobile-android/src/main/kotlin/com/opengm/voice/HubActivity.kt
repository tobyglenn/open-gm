package com.opengm.voice

import android.app.AlertDialog
import android.app.DatePickerDialog
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.os.Bundle
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate

/** The Hub's requests, to the computer this phone is paired with or to the Hub inside this app. They stop when the pairing changes. */
fun Remote.hub(): HubClient? {
    val route = link; val to = target
    val base = managerBase() ?: return if (!onPhone) null else HubClient { method, path, body, revision ->
        if (route !== link || demoMode) throw HubError("The connection changed. Open this page again.")
        askPhone(method, path, body, revision)
    }
    return HubClient { method, path, body, revision ->
        managerSend(method, base + path, body, to.managerToken, to.managerPin, revision, 120_000) { route === link && !demoMode }
    }
}

/** Asks for the Speediance sign-in. The password goes to the computer over the verified connection and is not kept here. */
fun UiActivity.speedianceSignIn(hub: HubClient, done: () -> Unit) {
    val prefs = getSharedPreferences("hub", 0); var region = prefs.getString("region", "Global") ?: "Global"
    val email = makeInput("Email", prefs.getString("email", "").orEmpty()).apply { inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS; setAutofillHints(View.AUTOFILL_HINT_USERNAME) }
    val password = makeInput("Password", "").apply { inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD; setAutofillHints(View.AUTOFILL_HINT_PASSWORD) }
    val problem = label("", 14f, amber).apply { visibility = View.GONE }
    lateinit var sheet: AlertDialog
    val body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(20), dp(12), dp(20), dp(8)) }
    fun regions(): LinearLayout = sectionRow(Triple("Global", if (region == "Global") greenDark else surfaceAlt) { region = "Global"; body.removeViewAt(3); body.addView(regions(), 3) },
        Triple("Europe", if (region == "EU") greenDark else surfaceAlt) { region = "EU"; body.removeViewAt(3); body.addView(regions(), 3) })
    body.addView(label("Use the email and password for your Speediance app.", 14f, textMuted).apply { setPadding(0, 0, 0, dp(10)) })
    body.addView(email); body.addView(password); body.addView(regions()); body.addView(problem)
    body.addView(label("Global includes the US and Asia. This goes to Speediance over an encrypted connection. Open GM doesn’t save your password.", 13f, textMuted))
    sheet = AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert).setTitle("Sign in to Speediance").setView(ScrollView(this).apply { addView(body) })
        .setNegativeButton("Cancel", null).setPositiveButton("Sign in", null).create()
    sheet.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    sheet.show()
    val go = sheet.getButton(AlertDialog.BUTTON_POSITIVE)
    go.setOnClickListener {
        val who = email.text.toString().trim(); val secret = password.text.toString(); val place = region
        if (who.isEmpty() || secret.isEmpty()) { problem.text = "Enter your email and password."; problem.visibility = View.VISIBLE; return@setOnClickListener }
        go.isEnabled = false; go.text = "Signing in…"; problem.visibility = View.GONE
        Thread {
            val error = try { hub.signIn(who, secret, place); null } catch (e: Exception) { e.message ?: "Sign-in did not work. Try again." }
            runOnUiThread {
                if (isDestroyed) return@runOnUiThread
                if (error == null) { prefs.edit().putString("email", who).putString("region", place).apply(); password.text.clear(); sheet.dismiss(); done() }
                else { go.isEnabled = true; go.text = "Sign in"; problem.text = error; problem.visibility = View.VISIBLE }
            }
        }.start()
    }
}

/** The Hub's pages on a phone: the same as on the Mac and PC, from the computer this phone is paired with. */
class HubActivity : UiActivity() {
    internal lateinit var hub: HubClient
    private lateinit var remote: Remote
    private lateinit var route: LinkRouter
    internal lateinit var content: LinearLayout
    private lateinit var scroll: ScrollView
    private lateinit var heading: TextView
    private lateinit var notice: TextView
    internal lateinit var footer: LinearLayout
    private var page = "today"
    private val typed = mutableMapOf<String, String>()
    private val picked = mutableMapOf<String, String>()
    private var working = 0
    private var picking: ((String) -> Unit)? = null
    private var saving: String? = null
    private val workouts by lazy { HubWorkouts(this) }
    private val training by lazy { HubTraining(this) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        remote = Remote.get(this); route = remote.link
        hub = remote.hub() ?: return finish()
        hub.onSessionChange = { runOnUiThread { if (workouts.closeDraft()) say("The Speediance account changed, so the open workout was closed.", true) } }
        page = savedInstanceState?.getString("page") ?: intent.getStringExtra("page") ?: "today"
        heading = label("", 20f, textPrimary, true).apply { layoutParams = LinearLayout.LayoutParams(0, -2, 1f) }
        notice = label("", 14f, green, true).apply { visibility = View.GONE; setPadding(dp(16), dp(12), dp(16), dp(12)); background = rounded(surfaceAlt, stroke, 12); setOnClickListener { visibility = View.GONE }
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE; layoutParams = LinearLayout.LayoutParams(-1, -2).apply { setMargins(dp(12), 0, dp(12), dp(8)) } }
        content = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(14), dp(6), dp(14), dp(24)); isFocusableInTouchMode = true }
        scroll = ScrollView(this).apply { addView(content); layoutParams = LinearLayout.LayoutParams(-1, 0, 1f) }
        footer = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(14), 0, dp(14), 0) }
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setBackgroundColor(bg)
            addView(LinearLayout(this@HubActivity).apply {
                gravity = Gravity.CENTER_VERTICAL; setPadding(dp(14), dp(8), dp(14), dp(8))
                addView(heading); addView(chip("Pages", surfaceAlt, textPrimary) { choosePage() }.apply { setPadding(dp(16), dp(8), dp(16), dp(8)) })
                addView(chip("Close", surfaceAlt, green) { leave { finish() } }.apply { setPadding(dp(16), dp(8), dp(16), dp(8)); (layoutParams as LinearLayout.LayoutParams).marginStart = dp(8) })
            })
            addView(scroll); addView(notice); addView(footer)
        }
        setContentView(root); keepClearOfBars(root)
        go(page)
    }

    override fun onSaveInstanceState(state: Bundle) { state.putString("page", page); super.onSaveInstanceState(state) }
    override fun onStart() { super.onStart(); if (route !== remote.link) finish() }
    @Deprecated("Deprecated in Java") override fun onBackPressed() { if (workouts.editing) leave { draw() } else finish() }

    /** Asks first when a workout has changes that are not saved. */
    private fun leave(then: () -> Unit) {
        if (workouts.saving) return say("Wait for Speediance to confirm the save first.", true)
        if (!workouts.changed) { workouts.closeDraft(); then() } else ask("Close without saving your workout?", "Close without saving") { workouts.closeDraft(); then() }
    }
    private fun choosePage() = AlertDialog.Builder(this).setItems(PAGES.map { it.second }.toTypedArray()) { _, i -> leave { go(PAGES[i].first) } }.show()

    // Shared by the pages

    internal fun go(to: String) { page = to; heading.text = PAGES.firstOrNull { it.first == to }?.second ?: "Open GM"; notice.visibility = View.GONE; draw(); scroll.scrollTo(0, 0); reload() }
    internal fun top() { scroll.post { scroll.scrollTo(0, 0) } }

    /** Does something with the computer, then draws the page again. What went wrong is shown. */
    internal fun work(then: () -> Unit = {}, block: () -> Unit) {
        working++; draw()
        Thread {
            val error = try { block(); null } catch (e: Exception) { e.message ?: "Something went wrong. Try again." }
            runOnUiThread {
                if (isDestroyed) return@runOnUiThread
                working--
                if (route !== remote.link) return@runOnUiThread finish()
                if (error == null) then() else say(error, true)
                draw()
            }
        }.start()
    }
    internal val busy get() = working > 0
    internal fun say(text: String, bad: Boolean = false) { notice.text = text; notice.setTextColor(if (bad) amber else green); notice.visibility = View.VISIBLE; notice.removeCallbacks(hide); notice.postDelayed(hide, if (bad) 12_000 else 5_000) }
    private val hide = Runnable { notice.visibility = View.GONE }
    internal fun ask(title: String, button: String, action: () -> Unit) { AlertDialog.Builder(this).setMessage(title).setNegativeButton("Cancel", null).setPositiveButton(button) { _, _ -> action() }.show() }

    internal fun section(title: String?, sub: String = "", build: LinearLayout.() -> Unit) { content.addView(card().apply {
        if (title != null) addView(label(title, 17f, textPrimary, true).apply { setPadding(0, 0, 0, dp(if (sub.isEmpty()) 8 else 2)) })
        if (sub.isNotEmpty()) addView(dim(sub))
        build()
    }) }
    internal fun dim(s: String) = label(s, 14f, textMuted).apply { setPadding(0, 0, 0, dp(10)) }
    internal fun strong(s: String, color: Int = textPrimary) = label(s, 15f, color, true)
    internal fun small(name: String, color: Int = surfaceAlt, act: () -> Unit) = Triple(name, color, act)

    internal fun text(key: String) = typed[key].orEmpty()
    internal fun type(key: String, value: String) { typed[key] = value }
    /** What is typed stays while the page is drawn again. */
    internal fun field(key: String, hint: String, number: Boolean = false, tall: Boolean = false, changed: ((String) -> Unit)? = null): EditText = makeInput(hint, text(key)).apply {
        tag = key; contentDescription = null
        if (number) inputType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL
        if (tall) { isSingleLine = false; minLines = 2; maxLines = 6; gravity = Gravity.TOP }
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun afterTextChanged(s: Editable?) { if (typed[key].orEmpty() != s.toString()) { typed[key] = s.toString(); changed?.invoke(s.toString()) } }
        })
    }
    internal fun labeled(name: String, view: View): LinearLayout = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; addView(label(name, 12f, textMuted)); addView(view) }
    internal fun columns(vararg views: View): LinearLayout = LinearLayout(this).apply { views.forEachIndexed { i, v -> addView(v, LinearLayout.LayoutParams(0, -2, 1f).apply { if (i < views.lastIndex) marginEnd = dp(8) }) } }

    internal fun value(key: String, fallback: String) = picked[key] ?: fallback
    internal fun pick(key: String, value: String) { picked[key] = value }
    /** A button that opens a list to choose from. */
    internal fun choice(key: String, name: String, options: List<Pair<String, String>>, fallback: String = options.firstOrNull()?.first.orEmpty(), changed: () -> Unit = { draw() }): View {
        val now = value(key, fallback)
        return fullButton("${options.firstOrNull { it.first == now }?.second ?: name}  ▾", surfaceAlt, textPrimary) {
            AlertDialog.Builder(this).setTitle(name).setSingleChoiceItems(options.map { it.second }.toTypedArray(), options.indexOfFirst { it.first == now }) { d, i -> d.dismiss(); picked[key] = options[i].first; changed() }.show()
        }.apply { contentDescription = "$name: ${options.firstOrNull { it.first == now }?.second ?: "nothing chosen"}" }
    }
    internal fun segments(key: String, options: List<Pair<String, String>>, changed: () -> Unit = { draw() }): View {
        val now = value(key, options[0].first)
        return sectionRow(*options.map { (id, name) -> Triple(name, if (id == now) greenDark else surfaceAlt) { picked[key] = id; changed() } }.toTypedArray())
    }
    internal fun entry(title: String, detail: String, vararg actions: Triple<String, Int, () -> Unit>): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL; setPadding(dp(12), dp(10), dp(12), dp(if (actions.isEmpty()) 10 else 2)); background = rounded(bg, stroke, 12)
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8) }
        addView(strong(title)); if (detail.isNotEmpty()) addView(label(detail, 13f, textMuted))
        if (actions.isNotEmpty()) addView(sectionRow(*actions).apply { setPadding(0, dp(8), 0, 0) })
    }
    internal fun figures(vararg all: Triple<String, String, String>) = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        all.toList().chunked(2).forEach { two -> addView(columns(*two.map { (name, value, more) -> LinearLayout(this@HubActivity).apply {
            orientation = LinearLayout.VERTICAL; setPadding(0, 0, 0, dp(10)); addView(label(value, 24f, textPrimary, true)); addView(label(name, 13f, textMuted)); if (more.isNotEmpty()) addView(label(more, 12f, textMuted))
        } }.toTypedArray())) }
    }
    internal fun ranked(rows: List<Pair<String, Double>>): View = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL; val most = maxOf(rows.maxOfOrNull { it.second } ?: 1.0, 1.0)
        for ((name, n) in rows) addView(LinearLayout(this@HubActivity).apply {
            gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(4), 0, dp(4)); contentDescription = "$name, ${J.figure(n, 0)} sets"
            addView(label(name, 14f), LinearLayout.LayoutParams(dp(100), -2))
            addView(LinearLayout(this@HubActivity).apply {
                addView(View(this@HubActivity).apply { background = rounded(green, Color.TRANSPARENT, 4) }, LinearLayout.LayoutParams(0, dp(10), (n / most).toFloat()))
                addView(View(this@HubActivity), LinearLayout.LayoutParams(0, dp(10), (1 - n / most).toFloat()))
            }, LinearLayout.LayoutParams(0, -2, 1f))
            addView(label(J.figure(n, 0), 14f, textMuted).apply { gravity = Gravity.END }, LinearLayout.LayoutParams(dp(44), -2))
        })
    }
    internal fun signInCard(why: String) = section(null) { addView(dim(why)); addView(fullButton("Sign in to Speediance", green, bg) { signIn() }) }
    internal fun signIn() = speedianceSignIn(hub) { say("Signed in to Speediance."); reload() }
    internal fun date(from: LocalDate, chosen: (LocalDate) -> Unit) = DatePickerDialog(this, { _, y, m, d -> chosen(LocalDate.of(y, m + 1, d)) }, from.year, from.monthValue - 1, from.dayOfMonth).show()

    // Files

    internal fun save(name: String, type: String, text: String) {
        saving = text
        runCatching { @Suppress("DEPRECATION") startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(type).putExtra(Intent.EXTRA_TITLE, name.replace('/', '-')), 1) }
            .onFailure { saving = null; say("This phone has no app for saving files.", true) }
    }
    internal fun openFile(read: (String) -> Unit) {
        picking = read
        runCatching { @Suppress("DEPRECATION") startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*").putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/json", "text/plain", "application/octet-stream")), 2) }
            .onFailure { picking = null; say("This phone has no app for opening files.", true) }
    }
    @Deprecated("Deprecated in Java") override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        val at = data?.data; val text = saving; val read = picking; saving = null; picking = null
        if (result != RESULT_OK || at == null) return
        if (code == 1 && text != null) work({ say("Saved.") }) { (contentResolver.openOutputStream(at, "wt") ?: throw HubError("That place can’t be written to.")).use { it.write(text.toByteArray()) } }
        if (code == 2 && read != null) {
            var found = ""
            work({ read(found) }) {
                val bytes = (contentResolver.openInputStream(at) ?: throw HubError("That file can’t be opened.")).use { s -> val out = java.io.ByteArrayOutputStream(); val part = ByteArray(65536)
                    while (true) { val n = s.read(part); if (n < 0) break; out.write(part, 0, n); if (out.size() > 8 * 1024 * 1024) throw HubError("Choose a workout file of 8 MB or less.") }; out.toByteArray() }
                found = String(bytes)
            }
        }
    }

    // Pages

    internal fun reload() = when (page) {
        "calendar" -> training.loadCalendar()
        "workouts" -> workouts.load()
        "progress" -> training.loadProgress()
        else -> work { when (page) {
            "today" -> { hub.load("account", "dashboard", "health/summary", "activities"); if (hub.behind) { runOnUiThread { draw() }; hub.sync {}; hub.load("dashboard", "activities") } }
            "plan" -> { hub.load("account", "coach", "coach/chat"); runOnUiThread { remember() } }
            "community" -> { hub.load("account", community(), "exercises/mine", "workouts/archive"); if (hub.connected) hub.load("workouts") }
            "notes" -> { hub.load("account", NOTES, "exercises/mine", "helper/config"); if (hub.connected) hub.loadLibrary() }
            "archive" -> hub.load("workouts/archive")
            "food" -> hub.load(food())
            else -> hub.load("account")
        } }
    }

    internal fun draw() {
        if (isDestroyed || !::content.isInitialized) return
        val had = (currentFocus as? EditText)?.let { it.tag as? String }; val at = (currentFocus as? EditText)?.selectionStart ?: 0; val place = scroll.scrollY
        if (had != null) content.requestFocus()   // keeps the keyboard up while the fields are made again
        content.removeAllViews(); footer.removeAllViews()
        if (busy) content.addView(label("Working…", 12f, textMuted).apply { setPadding(0, 0, 0, dp(4)) })
        when (page) {
            "today" -> today(); "calendar" -> training.calendar(); "workouts" -> workouts.draw(); "progress" -> training.progress(); "plan" -> plan()
            "community" -> communityPage(); "notes" -> notes(); "archive" -> archive(); "food" -> foodPage(); else -> files()
        }
        if (had != null) content.findViewWithTag<EditText>(had)?.let { it.requestFocus(); it.setSelection(at.coerceIn(0, it.text.length)) }
            ?: (getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager).hideSoftInputFromWindow(content.windowToken, 0)
        scroll.post { scroll.scrollTo(0, place) }
    }

    private fun today() {
        val s = hub["dashboard"]["stats"]; val h = hub["health/summary"]; val ready = h["readiness"]; val unit = hub["dashboard"]["unit"].text.ifEmpty { "kg" }
        if (hub.loaded("account") && !hub.connected) signInCard("Sign in with your Speediance account to bring in your workouts. You can also log activities and measurements here without signing in.")
        section("Readiness") {
            if (ready["score"].exists) addView(label("${ready["score"].count} of 100", 30f, textPrimary, true))
            if (ready["label"].exists) addView(strong(ready["label"].text))
            for (r in ready["reasons"].texts) addView(label(r, 14f, textMuted))
            addView(label("A rule of thumb from sleep, heart signals and recent training. Not medical advice.", 13f, textMuted).apply { setPadding(0, dp(6), 0, 0) })
        }
        section("Last 7 days") {
            addView(figures(Triple("Sessions", s["sessions_this_week"].count, ""), Triple("Minutes", s["duration_min_this_week"].count, ""), Triple("Volume ($unit)", s["volume_this_week"].count, ""), Triple("Calories", s["calories_this_week"].count, "")))
            val best = s["prs"].dict.toSortedMap()
            addView(dim(if (best.isEmpty()) "No new bests this week." else "New bests: " + best.entries.joinToString(", ") { "${it.key} ${it.value.short} $unit" }))
            addView(fullButton("See all progress", surfaceAlt, textPrimary) { go("progress") })
        }
        section("Body and recovery") {
            val have = METRICS.filter { h["series"].dict[it.first] != null }
            if (have.isEmpty()) addView(dim("Nothing here yet. Sync on the Health tab or record a measurement below.")) else {
                val key = value("metric", "").takeIf { k -> have.any { it.first == k } } ?: have[0].first; pick("metric", key)
                addView(choice("metric", "Measurement", have))
                val points = h["series"][key].list.mapNotNull { p -> J.date(p[0].text)?.let { it to p[1].number } }; val more = h["metrics"][key]["unit"].text
                val line = label(points.lastOrNull()?.let { "${J.figure(it.second, 1)} $more, ${it.first.format(J.DAY)}" }.orEmpty(), 15f, textPrimary, true)
                addView(line); addView(HubChart(this@HubActivity, points, false, have.first { it.first == key }.second + " over time") { i -> i?.let { line.text = "${J.figure(points[it].second, 1)} $more, ${points[it].first.format(J.DAY)}" } })
            }
        }
        section("Cardio") {
            val own = hub["activities"]["activities"].list.filter { it["activity_type"].text in listOf("run", "ride", "walk", "hike", "row", "rowing", "swim", "cardio") }
            if (own.isEmpty()) addView(dim("Runs, rides and walks appear here after a sync from Health Connect."))
            val all = value("cardio", "") == "all"
            for (a in if (all) own else own.take(3)) addView(entry(a["title"].text, activity(a), small("Delete") { ask("Delete this activity?", "Delete") { work({ reload() }) { hub.api("activities/${a["id"].long}", "DELETE") } } }))
            if (own.size > 3) addView(fullButton(if (all) "Show fewer" else "Show all ${own.size}", surfaceAlt, textPrimary) { pick("cardio", if (all) "" else "all"); draw() })
        }
        section("Log an activity") {
            val day = J.date(value("activity-day", "")) ?: LocalDate.now()
            addView(field("activity", "Evening run"))
            addView(columns(choice("activity-kind", "Kind", listOf("run" to "Run", "ride" to "Ride", "walk" to "Walk", "row" to "Row", "strength" to "Strength")),
                fullButton(day.format(J.DAY), surfaceAlt, textPrimary) { date(day) { pick("activity-day", it.toString()); draw() } }))
            addView(columns(labeled("Minutes", field("minutes", "30", true)), labeled("Kilometers", field("km", "5", true)), labeled("Calories", field("calories", "300", true))))
            addView(fullButton("Add activity", green, bg) {
                if (text("activity").isBlank()) return@fullButton say("Give the activity a name.", true)
                val body = JSONObject().put("title", text("activity").trim()).put("activity_type", value("activity-kind", "run")).put("duration_min", J.typed(text("minutes")) ?: 0.0).put("calories", J.typed(text("calories")) ?: 0.0)
                    .put("distance_m", (J.typed(text("km")) ?: 0.0) * 1000).put("activity_date", day.toString())
                work({ listOf("activity", "minutes", "km", "calories").forEach { type(it, "") }; say("Activity added."); reload() }) { hub.api("activities", "POST", body) }
            })
        }
        section("Record a measurement") {
            addView(choice("new-metric", "Measurement", METRICS.map { it.first to if (it.first == "body_weight") "${it.second} ($unit)" else it.second }))
            addView(field("metric-value", "Value", true))
            addView(fullButton("Save measurement", green, bg) {
                val n = J.typed(text("metric-value")) ?: return@fullButton say("Enter a number.", true); val key = value("new-metric", "body_weight")
                work({ type("metric-value", ""); say("Measurement saved."); reload() }) { hub.api("health/metrics", "POST", JSONObject().put("metric_key", key).put("value", n).put("unit", if (key == "body_weight") unit else "")) }
            })
        }
    }

    private fun activity(a: J): String {
        val meters = a["distance_m"].number; val minutes = a["duration_min"].number
        return listOfNotNull(a["activity_date"].day, if (meters > 0) "${J.figure(meters / 1000, 2)} km" else null, if (minutes > 0) "${a["duration_min"].count} min" else null,
            if (meters > 0 && minutes > 0 && a["activity_type"].text != "ride") Math.round(minutes * 60 / (meters / 1000)).let { "%d:%02d per km".format(it / 60, it % 60) } else null,
            a["source"].text.takeIf { it.isNotEmpty() && it != "manual" }?.let { "from ${it.replace('_', ' ')}" }).joinToString(", ")
    }

    // The coach's plan

    private var chosen = mutableMapOf<String, MutableSet<String>>()
    private fun remember() {
        val m = hub["coach"]["memory"]; if (!m.exists) return
        pick("goal", m["goal"].text.ifEmpty { "muscle" }); type("longest", m["minutes"].text); type("avoid", m["avoid"].texts.joinToString(", "))
        chosen = mutableMapOf("days" to m["days"].texts.toMutableSet(), "blocked_days" to m["blocked_days"].texts.toMutableSet(), "injuries" to m["injuries"].texts.toMutableSet())
    }
    private fun chips(key: String, options: List<Pair<String, String>>, across: Int): View = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL; val set = chosen.getOrPut(key) { mutableSetOf() }
        for (row in options.chunked(across)) addView(sectionRow(*row.map { (id, name) -> Triple(name, if (id in set) greenDark else surfaceAlt) { if (!set.remove(id)) set += id; draw() } }.toTypedArray()))
    }
    private fun tell(message: String, claude: Boolean = false) {
        val c = hub["coach"]["claude"]
        if (message.isBlank() || busy) return
        if (!hub["coach"].exists || c["on"].bool && !c["requires_consent"].bool) return say("Update Open Manager before sending coach messages to keep them private.", true)
        work({ type("coach", ""); reload() }) { hub.api("coach/chat", "POST", JSONObject().put("message", message.trim()).apply { if (claude) put("use_claude", true) }) }
    }
    private fun plan() {
        val c = hub["coach"]; val sessions = c["plan"]["sessions"].list; val unit = c["plan"]["unit"].text; val chat = hub["coach/chat"]["messages"].list; val claude = c["claude"]
        section("Coach") {
            if (chat.isEmpty()) addView(dim("Tell the coach your days and time, or what changed. It remembers injuries, movements you dislike, and days you are never free."))
            for (m in chat.takeLast(4)) addView(label(m["content"].text, 15f).apply { val mine = m["role"].text == "user"; setTextIsSelectable(true); setPadding(dp(12), dp(10), dp(12), dp(10)); background = rounded(if (mine) greenDark else surfaceAlt, Color.TRANSPARENT, 14)
                layoutParams = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8); if (mine) marginStart = dp(28) else marginEnd = dp(28) } })
            for (row in listOf("Plan next week", "Make today lighter", "Skip my next session", "How am I doing?").chunked(2)) addView(sectionRow(*row.map { t -> small(t) { tell(t) } }.toTypedArray()))
            addView(field("coach", "I slept badly, make tomorrow lighter", tall = true))
            addView(fullButton("Send", green, bg) { tell(text("coach")) }.apply { isEnabled = !busy })
            addView(dim("Send uses the coach built into Open GM."))
            if (claude["available"].bool && claude["on"].bool && claude["requires_consent"].bool) addView(fullButton("Send this message to Claude…", surfaceAlt, textPrimary) {
                val message = text("coach"); if (message.isBlank()) return@fullButton say("Type a message first.", true)
                ask("Send this message, the last six chat messages, your coach settings and plan names to Anthropic? Your API account will be billed.", "Send to Claude") { if (text("coach") == message) tell(message, true) }
            })
            if (chat.isNotEmpty()) addView(fullButton("Clear chat", surfaceAlt, textPrimary) { ask("Clear the whole chat?", "Clear") { work({ reload() }) { hub.api("coach/chat", "DELETE") } } })
        }
        section("This plan") {
            if (sessions.isEmpty()) {
                if (c.exists && !c["connected"].bool) { addView(dim("Sign in to Speediance first, so the coach can see your exercises and history.")); addView(fullButton("Sign in to Speediance", green, bg) { signIn() }) }
                else addView(dim("No plan yet. Ask for one, such as “Plan next week, 3 days, 45 minutes”."))
            } else addView(fullButton(if (c["unsaved"].bool) "Save to Speediance" else "Saved to Speediance", green, bg) {
                var n = 0
                work({ say(if (n > 0) "$n workout${if (n > 1) "s" else ""} saved and scheduled in Speediance." else "Your calendar is up to date."); reload() }) { n = hub.api("coach/plan/save", "POST")["saved"].int }
            }.apply { isEnabled = c["unsaved"].bool && !busy; alpha = if (isEnabled) 1f else 0.5f })
            for (s in sessions) {
                val status = mapOf("draft" to "not saved yet", "saved" to "on your calendar")[s["status"].text] ?: s["status"].text
                addView(entry("${s["date"].day}, ${s["focus"].text}", listOf(if (s["minutes"].int > 0) "about ${s["minutes"].int} min" else "", status).filter { it.isNotEmpty() }.joinToString(", ") + s["exercises"].list.joinToString("") { e ->
                    val first = e["sets"][0]
                    "\n${e["name"].text}: ${e["sets"].list.size} × ${first["reps"].text}" + (if (e["preset_id"].int == -1) " at ${first["weight"].short} $unit" else "") + if (e["unilateral"].bool) " each side" else ""
                }))
            }
        }
        section("What the coach remembers") {
            addView(label("Goal", 12f, textMuted)); addView(segments("goal", listOf("muscle" to "Muscle", "strength" to "Strength", "endurance" to "Endurance")))
            addView(labeled("Longest session (minutes)", field("longest", "45", true)))
            val week = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun").mapIndexed { i, n -> "$i" to n }
            addView(label("Days you can train", 12f, textMuted)); addView(chips("days", week, 7))
            addView(label("Days that are never free", 12f, textMuted)); addView(chips("blocked_days", week, 7))
            addView(label("Go easy on", 12f, textMuted)); addView(chips("injuries", listOf("Shoulder", "Elbow", "Wrist", "Back", "Knee", "Hip", "Ankle", "Neck").map { it.lowercase() to it }, 4))
            addView(labeled("Movements to leave out, separated by commas", field("avoid", "deadlift, burpee")))
            addView(fullButton("Save", green, bg) {
                fun numbers(k: String) = JSONArray(chosen[k].orEmpty().mapNotNull { it.toIntOrNull() }.sorted())
                val body = JSONObject().put("goal", value("goal", "muscle")).put("minutes", text("longest").toIntOrNull() ?: 45).put("avoid", JSONArray(text("avoid").split(",").map { it.trim() }.filter { it.isNotEmpty() }))
                    .put("days", numbers("days")).put("blocked_days", numbers("blocked_days")).put("injuries", JSONArray(chosen["injuries"].orEmpty().sorted()))
                work({ say("Saved. It applies from the next plan on."); reload() }) { hub.api("coach/memory", "PUT", body) }
            })
        }
    }

    // Community

    private val details = mutableMapOf<Long, J>()
    private fun community(): String { val sort = value("sort", "new"); return "community?q=${HubClient.escape(text("find"))}&kind=${value("kind", "")}&sort=${if (sort == "mine") "new" else sort}&mine=${if (sort == "mine") 1 else 0}" }
    private val search = Runnable { reload() }
    private fun communityPage() {
        val items = hub[community()]["items"].list
        content.addView(field("find", "Search workouts and exercises") { content.removeCallbacks(search); content.postDelayed(search, 400) })
        content.addView(segments("kind", listOf("" to "All", "workout" to "Workouts", "exercise" to "Exercises")) { reload() })
        content.addView(segments("sort", listOf("new" to "Newest", "popular" to "Most copied", "mine" to "Mine")) { reload() })
        if (hub.loaded(community()) && items.isEmpty()) section(null) { addView(dim(if (text("find").isEmpty()) "Nothing here yet. Be the first to share a workout." else "Nothing matches “${text("find")}”.")) }
        for (i in items) section(i["title"].text) {
            val id = i["id"].long; val n = i["copies"].int; val more = details[id]
            addView(dim("${if (i["kind"].text == "exercise") "Exercise" else "${i["exercise_count"].int} exercises"} by ${i["author"].text}, copied $n time${if (n == 1) "" else "s"}"))
            if (i["description"].text.isNotEmpty()) addView(label(i["description"].text, 15f))
            addView(dim(more?.get("exercises")?.list?.joinToString("\n") { e -> "${e["name"].text}: " + e["sets"].list.joinToString(", ") { if (it["unit"].text == "sec") "${it["reps"].text} s" else "${it["reps"].text} × ${it["weight"].short}" } + if (e["cues"].text.isEmpty()) "" else "\n${e["cues"].text}" }
                ?: i["exercises"].texts.joinToString(", ")))
            if (i["tags"].list.isNotEmpty()) addView(dim(i["tags"].texts.joinToString(" ") { "#$it" }))
            addView(fullButton("Copy to my account", green, bg) {
                var x = J(null)
                work({ say(if (x["workout"].exists) "“${x["workout"]["name"].text}” is now in your workouts." else "“${x["exercise"]["name"].text}” is now one of your exercises."); reload() }) { x = hub.api("community/$id/copy", "POST", JSONObject()) }
            })
            addView(sectionRow(small(if (more == null) "See sets" else "Hide sets") { if (details.remove(id) == null) work { val d = hub.api("community/$id")["payload"]; runOnUiThread { details[id] = d } } else draw() },
                if (i["mine"].bool) small("Take down") { ask("Take this down? Copies people made stay with them.", "Take down") { work({ reload() }) { hub.api("community/$id", "DELETE") } } } else small("Report") { report(id) }))
        }
        val mine = hub["workouts"]["workouts"].list.map { "w:${it["code"].text}" to it["name"].text } + hub["workouts/archive"]["workouts"].list.map { "a:${it["id"].text}" to "${it["name"].text} (archive)" } + hub["exercises/mine"]["exercises"].list.map { "e:${it["id"].text}" to "${it["name"].text} (my exercise)" }
        section("Share something", if (remote.onPhone) "This phone is its own Hub, so only you see what you put here. Connect to a computer or a shared Open Manager to share with others." else "Everyone who uses this Open Manager can see and copy it. Your account name and email are never shown.") {
            if (mine.isEmpty()) addView(dim("You have nothing to share yet. Make a workout, or save one of your own exercises, first.")) else {
                addView(choice("share", "Pick a workout or exercise", mine, "") { type("share-title", mine.first { it.first == value("share", "") }.second.removeSuffix(" (archive)").removeSuffix(" (my exercise)")); draw() })
                addView(field("share-title", "Title")); addView(field("share-about", "Who is it for, and how hard is it?", tall = true)); addView(field("share-name", "Name to show (optional)")); addView(field("share-tags", "Tags, separated by commas"))
                addView(fullButton("Share", green, bg) {
                    val what = value("share", ""); if (what.isEmpty() || text("share-title").isBlank()) return@fullButton say("Pick something and give it a title.", true)
                    val b = JSONObject().put("kind", if (what[0] == 'e') "exercise" else "workout").put("title", text("share-title")).put("description", text("share-about")).put("author", text("share-name")).put("tags", JSONArray(text("share-tags").split(",").map { it.trim() }.filter { it.isNotEmpty() }))
                    if (what[0] == 'w') b.put("code", what.drop(2)) else b.put(if (what[0] == 'a') "archive_id" else "my_exercise_id", what.drop(2).toLong())
                    ask("Share “${text("share-title")}” with everyone who uses this Open Manager?", "Share") { work({ pick("share", ""); listOf("share-title", "share-about", "share-tags").forEach { type(it, "") }; say("Shared."); reload() }) { hub.api("community", "POST", b) } }
                })
            }
        }
    }
    private fun report(id: Long) {
        val why = makeInput("What is wrong with it?", "")
        AlertDialog.Builder(this).setTitle("Report this").setView(LinearLayout(this).apply { setPadding(dp(20), dp(12), dp(20), 0); addView(why) }).setNegativeButton("Cancel", null)
            .setPositiveButton("Report") { _, _ -> val reason = why.text.toString(); work({ say("Thanks. It is hidden once five people report it.") }) { hub.api("community/$id/report", "POST", JSONObject().put("reason", reason)) } }.show()
    }

    // Notes and my own exercises

    /** Finds a Speediance exercise while you type. */
    private fun exercise(key: String, hint: String): View = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        val found = LinearLayout(this@HubActivity).apply { orientation = LinearLayout.VERTICAL }
        fun look(name: String) {
            found.removeAllViews()
            if (name.length < 2 || hub.library.containsKey(name)) return
            val names = hub.library.keys.filter { it.contains(name, true) }.sortedWith(compareBy({ it.length }, { it })).take(5)
            for (n in names) found.addView(fullButton(n, surfaceAlt, textPrimary) { type(key, n); draw() })
            if (names.isEmpty()) found.addView(dim(if (hub.library.isEmpty()) "Sign in to Speediance to see its exercises." else "No exercise has that name."))
        }
        addView(field(key, hint) { look(it) }); addView(found); look(text(key))
    }
    private fun notes() {
        val c = hub["helper/config"]; val sent = c["last_push"]; val all = hub[NOTES]["items"].list; val lib = hub.library
        section("Notes on the Gym Monster", "A note pops up on the machine when that exercise starts.") {
            addView(exercise("note-exercise", "Exercise")); addView(field("note", "Elbows in, pause at the bottom", tall = true))
            addView(fullButton("Save note", green, bg) {
                val name = text("note-exercise"); val note = text("note"); if (name.isBlank() || note.isBlank()) return@fullButton say("Pick an exercise and type a note.", true)
                val known = all.firstOrNull { it["exercise_name"].text == name }?.get("exercise_id")?.text
                work({ type("note-exercise", ""); type("note", ""); say("Note saved."); content.postDelayed({ reload() }, 600) }) { hub.api("exercises/${HubClient.escape(known ?: hub.exerciseId(name))}/note", "PUT", JSONObject().put("exercise_name", name).put("note", note)) }
            })
            addView(fullButton("Send to machine now", surfaceAlt, textPrimary) { var r = J(null); work({ say("${r["synced_count"].int} notes and ${r["exercises"].int} exercises sent to the machine."); reload() }) { r = hub.api("helper/notes/sync", "POST") } })
            addView(dim(if (c["host"].text.isEmpty()) if (remote.onPhone) "Pair this phone with your Gym Monster, and your notes go to it by themselves." else "Your computer has no Gym Monster saved yet. Set it up there, and your notes go to the machine by themselves." else if (!sent.exists) "Notes are sent as soon as you save them." else if (sent["ok"].bool) "The last change reached the machine." else "The machine did not answer last time. It gets everything on the next change, or press Send to machine now."))
            for (p in all) {
                val id = p["exercise_id"].text; val title = p["exercise_name"].text.ifEmpty { lib.entries.firstOrNull { it.value == id }?.key ?: id }
                addView(entry(title, p["note"].text, small("Edit") { type("note-exercise", title); type("note", p["note"].text); draw(); top() },
                    small("Delete") { ask("Delete the note for $title?", "Delete") { work({ reload() }) { hub.api("exercises/${HubClient.escape(id)}/note", "PUT", JSONObject().put("note", "")) } } }))
            }
        }
        section("My own exercises", "Give a library exercise your own name, cues and starting sets. The machine still shows its library name.") {
            for ((k, v) in listOf("own-sets" to "3", "own-reps" to "10", "own-weight" to "20", "own-rest" to "60")) if (k !in typed) type(k, v)
            addView(field("own", "Paused bench press")); addView(exercise("own-base", "Based on this library exercise")); addView(field("own-cues", "Cues", tall = true))
            addView(columns(labeled("Sets", field("own-sets", "3", true)), labeled("Reps", field("own-reps", "10", true)), labeled("Weight", field("own-weight", "20", true)), labeled("Rest (s)", field("own-rest", "60", true))))
            addView(fullButton("Save exercise", green, bg) {
                if (text("own").isBlank() || text("own-base").isBlank()) return@fullButton say("Give it a name and pick the exercise it is based on.", true)
                val sets = JSONArray(List((text("own-sets").toIntOrNull() ?: 3).coerceIn(1, 20)) { JSONObject().put("reps", text("own-reps").toIntOrNull() ?: 10).put("weight", J.typed(text("own-weight")) ?: 0.0).put("rest", text("own-rest").toIntOrNull() ?: 60) })
                val name = text("own"); val base = text("own-base"); val cues = text("own-cues")
                work({ listOf("own", "own-base", "own-cues").forEach { type(it, "") }; say("Exercise saved. Find it when you add exercises to a workout."); reload() }) { hub.api("exercises/mine", "POST", JSONObject().put("name", name).put("base_id", hub.exerciseId(base)).put("cues", cues).put("sets", sets)) }
            })
            for (e in hub["exercises/mine"]["exercises"].list) { val first = e["sets"][0]
                addView(entry(e["name"].text, "Based on ${e["base_name"].text}, ${e["sets"].list.size} × ${first["reps"].text} at ${first["weight"].short} ${e["unit"].text}" + if (e["cues"].text.isEmpty()) "" else "\n${e["cues"].text}",
                    small("Delete") { ask("Delete this exercise? Workouts that use it stay as they are.", "Delete") { work({ reload() }) { hub.api("exercises/mine/${e["id"].long}", "DELETE") } } })) }
        }
    }

    // Archive, food and files

    private fun archive() = section("Archive", "Speediance keeps 50 workouts. The archive has no limit. Keep a copy with More on the Workouts page, and bring it back here.") {
        val all = hub["workouts/archive"]["workouts"].list
        if (all.isEmpty()) addView(dim("The archive is empty."))
        for (w in all) { val id = w["id"].long
            addView(entry(w["name"].text, w["exercises"].list.joinToString(", ") { e -> e["name"].text.ifEmpty { e["title"].text.ifEmpty { "#${e["groupId"].text}" } } },
                small("Put in Speediance", greenDark) { work({ say("It is in your Speediance workouts.") }) { hub.api("workouts/archive/$id/push", "POST") } },
                small("Delete") { ask("Delete ${w["name"].text} from the archive? This cannot be undone.", "Delete") { work({ reload() }) { hub.api("workouts/archive/$id", "DELETE") } } })) }
    }

    private fun food() = "nutrition/entries?date=${LocalDate.now()}"
    private fun foodPage() = section("Food today") {
        val r = hub[food()]; val t = r["totals"]; val g = r["targets"]
        fun goal(name: String, key: String, unit: String) = Triple(name, t[key].count + unit, "of ${g[key].count}$unit")
        addView(figures(goal("Calories", "calories", ""), goal("Protein", "protein_g", " g"), goal("Carbs", "carbs_g", " g"), goal("Fat", "fat_g", " g")))
        addView(field("food", "2 eggs and toast with coffee"))
        addView(fullButton("Add", green, bg) {
            val what = text("food"); if (what.isBlank()) return@fullButton say("Type what you ate.", true); var none = false
            work({ type("food", ""); if (none) say("Saved, but none of these foods are in the built-in list, so it counts as 0.", true) else say("Added."); reload() }) {
                val e = hub.api("nutrition/describe", "POST", JSONObject().put("text", what)).v as? JSONObject ?: throw HubError("Open Manager did not read that. Try again.")
                hub.api("nutrition/entries", "POST", e.put("entry_date", LocalDate.now().toString())); none = J(e)["calories"].number == 0.0
            }
        })
        addView(dim("Calories and protein are rough estimates from a small built-in food list."))
        for (e in r["entries"].list) addView(entry(e["description"].text, "${e["calories"].count} kcal, ${e["protein_g"].count} g protein", small("Delete") { work({ reload() }) { hub.api("nutrition/entries/${e["id"].long}", "DELETE") } }))
    }

    private var understood: J? = null
    private fun files() {
        section("Take your data with you", "Choose where to keep each file.") {
            for (two in EXPORTS.chunked(2)) addView(sectionRow(*two.map { (path, name, file) -> small(name) { var made = ""; work({ save(file, "application/octet-stream", made) }) { made = hub.download(path) } } }.toTypedArray()))
        }
        section("Check a voice command", "Shows how a sentence is understood. Nothing is sent to the machine.") {
            addView(segments("say-mode", listOf("free_lift" to "Free Lift", "guided" to "Guided", "pilates" to "Pilates", "rowing" to "Rowing")))
            addView(toggle("Needs “Fred” first", "", value("say-wake", "") == "on") { pick("say-wake", if (it) "on" else "") })
            addView(field("say", "Change 5 to 10 pounds and then turn on"))
            addView(fullButton("Check", green, bg) {
                if (text("say").isBlank()) return@fullButton
                val b = JSONObject().put("utterance", text("say")).put("mode", value("say-mode", "free_lift")).put("wake_word_enabled", value("say-wake", "") == "on")
                work { val u = hub.api("voice/parse", "POST", b); runOnUiThread { understood = u } }
            })
            understood?.let { u ->
                val list = (if (u["actions"].exists) u["actions"] else u["commands"]).list
                if (list.isEmpty()) addView(label(if (u["reason"].text == "too_many_actions") "That is too many commands in one sentence." else if (value("say-wake", "") == "on" && !text("say").contains("fred", true)) "Say “Fred” first." else "Not understood. The Gym Monster would do nothing.", 15f, amber))
                list.forEachIndexed { i, a ->
                    val more = a["params"].dict.filter { it.value.text.isNotEmpty() }.toSortedMap().entries.joinToString(", ") { "${it.key.replace('_', ' ')} ${it.value.text}" }
                    addView(label("${i + 1}. ${a["action"].text.replace('_', ' ')}${if (more.isEmpty()) "" else " ($more)"}", 15f).apply { typeface = Typeface.DEFAULT })
                }
            }
        }
    }

    companion object {
        /** In the same order and with the same names as on the iPhone. */
        val PAGES = listOf("today" to "Today", "calendar" to "Calendar", "workouts" to "Workouts", "progress" to "Progress", "plan" to "Plan", "community" to "Community", "notes" to "Notes", "archive" to "Archive", "food" to "Food", "files" to "Files")
        private const val NOTES = "exercises/prefs?notes_only=1"
        private val METRICS = listOf("body_weight" to "Body weight", "body_fat" to "Body fat (%)", "resting_hr" to "Resting heart rate", "hrv" to "Heart rate variability", "sleep_hours" to "Sleep (hours)", "sleep_score" to "Sleep score", "recovery" to "Recovery score",
            "vo2max" to "VO₂ max", "steps" to "Steps", "crf" to "Fitness (CRF)", "strength_score" to "Strength score", "wellness_monitor" to "Wellness Monitor", "wellness_age" to "Wellness age")
        private val EXPORTS = listOf(Triple("exports/sets.csv", "Every set", "sets.csv"), Triple("exports/history.csv", "Sessions", "history.csv"), Triple("exports/workouts.csv", "Archive", "workouts.csv"), Triple("exports/nutrition.csv", "Food", "nutrition.csv"),
            Triple("exports/garmin.tcx", "Garmin", "garmin.tcx"), Triple("exports/home-assistant", "Home Assistant", "home-assistant.json"), Triple("calendar.ics", "Calendar", "calendar.ics"), Triple("openapi.json", "API description", "openapi.json"))
    }
}
