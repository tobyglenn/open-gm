import AVFoundation
import Speech
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

/// One place that sets up the shared audio session, because listening and playing machine audio overlap.
/// Everything mixes with other apps, so your music keeps playing.
enum AudioSessions {
    static func apply(listening: Bool, playing: Bool, bluetoothMic: Bool) throws {
        let s = AVAudioSession.sharedInstance()
        if listening {
            // A Bluetooth headset microphone switches the headset to call quality; without it, music stays in stereo.
            try s.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay] + (bluetoothMic ? [.allowBluetoothHFP] : []))
        } else if playing {
            try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        } else {
            return try s.setActive(false, options: .notifyOthersOnDeactivation)
        }
        try s.setActive(true)
    }
}

/// Keeps the microphone open and turns each utterance into text on the phone itself.
/// The same samples go to the on-device recogniser, Voice Guard and Field Debug.
final class HotMic: NSObject {
    /// Main queue. The readings of each recogniser, best first and empty when it understood nothing.
    var onUtterance: (([[String]], [Float]) -> Void)?
    var onProblem: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onRoute: (() -> Void)?
    /// While set, utterances go here instead of the recogniser (Voice Guard enrollment).
    var enrollment: (([Float]) -> Void)?
    /// Phrases the recogniser should favour.
    var hints: [String] = []
    var preferredInput: String? { didSet { UserDefaults.standard.set(preferredInput, forKey: "mic"); if running { restart() } } }
    var alsoPlaying = false
    private(set) var running = false
    var noiseFloor: Double { work.sync { segmenter.noiseFloor } }

