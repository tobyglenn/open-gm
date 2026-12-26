package com.opengm.voice.test

import android.app.Activity
import android.app.Instrumentation
import android.os.Bundle
import com.opengm.voice.Remote
import com.opengm.voice.UtteranceSegmenter
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Plays 16 kHz mono WAV files into the app's own voice path (segmenter, on-device recogniser, parser, Voice Guard, link).
 * -e texts "turn on,next screen"  supply the words and skip the recogniser (when its language pack is missing)
 * -e files a.wav,b.wav   what to say, in order       -e enroll c.wav,d.wav   train Voice Guard first
 * Only runs with this separate test package installed; the app itself has no such door.
 */
class SpeechProbe : Instrumentation() {
    private lateinit var args: Bundle
    override fun onCreate(arguments: Bundle?) { args = arguments ?: Bundle(); start() }

    private fun wav(name: String): FloatArray {
        val b = File(targetContext.getExternalFilesDir(null), name).readBytes()
        val body = b.copyOfRange(44, b.size)
        return FloatArray(body.size / 2) { ((body[2 * it].toInt() and 255) or (body[2 * it + 1].toInt() shl 8)) / 32768f }
    }

    override fun onStart() {
        val out = Bundle()
        val remote = Remote.get(targetContext)
        val log = StringBuilder()
        fun list(k: String) = args.getString(k).orEmpty().split(",").filter { it.isNotEmpty() }
        val seg = UtteranceSegmenter()
        val rnd = java.util.Random(1)
        fun quiet(n: Int) = FloatArray(n) { (rnd.nextGaussian() * 0.002).toFloat() }
        fun utterances(f: String) = (listOf(quiet(16000)) + listOf(wav(f)) + listOf(quiet(16000))).flatMap { a -> seg.push(a) }
        val enroll = list("enroll")
        if (enroll.isNotEmpty()) {
            val ok = remote.guard.enroll(remote.engine.micProfile(), enroll.flatMap { utterances(it) }, seg.noiseFloor)
            remote.guardOn = ok
            log.append("enroll=$ok\n")
        }
        if (args.getString("guard") == "off") remote.guardOn = false
        log.append("available=${remote.engine.unavailableReason() ?: "yes"}\n")
        val texts = list("texts")
        for ((i, f) in list("files").withIndex()) {
            for (u in utterances(f)) {
                val done = CountDownLatch(1)
                val t0 = System.currentTimeMillis()
                runOnMainSync {
                    remote.say("")
                    val text = texts.getOrNull(i)
                    if (text != null) {
                        log.append("$f ${"%.1f".format(u.size / 16000.0)}s says=$text")
                        remote.heard(listOf(text), u)
                        done.countDown()
                    } else remote.engine.recognise(u) { alternatives ->
                        log.append("$f ${"%.1f".format(u.size / 16000.0)}s ${System.currentTimeMillis() - t0}ms heard=$alternatives")
                        remote.heard(alternatives, u)
                        done.countDown()
                    }
                }
                done.await(12, TimeUnit.SECONDS)
                Thread.sleep(args.getString("wait")?.toLong() ?: 1500)
                log.append(" -> ${remote.feedback.replace("\n", " | ")}\n")
            }
        }
        out.putString("stream", "\n" + log)
        finish(Activity.RESULT_OK, out)
    }
}
