package com.opengm.helper

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Intent
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.DisplayMetrics
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Reads the Speediance screen and presses its controls. */
class SpeedianceAccessibilityService : AccessibilityService(), MachineUi {
    @Volatile private lateinit var reader: ScreenReader
    private lateinit var thread: HandlerThread
    private lateinit var worker: Handler
    val executor = CommandExecutor({ reader }, this) { HelperState.autoExtraWeight }
    private val pending = AtomicBoolean(false)
    private val refresh = Runnable { pending.set(false); refreshNow(); skipRest() }
    private val lookAgain = Runnable { refreshNow(); skipRest() }
    val autoRest = AutoSkipRest { android.os.SystemClock.elapsedRealtime() }
    private val readLock = Any()

    /** GET /state and window changes must never replay a previous foreground screen. */
    fun refreshNow() = synchronized(readLock) {
        val reading = runCatching { nodes()?.let(::observe) }.getOrNull()
        if (reading == null || instance !== this) HelperState.clearObservation() else HelperState.update(reading)
    }

    fun autoSkipChanged() { if (::worker.isInitialized) worker.post(lookAgain) }

    /** Ends a rest by itself while Auto Skip Rest is on. Runs only on the screen thread. */
    private fun skipRest() {
        if (instance !== this) return
        if (!HelperState.autoSkipRest || scanning) { autoRest.look(null); return }
        val nodes = runCatching { nodes() }.getOrNull()
        val button = nodes?.let(reader::restButton)
        if (nodes != null && button == null) autoRest.notice(reader.restLikeButtons(nodes))
        val before = autoRest.skipped to autoRest.stuck
        val step = autoRest.look(nodes?.let { button != null })
        if (step == AutoSkipRest.Step.PRESS) {
            // The guard stops the press if the mode is turned off meanwhile, and keeps this from waking a dark screen.
            val r = executor.run("end_rest", JSONObject().put("touch", autoRest.tries > 0)) { HelperState.autoSkipRest }
            if (r.reason != "busy") autoRest.pressed()
        }
        if (step != AutoSkipRest.Step.NONE) { worker.removeCallbacks(lookAgain); worker.postDelayed(lookAgain, 700) }
        if (before != autoRest.skipped to autoRest.stuck) HelperState.notifyListeners()
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        HelperState.init(this)
        reader = ScreenReader(loadSelectors())
        screenMap = loadMap()
        runCatching { JSONObject(statusFile().readText()) }.getOrNull()?.let {
            if (it.optString("state") == "running") it.put("state", "stopped").put("reason", "interrupted").put("message", "The helper restarted during the last scan. Check that Speediance is in your language.")
            scanStatus = it
        }
        thread = HandlerThread("opengm-screen").apply { start() }
        worker = Handler(thread.looper)
        instance = this
        worker.post(refresh)
        HelperState.notifyListeners()
    }

    override fun onDestroy() {
        executor.cancel()
        stopScan()
        if (instance === this) { instance = null; HelperState.clearObservation() }
        if (::thread.isInitialized) thread.quitSafely()
        super.onDestroy()
    }

    override fun onInterrupt() {}

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val pkg = event?.packageName?.toString() ?: return
        if (!::worker.isInitialized || instance !== this) return
        if (!isSpeediance(pkg) && event.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        if (pending.getAndSet(true)) return
        worker.postDelayed(refresh, 150)
    }

    private fun isSpeediance(pkg: String): Boolean {
        val list = reader.selectors.optJSONArray("speediance_packages") ?: JSONArray()
        return pkg != packageName && ((0 until list.length()).any { list.optString(it) == pkg })
    }

    // Scanning

    @Volatile private lateinit var screenMap: ScreenMap
    @Volatile private var scanner: Scanner? = null
    @Volatile var scanStatus = JSONObject().put("state", "never")
        private set
    val scanning get() = scanner != null

