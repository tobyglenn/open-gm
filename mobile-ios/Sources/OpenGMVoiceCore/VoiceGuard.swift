import Foundation

public struct VoiceGuardResult: Equatable, Sendable {
    public let allowed: Bool
    public let score: Double
    public let snrDb: Double
    public let reason: String
}

/// Speaker model produced by tools/train_voiceprint.py (contracts/voiceprint-model.json).
/// The same 40 features are computed in Python, Swift and Kotlin; shared fixtures keep them equal.
public struct VoiceprintModel: Decodable, Sendable {
    public let threshold: Double
    public let mean: [Double]
    public let projection: [[Double]]

    public static func load(_ data: Data) -> VoiceprintModel? {
        guard let m = try? JSONDecoder().decode(VoiceprintModel.self, from: data),
              m.mean.count == 40, m.projection.allSatisfy({ $0.count == 40 }) else { return nil }
        return m
    }

    static let frame = 400, hop = 160, fft = 512, mels = 26, ceps = 19
    private static let window: [Double] = (0..<frame).map { 0.54 - 0.46 * cos(2 * .pi * Double($0) / Double(frame - 1)) }
    private static let filters: [[Double]] = {
        func mel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        let lo = mel(100), hi = mel(7000)
        let hz = (0..<(mels + 2)).map { 700 * (pow(10, (lo + (hi - lo) * Double($0) / Double(mels + 1)) / 2595) - 1) }
        return (0..<mels).map { i in
            (0...(fft / 2)).map { k in
                let f = Double(k) * 16000 / Double(fft)
                return max(0, min((f - hz[i]) / (hz[i + 1] - hz[i]), (hz[i + 2] - f) / (hz[i + 2] - hz[i + 1])))
            }
        }
    }()
    private static let dct: [[Double]] = (1...ceps).map { k in
        (0..<mels).map { cos(.pi * Double(k) * (Double($0) + 0.5) / Double(mels)) }
    }

    /// 16 kHz mono samples -> 19 MFCC means, 19 deviations, log-pitch mean and spread.
    public static func features(_ x: [Float]) -> [Double]? {
        guard x.count >= frame + hop * 10 else { return nil }
        let n = 1 + (x.count - frame) / hop
        let energies = (0..<n).map { i -> Double in
            var s = 0.0
            for j in (i * hop)..<(i * hop + frame) { s += Double(x[j]) * Double(x[j]) }
            return log(s / Double(frame) + 1e-10)
        }
        let gate = energies.max()! - 6
        let voiced = (0..<n).filter { energies[$0] > gate }
        guard voiced.count >= 10 else { return nil }
        var cepstra: [[Double]] = []
        var pitches: [Double] = []
        for i in voiced {
            let f = x[(i * hop)..<(i * hop + frame)].map(Double.init)
            var re = [Double](repeating: 0, count: fft), im = re
            for j in 0..<frame { re[j] = (j == 0 ? f[0] * 0.03 : f[j] - 0.97 * f[j - 1]) * window[j] }
            transform(&re, &im)
            let power = (0...(fft / 2)).map { re[$0] * re[$0] + im[$0] * im[$0] }
            let logMel = filters.map { row -> Double in
                var s = 0.0
                for k in 0..<row.count { s += row[k] * power[k] }
                return log(s + 1e-10)
            }
            cepstra.append(dct.map { row in zip(row, logMel).reduce(0) { $0 + $1.0 * $1.1 } })
            if let p = pitch(f) { pitches.append(p) }
        }
        let count = Double(cepstra.count)
        let mean = (0..<ceps).map { c in cepstra.reduce(0) { $0 + $1[c] } / count }
        let std = (0..<ceps).map { c in sqrt(cepstra.reduce(0) { $0 + pow($1[c] - mean[c], 2) } / count) }
        if pitches.count < 5 { pitches = [log(150)] }
        let pm = pitches.reduce(0, +) / Double(pitches.count)
        let ps = sqrt(pitches.reduce(0) { $0 + pow($1 - pm, 2) } / Double(pitches.count))
        return mean + std + [pm, ps]
    }

    public func embed(_ samples: [Float]) -> [Double]? {
        guard let f = VoiceprintModel.features(samples) else { return nil }
        let e = projection.map { row in (0..<40).reduce(0.0) { $0 + row[$1] * (f[$1] - mean[$1]) } }
        let norm = sqrt(e.reduce(0) { $0 + $1 * $1 }) + 1e-9
        return e.map { $0 / norm }
    }

