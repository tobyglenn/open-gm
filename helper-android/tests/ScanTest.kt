import com.opengm.helper.*
import com.opengm.helper.Target
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Speediance 3.17 as measured on a real Gym Monster 2S: same places, sizes and behaviour, with traps on what must never be touched. */
class FakeSpeediance(val reader: ScreenReader, var known: ScreenMap) : MachineUi {
    val words = linkedMapOf(
        "English" to listOf("Free Lift", "TURN ON", "TURN OFF", "Switch Language", "Standard", "Chain", "Eccentric", "Isokinetic", "Pilates", "Rowing", "Skiing", "Non-Barbell", "Barbell", "Dual Load"),
        "中文(简体)" to listOf("自由训练", "开启", "关闭", "切换语言", "标准", "铁链", "离心", "等速", "普拉提", "划船", "滑雪", "非杠铃", "杠铃", "双侧"),
        "日本語" to listOf("フリー", "オン", "オフ", "言語", "標準", "チェーン", "エキセン", "等速性", "ピラティス", "ローイング", "スキー", "非バー", "バー", "両側"),
        "Deutsch" to listOf("Freies Training", "EINSCHALTEN", "AUSSCHALTEN", "Sprache wechseln", "Standard", "Kette", "Exzentrisch", "Isokinetisch", "Pilates", "Rudern", "Ski", "Ohne Langhantel", "Langhantel", "Doppelt"),
        "اللغة العربية" to listOf("رفع مجاني", "تشغيل", "إيقاف", "تبديل اللغة", "قياسي", "سلسلة", "لامركزي", "ثابت", "بيلاتس", "تجديف", "تزلج", "بدون", "بار", "مزدوج"),
        "Español" to listOf("Libre", "ENCENDER", "APAGAR", "Cambiar idioma", "Estándar", "Cadena", "Excéntrico", "Isocinético", "Pilates", "Remo", "Esquí", "Sin barra", "Barra", "Doble"),
        "Magyar" to listOf("Ingyenes", "BEKAPCSOLÁSA", "KI", "Nyelv", "Alapértelmezett", "Lánc", "Excentrikus (edzésfázis)", "Állandó sebesség", "Pilates", "Evezés", "Síelés", "Súlyzó", "Súlyzó", "Kettős terhelés"),
        "Italiano" to listOf("Libero", "ACCENDI", "SPEGNI", "Cambia lingua", "Standard ", "Catena", "Eccentrico", "Isocinetico", "Pilates", "Vogatore", "Sci", "Senza", "Bilanciere", "Doppio"))
    var lang = "English"
    var page = "home"      // home, dots, settings, languages, lift
    var menu = ""          // "", modes, accessories
    var scrolled = false
    var sleepy = 0
    val ignored = HashSet<String>()
    var mode = 2           // eccentric
    var accessory = 2      // dual load
    val weight = doubleArrayOf(8.0, 8.0)
    val extra = doubleArrayOf(0.0, 0.0)
    val extraFace = booleanArrayOf(false, false)
    var level = 1.0
    var speed = 0.1
    val bands = ArrayList<Int>()
    var on = false
    var front = true
    val bad = ArrayList<String>()
    val visited = LinkedHashSet<String>()
    var maxOn = 0.0
    var justOn = false  // turned on at the very moment of this touch, which nothing could have seen
    var onTap: (FakeSpeediance) -> Unit = {}
    var dropRow = false

    /** 3.17 takes the wheels away while the weight is on. */
    var hides = true
    var dark = false
    var spotNew = true; var spot = 0; var flips = 0
    override fun wake() { dark = false }
    private val rtl get() = lang == "اللغة العربية"
    private fun w(i: Int) = words[lang]!![i]
    private fun n(label: String, l: Double, t: Double, r: Double, b: Double, click: Boolean = false, id: String = label) =
        UiNode("", label, "", click, false, if (rtl) 1 - r else l, t, if (rtl) 1 - l else r, b, id)

    private val dual get() = accessory == 2 && mode <= 3
    private fun clamp() { for (i in 0..1) weight[i] = weight[i].coerceAtLeast(min()) }
    private fun min() = if (dual) 8.0 else if (accessory == 1) 16.0 else 8.0

