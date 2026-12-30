import com.opengm.helper.StickProtocol
import org.json.JSONObject
import java.io.File

/**
 * Offline, no machine access. Replay newline-delimited USB logs from the
 * firmware test harness and print the real Helper's response JSON per poll.
 * Only the test fixture's session field is rewritten to this attachment's random ID.
 */
object StickAudioReplay {
    @JvmStatic
    fun main(args: Array<String>) {
        require(args.size == 1) { "Pass one USB vector (.cdc)." }
        val protocol = StickProtocol()
        var now = 0L
        val query = JSONObject().put("client", "e3e42000-5100-4313-95e0-000000000000").put("after", -1)
        fun usb(s: String) {
            s.toByteArray(Charsets.US_ASCII).asList().chunked(64).forEach { packet ->
                protocol.receive(packet.toByteArray(), packet.size, now) { error("Unexpected control command") }
            }
        }
        usb("MIC 1\n")
        val lease = checkNotNull(protocol.audio.poll(query, { now }, 0))
        val session = lease.getString("session")
        check(protocol.audio.control(now) == "STREAM $session\n")
        query.put("session", session)
        var seq = 0
        var delivered = 0
        fun flush() {
            val reply = checkNotNull(protocol.audio.poll(query, { now }, 0))
            check(reply.getInt("first") == delivered)
            val bytes = java.util.Base64.getDecoder().decode(reply.getString("pcm"))
            check(bytes.size == (seq - delivered) * 640)
            delivered = seq
            println(reply)
            query.put("after", seq - 1)
        }
        File(args[0]).forEachLine(Charsets.US_ASCII) { line ->
            if (line.startsWith("PCM ")) {
                val fields = line.split(' ', limit = 4)
                check(fields[2].toInt() == seq)
                usb("PCM $session $seq ${fields[3]}\n")
                seq++
                now += 20
                if (seq % 5 == 0) flush()
            } else usb(line + "\n")
        }
        check(seq > 0)
        if (seq != delivered) flush()
        protocol.audio.close()
    }
}
