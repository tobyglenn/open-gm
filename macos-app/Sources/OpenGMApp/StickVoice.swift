import Foundation
import Speech
import OpenGMVoiceCore

/// One frame is 20 ms of signed 16-bit mono at 16 kHz. The USB and
/// authenticated Wi-Fi paths use the same batches and phrase boundaries.
struct StickBatch: Decodable {
    var session: String?
    let first: Int
    let pcm: Data
    func samples() throws -> [Float] {
        guard (0...0xffffffff).contains(first), pcm.count <= 25 * 640, pcm.count % 640 == 0,
              first + pcm.count / 640 <= 0x100000000 else { throw LinkError("Invalid microphone frame.") }
        return pcm.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count, by: 2).map { i in
                Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: Int16.self))) / 32768
            }
        }
    }
}

struct StickMatch {
    let text: String
    let actions: [ParsedAction]

    static func decide(_ ears: [[String]], parser: CommandParser, mode: String, unit: String, band: String) -> Self {
        func parse(_ text: String) -> ParseResult {
            parser.parse(text, mode: mode, wakeWordEnabled: false, bandKeyword: band, defaultUnit: unit,
                         ringMode: ["turn left", "turn right"].contains(text.lowercased().trimmingCharacters(in: .punctuationCharacters)))
        }
        switch Hearing.decide(ears, command: { parse($0).does }) {
        case .use(let text):
            let actions = parse(text).actions
            // Never load based only on a secondary guess or a different best reading.
            if actions.contains(where: { $0.action == "turn_on" }),
               !ears.compactMap(\.first).contains(where: { parse($0).does == parse(text).does }) {
                return .init(text: text, actions: [])
            }
            return .init(text: text, actions: actions)
        case .unsure: return .init(text: "Unclear command", actions: [])
        case .nothing: return .init(text: "No match", actions: [])
        }
    }

    /// Turning the weight on or off should not wait for the end of a phrase.
    static func quick(_ actions: [ParsedAction]) -> String? {
        actions.count == 1 && ["turn_on", "turn_off"].contains(actions[0].action) ? actions[0].action : nil
    }

    /// What is left to do once `did` was sent at a pause and more was said. Nil when that is nothing.
    func after(_ did: String, _ ears: [[String]]) -> StickMatch? {
        if actions.first?.action == did { return actions.count == 1 ? nil : .init(text: text, actions: Array(actions.dropFirst())) }
        if actions.isEmpty, did == "turn_on", Hearing.takesBack(ears) { return .init(text: "Turn off", actions: [ParsedAction(action: "turn_off")]) }
        return self
    }

    func feedback(_ status: String) -> String {
        let printable = text.utf8.map { (32...126).contains($0) ? $0 : 32 }
        let clean = String(decoding: printable, as: UTF8.self).split(separator: " ").joined(separator: " ")
        return String((status + " " + (clean.isEmpty ? "No match" : clean)).prefix(60))
    }
}

@MainActor
final class StickSpeech {
    typealias Output = ([[String]], Int) -> Void
    private let recognise: PhraseListener.Recognise
    private var segmenter = UtteranceSegmenter()
    private var pausedPhrase: [Float]?
    private var pauses = 0
    private var did: String?
    private var generation = 0
    private var lastFrame: ContinuousClock.Instant?
    private var quietFrames = 0
    private var needSilence = true
    private(set) var after = -1
    var onWords: Output?
    /// Words at a short pause. Returns the command it stands for and how to send it, or nil to wait for the end of the phrase.
    var onEarly: (([[String]], Int) -> (command: String, send: () -> Void)?)?
    /// While onWords runs: the command already sent at a pause in the same phrase.
    private(set) var already: String?
    var onProblem: ((String) -> Void)?

    init(recognise: @escaping PhraseListener.Recognise) { self.recognise = recognise }

