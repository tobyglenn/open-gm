package com.opengm.voice

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

data class VoiceGuardResult(val allowed: Boolean, val score: Double, val snrDb: Double, val reason: String)

/**
 * Speaker model produced by tools/train_voiceprint.py (contracts/voiceprint-model.json).
 * The same 40 features are computed in Python, Swift and Kotlin; shared fixtures keep them equal.
 */
class VoiceprintModel(json: JSONObject) {
    val threshold = json.getDouble("threshold")
    private val mean = json.getJSONArray("mean").doubles()
    private val projection = json.getJSONArray("projection").let { a -> Array(a.length()) { a.getJSONArray(it).doubles() } }

    fun embed(x: FloatArray): DoubleArray? {
        val f = features(x) ?: return null
        return unit(DoubleArray(projection.size) { r -> f.indices.sumOf { projection[r][it] * (f[it] - mean[it]) } })
    }

    companion object {
        private const val FRAME = 400
        private const val HOP = 160
        private const val FFT = 512
        private const val MELS = 26
        private const val CEPS = 19
        private val window = DoubleArray(FRAME) { 0.54 - 0.46 * cos(2 * PI * it / (FRAME - 1)) }
        private val filters: Array<DoubleArray> = run {
            fun mel(f: Double) = 2595 * log10(1 + f / 700)
            val lo = mel(100.0)
            val hi = mel(7000.0)
            val hz = DoubleArray(MELS + 2) { 700 * (10.0.pow((lo + (hi - lo) * it / (MELS + 1)) / 2595) - 1) }
            Array(MELS) { i ->
                DoubleArray(FFT / 2 + 1) { k ->
                    val f = k * 16000.0 / FFT
                    max(0.0, min((f - hz[i]) / (hz[i + 1] - hz[i]), (hz[i + 2] - f) / (hz[i + 2] - hz[i + 1])))
                }
            }
        }
        private val dct = Array(CEPS) { k -> DoubleArray(MELS) { cos(PI * (k + 1) * (it + 0.5) / MELS) } }

        fun JSONArray.doubles() = DoubleArray(length()) { getDouble(it) }

        fun unit(v: DoubleArray): DoubleArray {
            val norm = sqrt(v.sumOf { it * it }) + 1e-9
            return DoubleArray(v.size) { v[it] / norm }
        }

        /** 16 kHz mono samples -> 19 MFCC means, 19 deviations, log-pitch mean and spread. */
        fun features(x: FloatArray): DoubleArray? {
            if (x.size < FRAME + HOP * 10) return null
            val n = 1 + (x.size - FRAME) / HOP
            val energy = DoubleArray(n) { i ->
                var s = 0.0
                for (j in i * HOP until i * HOP + FRAME) s += x[j].toDouble() * x[j]
                ln(s / FRAME + 1e-10)
            }
            val gate = energy.max() - 6
            val voiced = (0 until n).filter { energy[it] > gate }
            if (voiced.size < 10) return null
            val cepstra = ArrayList<DoubleArray>(voiced.size)
            val pitches = ArrayList<Double>()
            for (i in voiced) {
                val f = DoubleArray(FRAME) { x[i * HOP + it].toDouble() }
                val re = DoubleArray(FFT)
                val im = DoubleArray(FFT)
                for (j in 0 until FRAME) re[j] = (if (j == 0) f[0] * 0.03 else f[j] - 0.97 * f[j - 1]) * window[j]
                fft(re, im)
                val logMel = DoubleArray(MELS) { m ->
                    var s = 0.0
                    for (k in 0..FFT / 2) s += filters[m][k] * (re[k] * re[k] + im[k] * im[k])
                    ln(s + 1e-10)
                }
                cepstra += DoubleArray(CEPS) { c -> logMel.indices.sumOf { dct[c][it] * logMel[it] } }
                pitch(f)?.let { pitches += it }
            }
            val out = DoubleArray(CEPS * 2 + 2)
            for (c in 0 until CEPS) {
                val m = cepstra.sumOf { it[c] } / cepstra.size
                out[c] = m
                out[CEPS + c] = sqrt(cepstra.sumOf { (it[c] - m) * (it[c] - m) } / cepstra.size)
            }
            val p = if (pitches.size >= 5) pitches else listOf(ln(150.0))
            val pm = p.average()
            out[CEPS * 2] = pm
            out[CEPS * 2 + 1] = sqrt(p.sumOf { (it - pm) * (it - pm) } / p.size)
            return out
        }

        private fun pitch(raw: DoubleArray): Double? {
            val m = raw.average()
            val f = DoubleArray(raw.size) { raw[it] - m }
            val r0 = f.sumOf { it * it } + 1e-9
            var best = 0.0
            var bestLag = 0
            for (lag in 40 until 229) {
                var r = 0.0
                for (j in 0 until f.size - lag) r += f[j] * f[j + lag]
                if (r / r0 > best) { best = r / r0; bestLag = lag }
            }
            return if (best > 0.35) ln(16000.0 / bestLag) else null
        }

        private fun fft(re: DoubleArray, im: DoubleArray) {
            val n = re.size
            var j = 0
            for (i in 1 until n) {
                var bit = n shr 1
                while (j and bit != 0) { j = j xor bit; bit = bit shr 1 }
                j = j xor bit
                if (i < j) { val a = re[i]; re[i] = re[j]; re[j] = a; val b = im[i]; im[i] = im[j]; im[j] = b }
            }
            var len = 2
            while (len <= n) {
                val ang = -2 * PI / len
                for (start in 0 until n step len) for (k in 0 until len / 2) {
                    val c = cos(ang * k)
                    val s = sin(ang * k)
                    val a = start + k
                    val b = a + len / 2
                    val tr = re[b] * c - im[b] * s
                    val ti = re[b] * s + im[b] * c
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                }
                len = len shl 1
            }
        }
    }
}