    private fun wheel(out: MutableList<UiNode>, i: Int, l: Double, r: Double, top: Double, bottom: Double, value: Double, low: Double, high: Double, step: Double, plus: Boolean) {
        val pitch = if (r - l < .6) .0714 else .1037
        out += n("", l, top, r, bottom, true, "wheel$i")
        val mid = (l + r) / 2
        for (k in -6..6) {
            val v = value + k * step
            val a = mid - pitch / 2 + k * pitch
            if (v < low - .001 || v > high + .001 || a < l - .001 || a + pitch > r + .001) continue
            out += n((if (plus && k == 0) "+\n" else "") + show(v), a, top, a + pitch, bottom, false, "num$i:$v")
        }
    }
    private fun show(v: Double) = if (v == Math.rint(v)) v.toInt().toString() else "%.1f".format(v)
    private fun values(i: Int) = when { mode == 5 || mode == 6 -> level; mode == 3 -> speed; extraFace[i] -> extra[i]; else -> weight[i] }
    private fun low(i: Int) = when { mode == 5 || mode == 6 -> 1.0; mode == 3 -> .1; extraFace[i] -> 0.0; else -> min() }
    private fun high(i: Int) = when { mode == 5 || mode == 6 -> 20.0; mode == 3 -> 1.0; extraFace[i] -> 40.0; else -> if (dual) 110.0 else 220.0 }
    private fun set(i: Int, v0: Double) {
        val v = v0.coerceIn(low(i), high(i))
        when { mode == 5 || mode == 6 -> level = v; mode == 3 -> speed = v; extraFace[i] -> extra[i] = v; else -> { weight[i] = v; if (on) maxOn = maxOf(maxOn, v) } }
    }

    private fun spotter() = buildList {
        add(n("05:55 PM", .0, .0, 1.0, .034, true, "root")); add(n("Spotter", .0, .0, 1.0, 1.0, true, "scrim"))
        if (spotNew) {
            add(n("Switch to Legacy", .744, .485, .922, .51, true, "spotLegacy")); add(n("", .825, .556, .894, .574, true, "spotToggle")); add(n("0.10 m/s", .246, .637, .313, .674, true, "spotSlider"))
            add(n("Cancel", .078, .917, .492, .961, true, "spotCancel")); add(n("Confirm", .508, .917, .922, .961, true, "spotConfirm"))
        } else listOf("Spotter Off", "I", "II", "Switch to New").forEachIndexed { i, t -> add(n(t, .519, .807 + i * .03125, .794, .807 + (i + 1) * .03125, true, "spot$i")) }
    }

    override fun nodes(): List<UiNode>? = if (!front) null else if (dark) emptyList() else if (page == "lift" && menu == "spotter") spotter() else buildList {
        add(n("05:55 PM", .0, .0, 1.0, 1.0, true, "root"))
        when (page) {
            "home", "dots" -> {
                add(n("Sam", .039, .035, .333, .077, true, "profile"))
                add(n("", .803, .041, .858, .072, true, "stats")); add(n("", .858, .041, .914, .072, true, "help")); add(n("", .914, .041, .969, .072, true, "dots"))
                add(n("", .655, .066, 1.0, .298, true, "body")); add(n("Set Goal", .028, .314, .331, .348, true, "goal"))
                add(n(w(0), .046, .463, .316, .5, true, "lift")); add(n("Cardio", .046, .506, .316, .543, true, "cardio"))
                add(n("ARIA", .383, .47, .669, .503, true, "custom"))
                add(n(w(0), .046, .939, .319, .999, true, "bar1")); add(n("Workouts", .364, .939, .637, .999, true, "bar2")); add(n("My Custom\n38", .681, .939, .955, .999, true, "bar3"))
                if (page == "dots") { add(n("", 0.0, 0.0, 1.0, 1.0, true, "scrim")); add(n("", .766, .085, .982, .122, true, "settings")); add(n("Settings", .844, .096, .918, .111, true, "settings")); add(n("", .766, .123, .982, .16, true, "messages")) }
            }
            "settings" -> {
                add(n("", .033, .034, .078, .084, true, "back"))
                val rows = listOf("Account", "Training", "Standby", w(3), "Clear Cache", "Network", "Time", "Policies", "Security", "Version", "Firmware", "Exit").let { if (dropRow && lang != "English") it - "Account" else it }
                rows.forEachIndexed { i, s -> add(n(s, if (i == 0 || i == rows.size - 1) .033 else .069, .091 + i * .06, if (i == 0 || i == rows.size - 1) .967 else .931, .15 + i * .06, true, "row:$s")) }
            }
            "languages" -> {
                add(n("", .033, .034, .078, .084, true, "back"))
                val all = words.keys.toList() + listOf("Polski")
                (if (scrolled) all.takeLast(6) else all.take(6)).forEachIndexed { i, s -> add(n(s, .0, .253 + i * .069, 1.0, .321 + i * .069, true, "lang:$s")) }
            }
            "lift" -> {
                add(n("", .022, .04, .067, .062, true, "exit")); add(n("", .939, .04, .978, .062, true, "flip"))
                add(n("FREE LIFT", .43, .043, .57, .059)); add(n("0\nlbs\nVolume\nLeft Weight (lbs)", .0, .0, 1.0, 1.0))
                add(n("New Set\nReady", .069, .264, .956, .298, true, "set")); add(n("Add Movement", .369, .329, .631, .36, true, "add"))
                add(n(if (on) w(2) else w(1), .35, .938, .65, 1.0, true, "main")); add(n(w(4 + mode), .033, .952, .231, .977, false, "modes"))
                add(n("", .917, .949, .978, .99, true, "ring"))
                add(n("Speed\n(m/s)\nCon.", .272, .714, .503, .736, true, "speed")); add(n("Mean", .75, .733, .822, .745, true, "mean")); add(n("Spotter", .674, .956, .794, .972, true, "spotter"))
                if (mode == 4) {
                    listOf(10, 14, 22, 25, 28, 34).forEachIndexed { i, v -> add(n("≤$v\nlbs", .033 + i * .157, .819, .182 + i * .157, .855, true, "band$i")) }
                    if (bands.isNotEmpty()) { add(n("", .292, .858, .331, .88, true, "clear")); bands.indices.forEach { add(n("", .358 + it * .045, .859, .403 + it * .045, .877, true, "tray$it")) } }
                } else if (!(on && hides)) {
                    val two = dual
                    for (i in 0..(if (two) 1 else 0)) {
                        val l = if (two) i * .5 else .033; val r = if (two) l + .5 else .967
                        val ex = extraFace[i] && (mode == 1 || mode == 2)
                        val top = (if (two) .817 else .822) - if (ex) .017 else .0
                        wheel(this, i, l, r, top, top + .091, values(i), low(i), high(i), if (mode == 3) .1 else 1.0, ex)
                        if (mode == 1 || mode == 2) { val c = (l + r) / 2; if (ex) add(n(show(weight[i]), c - .076, .853, c + .076, .884, true, "badge$i")) else add(n("+" + show(extra[i]), c - .076, .833, c + .076, .864, true, "badge$i")) }
                    }
                }
                if (menu.isNotEmpty()) add(n("", .0, .0, 1.0, 1.0, true, "scrim"))
                if (menu == "modes") {
                    val tops = listOf(.645, .676, .707, .739, .77, .87, .901); val ends = listOf(.676, .707, .739, .77, .835, .901, .932)
                    for (i in 0..6) add(n(if (i == 4) "Pilates\n" + w(8) else w(4 + i), .035, tops[i], if (lang == "Magyar") .433 else .31, ends[i], true, "mode$i"))
                }
                if (menu == "accessories") for (i in 0..2) add(n(w(11 + i), .255, .839 + i * .031, if (lang == "日本語") .634 else .534, .87 + i * .031, true, "acc$i"))
            }
        }
    }.map { if (it.desc.startsWith("Pilates\n")) UiNode("", if (words[lang]!![8] == "Pilates") "Pilates\nPilates" else words[lang]!![8] + "\nX", "", true, false, it.left, it.top, it.right, it.bottom, it.ref) else it }