    private let engine = AVAudioEngine()
    private let work = DispatchQueue(label: "opengm.mic")
    private let segmenter = UtteranceSegmenter()
    private let recogniser = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var waiting: [[Float]] = []
    private var task: SFSpeechRecognitionTask?
    private var busy = false
    private var captureID = UUID()
    private var restartItem: DispatchWorkItem?
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    override init() {
        super.init()
        preferredInput = UserDefaults.standard.string(forKey: "mic")
        let n = NotificationCenter.default
        n.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            self?.onRoute?()
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            if reason == .newDeviceAvailable || reason == .oldDeviceUnavailable { self?.restartSoon() }
        }
        n.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in self?.restartSoon() }
        n.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in self?.restartSoon() }
        n.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
            if ended { self?.restartSoon() }  // for example after a phone call
        }
    }

    static func askPermission(speech: Bool = true) async -> String? {
        guard await AVAudioApplication.requestRecordPermission() else { return "Allow the microphone in Settings to use voice control." }
        guard speech else { return nil }
        let status = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        return status == .authorized ? nil : "Allow speech recognition in Settings to use voice control."
    }

    var onDevice: Bool { recogniser?.supportsOnDeviceRecognition == true }

    func start() throws {
        guard !running else { return }
        if enrollment == nil && !onDevice { throw LinkError("This device has no offline speech recognition for English. Speech is never sent to a server, so voice control stays off.") }
        running = true
        SecondEar.prepare()
        do { try open() } catch { stop(); throw error }
    }

    func stop() {
        running = false
        captureID = UUID()
        restartItem?.cancel()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        task?.cancel(); task = nil
        waiting = []; busy = false
        try? AudioSessions.apply(listening: false, playing: alsoPlaying, bluetoothMic: false)
    }

    // Microphones

    static func kind(_ p: AVAudioSessionPortDescription) -> String {
        switch p.portType { case .usbAudio: "usb"; case .bluetoothHFP, .bluetoothLE: "bluetooth"; case .headsetMic: "wired"; default: "builtin" }
    }
    static func label(_ p: AVAudioSessionPortDescription) -> String {
        ["usb": "USB · ", "bluetooth": "Bluetooth · ", "wired": "Wired · "][kind(p), default: ""] + p.portName
    }
    private func chosen(_ inputs: [AVAudioSessionPortDescription]) -> AVAudioSessionPortDescription? {
        // Unless one was picked: wireless-mic receivers on USB first, then Bluetooth microphones, then the phone.
        inputs.first { $0.uid == preferredInput } ?? inputs.first { Self.kind($0) == "usb" } ?? inputs.first { Self.kind($0) == "bluetooth" } ?? inputs.first
    }
    func inputs() -> [AVAudioSessionPortDescription] {
        if !running { try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP, .allowBluetoothHFP]) }
        return AVAudioSession.sharedInstance().availableInputs ?? []
    }
    /// Voiceprints are kept per kind of microphone, because each one colours the voice differently.
    var micProfile: String { (AVAudioSession.sharedInstance().currentRoute.inputs.first ?? chosen(inputs())).map(Self.kind) ?? "builtin" }
    var micLabel: String { ((running ? AVAudioSession.sharedInstance().currentRoute.inputs.first : nil) ?? chosen(inputs())).map(Self.label) ?? "Built-in microphone" }

    // Capture

    private func open() throws {
        let id = UUID()
        captureID = id
        task?.cancel(); task = nil; busy = false; waiting = []
        let session = AVAudioSession.sharedInstance()
        try AudioSessions.apply(listening: true, playing: alsoPlaying, bluetoothMic: true)
        if let mic = chosen(session.availableInputs ?? []) {
            if Self.kind(mic) != "bluetooth" { try AudioSessions.apply(listening: true, playing: alsoPlaying, bluetoothMic: false) }
            try? session.setPreferredInput(mic)
        }
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let convert = AVAudioConverter(from: format, to: Self.format) else { throw LinkError("The microphone is not ready yet.") }
        work.sync { segmenter.reset() }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            let room = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / format.sampleRate) + 32
            guard let self, let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: room) else { return }
            var fed = false
            convert.convert(to: out, error: nil) { _, status in
                status.pointee = fed ? .noDataNow : .haveData
                defer { fed = true }
                return fed ? nil : buffer
            }
            guard out.frameLength > 0, let ch = out.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength)))
            let level = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
            self.work.async {
                for u in self.segmenter.push(samples) {
                    DispatchQueue.main.async { if self.captureID == id { self.finished(u) } }
                }
                DispatchQueue.main.async { if self.captureID == id { self.onLevel?(min(1, level * 8)) } }
            }
        }
        engine.prepare()
        try engine.start()
    }

    private func restart() {
        guard running else { return }
        engine.stop()
        do { try open(); onRoute?() } catch {
            onProblem?(error.localizedDescription)
            restartSoon(after: 2)  // another app may hold the microphone; keep trying
        }
    }
    private func restartSoon(after: Double = 0.4) {
        guard running else { return }
        restartItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.restart() }
        restartItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: item)
    }

    private func finished(_ u: [Float]) {
        guard running else { return }
        if let enrollment { return enrollment(u) }
        if waiting.count >= 4 { waiting.removeFirst() }
        waiting.append(u)
        next()
    }

    private func next() {
        guard !busy, !waiting.isEmpty else { return }
        busy = true
        let u = waiting.removeFirst(), id = captureID
        recognise(u) { [weak self] text in
            guard let self, self.running, self.captureID == id, self.enrollment == nil else { return }
            self.busy = false
            self.onUtterance?(text, u)
            self.next()
        }
    }

    /// Recognises recorded samples on the device, with both recognisers at once. Main queue only.
    func recognise(_ samples: [Float], done: @escaping ([[String]]) -> Void) {
        var first: [String]?, second: [String]?
        func both() { if let first, let second { done([second, first]) } }
        SecondEar.hear(samples, hints: hints) { second = $0; both() }
        recogniseFirst(samples) { first = $0; both() }
    }

    private func recogniseFirst(_ samples: [Float], done: @escaping ([String]) -> Void) {
        guard let recogniser, recogniser.isAvailable, onDevice else { onProblem?("Offline speech recognition is not ready on this device."); return done([]) }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true  // never falls back to Apple's servers
        request.shouldReportPartialResults = false
        request.taskHint = .confirmation
        request.contextualStrings = Array(hints.prefix(100))
        let padded = samples + [Float](repeating: 0, count: 8000)
        let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(padded.count))!
        buffer.frameLength = AVAudioFrameCount(padded.count)
        padded.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: padded.count) }
        var over = false
        func finish(_ text: [String]) { if !over { over = true; done(text) } }
        let id = captureID
        let current = recogniser.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard self?.captureID == id else { return finish([]) }
                if let result, result.isFinal { finish(([result.bestTranscription] + result.transcriptions).map(\.formattedString).filter { !$0.isEmpty }) }
                else if let e = error as NSError? {
                    // 1110 means nothing was said, 216 and 301 that the task was cancelled.
                    if !over, ![1110, 216, 301].contains(e.code) {
                        self?.onProblem?("Offline speech recognition failed (\(e.code)). In Settings, General, Keyboard, turn on Dictation with English so the iPhone downloads it.")
                    }
                    finish([])
                }
            }
        }
        task = current
        request.append(buffer)
        request.endAudio()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak current] in if !over { current?.cancel(); finish([]) } }
    }
}

private func + (a: AVAudioSession.CategoryOptions, b: AVAudioSession.CategoryOptions) -> AVAudioSession.CategoryOptions { a.union(b) }
