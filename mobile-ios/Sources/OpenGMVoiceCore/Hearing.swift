import AVFoundation
import Speech

/// Decides what was said when more than one recogniser listened to the same phrase.
public enum Hearing {
    public enum Outcome: Equatable {
        case use(String)
        case unsure(String, String)
        case nothing(String?)
    }

    /// `ears` has the readings of each recogniser, best first. `command` names what a reading would do, or nil when it is no command.
    public static func decide(_ ears: [[String]], command: (String) -> String?) -> Outcome {
        let ears = ears.map { $0.map { command($0) == nil ? withoutExtraWords($0, command: command) ?? $0 : $0 } }
        let picks: [(text: String, does: String)] = ears.compactMap { readings in
            let known = readings.compactMap { r in command(r).map { (text: r, does: $0) } }
            // "On" and "off" sound alike. When it is not clear which was said, off is the safe one.
            guard let first = known.first else { return nil }
            return first.does.contains("turn_on") ? known.first { $0.does == "turn_off" } ?? first : first
        }
        guard let first = picks.first else { return .nothing(ears.lazy.compactMap(\.first).first) }
        // "Fifteen" and "fifty" sound alike too. When any reading has the other one, ask again.
        for text in ears.joined() where swapsTeens(first.text, text) && command(text).map({ $0 != first.does }) == true { return .unsure(first.text, text) }
        guard let other = picks.first(where: { $0.does != first.does }) else { return .use(first.text) }
        if let off = picks.first(where: { $0.does == "turn_off" }) { return .use(off.text) }
        return .unsure(first.text, other.text)  // "ten" or "fifteen": change nothing
    }