    /** Touch control ends when the machine restarts. The screen can still be read, and buttons pressed by name. */
    var touch = true; var deaf = false; var clicks = 0

    override fun tapAt(x: Double, y: Double): Boolean {
        if (!touch) return false
        val was = on
        onTap(this)
        justOn = on && !was
        if (!front) { bad += "touched another app"; return true }
        val hits = nodes()!!.filter { it.contains(x, y) }
        // What is drawn last is on top; numbers sit on their wheel, the mode button and accessory button are plain areas.
        val nx = if (rtl) 1 - x else x
        val id = when {
            page == "lift" && menu.isEmpty() && y > .945 && nx in .03.. .235 -> "modes"
            page == "lift" && menu.isEmpty() && y > .945 && nx in .25.. .33 -> "accessories"
            else -> hits.filter { it.clickable || it.ref.toString().startsWith("num") }.lastOrNull { it.ref != "root" && !(it.ref == "scrim" && hits.any { h -> h.ref.toString().let { r -> r.startsWith("mode") && r != "modes" || r.startsWith("acc") || r == "settings" || r == "messages" } }) }?.ref?.toString() ?: ""
        }
        when {
            menu == "spotter" -> { when (id) { "spotLegacy" -> spotNew = false; "spot0", "spot1", "spot2" -> spot = id.last().digitToInt(); "scrim" -> {}; else -> bad += id }; menu = "" }
            id == "spotter" && mode in listOf(0, 2) -> menu = "spotter"
            id == "flip" -> flips++
            menu.isNotEmpty() && !(id.startsWith("mode") || id.startsWith("acc")) -> menu = ""
            menu == "modes" -> if (y in rowBand(id)) { mode = id.removePrefix("mode").toInt(); menu = ""; extraFace.fill(false); if (mode == 4) { accessory = 0; bands.clear() }; if (mode >= 5) accessory = 1; clamp() }
            menu == "accessories" -> { accessory = id.removePrefix("acc").toInt(); menu = ""; clamp() }
            id == "modes" || id == "accessories" -> menu = id
            page == "dots" && id == "settings" -> page = "settings"
            page == "dots" -> { if (id == "messages") bad += id; page = "home" }
            id == "dots" -> page = "dots"
            id == "lift" -> { page = "lift"; visited += lang }
            sleepy > 0 && (id == "exit" || id == "back") && ignored.add("$lang$id") -> {}  // too busy drawing to notice
            id == "exit" -> page = if (on) { if (!justOn) bad += "left with the weight on"; "leave?" } else "home"
            id == "back" -> page = if (page == "languages") "settings" else "home"
            id == "row:" + w(3) -> { page = "languages"; scrolled = false }
            id.startsWith("lang:") -> { val l = id.drop(5); if (l in words) lang = l ; page = "settings" }
            id == "main" -> { if (mode != 4 || bands.isNotEmpty()) on = !on; bad += "main" }
            id.startsWith("num") -> id.drop(3).split(":").let { set(it[0].toInt(), it[1].toDouble()) }
            id.startsWith("badge") -> id.last().digitToInt().let { extraFace[it] = !extraFace[it] }
            id.startsWith("band") -> if (bands.size < 5) bands += id.last().digitToInt()
            id.startsWith("tray") -> bands.removeAt(id.last().digitToInt())
            id == "clear" -> bands.clear()
            id.isEmpty() || id.startsWith("wheel") -> {}
            else -> bad += "$page: $id"
        }
        return true
    }
    /** The Pilates row's first half is only its heading. */
    private fun rowBand(id: String) = if (id == "mode4") .80.. .835 else 0.0..1.0

