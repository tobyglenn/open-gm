import com.opengm.helper.*
import org.json.JSONObject
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit

/** Runs the same byte framing, relay, lease and gesture checks as the Android helper. */
fun stickAudioChecks(spec: JSONObject, test: (Boolean, String) -> Unit) {
    val protocol = StickProtocol()
    val audio = protocol.audio
    var now = 0L
    val client = "FABC0000-0000-4000-8000-999900000000"
    val other = "01234567-89ab-4cde-8fab-f0123456789a"
    val header = JSONObject().put("client", client).put("after", -1)
    fun poll(body: JSONObject = header) = audio.poll(body, { now }, 0)
    var local = 0
    fun usb(line: String, width: Int = 64) {
        line.chunked(width).forEach {
            val part = it.toByteArray()
            protocol.receive(part, part.size, now) { local++ }
        }
    }
    test(poll() == null && !audio.available(now), "No lease without microphone firmware")
    usb("READY 9999 0/0 0\nMIC 2\nMIC 1\r\n")
    test(poll() == null, "No capture from invalid microphone marker")
    usb("MIC 1\n", 1)
    test(protocol.diagnostics(now).let { it.getBoolean("mic") && it.getInt("peak") == 9999 },
        "Microphone capability and diagnostics")
    test(audio.control(now) == null, "Idle board does not stream")
    test(poll(JSONObject().put("client", "short").put("after", -1)) == null, "Require full client UUID")
    val open = poll()!!
    val session = open.getString("session")
    test(session.matches(Regex("[0-9a-f]{16}")) && open.getString("pcm") == "" && open.getLong("first") == 0L &&
        audio.control(now) == "STREAM $session\n" && audio.control(now) == null, "Start one USB microphone lease")
    test(poll(JSONObject().put("client", other).put("after", -1)) == null, "Second listener cannot claim live mic")
    header.put("session", session)
    val heartbeat = protocol.heartbeat(now, false)
    val usbSession = heartbeat.split(" ")[1]
    usb("DO $usbSession 1 turn_on\n")
    test(local == 0, "Audio firmware cannot double-dispatch locally")
    fun raw(i: Int) = ByteArray(640) { j -> (i + j).toByte() }
    fun encode(bytes: ByteArray) = Base64.getEncoder().encodeToString(bytes)
    fun line(i: Int) = "PCM $session $i ${encode(raw(i))}\n"
    val bad = "PCM $session 0 "
    usb(line(0).replace(session, "0000000000000000"))
    usb(bad + "a".repeat(856) + "\n" + bad + " ".repeat(856) + "\n" + bad + encode(ByteArray(641)) + "\n")
    usb("x".repeat(900) + line(0))
    usb("PCM $session 00 ${encode(raw(0))}\n")
    test(poll()!!.getString("pcm").isEmpty(), "Reject overlong, wrong session, malformed and wrong sample count")
    fun command(i: Int) = JSONObject().put("stick_client", client).put("stick_session", session).put("stick_seq", i)
    usb(line(0), 1)
    usb(line(1) + line(1) + line(2), 1024)
    test(!audio.permits(command(0), now), "No command using a frame not delivered to the recognizer")
    test(poll()!!.let { it.getInt("first") == 0 && it.getString("pcm") == encode(raw(0) + raw(1) + raw(2)) },
        "Fragmented and coalesced USB packets preserve exact PCM without duplicate frames")
    test(StickAudio.marked(command(2)) && !StickAudio.marked(JSONObject()) &&
        StickAudio.marked(JSONObject().put("stick_seq", 2)) && audio.permits(command(2), now) &&
        !audio.permits(command(2).put("stick_client", other), now) &&
        !audio.permits(command(2).put("stick_session", "invalid"), now) &&
        !audio.permits(command(2).put("stick_seq", 2.5), now) &&
        !audio.permits(command(3), now), "Only delivered integer sequences for the active client can control")
    header.put("after", 2)
    test(poll()!!.let { it.getString("pcm") == "" && it.getInt("first") == 3 }, "Acknowledged samples not resent")
    test(poll(header.put("feedback", "bad\nSTREAM $session")) == null &&
        poll(header.put("feedback", "x".repeat(61))) == null && audio.control(now) == null, "No feedback injection")
    poll(header.put("feedback", "done weights on"))
    header.remove("feedback")
    test(audio.control(now) == "RESULT $session done weights on\n" && audio.control(now) == null, "Return one display result")
    usb(line(4) + line(5))
    test(poll()!!.let { it.getInt("first") == 4 && it.getString("pcm") == encode(raw(4) + raw(5)) } &&
        !audio.permits(command(2), now), "USB gap invalidates prior utterance")
    for (i in 6..35) { now += 20; usb(line(i)) }
    test(poll()!!.let { it.getInt("first") == 11 && it.getString("pcm").length == encode(ByteArray(25 * 640)).length },
        "Slow client receives at most half a second")
    test(audio.control(now) == "STREAM $session\n", "Streaming heartbeat refresh")
    test(!audio.permits(command(35), now + 651), "Stalled mic cannot trigger a gesture")
    for (i in 36..215) {
        now += 20
        if (i % 50 == 0) usb("MIC 1\n")
        usb(line(i))
        if (i % 5 == 0) poll(header.put("after", i - 5))
    }
    test(!audio.permits(command(35), now) && audio.permits(command(215), now), "Expired sample rejected on active stream")
    val machine = FakeMachine(spec)
    val executor = CommandExecutor({ machine.reader }, machine) { AutoExtraWeightConfig() }
    fun execute(action: String, i: Int) = executor.run(action, JSONObject()) { audio.permits(command(i), now) }
    test(!execute("turn_on", 35).ok && machine.presses == 0, "Expired voice action cannot touch simulated machine")
    test(execute("turn_on", 215).confirmed == true && machine.on, "Simulated machine acknowledges fresh load")
    usb(line(216))
    poll(header.put("after", 215))
    test(execute("turn_off", 216).confirmed == true && !machine.on, "Simulated machine acknowledges fresh release")
    now += 2001
    usb("MIC 1\n")
    test(audio.control(now) == null && poll() == null && !audio.permits(command(216), now), "No lease or stream after poll timeout")
    header.remove("session")
    val next = poll(header.put("after", -1))!!
    test(next.getString("session") != session && next.getString("pcm").isEmpty(), "Reconnection starts a distinct empty session")
    usb(line(217))
    test(poll()!!.getString("pcm").isEmpty(), "Delayed audio from former attachment ignored")
    audio.close()
    test(poll() == null && !audio.available(now) && audio.control(now) == null, "Disconnect stops stream immediately")

    // Exercise real concurrent blocking polls with a synthetic monotonic clock.
    // Latches synchronize entry before injecting bytes or detaching the board.
    val concurrent = StickProtocol()
    concurrent.audio.accept("MIC 1", 0L)
    fun pending(): FutureTask<JSONObject?> {
        val entered = CountDownLatch(1)
        val task = FutureTask { concurrent.audio.poll(header, { entered.countDown(); 0L }, 4000) }
        Thread(task).apply { isDaemon = true; start() }
        check(entered.await(2, TimeUnit.SECONDS))
        return task
    }
    val waiting = pending()
    val active = concurrent.audio.control(0L)!!.trim().substringAfter("STREAM ")
    for (i in 0..4) concurrent.audio.accept(line(i).replace(session, active).trim(), 0L)
    val reply = waiting.get(2, TimeUnit.SECONDS)!!
    test(reply.getString("session") == active && reply.getInt("first") == 0 &&
        Base64.getDecoder().decode(reply.getString("pcm")).size == 3200, "Five frames wake a live network poll")
    header.put("session", active).put("after", 4)
    val detaching = pending()
    concurrent.audio.close()
    test(detaching.get(2, TimeUnit.SECONDS) == null, "Detach wakes a live poll without any more samples")
}