    /// "Turn on the weights. Let's go." is still a command. Only whole sentences are left out, and only when they cannot change
    /// what was meant: "Turn on the weights. No, wait." is not one.
    static func withoutExtraWords(_ text: String, command: (String) -> String?) -> String? {
        guard let end = text.range(of: #"[.!] +(?=\S)"#, options: .regularExpression) else { return nil }
        let first = String(text[..<end.lowerBound]), rest = String(text[end.upperBound...])
        guard command(first) != nil else { return nil }
        let sentences = rest.components(separatedBy: CharacterSet(charactersIn: ".!?")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let off = sentences.first(where: { command($0) == "turn_off" }) { return off }
        let careful = #"\d|\b(no|not|nope|don'?t|won'?t|can'?t|wait|stop|hold|cancel|never|off|down|instead|sorry|actually|mean|meant|kidding|joking|when|after|before|until|once|if|unless|later|then|and|but|or|said|says|saying)\b"#
        let plain = rest.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        guard plain.range(of: careful, options: .regularExpression) == nil, !sentences.contains(where: { command($0) != nil }) else { return nil }
        return first
    }

    /// "Turn on... no, wait." For when the weight already came on at the pause: any sign of a change of mind counts.
    public static func takesBack(_ ears: [[String]]) -> Bool {
        ears.joined().contains { $0.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .range(of: #"\b(no|not|nope|don'?t|wait|stop|hold|cancel|never|off|sorry|actually)\b"#, options: .regularExpression) != nil }
    }

    /// True when the first amounts are a pair like 15 and 50.
    static func swapsTeens(_ a: String, _ b: String) -> Bool {
        func amount(_ t: String) -> Int? { t.range(of: #"\d+"#, options: .regularExpression).flatMap { Int(t[$0]) } }
        guard let x = amount(a), let y = amount(b) else { return false }
        let (low, high) = (min(x, y), max(x, y))
        return (13...19).contains(low) && high == (low - 10) * 10
    }

    /// Lights are not weights, so this never turns the weight on. It says what to say instead.
    public static func tip(_ text: String) -> String? {
        let t = text.lowercased()
        return t.contains("light") && t.range(of: #"\bon\b"#, options: .regularExpression) != nil ? "To turn on the weight, say “turn on”." : nil
    }

    /// The newer recogniser writes "15 pounds" as "£15".
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"£ ?(\d+(?:\.\d+)?)"#, with: "$1 pounds", options: .regularExpression)
    }
}

public extension ParseResult {
    /// The same for two phrases that would do exactly the same.
    var does: String? {
        guard matched else { return nil }
        return actions.map { a in
            ([a.action] + a.request.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }).joined(separator: " ")
        }.joined(separator: ", ")
    }
}

/// Apple's newer recogniser, on systems that have it. Like the first one it runs only on this device.
public enum SecondEar {
    /// Gets Apple's speech model ready. Until then, and on older systems, `hear` answers with nothing.
    public static func prepare() {
        if #available(iOS 26, macOS 26, *) { Task { await Ear.shared.prepare() } }
    }

    /// Wait for the local English model before starting a continuous stream.
    public static func readyForStream() async -> Bool {
        guard #available(iOS 26, macOS 26, *) else { return false }
        await Ear.shared.prepare()
        return await Ear.shared.ready
    }

    /// Always answers, on the main queue and within 3 seconds.
    public static func hear(_ samples: [Float], hints: [String], done: @escaping ([String]) -> Void) {
        var over = false
        func finish(_ text: [String]) { DispatchQueue.main.async { if !over { over = true; done(text) } } }
        guard #available(iOS 26, macOS 26, *) else { return finish([]) }
        let work = Task { finish(await Ear.shared.hear(samples, hints: hints)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if !over { work.cancel(); finish([]) } }
    }
}

@available(iOS 26, macOS 26, *)
private actor Ear {
    static let shared = Ear()
    private var locale: Locale?
    private var preparing = false
    var ready: Bool { locale != nil }

    private static func module(_ l: Locale) -> SpeechTranscriber { SpeechTranscriber(locale: l, preset: .transcriptionWithAlternatives) }

    func prepare() async {
        guard locale == nil, !preparing, SpeechTranscriber.isAvailable else { return }
        preparing = true
        defer { preparing = false }
        guard let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else { return }
        do {
            // Apple's own model, fetched once by the system. No sound is sent.
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [Self.module(l)]) { try await request.downloadAndInstall() }
            locale = l
        } catch {}  // the first recogniser carries on alone; the next start tries again
    }

    func hear(_ samples: [Float], hints: [String]) async -> [String] {
        guard let locale, !samples.isEmpty else { return [] }
        let module = Self.module(locale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]), let sound = Self.buffer(samples, format) else { return [] }
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .lingering))
        return await withTaskCancellationHandler {
            do {
                let context = AnalysisContext()
                context.contextualStrings = [.general: Array(hints.prefix(100))]
                try await analyzer.setContext(context)
                let words = Task { () -> [String] in
                    var all: [String] = []
                    for try await r in module.results {
                        let readings = ([r.text] + r.alternatives).map { String($0.characters) }
                        all = all.isEmpty ? readings : all.map { $0 + readings[0] }
                    }
                    return all
                }
                let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
                feed.yield(AnalyzerInput(buffer: sound)); feed.finish()
                if let end = try await analyzer.analyzeSequence(input) { try await analyzer.finalizeAndFinish(through: end) } else { await analyzer.cancelAndFinishNow() }
                return try await words.value.map { Hearing.plain($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            } catch { return [] }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
    }

    private static func buffer(_ samples: [Float], _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let padded = samples + [Float](repeating: 0, count: 8000)
        guard let mic = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let source = AVAudioPCMBuffer(pcmFormat: mic, frameCapacity: AVAudioFrameCount(padded.count)), let convert = AVAudioConverter(from: mic, to: format),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(padded.count) * format.sampleRate / 16000) + 64) else { return nil }
        source.frameLength = source.frameCapacity
        padded.withUnsafeBufferPointer { source.floatChannelData![0].update(from: $0.baseAddress!, count: padded.count) }
        var fed = false
        convert.convert(to: out, error: nil) { _, status in
            status.pointee = fed ? .endOfStream : .haveData
            defer { fed = true }
            return fed ? nil : source
        }
        return out.frameLength > 0 ? out : nil
    }
}