    override fun drag(x1: Double, y1: Double, x2: Double, y2: Double, ms: Long): Boolean {
        if (!touch) return false
        if (page == "languages") { scrolled = y2 < y1; return true }
        if (page != "lift" || menu.isNotEmpty()) { bad += "drag on $page"; return true }
        val a = if (rtl) 1 - x1 else x1; val b = if (rtl) 1 - x2 else x2
        val i = if (dual && a > .5) 1 else 0
        val pitch = if (dual) .0714 else .1037
        val steps = Math.round((a - b) / pitch * if (ms < 1000) 1.6 else 1.0)  // a quick flick keeps rolling
        set(i, values(i) + steps * if (mode == 3) .1 else 1.0)
        return true
    }
    override fun press(target: Target) = tapAt(target.x, target.y)
    override fun fallback(action: String): Boolean { if (action != "turn_on" && action != "turn_off") return false; bad += "key"; on = !on; return true }
    override fun touchReady() = touch
    override fun pressButton(node: UiNode) = if (touch) tapAt(node.cx, node.cy) else if (deaf) true else { clicks++; if (node.ref == "main") on = !on else bad += "clicked ${node.ref}"; true }
    override fun observe(nodes: List<UiNode>): Observation {
        val base = reader.read(nodes, emptySet()); val s = LiftScreen.of(nodes) ?: return if (known.homeButton(nodes) != null) base.copy(page = "home", mode = null, weightOn = null) else base
        val c = LiftControl(this, known, 0.0) { false }
        return if (c.language(s) == null) base else c.observe(s, base)
    }
    override fun map() = known
    override fun sleep(ms: Long) {}
}