    static func make() async throws -> StickSpeech {
        var auth = SFSpeechRecognizer.authorizationStatus()
        // SpeechTranscriber works directly on PCM without a microphone tap.
        // On newer Macs it can process the USB stream entirely offline.
        if auth != .denied, auth != .restricted, await SecondEar.readyForStream() {
            let hints = ["weights on", "weights off", "weights", "too heavy", "harder", "easier"] + AppController.speechHints
            return StickSpeech { samples, done in
                SecondEar.hear(samples, hints: hints) { done(.success([$0])) }
            }
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["OPENGM_STICK_PROBE"] != nil, auth != .authorized {
            throw LinkError("No local recognition model for the probe.")
        }
        #endif
        if auth == .notDetermined {
            auth = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        }
        guard auth == .authorized else { throw LinkError("Allow Speech Recognition for Open GM in System Settings → Privacy & Security.") }
        guard let engine = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              engine.isAvailable, engine.supportsOnDeviceRecognition else {
            throw LinkError("Enable English Dictation on this Mac to use offline recognition.")
        }
        return StickSpeech(recognise: PhraseListener.onDevice(engine, hints: AppController.speechHints))
    }

    func reset() {
        generation &+= 1
        segmenter = UtteranceSegmenter()
        pausedPhrase = nil
        pauses &+= 1
        did = nil
        after = -1
        needSilence = true
        quietFrames = 0
        lastFrame = nil
    }

    func push(_ batch: StickBatch) throws {
        let floats = try batch.samples()
        guard !floats.isEmpty else { return }
        guard batch.first > after else { throw LinkError("Repeated microphone data.") }
        let now = ContinuousClock.now
        if batch.first != after + 1 || lastFrame.map({ $0.duration(to: now) > .milliseconds(650) }) == true { reset() }
        lastFrame = now
        after = batch.first + floats.count / 320 - 1
        for offset in stride(from: 0, to: floats.count, by: 320) {
            let frame = Array(floats[offset..<(offset+320)])
            // Never interpret a sentence fragment left over from a reconnect.
            if needSilence {
                quietFrames = frame.reduce(Float(0)) { $0 + $1 * $1 } < 0.012 * 0.012 * 320 ? quietFrames + 1 : 0
                if quietFrames >= 10 { needSilence = false }
                continue
            }
            segmenter.onPause = { [weak self] phrase in MainActor.assumeIsolated { self?.pausedPhrase = phrase } }
            let finished = segmenter.push(frame)
            let seq = batch.first + offset / 320
            if let phrase = pausedPhrase {
                pausedPhrase = nil
                if onEarly != nil { early(phrase, seq) }
            }
            for phrase in finished {
                generation &+= 1
                let key = generation
                let before = segmenter.continued ? did : nil
                did = nil
                recognise(Self.audible(phrase)) { [weak self] result in
                    Task { @MainActor in
                        guard let self, key == self.generation else { return }
                        self.generation &+= 1
                        guard now.duration(to: .now) < .seconds(3) else {
                            self.onProblem?("Speech recognition took too long. Nothing sent.")
                            return
                        }
                        switch result {
                        case .success(let ears):
                            self.already = before
                            self.onWords?(ears, seq)
                            self.already = nil
                        case .failure(let error): self.onProblem?(error.localizedDescription)
                        }
                    }
                }
            }
        }
    }
}

extension StickSpeech {
    /// Make quiet, distant speech audible to the model without changing
    /// the segmenter's measured noise floor or clipping louder voices.
    private static func audible(_ phrase: [Float]) -> [Float] {
        let peak = phrase.reduce(Float(0)) { max($0, abs($1)) }
        let gain = min(12, 0.8 / max(peak, 0.001))
        return gain > 1 ? phrase.map { $0 * gain } : phrase
    }

    private func early(_ phrase: [Float], _ seq: Int) {
        pauses &+= 1
        let pause = pauses
        recognise(Self.audible(phrase)) { [weak self] result in
            Task { @MainActor in
                // Dropped when anything more was said meanwhile, or the whole phrase is being handled.
                guard let self, pause == self.pauses, case .success(let ears) = result,
                      let act = self.onEarly?(ears, seq), self.segmenter.take() else { return }
                self.did = act.command
                act.send()
            }
        }
    }
}

struct StickOrigin {
    let client: String
    let session: String
    let seq: Int
    let match: StickMatch
    let link: HelperClient

    func request(_ step: MachineCommands.Step) throws -> URLRequest {
        guard link.encrypted else { throw LinkError("Stick voice requires an encrypted connection.") }
        var request = URLRequest(url: link.baseURL.appendingPathComponent("command"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "type": "command", "command_id": UUID().uuidString, "action": step.action, "params": step.params,
            "stick_client": client, "stick_session": session, "stick_seq": seq
        ])
        return request
    }

    func send(_ step: MachineCommands.Step) async throws -> Data {
        let (data, response) = try await link.data(for: request(step))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw LinkError("Stick command not verified. Check the machine.")
        }
        return data
    }
}

/// A single short-lived pull session. Never save audio or retry a command.
/// The helper independently checks attachment and the age of the speech frame.
@MainActor
final class StickRelay {
    private var task: Task<Void, Never>?
    private var client = ""
    private var session: String?
    private var link: HelperClient?
    private var feedback: String?
    private var latest = -1
    private var speech: StickSpeech?
    var running: Bool { task != nil }

    func stop() {
        task?.cancel()
        task = nil
        link?.close()
        link = nil
        speech?.reset()
        speech = nil
        client = ""
        session = nil
        feedback = nil
        latest = -1
    }
    func current(_ origin: StickOrigin) -> Bool {
        running && client == origin.client && session == origin.session && latest == origin.seq
    }
    func report(_ status: String, _ origin: StickOrigin) {
        if current(origin) { feedback = origin.match.feedback(status) }
    }