    private fun mapFile() = File(filesDir, "speediance-map.json")
    private fun statusFile() = File(filesDir, "scan-status.json")

    /** The Speediance app's version number on this machine; the scan is only certain to fit the version it was made on. */
    fun speedianceVersion(): Int {
        val pkg = rootInActiveWindow?.packageName?.toString()?.takeIf(::isSpeediance) ?: "com.speediance.faraday"
        return runCatching { packageManager.getPackageInfo(pkg, 0).longVersionCode.toInt() }.getOrDefault(0)
    }

    /** A scan from this machine wins, unless a newer helper came with a map for a newer Speediance. */
    private fun shippedMap() = JSONObject(assets.open("speediance-map.json").bufferedReader().use { it.readText() })
    private fun loadMap(): ScreenMap {
        val shipped = shippedMap()
        val mine = runCatching { JSONObject(mapFile().readText()) }.getOrNull()?.takeIf { it.optInt("version") >= shipped.optInt("version") } ?: return ScreenMap(shipped)
        val languages = shipped.getJSONObject("languages")
        mine.optJSONObject("languages")?.let { m -> for (k in m.keys()) languages.put(k, m.get(k)) }
        return ScreenMap(shipped.put("version", mine.optInt("version")))
    }

    override fun map(): ScreenMap = screenMap

    fun scanJson(): JSONObject = JSONObject(scanStatus.toString()).put("speediance_version", speedianceVersion())
        .put("map_version", screenMap.version).put("map_languages", JSONArray(screenMap.names))
        .put("needs_scan", speedianceVersion().let { it != 0 && it != screenMap.version })

    /** Starts a scan on its own thread. False when one is already running. */
    @Synchronized
    fun startScan(onlyCurrent: Boolean, onlyMissing: Boolean = false): Boolean {
        if (scanner != null) return false
        val s = Scanner(this, screenMap, speedianceVersion()) { st -> scanStatus = JSONObject(st.toString()); runCatching { statusFile().writeText(scanStatus.toString()) } }
        if (!executor.beginScan()) return false
        scanner = s
        scanStatus = JSONObject().put("state", "running").put("step", "Starting")
        Thread({
            try {
                openSpeediance()
                val version = speedianceVersion()
                val mine = runCatching { JSONObject(mapFile().readText()) }.getOrNull()
                s.run(onlyCurrent, if (onlyMissing) ScreenMap.learnedFor(version, shippedMap(), mine) else emptySet())?.let { new ->
                    mapFile().writeText(ScreenMap.combine(mine, new).toString()); screenMap = loadMap()
                }
            } finally {
                scanner = null
                executor.endScan()
                worker.post(refresh)
            }
        }, "opengm-scan").start()
        return true
    }