/**
 * Checks that the enrolled person is speaking before a command runs. Everything stays on
 * the device. This is a convenience guard against other people nearby, not security: a recording
 * or a similar voice can pass.
 */
class VoiceGuard(private val model: VoiceprintModel?) {
    class Profile(val print: DoubleArray, val threshold: Double, val noiseFloor: Double)

    var enabled = false
    var minSnrDb = 3.0
    private val profiles = HashMap<String, Profile>()

    /** Needs at least two clear recordings of the same person. Returns false if they don't match each other. */
    fun enroll(micId: String, recordings: List<FloatArray>, noiseFloor: Double): Boolean {
        store(micId, analyze(recordings, noiseFloor) ?: return false)
        return true
    }

    fun store(micId: String, profile: Profile) { profiles[micId] = profile }

    fun analyze(recordings: List<FloatArray>, noiseFloor: Double): Profile? {
        val m = model ?: return null
        val e = recordings.mapNotNull { m.embed(it) }
        if (e.size < 2 || e.size != recordings.size) return null
        val worst = e.indices.minOf { i -> cosine(e[i], centroid(e.filterIndexed { j, _ -> j != i })) }
        if (worst < 0.5) return null
        return Profile(centroid(e), min(m.threshold, max(0.55, worst - 0.1)), max(noiseFloor, 1e-5))
    }

    fun hasProfile(micId: String) = profiles.containsKey(micId)
    fun removeProfile(micId: String) { profiles.remove(micId) }

    fun exportProfiles(): String = JSONObject().apply {
        for ((mic, p) in profiles) put(mic, JSONObject().put("print", JSONArray(p.print.toList()))
            .put("threshold", p.threshold).put("noiseFloor", p.noiseFloor))
    }.toString()

    fun importProfiles(text: String) {
        val o = runCatching { JSONObject(text) }.getOrNull() ?: return
        profiles.clear()
        for (mic in o.keys()) runCatching {
            val p = o.getJSONObject(mic)
            val a = p.getJSONArray("print")
            profiles[mic] = Profile(DoubleArray(a.length()) { a.getDouble(it) }, p.getDouble("threshold"), p.getDouble("noiseFloor"))
        }
    }

    /** [samples] is null when the platform cannot hand over the audio; the command is then refused. */
    fun verify(action: String, micId: String, samples: FloatArray?): VoiceGuardResult {
        if (!enabled || action in ALWAYS_ALLOWED) return VoiceGuardResult(true, 1.0, 99.0, "not_protected")
        val profile = profiles[micId] ?: return VoiceGuardResult(false, 0.0, 0.0, "no_voiceprint_for_mic")
        if (samples == null || model == null) return VoiceGuardResult(false, 0.0, 0.0, "audio_unavailable")
        val snr = snrDb(samples, profile.noiseFloor)
        if (snr < minSnrDb) return VoiceGuardResult(false, 0.0, snr, "too_noisy")
        val e = model.embed(samples) ?: return VoiceGuardResult(false, 0.0, snr, "too_short")
        val score = cosine(profile.print, e)
        val ok = score >= profile.threshold
        return VoiceGuardResult(ok, score, snr, if (ok) "verified" else "speaker_mismatch")
    }

