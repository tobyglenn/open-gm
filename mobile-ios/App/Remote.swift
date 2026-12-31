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

/// A paired route, the voice session and the screen state. Each route owns its credentials,
/// requests and command queue so practice and real sessions cannot share pending work.
@MainActor
final class Remote: ObservableObject {
    static let shared = Remote()
    static let modes = [("free_lift", "Free Lift"), ("guided", "Guided"), ("pilates", "Pilates"), ("rowing", "Rowing")]

    @Published var settings = Settings() {
        didSet {
            guard settings != oldValue else { return }
            if settings.demo != oldValue.demo || settings.connection != oldValue.connection {
                resetConnection()
            }
            apply()
        }
    }
    @Published private(set) var pairing = Pairing()
    @Published private(set) var state: [String: Any]?
    @Published private(set) var linkName: String?
    @Published private(set) var connectionProblem = ""
    @Published private(set) var feedback = ""
    @Published private(set) var feedbackOk = true
    @Published private(set) var lastHeard = ""
    @Published private(set) var startingMic = false
    @Published private(set) var listening = false
    @Published private(set) var micLevel: Float = 0
    @Published private(set) var micLabel = ""
    @Published private(set) var audioOn = false
    @Published private(set) var recording = false
    @Published private(set) var enrolling = false
    @Published private(set) var working = false
    /// Keep a release control available during a start and after a lost reply.
    /// A fresh, idle machine reading must confirm that the load is off.
    @Published private(set) var mayBeLoaded = false
    var changingConnectionUnsafe: Bool { working || state?["weight_on"] as? Bool == true }
    @Published private(set) var nearbyName: String?
    @Published private(set) var nearbyCode: String?
    @Published private(set) var sessionID = UUID()
    @Published var shareFile: ShareFile?
    @Published var enrollPrompt = ""

    struct ShareFile: Identifiable { let url: URL; var id: String { url.path } }

    // Open Manager
    @Published private(set) var dashboard: [String: Any]?
    @Published private(set) var health: [String: Any]?
    @Published private(set) var dashboardNote = ""
    @Published private(set) var healthNote = ""
    @Published private(set) var coachNote = ""
    @Published private(set) var coach: [(mine: Bool, text: String)] = []
    @Published private(set) var loadingDashboard = false
    @Published private(set) var loadingHealth = false
    @Published private(set) var uploadingHealth = false
    @Published private(set) var loadingCoach = false
    @Published private(set) var sendingCoach = false
    @Published private(set) var coachCanSend = false
    @Published private(set) var claudeAvailable = false
    @Published var coachDraft = ""

    let parser: CommandParser
    let guardian: VoiceGuard
    let mic = HotMic()
    private(set) var link: LinkRouter!
    private var commands: WorkoutCommands!
    private var manager: ManagerConnection!
    private var ble: BleTransport?
    private var wifi: WifiTransport?
    private var audioRequest: Task<Void, Never>?
    private var demo = DemoTransport()
    private let audio = AudioPassthrough()
    private let debug = FieldDebugSession()
    private let store = PairingStore()
    private let voiceStore = PairingStore(account: "voiceprint")
    private var polling = false
    private var timer: Timer?
    private var passingNotes = false
    private var opening = false
    private var nearbyTask: Task<Void, Never>?
    private var enrollmentID = UUID()
    private var micRequestID = UUID()
    private var plannerID: UUID?
    private(set) var away = false
    private var hubMachine = ""
    private var sharedFor: UUID?
    private var commandRevision = 0
    private var pendingArchive: URL?
    private var previousMode: String?
    private var lastPoll: Date?
    private var passedOn: (at: Date, body: NSDictionary)?