    /** Opened by name: going Home on the machine can turn its screen off. */
    private fun openSpeediance() {
        if (rootInActiveWindow?.packageName?.toString()?.let(::isSpeediance) == true) return
        val pkg = "com.speediance.faraday"
        val intent = packageManager.getLaunchIntentForPackage(pkg) ?: Intent(Intent.ACTION_MAIN).setClassName(pkg, "$pkg.MainActivity")
        runCatching { startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
        TouchClient.wakeIfDark(this)
        repeat(20) { if (rootInActiveWindow?.packageName?.toString()?.let(::isSpeediance) == true) { Thread.sleep(1500); return }; Thread.sleep(300) }
    }

    fun stopScan() { scanner?.cancel() }

    // Selectors

    private fun selectorFile() = File(filesDir, "selectors.json")
    private fun loadSelectors(): JSONObject {
        val base = JSONObject(assets.open("selectors.json").bufferedReader().use { it.readText() })
        runCatching { JSONObject(selectorFile().readText()) }.getOrNull()?.let { merge(base, it) }
        return base
    }

    private fun merge(base: JSONObject, over: JSONObject) {
        for (k in over.keys()) {
            val a = base.optJSONObject(k)
            val b = over.optJSONObject(k)
            if (a != null && b != null) merge(a, b) else base.put(k, over.get(k))
        }
    }

    fun selectors(): JSONObject = reader.selectors

    fun updateSelectors(change: JSONObject): JSONObject {
        val saved = runCatching { JSONObject(selectorFile().readText()) }.getOrDefault(JSONObject())
        merge(saved, change)
        selectorFile().writeText(saved.toString())
        reader = ScreenReader(loadSelectors())
        worker.post(refresh)
        return reader.selectors
    }

    fun resetSelectors(): JSONObject {
        selectorFile().delete()
        reader = ScreenReader(loadSelectors())
        return reader.selectors
    }

    fun teach(key: String, isReader: Boolean, x: Double, y: Double): JSONObject? {
        val spec = reader.teach(key, isReader, x, y, nodes() ?: return null) ?: return null
        updateSelectors(JSONObject().put(if (isReader) "readers" else "actions", JSONObject().put(key, spec)))
        return spec
    }

    // MachineUi

    override fun wake() {
        val power = getSystemService(android.os.PowerManager::class.java)
        if (power.isInteractive || !TouchClient.say("wake")) return
        repeat(30) { if (!nodes().isNullOrEmpty()) { Thread.sleep(600); return }; Thread.sleep(100) }
    }

    override fun nodes(): List<UiNode>? {
        val root = rootInActiveWindow ?: return null
        if (!isSpeediance(root.packageName?.toString().orEmpty())) return null
        return ArrayList<UiNode>().also { collect(root, it, screen(), 0) }
    }

    private fun collect(node: AccessibilityNodeInfo, out: MutableList<UiNode>, size: DisplayMetrics, depth: Int) {
        if (out.size >= 1500 || depth > 60 || !node.isVisibleToUser) return
        val r = Rect().also { node.getBoundsInScreen(it) }
        val w = size.widthPixels.toDouble()
        val h = size.heightPixels.toDouble()
        out += UiNode(node.text?.toString().orEmpty(), node.contentDescription?.toString().orEmpty(), node.viewIdResourceName.orEmpty(),
            node.isClickable, node.isSelected || node.isChecked, r.left / w, r.top / h, r.right / w, r.bottom / h, node)
        for (i in 0 until node.childCount) node.getChild(i)?.let { collect(it, out, size, depth + 1) }
    }

    override fun observe(nodes: List<UiNode>): Observation {
        val base = reader.read(nodes, HelperState.knownExercises())
        val page = LiftScreen.of(nodes) ?: return if (screenMap.homeButton(nodes) != null) base.copy(page = "home", mode = null, weightOn = null) else base
        val c = LiftControl(this, screenMap, 0.0) { false }
        return if (c.language(page) == null) base else c.observe(page, base)
    }

    override fun tapAt(x: Double, y: Double) = tap(x, y)

    override fun drag(x1: Double, y1: Double, x2: Double, y2: Double, ms: Long): Boolean {
        if (x1 !in 0.0..1.0 || x2 !in 0.0..1.0 || y1 !in 0.0..1.0 || y2 !in 0.0..1.0) return false
        if (!isSpeediance(rootInActiveWindow?.packageName?.toString().orEmpty())) return false
        val size = screen()
        fun px(v: Double, max: Int) = (v.coerceIn(0.0, 1.0) * (max - 1)).toFloat()
        val ax = px(x1, size.widthPixels); val ay = px(y1, size.heightPixels)
        val bx = px(x2, size.widthPixels); val by = px(y2, size.heightPixels)
        if (TouchClient.ready()) return TouchClient.drag(ax, ay, bx, by, ms)
        if (gesturesWork == false) return false
        return gesture(Path().apply { moveTo(ax, ay); if (ax != bx || ay != by) lineTo(bx, by) }, ms).also { gesturesWork = it }
    }

    /** Null until the first try. Speediance's own Android build never allows it; see [TouchServer]. */
    @Volatile private var gesturesWork: Boolean? = null
    fun canTouch() = gesturesWork == true || TouchClient.ready()

    override fun touchReady() = canTouch()

    /** Turning the weight on or off must not depend on touch control, which is gone after every restart. */
    override fun pressButton(node: UiNode): Boolean {
        if (canTouch()) return tapAt(node.cx, node.cy)
        val n = node.ref as? AccessibilityNodeInfo ?: return false
        if (!isSpeediance(rootInActiveWindow?.packageName?.toString().orEmpty())) return false
        // The same button turns the weight on and off, so it must still say what it said when it was chosen.
        if (!n.refresh() || n.contentDescription?.toString().orEmpty() != node.desc || n.text?.toString().orEmpty() != node.text) return false
        return n.isClickable && n.isEnabled && n.performAction(AccessibilityNodeInfo.ACTION_CLICK)
    }

    override fun sleep(ms: Long) = Thread.sleep(ms)

    override fun press(target: Target): Boolean {
        var cur = target.node?.ref as? AccessibilityNodeInfo
        repeat(5) {
            val n = cur ?: return@repeat
            // On Speediance the page itself counts as clickable, and clicking that would look like success and do nothing.
            val r = Rect().also { n.getBoundsInScreen(it) }
            val whole = screen().let { it.widthPixels.toLong() * it.heightPixels }
            if (n.isClickable && r.width().toLong() * r.height() < whole / 4) return n.isEnabled && n.performAction(AccessibilityNodeInfo.ACTION_CLICK)
            cur = n.parent
        }
        return tap(target.x, target.y)
    }

    override fun fallback(action: String): Boolean = when {
        // Android's own Back closes Speediance in the middle of a workout, so "previous" only ever presses a button that is on the page.
        // The left arrow key switches the weight over, so it is never used for the ring's "turn left"; Android lets a service send it from version 13.
        Build.VERSION.SDK_INT < 33 -> false
        action == "turn_on" || action == "turn_off" -> performGlobalAction(GLOBAL_ACTION_DPAD_LEFT)
        else -> false
    }

    private fun screen(): DisplayMetrics = DisplayMetrics().also {
        @Suppress("DEPRECATION")
        (getSystemService(WINDOW_SERVICE) as WindowManager).defaultDisplay.getRealMetrics(it)
    }

    /** Taps a point given as fractions of the full screen. True once the touch really happened. */
    fun tap(nx: Double, ny: Double): Boolean = drag(nx, ny, nx, ny, 60)

    private fun gesture(path: Path, ms: Long): Boolean {
        val done = CountDownLatch(1)
        var ok = false
        val callback = object : GestureResultCallback() {
            override fun onCompleted(g: GestureDescription?) { ok = true; done.countDown() }
            override fun onCancelled(g: GestureDescription?) { done.countDown() }
        }
        val gesture = GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path, 0, ms)).build()
        return dispatchGesture(gesture, callback, null) && done.await(ms + 2000, TimeUnit.MILLISECONDS) && ok
    }

    fun dumpUiTree(): JSONObject {
        val nodes = nodes().orEmpty().filter { it.text.isNotEmpty() || it.desc.isNotEmpty() || it.viewId.isNotEmpty() || it.clickable }
        return JSONObject().put("speediance_in_front", nodes.isNotEmpty()).put("node_count", nodes.size).put("nodes", JSONArray(nodes.map {
            JSONObject().put("view_id", it.viewId).put("text", it.text.take(120)).put("desc", it.desc.take(120)).put("clickable", it.clickable)
                .put("selected", it.selected).put("bounds", JSONArray(listOf(it.left, it.top, it.right, it.bottom).map { v -> Math.round(v * 1000) / 1000.0 }))
        }))
    }

    companion object {
        @Volatile var instance: SpeedianceAccessibilityService? = null
    }
}