    companion object {
        /** Every command is checked except the ones that stop or release: those must work for anyone. */
        val ALWAYS_ALLOWED = setOf("turn_off", "pause", "cancel_command")
        val PHRASES = listOf(
            "My voice controls this machine. Add ten pounds, then turn on the weight.",
            "Change forty to forty five pounds, set barbell, and set eccentric mode.",
            "Remove five pounds and pause the workout before the next exercise."
        )

        fun snrDb(x: FloatArray, floor: Double): Double {
            if (x.isEmpty()) return -99.0
            var s = 0.0
            for (v in x) s += v.toDouble() * v
            return 20 * log10(max(sqrt(s / x.size), 1e-6) / max(floor, 1e-6))
        }

        private fun centroid(v: List<DoubleArray>) = VoiceprintModel.unit(DoubleArray(v[0].size) { i -> v.sumOf { it[i] } })
        private fun cosine(a: DoubleArray, b: DoubleArray) = a.indices.sumOf { a[it] * b[it] }
    }
}

/**
 * Splits an always-open 16 kHz microphone stream into utterances, so each one can go to the
 * recogniser, Voice Guard and Field Debug as the same samples.
 */
class UtteranceSegmenter {
    private val frame = 320
    private val preRoll = 15
    // Wait for 400 ms of quiet before submitting a complete utterance.
    // Never act on partial recognizer results.
    private val hangover = 20
    private val maxFrames = 400
    private var pending = FloatArray(0)
    private val history = ArrayDeque<FloatArray>()
    private val current = ArrayList<FloatArray>()
    private var loud = 0
    private var quiet = 0
    private var frames = 0
    private var level = 0.0
    private var voice = 0.0
    private var rest = 0.0
    var speaking = false
        private set
    var noiseFloor = 0.004
        private set

    fun reset() { pending = FloatArray(0); history.clear(); current.clear(); speaking = false; loud = 0; quiet = 0; frames = 0 }

    /** Returns every utterance completed by these samples. */
    fun push(samples: FloatArray): List<FloatArray> {
        val all = pending + samples
        val done = ArrayList<FloatArray>()
        var start = 0
        while (all.size - start >= frame) {
            step(all.copyOfRange(start, start + frame))?.let { done += it }
            start += frame
        }
        pending = all.copyOfRange(start, all.size)
        return done
    }

    private fun step(f: FloatArray): FloatArray? {
        var s = 0.0
        for (v in f) s += v.toDouble() * v
        val rms = sqrt(s / frame)
        // Music or talk behind you stays well below your voice, so a phrase is over when only that is left.
        val isLoud = rms > maxOf(noiseFloor * 2.5, 0.004, if (speaking) voice * 0.25 else 0.0)
        if (!speaking) {
            // Follow quiet quickly and noise slowly, so music raises the floor but speech does not.
            noiseFloor = max(1e-4, noiseFloor + (rms - noiseFloor) * (if (rms < noiseFloor) 0.2 else 0.01))
            history.addLast(f)
            if (history.size > preRoll) history.removeFirst()
            loud = if (isLoud) loud + 1 else 0
            if (loud >= 3) { speaking = true; current.clear(); current += history; history.clear(); quiet = 0; frames = 0; loud = 0; level = rms; voice = 0.0; rest = 0.0 }
            return null
        }
        current += f
        frames++
        level += (rms - level) * 0.2
        voice = max(voice * 0.995, level)
        rest = if (isLoud) 0.0 else rest + rms
        quiet = if (isLoud) 0 else quiet + 1
        if (quiet < hangover && frames < maxFrames) return null
        if (frames >= maxFrames) noiseFloor = max(noiseFloor, rms * 0.6) // steady noise, not speech
        else noiseFloor = max(noiseFloor, rest / quiet * 0.6) // what is left when you stop
        speaking = false
        val out = FloatArray(current.size * frame)
        current.forEachIndexed { i, part -> part.copyInto(out, i * frame) }
        val long = current.size >= hangover + 8
        current.clear()
        return if (long) out else null
    }
}