    func start(_ link: HelperClient, status: @escaping (String) -> Void,
               parse: @escaping ([[String]]) -> StickMatch, send: @escaping (StickOrigin) -> Void) {
        guard !running, link.encrypted else { return }
        let id = UUID().uuidString
        client = id
        self.link = link
        status("Connecting Stick microphone…")
        task = Task { [self] in
            do {
                let engine = try await StickSpeech.make()
                guard client == id, !Task.isCancelled else { return }
                speech = engine
                engine.onEarly = { [weak self] ears, seq in
                    let match = parse(ears)
                    guard let command = StickMatch.quick(match.actions) else { return nil }
                    return (command, {
                        guard let self, self.client == id, let session = self.session else { return }
                        self.latest = seq
                        self.feedback = match.feedback("heard")
                        status("Heard “\(match.text)”")
                        send(StickOrigin(client: id, session: session, seq: seq, match: match, link: link))
                    })
                }
                engine.onWords = { [weak self, weak engine] ears, seq in
                    guard let self, self.client == id, let session = self.session else { return }
                    var match = parse(ears)
                    if let did = engine?.already {
                        guard let rest = match.after(did, ears), !rest.actions.isEmpty else { return }
                        match = rest
                    }
                    self.latest = seq
                    guard !match.actions.isEmpty else {
                        self.feedback = match.feedback("missed")
                        status("No clear command. Nothing sent.")
                        return
                    }
                    self.feedback = match.feedback("heard")
                    status("Heard “\(match.text)”")
                    send(StickOrigin(client: id, session: session, seq: seq, match: match, link: link))
                }
                engine.onProblem = { [weak self] message in
                    guard let self, self.client == id else { return }
                    self.feedback = "missed No match"
                    status(message)
                }
                var active = false
                var last = ContinuousClock.now
                while !Task.isCancelled, client == id {
                    var body: [String: Any] = ["client": id, "after": engine.after]
                    if let session { body["session"] = session }
                    if let feedback { body["feedback"] = feedback; self.feedback = nil }
                    var req = URLRequest(url: link.baseURL.appendingPathComponent("stick/audio"), timeoutInterval: 2)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (data, resp) = try await link.data(for: req)
                    guard client == id, !Task.isCancelled else { return }
                    guard (resp as? HTTPURLResponse)?.statusCode == 200, data.count < 24000 else {
                        throw LinkError("Waiting for the Stick microphone. Close any other Open GM listener.")
                    }
                    let batch = try JSONDecoder().decode(StickBatch.self, from: data)
                    guard let token = batch.session, token.utf8.count == 16,
                          token.allSatisfy({ $0.isASCII && $0.isHexDigit }), session == nil || session == token else {
                        throw LinkError("The Stick reconnected.")
                    }
                    session = token
                    try engine.push(batch)
                    if !batch.pcm.isEmpty {
                        if !active { status("Listening on StickS3 · Recognizing on Mac"); active = true }
                        last = .now
                    } else if last.duration(to: .now) > .seconds(2) {
                        throw LinkError("Waiting for microphone audio.")
                    }
                }
            } catch {
                guard client == id else { return }
                status(error.localizedDescription)
                stop()
            }
        }
    }
}

#if DEBUG
/// Offline integration probe. No controller, microphone capture or network sender.
@MainActor enum StickProbe {
    static func run(_ directory: String, to path: String) async {
        var lines = [String]()
        func log(_ line: String) {
            lines.append(line)
            try? lines.joined(separator:"\n").write(toFile:path, atomically:true, encoding:.utf8)
        }
        do {
            log("Speech status: \(SFSpeechRecognizer.authorizationStatus().rawValue)")
            let speech = try await StickSpeech.make()
            let parser = try CommandParser(contractData: Data(contentsOf: Bundle.main.url(forResource:"voice-commands", withExtension:"json")!))
            for file in try FileManager.default.contentsOfDirectory(atPath: directory).sorted() where file.hasSuffix(".ndjson") {
                speech.reset()
                var result = ""
                speech.onWords = { ears, seq in
                    let match = StickMatch.decide(ears, parser:parser, mode:file.contains("level_") ? "rowing" : "free_lift", unit:"lbs", band:"band")
                    result = "\(ears.compactMap(\.first)) -> \(match.actions.map { $0.action + " " + String(describing:$0.params) }) frame \(seq)"
                }
                speech.onProblem = { result = $0 }
                let input = try Data(contentsOf:URL(fileURLWithPath:directory).appendingPathComponent(file))
                for row in input.split(separator: 10) {
                    try speech.push(JSONDecoder().decode(StickBatch.self, from: row))
                }
                for _ in 0..<85 where result.isEmpty { try await Task.sleep(for:.milliseconds(100)) }
                log("\(file): \(result.isEmpty ? "NO RESULT" : result)")
            }
        } catch { log(error.localizedDescription) }
    }
}
#endif