fun scanChecks(repo: File, check: (Boolean, String) -> Unit) {
    val reader = ScreenReader(JSONObject(File(repo, "helper-android/assets/selectors.json").readText()))
    val seed = """{"version":31700,"languages":{"English":{"rtl":false,"home_free_lift":"Free Lift","settings_language":"Switch Language","turn_on":"TURN ON","turn_off":"TURN OFF","modes":{"standard":"Standard","chain":"Chain","eccentric":"Eccentric","constant_speed":"Isokinetic","pilates":"Pilates","rowing":"Rowing","skiing":"Skiing"},"accessories":{"non_barbell":"Non-Barbell","barbell":"Barbell","dual_load":"Dual Load"}}}}"""
    fun fake(set: FakeSpeediance.() -> Unit = {}) = FakeSpeediance(reader, ScreenMap(JSONObject(seed))).apply(set)
    fun scan(m: FakeSpeediance, only: Boolean = false): Pair<JSONObject?, JSONObject> { var st = JSONObject(); early = false; return Scanner(m, m.known, 31800) { st = it; if (it.optString("state") == "done" && (m.lang != "English" || m.page != "home")) early = true }.also { s = it }.run(only) to st }
    fun p(vararg kv: Pair<String, Any>) = JSONObject().apply { kv.forEach { put(it.first, it.second) } }

    // What ships with the helper: the scan of a real Gym Monster 2S
    val shipped = JSONObject(File(repo, "helper-android/assets/speediance-map.json").readText()).let { it.getJSONObject("languages") }
    val sm = ScreenMap(JSONObject(File(repo, "helper-android/assets/speediance-map.json").readText()))
    check(shipped.length() == 24, "shipped languages: ${shipped.length()}")
    for (n in shipped.keys()) shipped.getJSONObject(n).let { l ->
        check(l.getJSONObject("modes").keys().asSequence().toSet() == setOf("standard", "chain", "eccentric", "constant_speed", "pilates", "rowing", "skiing") &&
            l.getJSONObject("accessories").keys().asSequence().toSet() == setOf("non_barbell", "barbell", "dual_load") && sm.isTurnOn(l.getString("turn_on")) && !sm.isTurnOff(l.getString("turn_on")) &&
            l.getJSONObject("modes").keys().asSequence().all { k -> sm.modeKey(n, l.getJSONObject("modes").getString(k)) == k }, "shipped $n: $l")
    }

    fun scanned(v: Int, vararg names: String) = JSONObject().put("version", v).put("languages", JSONObject().apply { names.forEach { put(it, JSONObject().put("v", v)) } })
    check(ScreenMap.learnedFor(31800, scanned(31700, "English", "Dansk"), scanned(31800, "English")) == setOf("English"), "after an update, old languages are missing again")
    check(ScreenMap.learnedFor(31700, scanned(31700, "English", "Dansk"), null) == setOf("English", "Dansk"), "shipped languages count for their own version")
    check(ScreenMap.combine(scanned(31800, "Dansk"), scanned(31800, "English")).getJSONObject("languages").length() == 2 && ScreenMap.combine(scanned(31700, "Dansk"), scanned(31800, "English")).getJSONObject("languages").length() == 1, "only the same version is combined")

    // Assistance is Speediance's Spotter, and Flip is an unnamed corner button; neither may touch the weight
    for (name in listOf("English", "اللغة العربية")) for (new in listOf(true, false)) for ((i, l) in listOf("zero", "low", "high").withIndex()) {
        val f = fake { page = "lift"; spotNew = new; spot = 1; known = ScreenMap(JSONObject(seed).also { it.getJSONObject("languages").put(name, words[name]!!.let { w -> JSONObject().put("rtl", name != "English").put("home_free_lift", w[0]).put("turn_on", w[1]).put("turn_off", w[2]).put("modes", JSONObject().put("eccentric", w[6]).put("chain", w[5])) }) }); lang = name }
        val x = CommandExecutor({ reader }, f) { AutoExtraWeightConfig() }
        val r = x.run("set_assistance", p("level" to l))
        check(r.ok && f.spot == i && f.menu == "" && !f.on && f.bad.isEmpty(), "$name spotter $l from new=$new: ${r.reason} ${r.detail} ${f.spot} ${f.bad}")
        check(x.run("flip_screen", p()).ok && f.flips == 1 && f.bad.isEmpty(), "$name flip: ${f.bad}")
        check(x.run("previous_screen", p()).let { !it.ok && it.reason == "control_not_found" } && f.page == "lift" && f.bad.isEmpty(), "previous presses nothing on Free Lift: ${f.bad}")
        f.mode = 1; check(x.run("set_assistance", p("level" to l)).detail.contains("only has the spotter") && f.bad.isEmpty(), "no spotter in chain")
        f.mode = 2; f.on = true; check(x.run("set_assistance", p("level" to l)).reason == "weight_is_on" && f.on && f.bad.isEmpty(), "spotter waits for the weight to be off")
    }

    // A full scan
    val m = fake()
    val (map, st) = scan(m)
    check(st.optString("state") == "done", "scan finishes: $st")
    check(!early, "never says done before everything is back")
    check(m.bad.isEmpty(), "scan touches nothing it should not: ${m.bad}")
    check(m.lang == "English" && m.page == "home" && m.mode == 2 && m.accessory == 2 && m.weight.all { it == 8.0 } && !m.on, "everything is put back: ${m.lang} ${m.page} ${m.mode} ${m.accessory} ${m.weight.toList()}")
    check(st.optJSONObject("checks")?.let { c -> listOf("standard", "chain", "eccentric", "constant_speed", "pilates", "rowing", "wheel").all { c.optBoolean(it) } } == true, "every mode checked: ${st.opt("checks")}")
    val langs = map!!.getJSONObject("languages")
    check(m.words.keys.all { it in m.visited && langs.has(it) }, "all languages scanned: ${langs.keys().asSequence().toList()} ${st.opt("problems")}")
    check(st.getJSONObject("problems").keys().asSequence().toList() == listOf("Polski") && !langs.has("Polski"), "problems: ${st.opt("problems")}")
    for ((name, w) in m.words) langs.optJSONObject(name)?.let { l ->
        check(l.optString("turn_on") == w[1].trim() && l.getJSONObject("modes").optString("chain") == w[5] && l.getJSONObject("modes").optString("rowing") == w[9] &&
            l.getJSONObject("accessories").optString("dual_load") == w[13] && l.optString("settings_language") == w[3] && l.optBoolean("rtl") == (name == "اللغة العربية"), "$name learned: $l")
    }
    val full = ScreenMap(map)

    // The learned map then drives the page in every language
    for (name in m.words.keys) {
        val f = fake { known = full; lang = name; page = "lift" }
        val x = CommandExecutor({ reader }, f) { AutoExtraWeightConfig() }
        fun ok(a: String, vararg kv: Pair<String, Any>) = x.run(a, p(*kv)).let { r -> r.ok.also { if (!it) println("     $name $a: ${r.reason} ${r.detail}") } }
        val o = f.observe(f.nodes()!!)
        check(o.weightOn == false && o.weight == 8.0 && o.weightRight == 8.0 && o.unit == "lbs" && o.resistanceMode == "eccentric" && o.extraWeight == 0.0 && o.mode == "free_lift", "$name read: $o")
        check(ok("set_weight", "weight" to 43, "unit" to "lbs") && f.weight.all { it == 43.0 }, "$name set 43: ${f.weight.toList()}")
        check(ok("remove_weight", "delta" to 7, "unit" to "lbs") && f.weight.all { it == 36.0 }, "$name take off 7: ${f.weight.toList()}")
        check(ok("set_extra_weight", "weight" to 9, "unit" to "lbs") && f.extra.all { it == 9.0 } && f.weight.all { it == 36.0 } && f.extraFace.none { it }, "$name extra 9: ${f.extra.toList()}")
        check(f.observe(f.nodes()!!).let { it.extraWeight == 9.0 && it.weight == 36.0 }, "$name reads extra")
        check(ok("set_mode", "mode" to "standard") && f.mode == 0, "$name standard")
        check(ok("set_barbell") && f.accessory == 1, "$name barbell")
        check(ok("set_dumbbell") && f.accessory == 2, "$name dumbbell")
        check(f.bad.isEmpty(), "$name nothing else touched: ${f.bad}")
        check(ok("turn_on") && f.on && x.run("turn_on", p()).reason == "already" && f.on && f.observe(f.nodes()!!).weightOn == true && f.bad == listOf("main"), "$name on")
        check(x.run("turn_off", p()).ok && !f.on && x.run("turn_off", p()).reason == "already" && !f.on, "$name off, and off again never turns it on")
        check(ok("set_mode", "mode" to "pilates") && ok("add_band", "bands" to JSONArray(listOf("purple", "yellow", "blue"))) && f.bands == listOf(5, 0, 2), "$name bands ${f.bands}")
        check(ok("remove_band", "bands" to JSONArray(listOf("yellow"))) && f.bands == listOf(5, 2), "$name remove yellow ${f.bands}")
        check(ok("set_bands", "bands" to JSONArray(listOf("pink", "pink"))) && f.bands == listOf(1, 1) && ok("remove_all_bands") && f.bands.isEmpty(), "$name set and clear bands")
        check(ok("set_mode", "mode" to "rowing").let { it || f.mode == 5 } && ok("add_levels", "delta" to 7) && f.level == 8.0 && ok("remove_levels", "delta" to 2) && f.level == 6.0, "$name rowing level ${f.level}")
    }

    // From the home page, in every language of the pretend machine
    for (name in full.names) {
        fun at(set: FakeSpeediance.() -> Unit = {}) = fake { known = full; lang = name; set() }.let { it to CommandExecutor({ reader }, it) { AutoExtraWeightConfig() } }
        at().let { (f, x) ->
            check(f.observe(f.nodes()!!).let { it.page == "home" && it.weightOn == null && it.mode == null }, "$name home page is known")
            val first = x.run("turn_on", p())
            check(!first.ok && first.reason == "opened" && !f.on && f.page == "lift" && f.bad.isEmpty() && "8 lbs a side" in first.detail, "$name turn on from home only opens Free Lift: ${first.reason} ${first.detail}")
            check(x.run("turn_on", p()).ok && f.on, "$name the second turn on does it")
            check(x.run("open_mode", p("mode" to "rowing")).reason == "weight_is_on" && f.mode == 2, "$name no switching with the weight on")
        }
        at().let { (f, x) -> check(x.run("set_weight", p("weight" to 12)).ok && f.weight.all { it == 12.0 } && !f.on && x.run("turn_on", p()).ok && f.on, "$name set 12 and turn on, from home") }
        at().let { (f, x) ->
            check(x.run("open_mode", p("mode" to "pilates")).ok && f.mode == 4 && x.run("open_mode", p("mode" to "rowing")).ok && f.mode == 5 && x.run("open_mode", p("mode" to "free_lift")).ok && f.mode == 0 && !f.on && f.bad.isEmpty(), "$name mode buttons: ${f.mode} ${f.bad}")
            check(x.run("open_mode", p("mode" to "free_lift")).ok && f.mode == 0, "$name already there")
        }
        at { page = "settings" }.let { (f, x) -> check(x.run("open_mode", p("mode" to "pilates")).reason == "wrong_page" && !x.run("turn_on", p()).ok && !f.on && f.bad.isEmpty() && f.page == "settings", "$name other pages are left alone") }
    }

    // After the machine restarts nothing can touch the screen until the Mac starts that part again
    for (name in full.names) fake { known = full; lang = name; page = "lift"; touch = false }.let { f ->
        val x = CommandExecutor({ reader }, f) { AutoExtraWeightConfig() }
        x.run("turn_on", p()).let { check(it.ok && it.confirmed == true && f.on && f.clicks == 1, "$name on without touch: ${it.reason} ${it.detail}") }
        check(x.run("turn_on", p()).reason == "already" && f.on && f.clicks == 1, "$name on twice without touch presses once")
        x.run("turn_off", p()).let { check(it.ok && it.confirmed == true && !f.on && f.clicks == 2, "$name off without touch: ${it.reason} ${it.detail}") }
        check(x.run("turn_off", p()).reason == "already" && !f.on && f.clicks == 2 && f.bad.isEmpty(), "$name off again without touch never turns it on")
        for ((a, args) in listOf("set_weight" to p("weight" to 20), "set_mode" to p("mode" to "chain"), "set_extra_weight" to p("weight" to 5), "flip_screen" to p()))
            x.run(a, args).let { check(!it.ok && it.reason == "touch_off" && "OpenGM on your Mac" in it.detail && !f.on, "$name $a says touch is off: ${it.reason} ${it.detail}") }
        check(x.run("set_weight", p("weight" to 900)).reason == "over_limit", "$name other reasons are kept")
        f.deaf = true
        x.run("turn_on", p()).let { check(!it.ok && it.reason == "touch_off" && "Check the weight" in it.detail && !f.on, "$name ignored press: ${it.reason} ${it.detail}") }
        f.deaf = false; f.touch = true; f.clicks = 0
        check(x.run("turn_on", p()).ok && f.on && f.clicks == 0 && x.run("turn_off", p()).ok && !f.on && f.clicks == 0, "$name with touch it is touched, once")
    }

    // Weight details
    fake { page = "lift" }.let { f ->
        val x = CommandExecutor({ reader }, f) { AutoExtraWeightConfig() }
        f.weight[1] = 108.0
        check(x.run("add_weight", p("delta" to 5)).reason == "over_limit" && f.weight.toList() == listOf(8.0, 108.0), "preflight both sides before changing the first")
        f.weight[1] = 20.0
        check(x.run("add_weight", p("delta" to 5, "unit" to "lbs")).ok && f.weight.toList() == listOf(13.0, 25.0), "uneven sides each move by 5: ${f.weight.toList()}")
        check(x.run("set_weight", p("weight" to 2)).let { it.ok && it.reason == "nearest" } && f.weight.all { it == 8.0 }, "below the lightest stops at 8: ${f.weight.toList()}")
        check(x.run("set_weight", p("weight" to 25, "unit" to "kg")).ok && f.weight.all { it == 55.0 }, "25 kg settles lighter: ${f.weight.toList()}")
        check(x.run("set_weight", p("weight" to 400)).reason == "over_limit" && f.weight.all { it == 55.0 }, "limit")
        f.on = true
        val locked = listOf("set_weight" to p("weight" to 61), "add_weight" to p("delta" to 5), "set_extra_weight" to p("weight" to 5), "set_mode" to p("mode" to "chain"), "set_barbell" to p())
        for ((a, q) in locked) check(x.run(a, q).let { !it.ok && it.reason == "weight_is_on" }, "$a while the weight is on")
        check(f.on && f.bad.isEmpty() && f.weight.all { it == 55.0 }, "nothing is touched while the weight is on: ${f.bad} ${f.weight.toList()}")
        val held = f.observe(f.nodes()!!); f.on = false; val set = f.observe(f.nodes()!!); f.on = true
        check(held.weight == null && held.keepWeight(set).let { it.weight == 55.0 && it.weightRight == 55.0 && it.extraWeight == set.extraWeight && it.weightOn == true }, "the weight stays shown during a set: ${held.keepWeight(set)}")
        check(held.keepWeight(set.copy(resistanceMode = "chain")).weight == null && held.copy(weightOn = null).keepWeight(set).weight == null && held.keepWeight(null).weight == null, "an old weight is not shown for something else")
        f.hides = false; f.maxOn = 0.0  // a version that keeps them
        check(x.run("set_weight", p("weight" to 61)).ok && f.maxOn == 61.0, "with the weight on it never goes past the goal: ${f.maxOn}")
        val y = CommandExecutor({ reader }, f) { AutoExtraWeightConfig(enabled = true, targetPct = 20.0, barbellMin = 2.0) }
        check(y.run("set_weight", p("weight" to 50)).ok && f.extra.all { it == 10.0 }, "automatic extra weight ${f.extra.toList()}")
    }
    fake { page = "lift"; dark = true }.let { f ->
        check(CommandExecutor({ reader }, f) { AutoExtraWeightConfig() }.run("set_weight", p("weight" to 12)).ok && f.weight.all { it == 12.0 }, "a command wakes a dark screen first")
    }
    // An unknown button is never read as on or off, and is never pressed to turn the weight on
    fake { page = "lift"; known = ScreenMap(JSONObject(seed.replace("TURN ON", "GO"))) }.let { f ->
        val x = CommandExecutor({ reader }, f) { AutoExtraWeightConfig() }
        check(f.observe(f.nodes()!!).weightOn == null || f.observe(f.nodes()!!).weightOn == false, "unknown button")
        f.known = ScreenMap(JSONObject(seed.replace("TURN ON", "GO")))
        x.run("turn_on", p()); check(!f.on && f.bad.isEmpty(), "unknown button is not guessed ${f.bad}")
        x.run("turn_off", p()); check(!f.on && f.bad.isEmpty(), "an unknown button cannot be toggled to stop")
    }
    // Faults
    fake { page = "lift" }.let { f -> val r = scan(f); check(r.second.optString("reason") == "not_home" && f.bad.isEmpty() && f.page == "lift", "not on the home page: ${r.second}") }
    fake { lang = "Deutsch" }.let { f -> val r = scan(f); check(r.second.optString("reason") == "unknown_language" && f.bad.isEmpty(), "unknown language: ${r.second}") }
    fake { front = false }.let { f -> check(scan(f).second.optString("reason") == "speediance_not_in_front" && f.bad.isEmpty(), "other app in front") }
    // Whatever was set before a scan is set again after it, also when it is stopped halfway
    val setups = listOf(Triple(0, 2, listOf(8.0, 8.0)), Triple(0, 0, listOf(31.0, 31.0)), Triple(1, 1, listOf(45.0, 45.0)), Triple(1, 2, listOf(16.0, 16.0)), Triple(2, 2, listOf(12.0, 27.0)), Triple(2, 0, listOf(9.0, 14.0)), Triple(1, 5, listOf(22.0, 22.0)), Triple(0, 4, listOf(17.0, 17.0)))
    for ((a, md, ws) in setups) for (stop in listOf(0, 12, 30, 45, 60)) {
        var n = 0
        val f = fake { accessory = a; mode = md; ws.forEachIndexed { i, v -> weight[i] = v }; if (md in 1..2) extra.fill(6.0); onTap = { if (++n == stop) s?.cancel() } }
        val r = scan(f, true).second
        val same = f.accessory == a && f.mode == md && (if (a == 2) f.weight.toList() == ws else f.weight[0] == ws[0]) && (md !in 1..2 || f.extra[0] == 6.0 && (a != 2 || f.extra[1] == 6.0))
        check(same && f.page == "home" && f.bad.isEmpty() && !r.getJSONObject("problems").has("restore"), "put back accessory $a mode $md $ws (stop at $stop): ${f.accessory} ${f.mode} ${f.weight.toList()} ${f.extra.toList()} ${f.page} ${f.bad} $r")
    }
    // Someone turns the weight on in the middle: hands off, at whatever moment it happens
    var worst = 0
    for (at in 1..230) {
        var n = 0
        val f = fake { onTap = { if (++n == at && it.page == "lift") it.on = true } }
        val r = scan(f).second
        if (f.on && (f.bad.isNotEmpty() || r.optString("state") == "done" || r.optString("reason") !in setOf("weight_on", "language_left", "unexpected_page"))) { worst++; println("     at $at: ${f.bad} $r") }
        if (!f.on && f.bad.isNotEmpty()) worst++
    }
    check(worst == 0, "weight turned on mid-scan is always left alone ($worst bad)")
    // Stopped at any moment: still ends in English, with nothing wrong touched
    var left = 0
    for (at in 1..230 step 3) {
        var n = 0
        val f = fake { onTap = { if (++n == at) s?.cancel() } }
        scan(f)
        if (f.lang != "English" || f.bad.isNotEmpty() || f.on || f.page != "home") { left++; println("     cancel at $at: ${f.lang} ${f.page} ${f.menu} ${f.bad}") }
    }
    check(left == 0, "stopping always puts English back ($left bad)")
    fake { sleepy = 1 }.let { f -> val r = scan(f); check(r.second.optString("state") == "done" && f.words.keys.all { r.first!!.getJSONObject("languages").has(it) } && f.bad.isEmpty() && f.page == "home" && f.lang == "English", "ignored taps are repeated: ${r.second}") }
    fake { }.let { f ->
        var st = JSONObject()
        val r = Scanner(f, f.known, 31800) { st = it }.run(false, setOf("Deutsch", "Español"))!!.getJSONObject("languages")
        check(!r.has("Deutsch") && !r.has("Español") && r.has("日本語") && "Deutsch" !in f.visited && st.optString("state") == "done", "only the missing languages: $st")
    }
    // Settings laid out differently in another language: stop rather than press a neighbour such as Clear Cache
    fake { dropRow = true }.let { f -> val r = scan(f).second; check(f.bad.isEmpty() && r.optString("state") == "stopped", "changed settings page: ${f.bad} $r") }
    fake().let { f -> val r = scan(f, true); check(r.second.optString("state") == "done" && f.visited == setOf("English") && r.first!!.getJSONObject("languages").length() == 1, "scan of one language") }
}
var s: Scanner? = null
var early = false
