package com.opengm.voice

import android.app.AlertDialog
import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.view.Gravity
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import org.json.JSONObject
import java.text.NumberFormat

/** The three Open Manager tabs share a destination. Never carry data or an in-flight import to another one. */
class TrainingPages(
    private val ui: UiActivity,
    private val remote: Remote,
    private val page: LinearLayout,
    private val scroll: ScrollView,
    private val connect: () -> Unit,
    private val computers: () -> List<Pair<String, () -> Unit>>,
    private val privacy: () -> Unit,
    withMic: (() -> Unit) -> Unit
) {
    private val builder = WorkoutBuilder(ui, remote, withMic)
    fun closeBuilder() = builder.close()
    fun stopBuilderSpeech() = builder.stopSpeech()
    private var route = remote.link
    private var selected = "remote"
    private var dashboard: JSONObject? = null
    private var health: JSONObject? = null
    private var dashboardError = ""
    private var healthError = ""
    private var healthStatus = ""
    private var syncing = false
    private var consent: LinkRouter? = null
    private var coachError = ""
    private var claudeAvailable = false
    private var coachConsentSupported: Boolean? = null
    private var loaded = false
    private var sending = false
    private val pending = mutableSetOf<String>()
    private val messages = mutableListOf<Pair<String, String>>()
    private var draft = ""
    private var editor: EditText? = null
    private var calendar: TrainingCalendar? = null
    private var account: J? = null

    fun reset() {
        closeBuilder()
        calendar?.dismiss()
        calendar = null
        route = remote.link
        dashboard = null
        account = null
        health = null
        dashboardError = ""
        healthError = ""
        healthStatus = ""
        syncing = false
        consent = null
        coachError = ""
        claudeAvailable = false
        coachConsentSupported = null
        loaded = false
        sending = false
        pending.clear()
        messages.clear()
        editor = null
        draft = ""
    }

    fun show(tab: String) {
        if (route !== remote.link) reset()
        rememberDraft()
        selected = tab
        if (tab == "remote") return
        if (remote.demoMode) {
            dashboard = DemoData.dashboard()
            health = DemoData.health()
        }
        render()
        if (remote.demoMode || !remote.hasHub) return
        when (tab) {
            "dashboard" -> refreshDashboard()
            "health" -> refreshHealth()
            "coach" -> if (!sending) {
                claudeAvailable = false
                coachConsentSupported = null
                history()
                fetch("coachOptions", "/api/v1/coach") { result ->
                    val options = result.optJSONObject("claude")
                    coachConsentSupported = options?.opt("requires_consent") == true
                    claudeAvailable = coachConsentSupported == true && options?.opt("on") == true && options.opt("available") == true
                    refresh("coach")
                }
            }
        }
    }

    private fun rememberDraft() {
        editor?.let { draft = it.text.toString() }
        editor = null
    }

    private fun refresh(tab: String) {
        if (selected == tab && route === remote.link && !ui.isDestroyed) render()
    }

    private fun render() = with(ui) {
        rememberDraft()
        page.removeAllViews()
        val title = when (selected) { "dashboard" -> "Training overview"; "coach" -> "Coach"; else -> "Health" }
        page.addView(label(title, 23f, textPrimary, true).apply { setPadding(0, dp(6), 0, dp(4)) })
        if (remote.demoMode) {
            val explanation = when (selected) {
                "coach" -> "Demo Mode · Sample replies stay on this phone."
                "health" -> "Sample data · Health Connect is off in Demo Mode."
                else -> "Demo Mode · Sample workout data"
            }
            page.addView(label(explanation, 14f, amber).apply { setPadding(0, dp(2), 0, dp(14)) })
        } else if (!remote.hasHub) {
            page.addView(card().apply {
                addView(label(when (selected) {
                    "coach" -> "Connect Open Manager to plan your week, revisit your conversation and adjust workouts."
                    "health" -> "Connect Open Manager to see recovery trends and choose which Health Connect records to sync."
                    else -> "Connect Open Manager to see your activity, training streak and personal records."
                }, 15f, textMuted).apply { setPadding(0, 0, 0, dp(14)) })
                val found = computers()
                for ((name, pair) in found) addView(fullButton("Connect to $name", green, bg, pair))
                if (found.isEmpty()) addView(label("Looking for a Mac or PC with Open GM on this Wi-Fi…", 14f, textMuted).apply { setPadding(0, 0, 0, dp(10)) })
                addView(fullButton("Other ways to connect", surfaceAlt, textPrimary, connect))
                if (selected == "health") addView(fullButton("Privacy", surfaceAlt, textPrimary, privacy))
            })
            return@with
        }
        when (selected) {
            "dashboard" -> renderDashboard()
            "health" -> renderHealth()
            "coach" -> renderCoach()
        }
    }

    private fun number(n: Double): String = NumberFormat.getNumberInstance().apply { maximumFractionDigits = 1 }.format(n)

    private fun pair(l1: String, v1: String, l2: String, v2: String) = with(ui) {
        page.addView(LinearLayout(ui).apply {
            orientation = LinearLayout.HORIZONTAL
            listOf(l1 to v1, l2 to v2).forEachIndexed { i, (key, value) ->
                addView(card().apply {
                    layoutParams = LinearLayout.LayoutParams(0, -2, 1f).apply {
                        bottomMargin = dp(10)
                        if (i == 0) marginEnd = dp(8)
                    }
                    addView(label(key, 13f, textMuted))
                    addView(label(value, 22f, textPrimary, true))
                })
            }
        })
    }

    private fun row(name: String, value: String) = with(ui) {
        LinearLayout(ui).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(7), 0, dp(7))
            addView(label(name, 15f).apply { layoutParams = LinearLayout.LayoutParams(0, -2, 1f) })
            addView(label(value, 16f, green, true))
        }
    }

    private fun renderDashboard() = with(ui) {
        if (dashboardError.isNotEmpty()) {
            page.addView(label(dashboardError, 14f, amber).apply { setPadding(0, 0, 0, dp(10)) })
            if (remote.managerBase() != null && PhoneHub.available(ui)) page.addView(fullButton("Use this phone instead", green, bg) { remote.away = true; again() })
        }
        val data = dashboard
        if (data != null) {
            val today = data.optJSONObject("today") ?: JSONObject()
            val stats = data.optJSONObject("stats") ?: JSONObject()
            val unit = data.optString("unit")
            val days = data.optInt("window_days", 7)
            page.addView(card().apply {
                addView(label("Today", 14f, green, true))
                addView(label("${number(today.optDouble("volume", 0.0))} $unit", 34f, textPrimary, true))
                val count = today.optInt("sessions")
                addView(label("$count ${if (count == 1) "session" else "sessions"}  ·  ${number(today.optDouble("duration_min", 0.0))} min  ·  ${number(today.optDouble("calories", 0.0))} kcal", 14f, textMuted))
            })
            if (remote.demoMode) {
                page.addView(fullButton("Training calendar", green, bg) { calendar = TrainingCalendar(ui, remote).also { it.show() } })
                page.addView(fullButton("My workouts", surfaceAlt, textPrimary) { calendar = TrainingCalendar(ui, remote).also { it.show(saved = true) } })
            } else {
                val signedOut = account?.get("connected")?.exists == true && !account!!["connected"].bool
                val found = if (remote.onPhone && !remote.target.hasManager) computers() else emptyList()
                if (signedOut) page.addView(card().apply {
                    addView(label(if (remote.onPhone) "Sign in to Speediance" else "Your computer isn’t signed in to Speediance", 16f, textPrimary, true))
                    addView(label(if (!remote.onPhone) "Sign in here once. This phone and the computer then both show your workouts."
                        else "Your workouts, calendar and history, right on this phone. No computer is needed.", 14f, textMuted).apply { setPadding(0, dp(4), 0, dp(10)) })
                    addView(fullButton("Sign in", green, bg) { remote.hub()?.let { ui.speedianceSignIn(it) { remote.signedIn(); refreshDashboard() } } })
                })
                if (found.isNotEmpty()) page.addView(card().apply {
                    addView(label("Open GM is on a computer nearby", 16f, textPrimary, true))
                    addView(label("Connect to share its training data. If either one is signed in to Speediance, the other is too.", 14f, textMuted).apply { setPadding(0, dp(4), 0, dp(10)) })
                    for ((name, pair) in found) addView(fullButton("Connect to $name", surfaceAlt, textPrimary, pair))
                })
                if (remote.away) page.addView(card().apply {
                    addView(label("Showing what’s on this phone, because your computer can’t be reached.", 14f, textMuted).apply { setPadding(0, 0, 0, dp(10)) })
                    addView(fullButton("Try the computer again", surfaceAlt, textPrimary) { remote.away = false; again() })
                })
                for (two in HubActivity.PAGES.chunked(2)) page.addView(sectionRow(*two.map { (id, name) -> Triple(name, surfaceAlt) { ui.startActivity(Intent(ui, HubActivity::class.java).putExtra("page", id)) } }.toTypedArray()))
            }
            page.addView(label("Last $days days", 16f, textPrimary, true).apply { setPadding(0, dp(4), 0, dp(10)) })
            val streak = stats.optInt("streak_days")
            pair("Streak", "$streak ${if (streak == 1) "day" else "days"}", "Volume", "${number(stats.optDouble("volume_this_week", 0.0))} $unit")
            pair("Sessions", stats.optInt("sessions_this_week").toString(), "Training time", "${number(stats.optDouble("duration_min_this_week", 0.0))} min")
            stats.optJSONObject("prs")?.takeIf { it.length() > 0 }?.let { records ->
                page.addView(card().apply {
                    addView(label("Personal records", 16f, textPrimary, true))
                    for (name in records.keys().asSequence().sorted()) addView(row(name, "${number(records.optDouble(name))} $unit"))
                })
            }
        } else if (dashboardError.isEmpty()) page.addView(label("Loading your training…", 14f, textMuted))
        if (remote.onPhone && account?.get("connected")?.bool == true) page.addView(fullButton("Sign out of Speediance", surfaceAlt, textMuted) { signOut() })
        if (!remote.demoMode) page.addView(fullButton("Refresh", surfaceAlt, textPrimary) { refreshDashboard() })
    }

    private fun renderCoach() = with(ui) {
        if (coachError.isNotEmpty()) {
            page.addView(label(coachError, 14f, amber))
            if (!loaded) page.addView(fullButton("Retry history", surfaceAlt, textPrimary) { history() })
        }
        page.addView(card().apply {
            if (messages.isEmpty()) {
                addView(label("Plan your week", 18f, textPrimary, true))
                addView(label("Tell Coach how many days you can train, how you slept or which session you missed.", 15f, textMuted)
                    .apply { setPadding(0, dp(6), 0, dp(8)) })
                if (remote.demoMode) {
                    for (text in listOf("I can train three days this week.", "I slept poorly last night.", "I missed a session.")) {
                        addView(fullButton(text, surfaceAlt, textPrimary) { send(text) })
                    }
                } else addView(label("Send message uses ${if (remote.onPhone) "the coach built into this app" else "your Open Manager’s local coach"}.", 13f, textMuted))
            }
            for ((role, text) in messages) {
                val user = role == "user"
                addView(label(text, 15f, Color.WHITE).apply {
                    setPadding(dp(12), dp(10), dp(12), dp(10))
                    background = rounded(if (user) greenDark else surfaceAlt, Color.TRANSPARENT, 14)
                    layoutParams = LinearLayout.LayoutParams(-1, -2).apply {
                        bottomMargin = dp(8)
                        if (user) marginStart = dp(28) else marginEnd = dp(28)
                    }
                })
            }
            if (sending || "history" in pending) addView(label(if (sending) "Waiting for Coach…" else "Loading your conversation…", 13f, textMuted))
        })
        page.addView(card().apply {
            if (!remote.demoMode) {
                if (!remote.onPhone) addView(fullButton("Build by voice", surfaceAlt, textPrimary) { builder.open() })
            }
            val input = makeInput("Ask Coach…", draft).apply {
                isSingleLine = false
                maxLines = 5
                filters = arrayOf(android.text.InputFilter.LengthFilter(2000))
                setSelection(text.length)
            }
            editor = input
            addView(input)
            if (!remote.demoMode && coachConsentSupported == false) {
                addView(label("Update Open Manager and reopen Coach. Sending is paused until the manager can enforce your sharing choice.", 14f, amber))
            }
            val available = !sending && "history" !in pending && (remote.demoMode || coachConsentSupported == true)
            addView(fullButton("Send message", green, bg) { send(input.text.toString()) }
                .apply { isEnabled = available; alpha = if (isEnabled) 1f else 0.5f })
            if (!remote.demoMode && claudeAvailable) {
                addView(fullButton("Send with Claude…", surfaceAlt, textPrimary) {
                    val message = input.text.toString().trim()
                    val destination = remote.link
                    if (message.isBlank()) return@fullButton
                    AlertDialog.Builder(ui).setTitle("Share this message with Anthropic?")
                        .setMessage("Open Manager will send this message, your recent Coach conversation, Coach settings and training plan to Anthropic for a reply from Claude. This choice applies only to this message.")
                        .setNegativeButton("Cancel", null)
                        .setPositiveButton("Send to Claude") { _, _ ->
                            if (destination === remote.link && !remote.demoMode && claudeAvailable && selected == "coach" &&
                                editor?.text?.toString()?.trim() == message) send(message, useClaude = true)
                        }.show()
                }.apply { isEnabled = available })
                addView(label("Send message stays ${if (remote.onPhone) "on this phone" else "in Open Manager"}. Claude needs separate permission for each message.", 13f, textMuted))
            }
        })
    }

    private fun bottom() {
        if (selected == "coach" && messages.isNotEmpty()) scroll.post { if (selected == "coach") scroll.fullScroll(View.FOCUS_DOWN) }
    }

    private fun send(text: String, useClaude: Boolean = false) {
        val msg = text.trim()
        if (msg.isBlank() || sending || "history" in pending || !remote.demoMode && coachConsentSupported != true) return
        messages += "user" to msg
        draft = ""
        editor = null
        coachError = ""
        if (remote.demoMode) {
            messages += "assistant" to DemoData.coach(msg)
            refresh("coach")
            bottom()
            return
        }
        sending = true
        refresh("coach")
        bottom()
        val body = JSONObject().put("message", msg)
        if (useClaude) body.put("use_claude", true)
        fetch("message", "/api/v1/coach/chat", body) { r ->
            sending = false
            val reply = r.optJSONObject("reply")?.optString("reply").orEmpty()
            if (reply.isBlank()) {
                messages.removeAt(messages.lastIndex)
                if (editor?.text.isNullOrEmpty() && draft.isEmpty()) { editor = null; draft = msg }
                coachError = r.optString("error", "Coach did not answer. Check your conversation before resending.")
            } else {
                loaded = true
                messages += "assistant" to reply
            }
            refresh("coach")
            if (coachError.isEmpty()) bottom() else scroll.post { if (selected == "coach") scroll.scrollTo(0, 0) }
        }
    }

    private fun history() {
        fetch("history", "/api/v1/coach/chat") { r ->
            val list = r.optJSONArray("messages")
            if (list == null) coachError = r.optString("error", "Could not load your conversation.")
            else {
                loaded = true
                coachError = ""
                messages.clear()
                for (i in 0 until list.length()) {
                    val m = list.optJSONObject(i) ?: continue
                    messages += m.optString("role") to m.optString("content")
                }
            }
            refresh("coach")
            bottom()
        }
        refresh("coach")
    }

    private fun renderHealth() = with(ui) {
        val ready = health?.optJSONObject("readiness")
        page.addView(card().apply {
            addView(label("Readiness estimate", 14f, green, true))
            val score = ready?.takeUnless { it.isNull("score") }?.let { "${it.optInt("score")} · ${it.optString("label")}" }
            addView(label(score ?: if (health == null && healthError.isEmpty()) "Loading…" else "No estimate yet", 26f, textPrimary, true))
            ready?.optJSONArray("reasons")?.let { a -> for (i in 0 until a.length()) addView(label(a.optString(i), 14f, textMuted)) }
        })
        health?.optJSONObject("metrics")?.takeIf { it.length() > 0 }?.let { metrics ->
            page.addView(card().apply {
                addView(label("Latest measurements", 16f, textPrimary, true))
                for (k in metrics.keys().asSequence().sorted()) {
                    val item = metrics.optJSONObject(k) ?: continue
                    if (item.isNull("value")) continue
                    val name = mapOf("hrv" to "Heart rate variability", "resting_hr" to "Resting heart rate", "sleep_hours" to "Sleep", "vo2max" to "VO₂ max")[k]
                        ?: k.replace('_', ' ').replaceFirstChar { it.uppercase() }
                    val unit = item.optString("unit").takeUnless { it == "steps" }.orEmpty()
                    addView(row(name, "${number(item.optDouble("value"))} $unit".trim()))
                }
            })
        }
        if (healthError.isNotEmpty()) page.addView(label(healthError, 14f, amber))
        if (healthStatus.isNotEmpty()) page.addView(label(healthStatus, 14f, green))
        page.addView(card().apply {
            addView(label("Health Connect", 16f, textPrimary, true))
            addView(label(if (remote.demoMode) "Connect your own Open Manager outside Demo Mode to choose which records to sync." else HEALTH_USE, 14f, textMuted)
                .apply { setPadding(0, dp(6), 0, dp(12)) })
            if (!remote.demoMode) {
                addView(fullButton(if (syncing) "Syncing…" else "Sync from Health Connect", blue, Color.WHITE) { confirmHealth() }.apply { isEnabled = !syncing })
                if (Build.VERSION.SDK_INT >= 34) addView(fullButton("Manage access", surfaceAlt, textPrimary) {
                    runCatching {
                        startActivity(Intent(android.health.connect.HealthConnectManager.ACTION_MANAGE_HEALTH_PERMISSIONS)
                            .putExtra(Intent.EXTRA_PACKAGE_NAME, packageName))
                    }.recoverCatching {
                        startActivity(Intent("android.health.connect.action.HEALTH_HOME_SETTINGS"))
                    }.onFailure {
                        healthError = "Open Health Connect in Android settings to manage access."
                        refresh("health")
                    }
                })
            }
            addView(fullButton("Privacy", surfaceAlt, textPrimary, privacy))
        })
        page.addView(label("For fitness tracking only. This app is not a medical device. Ask a health professional for medical advice.", 13f, textMuted))
    }

    private fun confirmHealth() {
        if (remote.demoMode || syncing || consent != null) return
        if (!remote.hasHub) return
        val destination = remote.managerBase() ?: "The Hub on this phone"
        val unavailable = HealthSync.unavailableReason()
        if (unavailable != null) { healthError = unavailable; refresh("health"); return }
        val requested = remote.link
        AlertDialog.Builder(ui).setTitle(if (remote.onPhone) "Keep in Open GM?" else "Send to Open Manager?")
            .setMessage("$HEALTH_USE\n\nDestination\n$destination")
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Continue") { _, _ ->
                if (requested === remote.link && !remote.demoMode && !syncing) {
                    consent = requested
                    if (HealthSync.anyGranted(ui)) onHealthPermission()
                    else ui.requestPermissions(HealthSync.PERMISSIONS, 2003)
                }
            }.show()
    }

    fun onHealthPermission() {
        val request = consent ?: return
        consent = null
        if (request !== remote.link || remote.demoMode || syncing) return
        if (!HealthSync.anyGranted(ui)) {
            healthError = "Allow at least one type of data in Health Connect to sync."
            refresh("health")
            return
        }
        syncing = true
        healthError = ""
        healthStatus = "Reading Health Connect…"
        refresh("health")
        Thread {
            val result = runCatching { HealthSync.collect(ui) }
            ui.runOnUiThread {
                if (ui.isDestroyed || request !== remote.link || remote.demoMode) return@runOnUiThread
                val data = result.getOrNull()
                if (data == null || (data.getJSONArray("metrics").length() == 0 && data.getJSONArray("activities").length() == 0)) {
                    syncing = false
                    healthStatus = ""
                    healthError = if (data == null) "Health Connect could not be read. Check access and try again."
                        else "No records to sync in the last 30 days. Check your Health Connect sources and permissions."
                    refresh("health")
                    return@runOnUiThread
                }
                healthStatus = if (remote.onPhone) "Saving…" else "Sending to Open Manager…"
                refresh("health")
                fetch("sync", "/api/v1/health/import", data) { r ->
                    syncing = false
                    healthStatus = ""
                    if (!r.has("imported_metrics")) {
                        healthError = r.optString("error", "Sync failed. Check your write permissions in Open Manager.")
                    } else {
                        val skipped = r.optInt("skipped")
                        healthStatus = "Synced ${r.optInt("imported_metrics")} measurements and ${r.optInt("imported_activities")} activities." +
                            if (skipped > 0) " $skipped skipped." else ""
                        refreshHealth()
                    }
                    refresh("health")
                }
            }
        }.start()
    }

    /** The list of nearby computers changed. */
    fun computersChanged() { if (selected != "remote" && !remote.demoMode && remote.managerBase() == null) refresh(selected) }

    private fun refreshDashboard() {
        readDashboard()
        fetch("account", "/api/v1/account") { r -> account = J(r); refresh("dashboard"); shareSignIn(); catchUp() }
    }
    /** The Hub in use changed between the computer's and this phone's. */
    private fun again() { reset(); show(selected) }
    private fun signOut() = AlertDialog.Builder(ui).setTitle("Sign out of Speediance?").setMessage("Your notes, food and records stay on this phone.")
        .setNegativeButton("Cancel", null).setPositiveButton("Sign out") { _, _ -> fetch("signOut", "/api/v1/account/logout", JSONObject()) { again() } }.show()
    private fun shareSignIn() {
        val at = remote.link
        if (remote.managerBase() == null || account?.get("connected")?.exists != true || !pending.add("share")) return
        Thread {
            val changed = runCatching { remote.shareSignIn() }.getOrDefault(false)
            ui.runOnUiThread { if (!ui.isDestroyed && at === remote.link && route === at) { pending.remove("share"); if (changed) refreshDashboard() } }
        }.start()
    }
    /** Brings in finished sessions once, so the first look after signing in isn't a row of zeros. */
    private fun catchUp() {
        val at = remote.link; val hub = remote.hub() ?: return
        if (account?.get("connected")?.bool != true || !pending.add("catchUp")) return
        Thread {
            val read = try { hub.refreshAccount(); if (hub.behind) hub.sync {} else 0 } catch (_: Exception) { 0 }  // Progress says what went wrong
            ui.runOnUiThread { if (!ui.isDestroyed && at === remote.link && route === at) { pending.remove("catchUp"); if (read > 0) readDashboard() } }
        }.start()
    }
    private fun readDashboard() = fetch("dashboard", "/api/v1/dashboard") { r ->
        if (!r.has("stats") || !r.has("today")) {
            dashboardError = r.optString("error", "Could not read training data from this manager.")
            dashboard = null
        } else {
            dashboard = r
            dashboardError = ""
        }
        refresh("dashboard")
    }

    private fun refreshHealth() = fetch("health", "/api/v1/health/summary") { r ->
        if (r.has("error")) { healthError = r.optString("error"); health = null }
        else { health = r; healthError = "" }
        refresh("health")
    }

    private fun fetch(key: String, path: String, body: JSONObject? = null, done: (JSONObject) -> Unit) {
        if (remote.demoMode || route !== remote.link) return
        if (!remote.hasHub || !pending.add(key)) return
        val request = remote.link
        Thread {
            val result = try {
                remote.askHub(if (body == null) "GET" else "POST", path, body) { request === remote.link && !remote.demoMode }
            } catch (e: Exception) { JSONObject().put("unreachable", true).put("error", if (remote.onPhone) e.message.orEmpty() else "Your computer could not be reached. ${e.message.orEmpty()}") }
            ui.runOnUiThread {
                if (!ui.isDestroyed && request === remote.link && route === request && !remote.demoMode) {
                    pending.remove(key)
                    done(result)
                }
            }
        }.start()
    }

    companion object {
        const val HEALTH_USE = "Only when you choose to sync, the app reads permitted workouts, sleep, steps, distance, active calories, heart and body measurements from the last 30 days. It sends them to your Open Manager and never writes to Health Connect."
    }
}
