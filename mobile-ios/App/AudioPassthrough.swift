import AVFoundation
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

/// Plays the Gym Monster's sound on the phone's headphones, mixed with your own music, and reconnects when it drops.
final class AudioPassthrough: NSObject, URLSessionDataDelegate {
    private(set) var active = false
    var onStatus: ((String, Bool) -> Void)?
    var isListening: () -> Bool = { false }
    private var url: () -> URL? = { nil }
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var session: URLSession?
    private var format: AVAudioFormat?
    private var leftover = Data()
    private var queued = 0
    private let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; return q }()

    override init() { super.init(); engine.attach(player) }

    func start(_ url: @escaping () -> URL?) {
        guard !active else { return }
        active = true
        self.url = url
        connect()
    }

    func stop() {
        active = false
        session?.invalidateAndCancel(); session = nil
        player.stop(); engine.stop()
        if !isListening() { try? AudioSessions.apply(listening: false, playing: false, bluetoothMic: false) }
    }

    private func connect() {
        guard active else { return }
        guard let u = url() else { active = false; onStatus?("Audio needs Wi-Fi to the Gym Monster.", false); return }
        session?.invalidateAndCancel()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10
        session = URLSession(configuration: c, delegate: self, delegateQueue: queue)
        session?.dataTask(with: u).resume()
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse) async -> URLSession.ResponseDisposition {
        let h = r as? HTTPURLResponse
        guard h?.statusCode == 200 else {
            report(h?.statusCode == 503 ? "Start Mirror & Audio in Open GM Helper on the Gym Monster." : "Audio refused (\(h?.statusCode ?? 0)).", false)
            return .cancel
        }
        let rate = Double(h?.value(forHTTPHeaderField: "X-Sample-Rate") ?? "") ?? 16000
        do {
            if !isListening() { try AudioSessions.apply(listening: false, playing: true, bluetoothMic: false) }
            let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
            engine.stop()
            engine.connect(player, to: engine.mainMixerNode, format: f)
            try engine.start()
            player.play()
            format = f; leftover = Data(); queued = 0
            report("Playing Gym Monster audio", true)
            return .allow
        } catch { report("Audio: \(error.localizedDescription)", false); return .cancel }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let format, active else { return }
        leftover.append(data)
        let count = leftover.count / 2
        // After a network stall, skip old audio instead of falling further behind.
        guard count > 0, engine.isRunning, queued < Int(format.sampleRate * 0.6), let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
            leftover = leftover.count % 2 == 1 ? Data(leftover.suffix(1)) : Data(); return
        }
        b.frameLength = AVAudioFrameCount(count)
        leftover.withUnsafeBytes { raw in
            for i in 0..<count { b.floatChannelData![0][i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768 }
        }
        leftover = Data(leftover.dropFirst(count * 2))
        queued += count
        player.scheduleBuffer(b) { [weak self] in self?.queue.addOperation { self?.queued -= count } }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard s === session else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if self?.active == true { self?.connect() } }
    }

    private func report(_ text: String, _ ok: Bool) { DispatchQueue.main.async { self.onStatus?(text, ok) } }
}