    private init() {
        func file(_ n: String) -> Data { Bundle.main.url(forResource: n, withExtension: "json").flatMap { try? Data(contentsOf: $0) } ?? Data() }
        parser = try! CommandParser(contractData: file("voice-commands"))
        guardian = VoiceGuard(model: VoiceprintModel.load(file("voiceprint-model")))
        if let d = store.load(), let previous = try? Pairing.unpack(d) { pairing = previous }
        if let d = UserDefaults.standard.data(forKey: "settings"), let v = try? JSONDecoder().decode(Settings.self, from: d) { settings = v }
        previousMode = UserDefaults.standard.string(forKey: "realMode")
        if settings.wakeWord == "jarvis" { settings.wakeWord = "fred" }
        if let d = voiceStore.load() { guardian.importProfiles(d) }
        mic.onUtterance = { [weak self] text, samples in self?.heard(text, samples) }
        mic.onProblem = { [weak self] in self?.say($0, false) }
        mic.onLevel = { [weak self] in self?.micLevel = $0 }
        mic.onRoute = { [weak self] in self?.micLabel = self?.mic.micLabel ?? "" }
        audio.onStatus = { [weak self] text, ok in self?.say(text, ok); self?.audioOn = self?.audio.active == true }
        audio.isListening = { [weak mic] in mic?.running == true }

        #if DEBUG && targetEnvironment(simulator)
        let isUITest = ProcessInfo.processInfo.arguments.contains("-OpenGMUITesting")
        if isUITest {
            // The disposable test simulator may persist only its own loopback Wi-Fi choice.
            let previous = pairing
            pairing = Pairing()
            settings = Settings()
            if let port = ProcessInfo.processInfo.environment["OPENGM_UI_FIXTURE_PORT"].flatMap(Int.init) {
                pairing = Pairing(host: "127.0.0.1", helper_host: "127.0.0.1", helper_port: port,
                                  helper_token: "demo-helper", manager_url: "http://127.0.0.1:\(port)",
                                  manager_port: port, manager_token: "demo-manager", host_name: "Test gym")
                if previous.helper_host == pairing.helper_host, previous.helper_port == port,
                   previous.helper_token == pairing.helper_token, previous.manager_url == pairing.manager_url {
                    pairing.helper_encrypted = previous.helper_encrypted
                }
                settings.connection = "wifi"
            }
        }
        #else
        let isUITest = false
        #endif

        configureConnection()
        apply()
        if !settings.demo, pairing.needsSecurePairing { say("Update Open Manager and pair again to use HTTPS.", false) }
        // The Mac can hand over a pairing during installation, without putting credentials in deep links.
        if !isUITest, !settings.demo, let raw = ProcessInfo.processInfo.environment["OPENGM_PAIRING"],
           let given = try? Pairing.unpack(Data(raw.utf8), preservingEncrypted: pairing.helper_encrypted) {
            do { try savePairing(given) }
            catch { say(error.localizedDescription, false) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        poll()
        #if DEBUG
        if !isUITest { Task { await probe() } }
        #endif
    }

    private func configureConnection() {
        let p = settings.demo ? Pairing() : pairing
        let enableBLE = !settings.demo && settings.connection != "wifi" && p.helperReady
        let bluetooth = BleTransport(token: { p.helper_token }, enabled: { enableBLE })
        ble = bluetooth
        let wifi = WifiTransport {
            .init(host: p.helperReady ? p.helper_host : "", port: p.helper_port, token: p.helper_token,
                  encrypted: p.helper_encrypted)
        }
        self.wifi = wifi
        demo = DemoTransport()
        link = LinkRouter(wifi: wifi, bluetooth: bluetooth, demo: demo)
        link.mode = settings.connection
        link.demoMode = settings.demo
        commands = WorkoutCommands(link: link)
        let local = onPhone
        manager = ManagerConnection(pairing: p, phone: local ? { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.askPhone($0, $1, $2, $3)
        } : nil)
        let hub = manager!
        HubModel.connect(p.managerReady || local ? { try await hub.send($0, $1, $2, revision: $3) } : nil, onPhone: local)
    }

    private func resetConnection() {
        plannerID = nil
        commands?.close()
        ble?.close()
        manager?.close()
        cancelNearby()
        cancelEnroll()
        if listening || startingMic { stopListening() }
        audioRequest?.cancel(); audioRequest = nil
        if audio.active { audio.stop() }
        if recording { debug.discard(); recording = false }
        audioOn = false
        mic.alsoPlaying = false
        dashboard = nil; health = nil; coach = []; coachDraft = ""
        dashboardNote = ""; healthNote = ""; coachNote = ""
        loadingDashboard = false; loadingHealth = false; uploadingHealth = false
        loadingCoach = false; sendingCoach = false
        coachCanSend = false; claudeAvailable = false
        state = nil; linkName = nil; connectionProblem = ""; feedback = ""; lastHeard = ""
        passedOn = nil; passingNotes = false; polling = false; opening = false; working = false
        mayBeLoaded = false
        lastPoll = nil
        sessionID = UUID()
        configureConnection()
        poll()
    }

    func setDemo(_ enabled: Bool) {
        guard enabled != settings.demo else { return }
        if enabled && changingConnectionUnsafe {
            return say("Wait for the command to finish and turn the weight off first.", false)
        }
        var next = settings
        if enabled {
            previousMode = next.mode
            UserDefaults.standard.set(previousMode, forKey: "realMode")
            next.mode = "free_lift"
        } else {
            next.mode = previousMode ?? "free_lift"
            previousMode = nil
            UserDefaults.standard.removeObject(forKey: "realMode")
        }
        next.demo = enabled
        settings = next
    }

    private func apply() {
        if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "settings") }
        demo.mode = settings.mode
        guardian.enabled = settings.voiceGuard
        // Apple uses at most 100 hints, so the user's own words come first. No amounts: a hint of "fifteen" turns a spoken "ten" into fifteen.
        mic.hints = Array(settings.customPhrases.keys) + [settings.wakeWord, "stop", "turn the weights on", "turn the weights off", "turn on the weights", "turn off the weights", "set the weights to", "heavier", "lighter", "spotter", "add", "remove", "change", "pounds", "kilos",
            "turn on", "turn off", "cancel turn off", "flip screen", "skip step", "next screen", "previous screen", "more seconds", "continue training", "turn left", "turn right",
            "cancel command", "extra weight", "barbell", "dumbbell", "standard mode", "chain mode", "eccentric mode", "constant speed", "zero assistance", "low assistance", "high assistance",
            "yellow band", "pink band", "blue band", "orange band", "green band", "purple band", "remove all bands", "levels"]
    }

    func say(_ text: String, _ ok: Bool = true) { feedback = text; feedbackOk = ok }

    // Pairing

