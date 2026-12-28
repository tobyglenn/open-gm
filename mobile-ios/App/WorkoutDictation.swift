import AVFoundation
import Speech
import UIKit

/// A single, user-started planning recording. It has no command parser, debug
/// recorder, enrollment or wake-word callbacks and never resumes automatically.
@MainActor final class WorkoutDictation: ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var preparing = false
    @Published private(set) var transcript = ""
    @Published private(set) var note = ""
    var active: Bool { recording || preparing }

    private var attempt = UUID()
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var deadline: Task<Void, Never>?

    func start() {
        guard !active else { return }
        attempt = UUID()
        let id = attempt
        preparing = true
        note = ""
        transcript = ""
        Task { [weak self] in
            let problem = await HotMic.askPermission()
            guard let self, id == attempt else { return }
            guard UIApplication.shared.applicationState != .background else { return cancel() }
            if let problem { return fail(problem + " You can type instead.") }
            guard let speech = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
                  speech.supportsOnDeviceRecognition, speech.isAvailable else {
                return fail("Offline English dictation is unavailable. Type your request or install English dictation in Settings.")
            }
            do {
                let input = AVAudioEngine()
                engine = input
                try AudioSessions.apply(listening: true, playing: false, bluetoothMic: true)
                let format = input.inputNode.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else {
                    return fail("No microphone is available. Type your request instead.")
                }
                let audio = SFSpeechAudioBufferRecognitionRequest()
                audio.requiresOnDeviceRecognition = true
                audio.shouldReportPartialResults = true
                audio.taskHint = .dictation
                request = audio
                recognizer = speech
                recognition = speech.recognitionTask(with: audio) { [weak self] result, error in
                    let words = result?.bestTranscription.formattedString
                    let final = result?.isFinal == true
                    Task { @MainActor in
                        guard let self, self.attempt == id else { return }
                        if let words, !words.isEmpty { self.transcript = words }
                        if final || error != nil {
                            if self.transcript.isEmpty { self.note = "No speech recognized. Try again or type your request." }
                            else if error != nil { self.note = "Dictation ended. Review the words before sending." }
                            self.cancel()
                        }
                    }
                }
                input.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in audio.append(buffer) }
                input.prepare()
                try input.start()
                preparing = false
                recording = true
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    if self?.attempt == id { self?.stop() }
                }
            } catch { fail("Could not start dictation. Check your microphone or type your request.") }
        }
    }

    func stop() {
        guard recording else { return cancel() }
        stopAudio()
        request?.endAudio()
        recognition?.finish()
        recording = false
        preparing = true
        let id = attempt
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.attempt == id else { return }
            if self.transcript.isEmpty { self.note = "No speech recognized. Try again or type your request." }
            self.cancel()
        }
    }

    private func stopAudio() {
        guard let engine else { return }
        if request != nil { engine.inputNode.removeTap(onBus: 0) }
        engine.stop()
        self.engine = nil
        try? AudioSessions.apply(listening: false, playing: false, bluetoothMic: false)
    }

    private func fail(_ message: String) {
        note = message
        cancel()
    }

    func cancel() {
        attempt = UUID()
        deadline?.cancel()
        deadline = nil
        stopAudio()
        recognition?.cancel()
        recognition = nil
        recognizer = nil
        request = nil
        recording = false
        preparing = false
    }
}