    private static func pitch(_ raw: [Double]) -> Double? {
        let m = raw.reduce(0, +) / Double(raw.count)
        let f = raw.map { $0 - m }
        let r0 = f.reduce(0) { $0 + $1 * $1 } + 1e-9
        var best = 0.0, bestLag = 0
        for lag in 40..<229 {
            var r = 0.0
            for j in 0..<(f.count - lag) { r += f[j] * f[j + lag] }
            if r / r0 > best { best = r / r0; bestLag = lag }
        }
        return best > 0.35 ? log(16000 / Double(bestLag)) : nil
    }

    private static func transform(_ re: inout [Double], _ im: inout [Double]) {
        let n = re.count
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let ang = -2 * Double.pi / Double(len)
            for start in stride(from: 0, to: n, by: len) {
                for k in 0..<(len / 2) {
                    let c = cos(ang * Double(k)), s = sin(ang * Double(k))
                    let a = start + k, b = a + len / 2
                    let tr = re[b] * c - im[b] * s, ti = re[b] * s + im[b] * c
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                }
            }
            len <<= 1
        }
    }
}

/// Checks that the enrolled person is speaking before a command runs. Everything stays
/// on the device. This is a convenience guard against other people nearby, not security: a
/// recording or a similar voice can pass.
public final class VoiceGuard {
    public struct Profile: Codable, Equatable, Sendable {
        public var print: [Double]
        public var threshold: Double
        public var noiseFloor: Double
    }

    public static let phrases = [
        "My voice controls this machine. Add ten pounds, then turn on the weight.",
        "Change forty to forty five pounds, set barbell, and set eccentric mode.",
        "Remove five pounds and pause the workout before the next exercise."
    ]

    public var enabled = false
    public var minSnrDb = 3.0
    /// Every command is checked except the ones that stop or release: those must work for anyone.
    public static let alwaysAllowed: Set<String> = ["turn_off", "pause", "cancel_command"]
    public private(set) var profiles: [String: Profile] = [:]
    private let model: VoiceprintModel?

    public init(model: VoiceprintModel?) { self.model = model }

    /// Needs at least two clear recordings of the same person. Returns false if they don't match each other.
    @discardableResult
    public func enroll(micId: String, recordings: [[Float]], noiseFloor: Double) -> Bool {
        guard let model else { return false }
        let embeddings = recordings.compactMap { model.embed($0) }
        guard embeddings.count >= 2, embeddings.count == recordings.count else { return false }
        let self_ = embeddings.indices.map { i in
            Self.cosine(embeddings[i], Self.centroid(embeddings.indices.filter { $0 != i }.map { embeddings[$0] }))
        }
        guard let worst = self_.min(), worst >= 0.5 else { return false }
        profiles[micId] = Profile(print: Self.centroid(embeddings),
                                  threshold: min(model.threshold, max(0.55, worst - 0.1)),
                                  noiseFloor: max(noiseFloor, 1e-5))
        return true
    }

    public func hasProfile(micId: String) -> Bool { profiles[micId] != nil }
    public func removeProfile(micId: String) { profiles[micId] = nil }
    public func exportProfiles() -> Data? { try? JSONEncoder().encode(profiles) }
    public func importProfiles(_ data: Data) {
        if let p = try? JSONDecoder().decode([String: Profile].self, from: data) { profiles = p }
    }

    /// `samples` is nil when the platform cannot hand over the audio; the command is then refused.
    public func verify(action: String, micId: String, samples: [Float]?) -> VoiceGuardResult {
        guard enabled, !Self.alwaysAllowed.contains(action) else {
            return VoiceGuardResult(allowed: true, score: 1, snrDb: 99, reason: "not_protected")
        }
        guard let profile = profiles[micId] else {
            return VoiceGuardResult(allowed: false, score: 0, snrDb: 0, reason: "no_voiceprint_for_mic")
        }
        guard let samples, let model else {
            return VoiceGuardResult(allowed: false, score: 0, snrDb: 0, reason: "audio_unavailable")
        }
        let snr = Self.snrDb(samples, floor: profile.noiseFloor)
        guard snr >= minSnrDb else { return VoiceGuardResult(allowed: false, score: 0, snrDb: snr, reason: "too_noisy") }
        guard let e = model.embed(samples) else {
            return VoiceGuardResult(allowed: false, score: 0, snrDb: snr, reason: "too_short")
        }
        let score = Self.cosine(profile.print, e)
        let ok = score >= profile.threshold
        return VoiceGuardResult(allowed: ok, score: score, snrDb: snr, reason: ok ? "verified" : "speaker_mismatch")
    }