    func savePairing(_ value: Pairing) throws {
        guard !changingConnectionUnsafe else { throw LinkError("Wait for the command to finish and turn the weight off first.") }
        let valid = try value.validated()
        guard store.save(try JSONEncoder().encode(valid)) else {
            throw LinkError("Could not save this pairing to Keychain. Unlock the device and try again.")
        }
        pairing = valid
        away = false
        if settings.demo { setDemo(false) } else { resetConnection() }
        if settings.connection == "wifi", valid.helper_host.isEmpty, valid.helperReady { settings.connection = "hybrid" }
        say("Paired with \(valid.host_name).")
    }

    func forgetPairing() throws {
        guard !changingConnectionUnsafe else { throw LinkError("Wait for the command to finish and turn the weight off first.") }
        guard store.forget() else { throw LinkError("Could not remove the pairing from Keychain. Unlock the device and try again.") }
        pairing = Pairing()
        away = false
        resetConnection()
    }

    var isSetUp: Bool { settings.demo || (pairing.helperReady && (!pairing.helper_host.isEmpty || settings.connection != "wifi")) }
    var managerBase: String? { settings.demo ? nil : pairing.managerAddress?.absoluteString }
    var managerReady: Bool { settings.demo || pairing.managerReady || onPhone }
    /// True when the Hub inside this app answers, because there is no computer to ask.
    var onPhone: Bool { !settings.demo && (away || !pairing.managerReady) && PhoneHub.available }

    /// The paired computer can't be reached, so this device's own Hub stands in until the app closes or the pairing changes.
    func usePhone(_ on: Bool) {
        guard !changingConnectionUnsafe else { return say("Wait for the command to finish and turn the weight off first.", false) }
        away = on
        resetConnection()
    }

    private func askPhone(_ path: String, _ method: String, _ body: [String: Any]?, _ revision: String) async throws -> (Data, Int) {
        let machine = pairing
        if machine.helperReady, !machine.helper_host.isEmpty, hubMachine != machine.helper_host + machine.helper_token {
            // So its notes reach the Gym Monster this device is paired with.
            _ = try await PhoneHub.send("/api/v1/helper/config", "PUT", ["host": machine.helper_host, "port": machine.helper_port,
                                                                         "token": machine.helper_token, "encrypted": machine.helper_encrypted], "")
            hubMachine = machine.helper_host + machine.helper_token
        }
        return try await PhoneHub.send(path, method, body, revision)
    }

    /// Signing in on one is enough: whichever of the paired computer and this device is signed in to Speediance signs in the other.
    /// The session is passed over the pinned connection, never a password.
    func shareSignIn() async {
        guard !settings.demo, pairing.managerReady, !away, PhoneHub.available, sharedFor != sessionID else { return }
        let stamp = sessionID, computer = manager!, path = "api/v1/account/session"
        let phone = ManagerConnection(pairing: Pairing(), phone: { try await PhoneHub.send($0, $1, $2, $3) })
        sharedFor = stamp
        do {
            let theirs = try await computer.request("GET", path), ours = try await phone.request("GET", path)
            guard stamp == sessionID, let there = theirs["connected"] as? Bool, let here = ours["connected"] as? Bool, there != here else { return }
            if there { _ = try await phone.request("POST", path, theirs) }
            else {
                _ = try await computer.request("POST", path, ours)
                guard stamp == sessionID else { return }
                try? await HubModel.shared.refreshAccount()
                await refreshDashboard()
            }
        } catch { if stamp == sessionID { sharedFor = nil } }   // tried again the next time the Dashboard opens
    }
    /// After someone signs in, the other device is told again.
    func signedIn() async { sharedFor = nil; await shareSignIn(); await refreshDashboard() }
    func signOutOfPhone() async {
        _ = try? await manager.request("POST", "api/v1/account/logout", [:])
        resetConnection()
    }
    var wifiAvailable: Bool { !settings.demo && pairing.helperReady && !pairing.helper_host.isEmpty }

    /// Keep tokens out of stream URLs and caches.
    func streamRequest(_ path: String) async throws -> PinnedRequest {
        guard wifiAvailable, let wifi else { throw LinkError("Connect to Open GM Helper over Wi-Fi first.") }
        let stamp = sessionID
        let request = try await wifi.stream(path)
        try Task.checkCancellation()
        guard sessionID == stamp else { throw CancellationError() }
        return request
    }

    // Machine

    func poll() {
        guard isSetUp else { state = nil; linkName = nil; return }
        guard !polling else { return }
        polling = true
        let stamp = sessionID, revision = commandRevision, route = link!
        Task {
            defer { if stamp == sessionID { polling = false } }
            do {
                let s = try await route.state()
                guard stamp == sessionID, revision == commandRevision else { return }
                if s["error"] as? String == "unauthorized" || s["http_status"] as? Int == 401 {
                    throw LinkError("Check the pairing code in Open GM Helper, then reconnect.")
                }
                guard s["error"] == nil, s["controller_ready"] is Bool || s.keys.contains("weight_on") else {
                    throw LinkError("Open GM Helper did not return the machine state. Check the address and port.")
                }
                connectionProblem = ""
                lastPoll = Date()
                if let on = s["weight_on"] as? Bool, on || (!working && s["controller_ready"] as? Bool == true) {
                    if mayBeLoaded != on { mayBeLoaded = on }
                }
                if NSDictionary(dictionary: s) != state.map({ NSDictionary(dictionary: $0) }) { state = s }
                if linkName != route.active { linkName = route.active; passedOn = nil }
                if !settings.demo, !opening, let m = s["mode"] as? String,
                   m != settings.mode, Self.modes.contains(where: { $0.0 == m }) { settings.mode = m }
                if !passingNotes { Task { await passOnNotes() } }
            } catch {
                guard stamp == sessionID, revision == commandRevision else { return }
                state = nil; linkName = nil; connectionProblem = error.localizedDescription
            }
        }
    }

