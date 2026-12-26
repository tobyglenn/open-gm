import AVFoundation
import CryptoKit
import Speech
import SwiftUI
import UIKit
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

struct Settings: Codable, Equatable {
    var mode = "free_lift"
    var followMachine = true
    var wakeRequired = false
    var wakeWord = "fred"
    var ringMode = false
    var predefined = true
    var guidedPilates = true
    var bandKeyword = "band"
    var beeps = true
    var connection = "hybrid"
    var demo = false
    var voiceGuard = false
    var customPhrases: [String: String] = [:]
}

struct Pairing: Codable, Equatable {
    var host = ""
    var helper_host = ""
    var helper_port = 8765
    var helper_token = ""
    var manager_url = ""
    var manager_port = 5001
    var manager_token = ""
    var host_name = "Not paired"
}

/// Settings, the link to the machine, the microphone and the command queue. Views only show it, so voice
/// control and Siri work the same with the screen off.
@MainActor
final class Remote: ObservableObject {
    static let shared = Remote()
    static let modes = [("free_lift", "Free Lift"), ("guided", "Guided"), ("pilates", "Pilates"), ("rowing", "Rowing")]

    @Published var settings = Settings() { didSet { if settings != oldValue { apply() } } }
    @Published var pairing = Pairing()
    @Published private(set) var state: [String: Any]?
    @Published private(set) var linkName: String?
    @Published private(set) var feedback = ""
    @Published private(set) var feedbackOk = true
    @Published private(set) var lastHeard = ""
    @Published private(set) var listening = false
    @Published private(set) var micLevel: Float = 0
    @Published private(set) var micLabel = ""
    @Published private(set) var audioOn = false
    @Published private(set) var recording = false
    @Published var shareFile: ShareFile?
    @Published var enrollPrompt = ""

    struct ShareFile: Identifiable { let url: URL; var id: String { url.path } }

    // Open Manager
    @Published var dashboard: [String: Any]?
    @Published var health: [String: Any]?
    @Published var managerNote = ""
    @Published var coach: [(mine: Bool, text: String)] = []

    let parser: CommandParser
    let guardian: VoiceGuard
    let mic = HotMic()
    let link: LinkRouter
    private let ble: BleTransport
    private let demo = DemoTransport()
    private let audio = AudioPassthrough()
    private let debug = FieldDebugSession()
    private let store = PairingStore()
    private let voiceStore = PairingStore(account: "voiceprint")
    private var queue: Task<Void, Never>?
    private var generation = 0
    private var polling = false
    private var timer: Timer?
    /// The link runs off the main thread, so it reads this copy.
    private final class Shared: @unchecked Sendable { private let lock = NSLock(); private var p = Pairing(), ble = true
        var pairing: Pairing { get { lock.withLock { p } } set { lock.withLock { p = newValue } } }
        var bluetooth: Bool { get { lock.withLock { ble } } set { lock.withLock { ble = newValue } } } }
    private let shared = Shared()

