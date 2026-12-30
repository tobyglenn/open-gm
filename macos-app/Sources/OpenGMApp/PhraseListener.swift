import AVFoundation
import OpenGMVoiceCore
import Speech

/// Cuts the microphone's sound into phrases and turns each one into text on this Mac. The recogniser never decides by itself
/// that a phrase is over while the microphone stays open, so the same splitter as in the phone app does that.
final class PhraseListener: @unchecked Sendable {
    typealias Recognise = (_ phrase: [Float], _ done: @escaping (Result<[[String]], Error>) -> Void) -> Void

    /// Main queue. The readings of each recogniser, best first; empty when it understood no words.
    var onPhrase: (([[String]]) -> Void)?
    var onProblem: ((String) -> Void)?
    /// Main queue. Words at a short pause. Returns how to act on them, or nil to wait for the end of the phrase.
    var onEarly: (([[String]]) -> (() -> Void)?)?
    /// While onPhrase runs: this phrase began with words that were already acted on.
    private(set) var continued = false

    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private let work = DispatchQueue(label: "opengm.phrases")
    private let segmenter = UtteranceSegmenter()
    private let recognise: Recognise
    private var converter: AVAudioConverter?
    private var pauses = 0  // work queue
    private var waiting: [(phrase: [Float], continued: Bool)] = []  // main queue, like the rest below
    private var busy = false, stopped = false

    init(recognise: @escaping Recognise) {
        self.recognise = recognise
        segmenter.onPause = { [weak self] phrase in
            guard let self else { return }
            self.pauses += 1
            let pause = self.pauses
            DispatchQueue.main.async { self.early(phrase, pause) }
        }
    }

    private func early(_ phrase: [Float], _ pause: Int) {
        guard !busy, !stopped, waiting.isEmpty, onEarly != nil else { return }
        busy = true
        recognise(phrase) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.busy, !self.stopped else { return }
                self.busy = false
                if case .success(let words) = result, let act = self.onEarly?(words) {
                    self.work.async {
                        // Not when anything more was said meanwhile, or the whole phrase is already waiting.
                        guard pause == self.pauses, self.segmenter.take() else { return }
                        DispatchQueue.main.async { if !self.stopped { act() } }
                    }
                }
                self.next()
            }
        }
    }

    func stop() { stopped = true; waiting = [] }

    /// Called on the audio thread, which reuses the buffer afterwards, so the samples are copied here.
    func hear(_ buffer: AVAudioPCMBuffer) {
        if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: Self.format) }
        let room = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 32
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: room) else { return }
        var fed = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = fed ? .noDataNow : .haveData
            defer { fed = true }
            return fed ? nil : buffer
        }
        guard out.frameLength > 0, let ch = out.floatChannelData?[0] else { return }
        hear(Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength))))
    }

    /// 16 kHz mono samples.
    func hear(_ samples: [Float]) {
        work.async {
            for phrase in self.segmenter.push(samples) {
                let continued = self.segmenter.continued
                DispatchQueue.main.async { self.finished(phrase, continued) }
            }
        }
    }

    private func finished(_ phrase: [Float], _ continued: Bool) {
        guard !stopped else { return }
        if waiting.count >= 4 { waiting.removeFirst() }
        waiting.append((phrase, continued))
        next()
    }

    private func next() {
        guard !busy, !stopped, !waiting.isEmpty else { return }
        busy = true
        let (phrase, continued) = waiting.removeFirst()
        recognise(phrase) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.busy, !self.stopped else { return }
                self.busy = false
                switch result {
                case .success(let words):
                    self.continued = continued
                    self.onPhrase?(words)
                    self.continued = false
                case .failure(let e): self.onProblem?(e.localizedDescription)  // and keep listening
                }
                self.next()
            }
        }
    }

    /// Both recognisers on this Mac at once.
    static func onDevice(_ recogniser: SFSpeechRecognizer, hints: [String]) -> Recognise {
        SecondEar.prepare()
        let hear = firstEar(recogniser, hints: hints)
        return { phrase, done in
            var first: Result<[String], Error>?, second: [String]?
            func both() {
                guard let first, let second else { return }
                if case .failure(let e) = first, second.isEmpty { return done(.failure(e)) }
                done(.success([second, (try? first.get()) ?? []]))
            }
            SecondEar.hear(phrase, hints: hints) { second = $0; both() }
            hear(phrase) { first = $0; both() }
        }
    }

    /// On this Mac only; it never falls back to Apple's servers. Answers on the main queue.
    private static func firstEar(_ recogniser: SFSpeechRecognizer, hints: [String]) -> (_ phrase: [Float], _ done: @escaping (Result<[String], Error>) -> Void) -> Void {
        { phrase, done in
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = false
            request.taskHint = .confirmation
            request.contextualStrings = Array(hints.prefix(100))
            let padded = phrase + [Float](repeating: 0, count: 8000)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(padded.count)) else { return DispatchQueue.main.async { done(.success([])) } }
            buffer.frameLength = AVAudioFrameCount(padded.count)
            padded.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: padded.count) }
            var over = false
            func finish(_ r: Result<[String], Error>) { DispatchQueue.main.async { if !over { over = true; done(r) } } }
            let task = recogniser.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    finish(.success(([result.bestTranscription] + result.transcriptions).map(\.formattedString).filter { !$0.isEmpty }))
                } else if let e = error as NSError? {
                    // 1110 means nothing was said, 216 and 301 that the task was cancelled.
                    if [1110, 216, 301].contains(e.code) { return finish(.success([])) }
                    finish(.failure(LinkError("Offline speech recognition failed (\(e.code)). Turn on Dictation with English in System Settings → Keyboard, so this Mac downloads it.")))
                }
            }
            request.append(buffer)
            request.endAudio()
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if !over { task.cancel(); finish(.success([])) } }
        }
    }
}
