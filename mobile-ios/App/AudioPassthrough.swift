import AVFoundation
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

/// Plays the Gym Monster's sound on the phone's headphones, mixed with your own music, and reconnects when it drops.
final class AudioPassthrough: NSObject, URLSessionDataDelegate {
    private(set) var active = false
    var onStatus: ((String, Bool) -> Void)?
    var isListening: () -> Bool = { false }
    private var request: PinnedRequest?
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var session: URLSession?
    private var format: AVAudioFormat?
    private var leftover = Data()
    private var queued = 0
    private let queue: OperationQueue = .main

    override init() { super.init(); engine.attach(player) }

    func start(_ request: PinnedRequest) {
        guard !active else { return }
        active = true
        self.request = request
        connect()
    }

    func stop() {
        active = false
        request = nil
        session?.invalidateAndCancel(); session = nil
        player.stop(); engine.stop()
        if !isListening() { try? AudioSessions.apply(listening: false, playing: false, bluetoothMic: false) }
    }

    private func connect() {
        guard active else { return }
        guard let request else { active = false; return }
        session?.invalidateAndCancel()
        let c = DirectRequests.configuration()
        c.timeoutIntervalForRequest = 10
        session = URLSession(configuration: c, delegate: self, delegateQueue: queue)
        session?.dataTask(with: request.request).resume()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard self.session === session, let pin = request?.pin else { return completionHandler(.cancelAuthenticationChallenge, nil) }
        PinnedHTTPS.respond(to: challenge, pin: pin, completion: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard active, session === s else { return completionHandler(.cancel) }
        let h = r as? HTTPURLResponse
        guard h?.statusCode == 200 else {
            report(h?.statusCode == 503 ? "Start Mirror & Audio in Open GM Helper on the Gym Monster." : "Audio refused (\(h?.statusCode ?? 0)).", false)
            stop()
            return completionHandler(.cancel)
        }
        let rate = Double(h?.value(forHTTPHeaderField: "X-Sample-Rate") ?? "") ?? 16000
        do {
            if !isListening() { try AudioSessions.apply(listening: false, playing: true, bluetoothMic: false) }
            guard (8_000...96_000).contains(rate), let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else {
                throw LinkError("Unexpected audio format.")
            }
            engine.stop()
            engine.connect(player, to: engine.mainMixerNode, format: f)
            try engine.start()
            player.play()
            format = f; leftover = Data(); queued = 0
            report("Playing Gym Monster audio", true)
            completionHandler(.allow)
        } catch { report("Audio: \(error.localizedDescription)", false); stop(); completionHandler(.cancel) }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let format, active, session === s else { return }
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
        player.scheduleBuffer(b) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session === s else { return }
                self.queued = max(0, self.queued - count)
            }
        }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard s === session else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if self?.active == true, self?.session === s { self?.connect() } }
    }

    private func report(_ text: String, _ ok: Bool) { DispatchQueue.main.async { self.onStatus?(text, ok) } }
}