    static func snrDb(_ x: [Float], floor: Double) -> Double {
        guard !x.isEmpty else { return -99 }
        let rms = sqrt(x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count))
        return 20 * log10(max(rms, 1e-6) / max(floor, 1e-6))
    }

    private static func centroid(_ v: [[Double]]) -> [Double] {
        let sum = (0..<v[0].count).map { i in v.reduce(0) { $0 + $1[i] } }
        let norm = sqrt(sum.reduce(0) { $0 + $1 * $1 }) + 1e-9
        return sum.map { $0 / norm }
    }

    private static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }
}

/// Splits an always-open 16 kHz microphone stream into utterances, so each one can go to the
/// recogniser, Voice Guard and Field Debug as the same samples.
public final class UtteranceSegmenter {
    private let frame = 320, preRoll = 15, hangover = 35, maxFrames = 400
    private var pending: [Float] = []
    private var history: [[Float]] = []
    private var current: [Float] = []
    private var active = false, loud = 0, quiet = 0, frames = 0
    private var level = 0.0, voice = 0.0, rest = 0.0
    public private(set) var noiseFloor = 0.004
    public var speaking: Bool { active }

    /// Called at a short pause, long before a phrase counts as over, so a command that must be quick can be recognised already.
    public var onPause: (([Float]) -> Void)?
    private let pause = 16
    private var taken = false, resumed = false
    /// True when the phrase returned last began with words that were already acted on.
    public private(set) var continued = false
    /// Call when the words up to this pause were acted on. They are not returned again unless more is said. False when speech has gone on.
    public func take() -> Bool {
        guard active, quiet >= pause else { return false }
        taken = true
        return true
    }

    public init() {}

    public func reset() { taken = false; resumed = false; continued = false; pending = []; history = []; current = []; active = false; loud = 0; quiet = 0; frames = 0 }

    /// Returns every utterance completed by these samples.
    public func push(_ samples: [Float]) -> [[Float]] {
        pending += samples
        var done: [[Float]] = []
        var start = 0
        while pending.count - start >= frame {
            if let u = step(Array(pending[start..<(start + frame)])) { done.append(u) }
            start += frame
        }
        pending.removeFirst(start)
        return done
    }

    private func step(_ f: [Float]) -> [Float]? {
        let rms = sqrt(f.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(frame))
        // Music or talk behind you stays well below your voice, so a phrase is over when only that is left.
        let isLoud = rms > max(noiseFloor * 2.5, 0.004, active ? voice * 0.25 : 0)
        if !active {
            // Follow quiet quickly and noise slowly, so music raises the floor but speech does not.
            noiseFloor = max(1e-4, noiseFloor + (rms - noiseFloor) * (rms < noiseFloor ? 0.2 : 0.01))
            history.append(f)
            if history.count > preRoll { history.removeFirst() }
            loud = isLoud ? loud + 1 : 0
            if loud >= 3 { active = true; current = history.flatMap { $0 }; history = []; quiet = 0; frames = 0; loud = 0; level = rms; voice = 0; rest = 0; taken = false; resumed = false }
            return nil
        }
        current += f
        frames += 1
        level += (rms - level) * 0.2
        voice = max(voice * 0.995, level)
        rest = isLoud ? 0 : rest + rms
        quiet = isLoud ? 0 : quiet + 1
        if isLoud, taken { taken = false; resumed = true }
        if quiet == pause { onPause?(current) }
        guard quiet >= hangover || frames >= maxFrames else { return nil }
        if frames >= maxFrames { noiseFloor = max(noiseFloor, rms * 0.6) }  // steady noise, not speech
        else { noiseFloor = max(noiseFloor, rest / Double(quiet) * 0.6) }  // what is left when you stop
        let out = current
        active = false; current = []
        continued = resumed
        if taken { return nil }
        return out.count >= frame * (hangover + 8) ? out : nil
    }
}