fun stickStandbyChecks(spec: JSONObject, test: (Boolean, String) -> Unit) {
    val board = StickProtocol()
    val heard = mutableListOf<StickProtocol.Request>()
    fun usb(s: String) { board.receive(s.toByteArray(), s.length, 100, heard::add) }
    val token = board.powerHeartbeat(0, false).split(' ')[1]
    usb("DO $token 1 turn_on\n")
    val pending = heard.single()
    test(board.current(pending) && !board.diagnostics(0).getBoolean("standby"), "Awake legacy request current")
    board.heartbeat(10, false)
    usb("DO $token 2 turn_")
    board.updateStandby(true)
    val asleep = board.powerHeartbeat(30, false)
    test(asleep.endsWith(" 3 ?\nSTANDBY 1\n") && !board.current(pending), "Standby invalidates heartbeat and queued command")
    usb("on\nDO ${asleep.split(' ')[1]} 3 turn_off\nHEARD stop\nREADY 700 25/25 0\n")
    test(heard.size == 1 && board.diagnostics(110).let { it.getBoolean("standby") && it.isNull("heard") && it.isNull("peak") },
        "Legacy DO and diagnostics ignored during standby")
    board.updateStandby(false)
    val awake = board.powerHeartbeat(40, null)
    val resumed = awake.split(' ')[1]
    test(awake.endsWith(" 4 ?\nSTANDBY 0\n") && resumed != token && !board.current(pending),
        "Wake rotates the GM session even with unknown weight")
    usb("DO $token 2 turn_on\nDO ${asleep.split(' ')[1]} 3 turn_on\n")
    test(heard.size == 1, "Wake does not authorize pre-standby USB frames")
    board.heartbeat(50, false)
    usb("DO $resumed 5 turn_on\n")
    test(heard.size == 2 && board.current(heard.last()), "Wake accepts a fresh legacy heartbeat")
    val machine = FakeMachine(spec)
    var wakes = 0
    val ui = object : MachineUi by machine { override fun wake() { wakes++ } }
    val executor = CommandExecutor({ machine.reader }, ui) { AutoExtraWeightConfig() }
    test(!executor.run("turn_on", JSONObject()) { board.current(pending) }.ok &&
        machine.presses == 0 && wakes == 0, "Pre-sleep request cannot wake or press")
    test(executor.run("turn_on", JSONObject()) { board.current(heard.last()) }.ok && wakes == 0,
        "A voice command never uses the device wake path")
    test(executor.run("turn_off", JSONObject()).ok && wakes == 1, "Explicit remote controls retain their wake behavior")

    val audio = board.audio
    val client = "12345678-ABCD-4CDE-8F12-000000000000"
    val query = JSONObject().put("client", client).put("after", -1)
    fun poll() = audio.poll(query, { 111L }, 0)
    usb("MIC 1\n")
    val s = poll()!!.getString("session")
    val pcm = Base64.getEncoder().encodeToString(ByteArray(640))
    usb("PCM $s 0 $pcm\n")
    query.put("session", s).put("feedback", "done weights on")
    val command = JSONObject().put("stick_client", client).put("stick_session", s).put("stick_seq", 0)
    test(poll()!!.getString("pcm") == pcm && audio.permits(command, 111), "Mac stream active before standby")
    val entered = CountDownLatch(1)
    query.put("after", 0)
    val waiting = FutureTask { audio.poll(query, { entered.countDown(); 111L }, 4000) }
    Thread(waiting).apply { isDaemon = true; start() }
    check(entered.await(2, TimeUnit.SECONDS))
    board.updateStandby(true)
    test(waiting.get(2, TimeUnit.SECONDS) == null, "Standby immediately terminates blocked microphone poll")
    usb("MIC 1\nPCM $s 1 $pcm\n")
    test(poll() == null && audio.control(112) == null && !audio.permits(command, 112) &&
        board.diagnostics(112).let { it.getBoolean("standby") && !it.getBoolean("mic") },
        "No incoming PCM, poll, feedback, stream or pending action during standby")
    query.remove("session")
    query.remove("feedback")
    query.put("after", -1)
    board.updateStandby(false)
    test(poll() == null && !audio.available(113), "Wake waits for a fresh microphone advertisement")
    usb("MIC 1\n")
    val fresh = poll()!!.getString("session")
    usb("PCM $s 1 $pcm\n")
    test(fresh != s && audio.control(114) == "STREAM $fresh\n" && audio.control(115) == null &&
        poll()!!.getString("pcm").isEmpty() && !audio.permits(command, 115), "Wake invalidates old frames and stale feedback")
    usb("PCM $fresh 0 $pcm\n")
    query.put("session", fresh)
    test(poll()!!.getString("pcm") == pcm && audio.permits(command.put("stick_session", fresh), 116),
        "Only newly recorded speech is actionable after wake")
}