    func becameActive() {
        if let lastPoll, Date().timeIntervalSince(lastPoll) > 5 { state = nil; linkName = nil }
        poll()
    }

    func parse(_ text: String, mode: String? = nil) -> ParseResult {
        parser.parse(text, mode: mode ?? settings.mode, wakeWordEnabled: settings.wakeRequired, wakeWord: settings.wakeWord, bandKeyword: settings.bandKeyword,
                     customPhrases: settings.customPhrases, ringMode: settings.ringMode, predefinedGuided: settings.predefined, guidedPilates: settings.guidedPilates)
    }

    private func heard(_ ears: [[String]], _ samples: [Float]) {
        guard plannerID == nil else { return }
        let clip = debug.addClip(samples)
        debug.log("heard", ["clip": clip ?? "", "readings": ears.map { $0.joined(separator: " / ") }.joined(separator: " // ")])
        switch Hearing.decide(ears, command: { parse($0).does }) {
        case .use(let text), .nothing(let text?): handle(parse(text), samples, clip)
        case .unsure(let a, let b):
            lastHeard = a
            say("That sounded like “\(a)” or “\(b)”. Nothing changed. Say it again.", false)
            beep(false)
        case .nothing(nil): debug.log("no_speech", ["clip": clip ?? ""])
        }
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
            else if typed && r.reason == "missing_wake_word" { say("Start with “\(settings.wakeWord)” or turn off Wake word in Voice settings.", false) }
            else if r.reason != "missing_wake_word" { say("Heard \"\(r.raw)\", which is not a command here." + (Hearing.tip(r.raw).map { " " + $0 } ?? ""), false) }
            return
        }
        if !typed { for a in r.actions {
            let v = guardian.verify(action: a.action, micId: mic.micProfile, samples: samples)
            debug.log("voice_guard", ["score": v.score, "snr_db": v.snrDb, "reason": v.reason])
            if !v.allowed { say("Voice Guard: " + (Self.guardText[v.reason] ?? v.reason), false); return beep(false) }
        } }
        submit(r.actions.map { ($0.action, $0.request) })
    }
    private static let guardText = ["speaker_mismatch": "that did not sound like you.", "too_noisy": "too noisy to be sure it was you.", "too_short": "that was too short to check.",
                                    "no_voiceprint_for_mic": "record your voice with this microphone first.", "audio_unavailable": "there was no sound to check."]

    /// Practice has no machine to follow, so its pretend one is switched here.
    func showDemo(_ screen: String) {
        guard settings.demo, !working else { return }
        demo.show(screen)
        say("")
        if Self.modes.contains(where: { $0.0 == screen }) { settings.mode = screen }
        poll()
    }

    /// Opens Free Lift, Pilates or Rowing on the machine. A guided workout starts from its own list there.
    func open(_ mode: String) {
        if settings.demo { return showDemo(mode) }
        guard !working else { return }
        if state?["weight_on"] as? Bool == true {
            return say("Turn off the weight before switching modes.", false)
        }
        lastHeard = ""
        say("")
        settings.mode = mode
        guard isSetUp, mode != "guided", let page = state?["page"] as? String,
              page == "home" || page == "lift" else { return poll() }
        opening = true
        let stamp = sessionID, task = submit([("open_mode", ["mode": mode])])
        Task {
            _ = await task.value
            guard stamp == sessionID else { return }
            opening = false; poll()
        }
    }

    func setSkipRest(_ on: Bool) {
        let route = link!, stamp = sessionID
        Task {
            let r = try? await route.request("PUT", "/auto-skip-rest", body: ["enabled": on])
            guard stamp == sessionID else { return }
            let ok = r?["ok"] as? Bool == true
            say(ok ? "Auto Skip Rest is \(on ? "on" : "off")." : "Auto Skip Rest could not be changed. Check the connection.", ok)
            poll()
        }
    }

    func send(_ action: String, _ params: [String: Any] = [:]) {
        lastHeard = ""
        submit([(action, params)])
    }

    @discardableResult
    private func submit(_ actions: [WorkoutCommands.Action]) -> Task<WorkoutCommands.Result, Never> {
        guard isSetUp else {
            say("Connect to a Gym Monster first, or try Demo Mode.", false)
            let text = feedback
            return Task { (false, text) }
        }
        working = true
        if actions.contains(where: { $0.0 == "turn_on" }) { mayBeLoaded = true }
        commandRevision += 1
        let stamp = sessionID, revision = commandRevision
        return commands.submit(actions) { [weak self] action, r, duration in
            guard let self, stamp == self.sessionID else { return }
            self.debug.log("helper_command", ["action": action, "ok": r["ok"] as? Bool == true,
                "reason": r["reason"] as? String ?? "", "detail": r["detail"] as? String ?? "",
                "link": self.link.active ?? "", "latency_ms": Int(duration * 1000)])
            if let s = r["state"] as? [String: Any] {
                self.state = s
                if s["weight_on"] as? Bool == true { self.mayBeLoaded = true }
            }
            self.linkName = self.link.active
        } finished: { [weak self] result in
            guard let self, stamp == self.sessionID else { return }
            if revision == self.commandRevision {
                self.working = false
                self.commandRevision += 1
                self.poll()
            }
            self.say(result.text, result.ok)
            self.beep(result.ok)
        }
    }

    func run(_ actions: [WorkoutCommands.Action]) async -> WorkoutCommands.Result {
        if plannerID != nil && !actions.allSatisfy({ VoiceGuard.alwaysAllowed.contains($0.0) }) {
            return (false, "Close the workout builder before controlling your gym.")
        }
        return await submit(actions).value
    }

    // Planning owns a separate speech recognizer. Stopping it never arms the machine's microphone.
    func beginPlanning(_ id: UUID) -> Bool {
        guard plannerID == nil, !settings.demo, pairing.managerReady, !enrolling,
              !changingConnectionUnsafe, !mayBeLoaded else { return false }
        plannerID = id
        if listening || startingMic || mic.running { stopListening() }
        if audio.active || audioRequest != nil { toggleAudio() }
        return true
    }

    func finishPlanning(_ id: UUID) {
        if plannerID == id { plannerID = nil }
    }

    func workoutBuilder(_ id: UUID? = nil) -> WorkoutBuilder {
        let stamp = sessionID
        return WorkoutBuilder { [weak self] method, path, body in
            guard let self, self.sessionID == stamp, !self.settings.demo, self.pairing.managerReady,
                  (id == nil ? method == "GET" : self.plannerID == id) else { throw CancellationError() }
            try Task.checkCancellation()
            let row = try await self.manager.request(method, path, body)
            try Task.checkCancellation()
            guard self.sessionID == stamp, id == nil || self.plannerID == id else { throw CancellationError() }
            return row
        }
    }

    private func beep(_ ok: Bool) { if settings.beeps { AudioServicesPlaySystemSound(ok ? 1057 : 1053) } }

    // Microphone

    func toggleListening() {
        if listening || startingMic { stopListening() }
        else {
            let stamp = sessionID
            Task { if stamp == sessionID { await startListening() } }
        }
    }

    func startListening() async {
        guard plannerID == nil else { return say("Close the workout builder before starting voice control.", false) }
        guard !listening, !startingMic, !enrolling else { return }
        guard isSetUp else { return say("Connect to a Gym Monster or try Demo Mode first.", false) }
        let requestID = UUID()
        micRequestID = requestID
        startingMic = true
        defer { if requestID == micRequestID { startingMic = false } }
        let problem = await HotMic.askPermission()
        guard requestID == micRequestID, !Task.isCancelled else { return }
        if let problem { return say(problem, false) }
        do {
            mic.alsoPlaying = audio.active
            try mic.start()
            listening = true
            micLabel = mic.micLabel
            say("Listening")
        } catch { say(error.localizedDescription, false) }
    }

    func stopListening() {
        micRequestID = UUID()
        startingMic = false
        if mic.running { mic.stop() }
        listening = false; micLevel = 0; say("Microphone off")
    }
    func refreshMicLabel() { micLabel = mic.micLabel }

    func toggleAudio() {
        if audio.active || audioRequest != nil {
            audioRequest?.cancel(); audioRequest = nil
            audio.stop(); say("Audio off")
        } else {
            let stamp = sessionID
            audioRequest = Task {
                defer {
                    if !Task.isCancelled, stamp == sessionID {
                        audioRequest = nil; audioOn = audio.active; mic.alsoPlaying = audio.active
                    }
                }
                do { audio.start(try await streamRequest("audio.pcm")) }
                catch { if !Task.isCancelled, stamp == sessionID { say(error.localizedDescription, false) } }
            }
        }
        audioOn = audio.active
        mic.alsoPlaying = audio.active
    }

    // Voice Guard

    var hasVoiceprint: Bool { guardian.hasProfile(micId: mic.micProfile) }

    func enroll() async {
        guard !enrolling else { return }
        let id = UUID(), wasOn = listening
        enrollmentID = id
        enrolling = true
        enrollPrompt = "Checking microphone access…"
        if listening || startingMic { stopListening() }
        let problem = await HotMic.askPermission(speech: false)
        guard id == enrollmentID, !Task.isCancelled else { return }
        if let problem { enrolling = false; enrollPrompt = problem; return }
        var clips: [[Float]] = []
        let phrases = VoiceGuard.phrases
        func ask() { enrollPrompt = "Say \(clips.count + 1) of \(phrases.count)\n\(phrases[clips.count])" }
        ask()
        mic.enrollment = { [weak self] u in
            guard let self, self.enrollmentID == id, clips.count < phrases.count else { return }
            guard u.count > 16000 * 2 else {
                self.enrollPrompt = "That was too short. Read the whole sentence.\n\(phrases[clips.count])"
                return
            }
            clips.append(u)
            if clips.count < phrases.count { return ask() }
            let floor = self.mic.noiseFloor, micID = self.mic.micProfile
            self.mic.stop(); self.mic.enrollment = nil; self.micLevel = 0
            self.enrollPrompt = "Checking…"
            let saved = self.guardian.exportProfiles(), recordings = clips
            Task {
                // Do expensive embedding on an isolated copy. Never mutate the live profile after cancellation.
                let newProfiles: Data? = await Task.detached {
                    guard let url = Bundle.main.url(forResource: "voiceprint-model", withExtension: "json"),
                          let data = try? Data(contentsOf: url) else { return nil }
                    let copy = VoiceGuard(model: VoiceprintModel.load(data))
                    if let saved { copy.importProfiles(saved) }
                    guard copy.enroll(micId: micID, recordings: recordings, noiseFloor: floor) else { return nil }
                    return copy.exportProfiles()
                }.value
                guard self.enrollmentID == id else { return }
                self.enrolling = false
                if let data = newProfiles {
                    guard self.voiceStore.save(data) else { self.enrollPrompt = "Could not save your voiceprint. Try again."; return }
                    self.guardian.importProfiles(data)
                    self.settings.voiceGuard = true
                    self.enrollPrompt = "Saved for this microphone."
                } else { self.enrollPrompt = "The recordings did not match. Try again somewhere quieter." }
                if wasOn { await self.startListening() }
            }
        }
        do { try mic.start() } catch { cancelEnroll(); enrollPrompt = error.localizedDescription }
    }

    func cancelEnroll() {
        enrollmentID = UUID()
        if mic.enrollment != nil { mic.stop(); mic.enrollment = nil; listening = false; micLevel = 0 }
        enrolling = false; enrollPrompt = ""
    }

    func deleteVoiceprint() {
        let backup = guardian.exportProfiles()
        guardian.removeProfile(micId: mic.micProfile)
        guard let d = guardian.exportProfiles(), voiceStore.save(d) else {
            if let backup { guardian.importProfiles(backup) }
            enrollPrompt = "Could not remove your voiceprint. Unlock this device and try again."
            return
        }
        settings.voiceGuard = false
        enrollPrompt = "Voiceprint removed."
    }

    // Field Debug

    func toggleDebug() {
        if !debug.isRecording { debug.start(); recording = true; return say("Recording. Mark any missed command.") }
        recording = false
        do {
            let info: [String: Any] = ["model": UIDevice.current.model, "ios": UIDevice.current.systemVersion, "microphone": micLabel, "locale": Locale.current.identifier,
                "wake_word_enabled": settings.wakeRequired, "voice_guard_enabled": settings.voiceGuard, "connection_mode": settings.connection, "helper_reachable": state != nil]
            pendingArchive = try debug.stopAndExportZip(to: FileManager.default.temporaryDirectory, deviceInfo: info)
            shareFile = pendingArchive.map(ShareFile.init)
            say("Recording stopped")
        } catch { debug.discard(); say("Could not save the recording. \(error.localizedDescription)", false) }
    }
    func markMissed() { debug.addMarker(); say("Marked. Stop recording when you’re done.") }
    func removeSharedFile() {
        if let pendingArchive { try? FileManager.default.removeItem(at: pendingArchive) }
        pendingArchive = nil
    }

    // Pairing with Open GM on a Mac

    func cancelNearby() {
        nearbyTask?.cancel()
        nearbyTask = nil; nearbyName = nil; nearbyCode = nil
    }

    func requestNearbyPair(_ host: DiscoveredHost, encrypted: Bool? = nil) {
        guard !settings.demo else { return say("Leave Demo Mode to pair.", false) }
        cancelNearby()
        nearbyName = host.name
        say("Connecting securely to \(host.name)…")
        nearbyTask = Task {
            do {
                var given = try await nearby(host)
                if let encrypted { given.helper_encrypted = encrypted }
                try Task.checkCancellation()
                try savePairing(given)
            } catch {
                if !Task.isCancelled { say("Could not pair. \(error.localizedDescription)", false) }
            }
            if !Task.isCancelled { nearbyName = nil; nearbyTask = nil; nearbyCode = nil }
        }
    }

    private func nearby(_ t: DiscoveredHost) async throws -> Pairing {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw LinkError("Please try again.") }
        let raw = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let hash = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        let base = try Endpoint.managerHost(t.address, port: t.managerPort)
        let url = base.appendingPathComponent("api/v1/nearby-pairing")
        let service = try PinnedHTTPS.session(pin: t.managerPin)
        defer { service.invalidateAndCancel() }
        let name = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        let begin = try await ManagerConnection.nearby(url, ["action": "begin", "name": name, "proof": hash], session: service)
        try Task.checkCancellation()
        guard let id = begin["id"] as? String else { throw LinkError("Open Manager is not running on \(t.name).") }
        nearbyCode = try PinnedHTTPS.verificationCode(pin: t.managerPin, id: id, proofHash: hash)
        say("Enter this code on \(t.name) to pair.")
        for _ in 0..<60 {
            try await Task.sleep(nanoseconds: 1_500_000_000)
            let r = try await ManagerConnection.nearby(url, ["action": "check", "id": id, "proof": raw, "claim": true], session: service)
            switch r["state"] as? String {
            case "paired":
                let helper = r["helper_host"] as? String ?? ""
                let code = r["helper_token"] as? String ?? ""
                return Pairing(host: t.address, helper_host: code.isEmpty ? "" : helper.isEmpty ? t.address : helper,
                               helper_port: r["helper_port"] as? Int ?? 8765, helper_token: code,
                               helper_encrypted: try Pairing.helperEncryption(r, preservingEncrypted: pairing.helper_encrypted),
                               manager_url: base.absoluteString, manager_port: t.managerPort,
                               manager_token: r["manager_token"] as? String ?? "", host_name: t.name, manager_pin: t.managerPin)
            case "denied": throw LinkError("Your request was declined.")
            case "expired": throw LinkError("The request expired. Try again.")
            default: break
            }
        }
        throw LinkError("The pairing code expired. Start a new request.")
    }

    // Open Manager

    private func passOnNotes() async {
        guard !passingNotes, link.active == "Wi-Fi", !settings.demo, managerReady else { return }
        if let p = passedOn, Date().timeIntervalSince(p.at) < 120 { return }
        let stamp = sessionID, route = link!
        passingNotes = true
        defer { if stamp == sessionID { passingNotes = false } }
        do {
            let result = try await manager.request("GET", "api/v1/helper/payload")
            guard stamp == sessionID, route.active == "Wi-Fi", let exercises = result["exercises"] as? [String: Any] else { return }
            let body = NSDictionary(dictionary: result)
            if passedOn?.body != body {
                var notes = result
                notes["exercises"] = nil
                guard try await route.request("PUT", "/notes", body: notes)["ok"] as? Bool == true,
                      stamp == sessionID, route.active == "Wi-Fi",
                      try await route.request("PUT", "/exercise-context", body: ["exercises": exercises])["ok"] as? Bool == true,
                      stamp == sessionID else { return }
                debug.log("notes_passed_on", ["exercises": exercises.count])
            }
            passedOn = (Date(), body)
        } catch {
            if stamp == sessionID { passedOn = (Date(), passedOn?.body ?? [:]) }
        }
    }

    func refreshDashboard() async {
        guard !loadingDashboard, managerReady else { return }
        let stamp = sessionID
        loadingDashboard = true; dashboardNote = ""
        defer { if stamp == sessionID { loadingDashboard = false } }
        do {
            let value = settings.demo ? SampleTraining.dashboard : try await manager.request("GET", "api/v1/dashboard")
            guard stamp == sessionID else { return }
            guard value["today"] is [String: Any], value["stats"] is [String: Any] else {
                throw LinkError("This server did not send a dashboard. Check your Open Manager address.")
            }
            dashboard = value
        } catch {
            if stamp == sessionID, !Task.isCancelled { dashboardNote = error.localizedDescription }
        }
    }

    /// Read-only navigation. A demo never even constructs a network request for these views.
    func calendarMonth(_ date: Date) async throws -> TrainingMonth {
        let id = sessionID
        let month = TrainingMonth.key(date)
        let data = settings.demo ? SampleTraining.month(date) :
            try await manager.request("GET", "api/v1/calendar", query: [URLQueryItem(name: "month", value: month)])
        guard id == sessionID else { throw CancellationError() }
        try Task.checkCancellation()
        return try TrainingMonth(data, expected: month)
    }

    func savedWorkouts() async throws -> [TrainingMonth.Item] {
        let stamp = sessionID
        let data: [String: Any] = settings.demo ? SampleTraining.workouts : try await manager.request("GET", "api/v1/workouts")
        guard stamp == sessionID else { throw CancellationError() }
        try Task.checkCancellation()
        return try TrainingMonth.savedWorkouts(data)
    }

    func workoutDetail(_ item: TrainingMonth.Item) async throws -> [String: Any] {
        let stamp = sessionID
        guard let path = item.detailPath else { throw LinkError("This workout has no details.") }
        let data = settings.demo ? SampleTraining.session(item) :
            try await manager.request("GET", path)
        guard stamp == sessionID else { throw CancellationError() }
        try Task.checkCancellation()
        guard data["exercises"] is [[String: Any]] else { throw LinkError("Open Manager did not send set details.") }
        return data
    }

    func refreshHealth(keepingNote: Bool = false) async {
        guard !loadingHealth, managerReady else { return }
        let stamp = sessionID
        loadingHealth = true
        if !keepingNote { healthNote = "" }
        defer { if stamp == sessionID { loadingHealth = false } }
        do {
            let value = settings.demo ? SampleTraining.health : try await manager.request("GET", "api/v1/health/summary")
            guard stamp == sessionID else { return }
            guard value["metrics"] is [String: Any], value["readiness"] is [String: Any] else {
                throw LinkError("This server did not send a Health summary. Check your Open Manager address.")
            }
            health = value
        } catch {
            if stamp == sessionID, !Task.isCancelled {
                healthNote = (keepingNote ? healthNote + "\nRefresh failed. " : "") + error.localizedDescription
            }
        }
    }

    func refreshCoach() async {
        guard managerReady, !settings.demo, !loadingCoach, !sendingCoach else { return }
        let stamp = sessionID, service = manager!
        coachCanSend = false; claudeAvailable = false
        loadingCoach = true; coachNote = ""
        defer { if stamp == sessionID { loadingCoach = false } }
        do {
            let result = try await service.request("GET", "api/v1/coach/chat")
            guard stamp == sessionID else { return }
            guard let messages = result["messages"] as? [[String: Any]] else { throw LinkError("Could not read Coach history.") }
            coach = messages.compactMap { message in
                guard let role = message["role"] as? String, ["user", "assistant"].contains(role),
                      let text = message["content"] as? String else { return nil }
                return (role == "user", text)
            }
            let options = try await service.request("GET", "api/v1/coach")
            guard stamp == sessionID, !Task.isCancelled else { return }
            guard let ai = options["claude"] as? [String: Any], ai["requires_consent"] as? Bool == true else {
                throw LinkError("Update Open Manager before sending a message. It must support per-message sharing controls.")
            }
            claudeAvailable = ai["available"] as? Bool == true && ai["on"] as? Bool == true
            coachCanSend = true
        } catch {
            if stamp == sessionID, !Task.isCancelled { coachNote = error.localizedDescription }
        }
    }

    func sendCoach(usingClaude: Bool = false) {
        let text = coachDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !loadingCoach, !sendingCoach, managerReady else { return }
        guard settings.demo ? !usingClaude : (coachCanSend && (!usingClaude || claudeAvailable)) else { return }
        guard text.count <= 2000 else { coachNote = "Keep your message under 2,000 characters."; return }
        let stamp = sessionID, practice = settings.demo, service = manager!
        sendingCoach = true; coachNote = ""
        Task {
            guard stamp == sessionID else { return }
            defer { if stamp == sessionID { sendingCoach = false } }
            do {
                let answer: String
                if practice { answer = SampleTraining.answer(text) }
                else {
                    let result = try await service.request("POST", "api/v1/coach/chat", ["message": text, "use_claude": usingClaude])
                    guard let reply = (result["reply"] as? [String: Any])?["reply"] as? String, !reply.isEmpty else {
                        throw LinkError("No reply received. Refresh the conversation before sending again.")
                    }
                    answer = reply
                }
                guard stamp == sessionID else { return }
                coach.append((true, text)); coach.append((false, answer))
                coachDraft = ""
            } catch {
                if stamp == sessionID { coachNote = error.localizedDescription }
            }
        }
    }

    func syncHealth(to requestedSession: UUID) async {
        guard requestedSession == sessionID, !settings.demo, managerReady, !uploadingHealth, !loadingHealth else { return }
        guard HealthSync.available else { healthNote = "Apple Health is unavailable on this device."; return }
        let service = manager!
        uploadingHealth = true
        defer { if requestedSession == sessionID { uploadingHealth = false } }
        healthNote = "Reading Apple Health…"
        do {
            try await HealthSync.ask()
            guard requestedSession == sessionID, !Task.isCancelled else { return }
            let payload = try await HealthSync.collect()
            guard requestedSession == sessionID, !Task.isCancelled else { return }
            guard (payload["activities"] as? [[String: Any]])?.isEmpty == false ||
                  (payload["metrics"] as? [[String: Any]])?.isEmpty == false else {
                healthNote = "No readable Health data for the last 30 days. Check Open GM access in Apple Health. Nothing was sent."
                return
            }
            healthNote = onPhone ? "Saving…" : "Sending to Open Manager…"
            let result = try await service.request("POST", "api/v1/health/import", payload)
            guard requestedSession == sessionID else { return }
            guard let measurements = result["imported_metrics"] as? Int, let activities = result["imported_activities"] as? Int else {
                throw LinkError("Open Manager did not confirm the import. Check the Health summary.")
            }
            let skipped = result["skipped"] as? Int ?? 0
            healthNote = "Synced \(measurements) measurements and \(activities) activities." + (skipped == 0 ? "" : " \(skipped) skipped.")
            await refreshHealth(keepingNote: true)
        } catch { if requestedSession == sessionID { healthNote = error.localizedDescription } }
    }

    #if DEBUG
    /// Test builds only: OPENGM_PROBE="/dir/a.wav=what is said;/dir/b.wav" plays 16 kHz WAV files into the voice path and prints the
    /// result. Without "=words" the on-device recogniser supplies them. OPENGM_ENROLL lists files to train Voice Guard with first.
    private func probe() async {
        let env = ProcessInfo.processInfo.environment
        if let p = env["OPENGM_PAIR"]?.split(separator: "|", omittingEmptySubsequences: false).map(String.init), p.count >= 3 {
            pairing.helper_host = p[0]; pairing.helper_port = Int(p[1]) ?? 8765; pairing.helper_token = p[2]; try? savePairing(pairing)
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
                let words: [[String]]
                if parts.count > 1 { words = [[parts[1]]] } else { words = await withCheckedContinuation { c in mic.recognise(u) { c.resume(returning: $0) } } }
                heard(words, u)
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                out += "\((parts[0] as NSString).lastPathComponent) heard=\(words) -> \(feedback.replacingOccurrences(of: "\n", with: " | "))\n"
            }
        }
        try? out.write(toFile: env["OPENGM_PROBE_OUT"] ?? "/tmp/opengm-probe.txt", atomically: true, encoding: .utf8)
    }
    #endif
}