    private init() {
        func file(_ n: String) -> Data { Bundle.main.url(forResource: n, withExtension: "json").flatMap { try? Data(contentsOf: $0) } ?? Data() }
        parser = try! CommandParser(contractData: file("voice-commands"))  // bundled with the app
        guardian = VoiceGuard(model: VoiceprintModel.load(file("voiceprint-model")))
        let s = shared
        ble = BleTransport(token: { s.pairing.helper_token }, enabled: { s.bluetooth })
        link = LinkRouter(wifi: WifiTransport { let p = s.pairing; return .init(host: p.helper_host, port: p.helper_port, token: p.helper_token) }, bluetooth: ble, demo: demo)
        if let d = store.load(), let old = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            pairing.host = old["host"] as? String ?? ""
            pairing.helper_host = old["helper_host"] as? String ?? pairing.host
            pairing.helper_port = old["helper_port"] as? Int ?? 8765
            pairing.helper_token = old["helper_token"] as? String ?? ""
            pairing.manager_url = old["manager_url"] as? String ?? ""
            pairing.manager_port = old["manager_port"] as? Int ?? 5001
            pairing.manager_token = old["manager_token"] as? String ?? ""
            pairing.host_name = old["host_name"] as? String ?? pairing.host
        }
        // OpenGM on a Mac hands the pairing over when it installs and opens the app. Only a Mac this phone trusts can set this.
        if let raw = ProcessInfo.processInfo.environment["OPENGM_PAIRING"], let given = try? JSONDecoder().decode(Pairing.self, from: Data(raw.utf8)) {
            pairing = given
            if let d = try? JSONEncoder().encode(given) { store.save(d) }
            feedback = "Paired with \(given.host_name)."
        }
        if let d = UserDefaults.standard.data(forKey: "settings"), let v = try? JSONDecoder().decode(Settings.self, from: d) { settings = v }
        if settings.wakeWord == "jarvis" { settings.wakeWord = "fred" }  // the wake word before 26 December 2026, saved without anybody choosing it
        if let d = voiceStore.load() { guardian.importProfiles(d) }
        mic.onUtterance = { [weak self] text, samples in self?.heard(text, samples) }
        mic.onProblem = { [weak self] in self?.say($0, false) }
        mic.onLevel = { [weak self] in self?.micLevel = $0 }
        mic.onRoute = { [weak self] in self?.micLabel = self?.mic.micLabel ?? "" }
        audio.onStatus = { [weak self] text, ok in self?.say(text, ok); self?.audioOn = self?.audio.active == true }
        audio.isListening = { [weak mic] in mic?.running == true }
        apply()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in Task { @MainActor in self?.poll() } }
        #if DEBUG
        Task { await probe() }
        #endif
    }

    private func apply() {
        if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "settings") }
        shared.pairing = pairing
        shared.bluetooth = settings.connection != "wifi" && !settings.demo
        link.mode = settings.connection
        link.demoMode = settings.demo
        demo.mode = settings.mode
        guardian.enabled = settings.voiceGuard
        // Apple uses at most 100 hints, so the user's own words come first.
        mic.hints = Array(settings.customPhrases.keys) + [settings.wakeWord, "stop", "turn the weights on", "turn the weights off", "heavier", "lighter", "spotter", "add five pounds", "remove ten pounds", "set weight to", "change", "pounds", "kilos",
            "turn on", "turn off", "cancel turn off", "flip screen", "skip step", "next screen", "previous screen", "fifteen more seconds", "continue training", "turn left", "turn right",
            "cancel command", "extra weight", "barbell", "dumbbell", "standard mode", "chain mode", "eccentric mode", "constant speed", "zero assistance", "low assistance", "high assistance",
            "yellow band", "pink band", "blue band", "orange band", "green band", "purple band", "remove all bands", "add two levels", "remove one level"]
    }

    func say(_ text: String, _ ok: Bool = true) { feedback = text; feedbackOk = ok }

    // Pairing

    func savePairing() {
        ble.close()
        if let d = try? JSONEncoder().encode(pairing) { store.save(d) }
        apply()
        poll()
    }
    func forgetPairing() { store.forget(); pairing = Pairing(); state = nil; linkName = nil; ble.close(); apply() }

    var isSetUp: Bool { settings.demo || !pairing.helper_host.isEmpty || (!pairing.helper_token.isEmpty && settings.connection != "wifi") }
    var managerBase: String? {
        let u = pairing.manager_url.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return !u.isEmpty ? u : pairing.host.isEmpty ? nil : "http://\(pairing.host):\(pairing.manager_port)"
    }
    /// Mirror and audio need the bandwidth of Wi-Fi.
    func streamURL(_ path: String) -> URL? {
        guard !settings.demo, !pairing.helper_host.isEmpty else { return nil }
        var c = URLComponents(string: "http://\(pairing.helper_host):\(pairing.helper_port)\(path)")
        c?.queryItems = [URLQueryItem(name: "token", value: pairing.helper_token)]
        return c?.url
    }

    // Machine

    func poll() {
        guard isSetUp else { state = nil; linkName = nil; return }
        guard !polling else { return }
        polling = true
        Task {
            defer { polling = false }
            let s = try? await link.state()
            if s?["error"] as? String == "unauthorized" { say("Wrong pairing code for the Gym Monster.", false); state = nil; linkName = nil; return }
            if s.map({ NSDictionary(dictionary: $0) }) != state.map({ NSDictionary(dictionary: $0) }) { state = s }
            if linkName != link.active { linkName = link.active; passedOn = nil }
            if s != nil { Task { await passOnNotes() } }
            if settings.followMachine, !settings.demo, !opening, let m = s?["mode"] as? String, m != settings.mode, Self.modes.contains(where: { $0.0 == m }) { settings.mode = m }
        }
    }

    func parse(_ text: String, mode: String? = nil) -> ParseResult {
        parser.parse(text, mode: mode ?? settings.mode, wakeWordEnabled: settings.wakeRequired, wakeWord: settings.wakeWord, bandKeyword: settings.bandKeyword,
                     customPhrases: settings.customPhrases, ringMode: settings.ringMode, predefinedGuided: settings.predefined, guidedPilates: settings.guidedPilates)
    }

    private func heard(_ alternatives: [String], _ samples: [Float]) {
        let clip = debug.addClip(samples)
        guard let first = alternatives.first else { return debug.log("no_speech", ["clip": clip ?? ""]) }
        // Take the first alternative that is a command; "ad 5 pounds" is often followed by "add 5 pounds".
        let known = alternatives.map { parse($0) }.filter(\.matched)
        // "On" and "off" sound alike. When the phone is not sure which was said, off is the safe one.
        let off = known.first { $0.actions.map(\.action) == ["turn_off"] }
        let best = known.first.map { k in k.actions.contains { $0.action == "turn_on" } ? off ?? k : k }
        handle(best ?? parse(first), samples, clip)
    }

    /// A command the user typed; the phone's owner is present, so Voice Guard does not apply.
    func type(_ text: String) { handle(parse(text), nil, nil, typed: true) }

    private func handle(_ r: ParseResult, _ samples: [Float]?, _ clip: String?, typed: Bool = false) {
        lastHeard = r.raw
        debug.log("parse_result", ["transcript": r.raw, "matched": r.matched, "reason": r.reason ?? "", "wake_word": r.wakeWordMatched, "mode": settings.mode,
                                   "clip": clip ?? "", "actions": r.actions.map(\.action).joined(separator: ", ")])
        guard r.matched else {
            // With a wake word on, talk that is not for the app is ignored quietly.
            if r.reason == "wake_word_only" { say("Yes? Say a command after \"\(r.raw)\".") }
            else if r.reason != "missing_wake_word" { say("Heard \"\(r.raw)\", which is not a command here.", false) }
            return
        }
        if !typed { for a in r.actions {
            let v = guardian.verify(action: a.action, micId: mic.micProfile, samples: samples)
            debug.log("voice_guard", ["score": v.score, "snr_db": v.snrDb, "reason": v.reason])
            if !v.allowed { say("Voice Guard: " + (Self.guardText[v.reason] ?? v.reason), false); return beep(false) }
        } }
        Task { await run(r.actions.map { a in
            var p: [String: Any] = a.params
            if !a.bands.isEmpty { p["bands"] = a.bands }
            return (a.action, p)
        }) }
    }
    private static let guardText = ["speaker_mismatch": "that did not sound like you.", "too_noisy": "too noisy to be sure it was you.", "too_short": "that was too short to check.",
                                    "no_voiceprint_for_mic": "record your voice with this microphone first.", "audio_unavailable": "there was no sound to check."]

    /// The Free Lift, Guided, Pilates and Rowing buttons. The machine has no page to open for a guided workout; that starts from its own list.
    func open(_ mode: String) {
        settings.mode = mode
        guard isSetUp, !settings.demo, mode != "guided", let page = state?["page"] as? String, page == "home" || page == "lift" else { return poll() }
        opening = true  // until the machine has switched, it would only switch the phone back
        Task { await run([("open_mode", ["mode": mode])]); opening = false; poll() }
    }
    private var opening = false

    func send(_ action: String, _ params: [String: Any] = [:]) { Task { await run([(action, params)]) } }

    /// Runs the actions in order after anything already queued, and stops at the first one that fails.
    @discardableResult func run(_ actions: [(String, [String: Any])]) async -> (ok: Bool, text: String) {
        guard isSetUp else { say("Connect to a Gym Monster first, or turn on Demo Mode.", false); return (false, feedback) }
        if actions.contains(where: { $0.0 == "cancel_command" }) {
            generation += 1  // drops everything still waiting
            _ = try? await link.command("cancel_command")
            say("Cancelled"); beep(true)
            return (true, "Cancelled")
        }
        let mine = generation, before = queue
        let work = Task { () -> (Bool, String) in
            await before?.value
            var lines: [String] = []
            for (action, params) in actions {
                guard self.generation == mine else { return (false, "Cancelled") }
                let began = Date()
                let r: [String: Any]
                do { r = try await self.link.command(action, params: params) } catch { r = ["ok": false, "detail": error.localizedDescription] }
                let ok = r["ok"] as? Bool == true
                self.debug.log("helper_command", ["action": action, "ok": ok, "reason": r["reason"] as? String ?? "", "detail": r["detail"] as? String ?? "",
                                                  "link": self.link.active ?? "", "latency_ms": Int(Date().timeIntervalSince(began) * 1000)])
                if let s = r["state"] as? [String: Any] { self.state = s }
                self.linkName = self.link.active
                lines.append(describeReply(action, r))
                self.say(lines.joined(separator: "\n"), ok)
                if !ok { self.beep(false); return (false, lines.joined(separator: ". ")) }
            }
            self.beep(true)
            return (true, lines.joined(separator: ". "))
        }
        queue = Task { _ = await work.value }
        return await work.value
    }

    private func beep(_ ok: Bool) { if settings.beeps { AudioServicesPlaySystemSound(ok ? 1057 : 1053) } }

    // Microphone

    func toggleListening() { if listening { stopListening() } else { Task { await startListening() } } }

    func startListening() async {
        guard !listening else { return }
        if let problem = await HotMic.askPermission() { return say(problem, false) }
        do {
            mic.alsoPlaying = audio.active
            try mic.start()
            listening = true
            micLabel = mic.micLabel
            UIApplication.shared.isIdleTimerDisabled = false
            say("Listening")
        } catch { say(error.localizedDescription, false) }
    }
    func stopListening() { mic.stop(); listening = false; micLevel = 0; say("Microphone off") }
    func refreshMicLabel() { micLabel = mic.micLabel }

    func toggleAudio() {
        if audio.active { audio.stop(); say("Audio off") } else { audio.start { [weak self] in MainActor.assumeIsolated { self?.streamURL("/audio.pcm") } } }
        audioOn = audio.active
        mic.alsoPlaying = audio.active
    }

    // Voice Guard

    var hasVoiceprint: Bool { guardian.hasProfile(micId: mic.micProfile) }

    func enroll() async {
        if let problem = await HotMic.askPermission() { enrollPrompt = problem; return }
        let wasOn = listening
        if wasOn { mic.stop(); listening = false }
        var clips: [[Float]] = []
        let phrases = VoiceGuard.phrases
        func ask() { enrollPrompt = "Say (\(clips.count + 1) of \(phrases.count)):\n\(phrases[clips.count])" }
        ask()
        mic.enrollment = { [weak self] u in
            guard let self else { return }
            guard u.count > 16000 * 2 else { self.enrollPrompt = "That was too short. Read the whole sentence:\n\(phrases[clips.count])"; return }
            clips.append(u)
            if clips.count < phrases.count { return ask() }
            let floor = self.mic.noiseFloor, id = self.mic.micProfile
            self.cancelEnroll()
            self.enrollPrompt = "Checking…"
            Task {
                let g = self.guardian, c = clips
                let ok = await Task.detached { g.enroll(micId: id, recordings: c, noiseFloor: floor) }.value
                if ok { if let d = g.exportProfiles() { self.voiceStore.save(d) }; self.settings.voiceGuard = true }
                self.enrollPrompt = ok ? "Saved." : "The recordings did not match each other. Try again somewhere quieter."
                if wasOn { await self.startListening() }
            }
        }
        do { try mic.start() } catch { cancelEnroll(); enrollPrompt = error.localizedDescription }
    }
    func cancelEnroll() { if mic.enrollment != nil { mic.stop(); mic.enrollment = nil; listening = false; enrollPrompt = "" } }
    func deleteVoiceprint() { guardian.removeProfile(micId: mic.micProfile); if let d = guardian.exportProfiles() { voiceStore.save(d) }; settings.voiceGuard = false }

    // Field Debug

    func toggleDebug() {
        if !debug.isRecording { debug.start(); recording = true; return say("Recording. Say your commands, and tap \"It missed me\" after one that fails.") }
        recording = false
        do {
            let info: [String: Any] = ["model": UIDevice.current.model, "ios": UIDevice.current.systemVersion, "microphone": micLabel, "locale": Locale.current.identifier,
                "wake_word_enabled": settings.wakeRequired, "voice_guard_enabled": settings.voiceGuard, "connection_mode": settings.connection, "helper_reachable": state != nil]
            shareFile = try debug.stopAndExportZip(to: FileManager.default.temporaryDirectory, deviceInfo: info).map(ShareFile.init)
            say("Recording stopped")
        } catch { say("Could not save the recording: \(error.localizedDescription)", false) }
    }
    func markMissed() { debug.addMarker(); say("Marked. Keep going, or stop to send the recording.") }

    // Pairing with OpenGM on a Mac

    func requestNearbyPair(_ t: DiscoveredHost) async {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let raw = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let hash = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        let url = "http://\(t.address):\(t.managerPort)/api/v1/nearby-pairing"
        say("Press Allow on \(t.name)…")
        do {
            let begin = try await http("POST", url, ["action": "begin", "name": UIDevice.current.name, "proof": hash], token: "")
            guard let id = begin["id"] as? String else { return say("Open Manager is not running on \(t.name).", false) }
            for _ in 0..<60 {
                try await Task.sleep(nanoseconds: 1_500_000_000)
                let r = try await http("POST", url, ["action": "check", "id": id, "proof": raw, "claim": true], token: "")
                switch r["state"] as? String {
                case "paired":
                    let helper = r["helper_host"] as? String ?? ""
                    pairing = Pairing(host: t.address, helper_host: helper.isEmpty ? t.address : helper, helper_port: r["helper_port"] as? Int ?? 8765, helper_token: r["helper_token"] as? String ?? "",
                                      manager_url: "", manager_port: t.managerPort, manager_token: r["manager_token"] as? String ?? "", host_name: t.name)
                    savePairing()
                    return say("Paired with \(t.name).")
                case "denied": return say("\(t.name) said no.", false)
                case "expired": return say("The request ran out. Try again.", false)
                default: break
                }
            }
            say("Nobody pressed Allow in time.", false)
        } catch { say("Could not pair: \(error.localizedDescription)", false) }
    }

    // Open Manager

    func manager(_ method: String, _ path: String, _ body: [String: Any]? = nil) async -> [String: Any] {
        guard let base = managerBase else { return ["error": "Pair with Open Manager first."] }
        do { return try await http(method, base + path, body, token: pairing.manager_token) } catch { return ["error": "Open Manager did not answer: \(error.localizedDescription)"] }
    }

    private func http(_ method: String, _ url: String, _ body: [String: Any]?, token: String) async throws -> [String: Any] {
        guard let u = URL(string: url) else { throw LinkError("\"\(url)\" is not a valid address.") }
        var r = URLRequest(url: u, timeoutInterval: 60)
        r.httpMethod = method
        if !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await URLSession.shared.data(for: r)
        var o = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400, o["error"] == nil { o["error"] = "Open Manager answered \(status)." }
        return o
    }

    private var passedOn: (at: Date, body: NSDictionary)?

    /// Brings notes, setup and last sets from Open Manager to the machine. A hosted Open Manager cannot reach the machine itself,
    /// and one at home may have changed while the machine was off. Wi-Fi only, because Bluetooth is slow and kept for commands.
    private func passOnNotes() async {
        guard link.active == "Wi-Fi", managerBase != nil, !pairing.manager_token.isEmpty, !settings.demo else { return }
        if let p = passedOn, Date().timeIntervalSince(p.at) < 120 { return }
        let r = await manager("GET", "/api/v1/helper/payload"), body = NSDictionary(dictionary: r)
        guard r["error"] == nil, let exercises = r["exercises"] as? [String: Any] else { passedOn = (Date(), passedOn?.body ?? [:]); return }
        if passedOn?.body != body {
            var notes = r; notes["exercises"] = nil
            guard (try? await link.request("PUT", "/notes", body: notes))?["ok"] as? Bool == true,
                  (try? await link.request("PUT", "/exercise-context", body: ["exercises": exercises]))?["ok"] as? Bool == true else { return }
            debug.log("notes_passed_on", ["exercises": exercises.count])
        }
        passedOn = (Date(), body)
    }

    func refreshDashboard() async { let r = await manager("GET", "/api/v1/dashboard"); if let e = r["error"] as? String { managerNote = e } else { dashboard = r; managerNote = "" } }
    func refreshHealth() async { let r = await manager("GET", "/api/v1/health/summary"); if let e = r["error"] as? String { managerNote = e } else { health = r } }

    func askCoach(_ text: String) async {
        coach.append((true, text))
        let r = await manager("POST", "/api/v1/coach/chat", ["message": text])
        coach.append((false, (r["reply"] as? [String: Any])?["reply"] as? String ?? r["error"] as? String ?? "Coach did not answer."))
    }

    func syncHealth() async {
        guard HealthSync.available else { managerNote = "Apple Health is not available on this device."; return }
        managerNote = "Reading Apple Health…"
        do {
            try await HealthSync.ask()
            let r = await manager("POST", "/api/v1/health/import", try await HealthSync.collect())
            managerNote = r["error"] as? String ?? "Synced \(r["imported_metrics"] as? Int ?? 0) measurements and \(r["imported_activities"] as? Int ?? 0) activities."
            if r["error"] == nil { await refreshHealth() }
        } catch { managerNote = "Apple Health: \(error.localizedDescription)" }
    }

    #if DEBUG
    /// Test builds only: OPENGM_PROBE="/dir/a.wav=what is said;/dir/b.wav" plays 16 kHz WAV files into the voice path and prints the
    /// result. Without "=words" the on-device recogniser supplies them. OPENGM_ENROLL lists files to train Voice Guard with first.
    private func probe() async {
        let env = ProcessInfo.processInfo.environment
        if let p = env["OPENGM_PAIR"]?.split(separator: "|", omittingEmptySubsequences: false).map(String.init), p.count >= 3 {
            pairing.helper_host = p[0]; pairing.helper_port = Int(p[1]) ?? 8765; pairing.helper_token = p[2]; savePairing()
        }
        guard let list = env["OPENGM_PROBE"] else { return }
        await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { _ in c.resume() } }  // never opens the microphone
        var out = "onDevice=\(mic.onDevice)\n"
        func utterances(_ path: String) -> [[Float]] {
            let d = (try? Data(contentsOf: URL(fileURLWithPath: path)))?.dropFirst(44) ?? Data()
            let x = Array(d).withUnsafeBytes { raw in (0..<raw.count / 2).map { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32768 } }
            let seg = UtteranceSegmenter(), quiet = { (0..<16000).map { _ in Float.random(in: -0.003...0.003) } }
            return seg.push(quiet()) + seg.push(x) + seg.push(quiet())
        }
        if let e = env["OPENGM_ENROLL"] {
            let ok = guardian.enroll(micId: mic.micProfile, recordings: e.split(separator: ";").flatMap { utterances(String($0)) }, noiseFloor: 0.0017)
            settings.voiceGuard = ok; out += "enroll=\(ok)\n"
        } else { settings.voiceGuard = false }
        for item in list.split(separator: ";") {
            let parts = item.split(separator: "=", maxSplits: 1).map(String.init)
            for u in utterances(parts[0]) {
                say("")
                let words: [String]
                if parts.count > 1 { words = [parts[1]] } else { words = await withCheckedContinuation { c in mic.recognise(u) { c.resume(returning: $0) } } }
                heard(words, u)
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                out += "\((parts[0] as NSString).lastPathComponent) heard=\(words) -> \(feedback.replacingOccurrences(of: "\n", with: " | "))\n"
            }
        }
        try? out.write(toFile: env["OPENGM_PROBE_OUT"] ?? "/tmp/opengm-probe.txt", atomically: true, encoding: .utf8)
    }
    #endif
}
