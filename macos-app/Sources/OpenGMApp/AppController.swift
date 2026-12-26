import CryptoKit
import Foundation
import AppKit
import OpenGMVoiceCore
import Speech
import AVFoundation
import CoreAudio
import AudioToolbox

struct AudioInputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let name: String
}

struct DiscoveredDevice: Identifiable, Equatable {
    let id: String
    let serviceName: String
    let serviceType: String
    let endpoint: String
    var host: String {
        endpoint.split(separator: ":").first.map(String.init) ?? endpoint
    }
    var port: String {
        endpoint.split(separator: ":").dropFirst().first.map(String.init) ?? ""
    }
}

struct PendingPairRequest: Identifiable, Equatable {
    let id: String
    let name: String
    let address: String
}

struct MachineStateSnapshot: Equatable {
    var mode: String = "offline"
    var weightOn: Bool = false
    var weightValue: Double = 0
    var extraWeightValue: Double = 0
    var unit: String = "lbs"
    var implement: String = "barbell"
    var resistanceMode: String = "standard"
    var assistance: String = "zero"
    var pilatesBands: [String] = []
    var rowingLevel: Int = 1
    var exerciseName: String = ""
    var activeNote: String = ""
    var reachable: Bool = false
    var controllerReady: Bool = false
    var isMock: Bool = false
}

@MainActor
final class AppController: ObservableObject {
    // Repo & binary paths
    @Published var repoPath: String = ""
    @Published var selectedTab: String = "overview"

    // Managed background servers
    @Published var webServerRunning = false
    @Published var mockServerRunning = false
    @Published var webStatusText = "Stopped"
    @Published var mockStatusText = "Stopped"
    @Published var managerURL = URL(string: "http://127.0.0.1:5001/gm-hub")!

    // Connection / Pairing state
    @Published var gymModel: String = "gm1"
    @Published var firmwareTrack: String = "3.16"
    @Published var useMockTarget: Bool = false  // the pretend machine; never remembered, so the app always opens on the real one
    @Published var helperHost: String = ""
    @Published var helperPort: String = "8765"
    @Published var pairPort: String = ""
    @Published var connectPort: String = ""
    @Published var pairCode: String = ""
    @Published var pairingToken: String = "dev-token"
    @Published var helperToken: String = ""
    @Published var discoveredDevices: [DiscoveredDevice] = []
    @Published var adbStatus: String = "Ready"
    @Published var uiTreeDump: String = ""
    @Published var isBusyADB: Bool = false
    @Published var setupFailed = false
    @Published var connectedDevice = ""   // what the paired device calls itself, once connected
    @Published var helperInstalled = UserDefaults.standard.bool(forKey: "helperInstalled") { didSet { UserDefaults.standard.set(helperInstalled, forKey: "helperInstalled") } }
    @Published var backInSpeediance = UserDefaults.standard.bool(forKey: "backInSpeediance") { didSet { UserDefaults.standard.set(backInSpeediance, forKey: "backInSpeediance") } }
    @Published var phoneStatus = ""
    @Published var phoneFailed = false
    @Published var phoneReady = UserDefaults.standard.bool(forKey: "phoneReady") { didSet { UserDefaults.standard.set(phoneReady, forKey: "phoneReady") } }
    @Published var runningHelperVersion = ""
    private var missedAnswers = 0
    @Published var helperParts: [String: Bool] = [:]  // which parts of the helper are on, from its /health
    @Published var networkProblem = ""
    private var triedReconnect = false
    private var reconnectTries = 0
    private var lastConnectionCheck = Date.distantPast
    private let browser = WirelessDebugBrowser()

    // Live machine state & controls
    @Published var machineState = MachineStateSnapshot()
    @Published var voiceMode: String = "free_lift"
    @Published var wakeWordEnabled: Bool = false
    @Published var wakeWord: String = "fred"
    @Published var bandKeyword: String = "band"
    @Published var commandInput: String = "Fred, change 5 to 10 pounds and then turn on"
    @Published var lastVoiceResult: String = ""
    @Published var isListeningMic: Bool = false
    @Published var availableInputDevices: [AudioInputDevice] = []
    @Published var selectedInputDeviceID: AudioDeviceID = 0 // 0 = System Default
    @Published var micLevel: Float = 0

    // Smart Overlays & Auto Extra Weight
    @Published var overlayStatsBar = true
    @Published var overlayExerciseCard = true
    @Published var overlayProgressPanel = false
    @Published var overlayCustomNote = true
    @Published var aewEnabled = false
    @Published var aewTargetPct: Double = 50
    @Published var aewBarbellMin: Double = 5
    @Published var aewBarbellMax: Double = 30
    @Published var aewNonBarbellMin: Double = 2
    @Published var aewNonBarbellMax: Double = 15

    // Field Debug
    @Published var debugRecording = false
    @Published var debugMarkerNote = ""
    @Published var debugExportMessage = ""
    private let debugSession = FieldDebugSession()

    // Logs
    @Published var webLogs: String = ""
    @Published var mockLogs: String = ""
    @Published var adbLogs: String = ""
    @Published var appLogs: String = ""

    // Nearby auto-pairing & Bonjour advertising
    @Published var pendingPairRequests: [PendingPairRequest] = []
    private var bonjourService: NetService?
    private var hostFingerprint: String = ""

    private var webProcess: Process?
    private var mockProcess: Process?
    private var parser: CommandParser?
    private var pollTimer: Timer?

    // Mac live microphone speech recognition
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    private var audioConfigObserver: NSObjectProtocol?

    var activeHost: String { useMockTarget ? "127.0.0.1" : helperHost.trimmingCharacters(in: .whitespaces) }
    var activePort: Int { Int(useMockTarget ? "18765" : helperPort) ?? 8765 }
    var activeToken: String {
        if useMockTarget { return "dev-token" }
        let t = helperToken.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? pairingToken : t
    }
    var helperClient: HelperClient {
        HelperClient(host: activeHost, port: activePort, token: activeToken)
    }

    // With the project folder beside it, the app runs that copy and its data. Otherwise it uses the copies packed inside itself.
    private static let packed = Bundle.main.resourceURL?.path ?? ""
    var hasProject: Bool { !repoPath.isEmpty }
    private var projectPython: String? {
        let p = "\(repoPath)/.venv/bin/python"
        return hasProject && FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }
    var managerPath: String { projectPython != nil || !FileManager.default.fileExists(atPath: "\(Self.packed)/OpenManager/app.py") ? repoPath : "\(Self.packed)/OpenManager" }
    var pythonBin: String {
        let inside = "\(Self.packed)/python/bin/python3"
        return projectPython ?? (FileManager.default.isExecutableFile(atPath: inside) ? inside : "/opt/homebrew/bin/python3")
    }
    /// Where Open Manager keeps its data. nil means the project folder, as it always was.
    var managerDataPath: String? {
        if managerPath == repoPath { return nil }
        if hasProject { return repoPath }
        if let given = ProcessInfo.processInfo.environment["OPENGM_DATA_DIR"], !given.isEmpty { return given }
        return NSHomeDirectory() + "/Library/Application Support/OpenGM"
    }
    var managerEnvironment: [String: String] {
        var env = ["PYTHONUNBUFFERED": "1", "ADB_PATH": adbBin, "ADB_LIBUSB": "0"]
        if let data = managerDataPath { env["OPENGM_DATA_DIR"] = data; env["PYTHONDONTWRITEBYTECODE"] = "1" }
        return env
    }
    private func packedOr(_ name: String, _ built: String) -> String {
        let own = "\(repoPath)/\(built)"
        return hasProject && FileManager.default.fileExists(atPath: own) ? own : "\(Self.packed)/android/\(name)"
    }

    var adbBin: String {
        let sdk = "sdk/platform-tools/adb"
        for cand in [
            "\(Self.packed)/adb",
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(sdk).path,
            URL(fileURLWithPath: repoPath).deletingLastPathComponent().appendingPathComponent(sdk).path,
            NSHomeDirectory() + "/Library/Android/" + sdk,
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb"
        ] {
            if FileManager.default.isExecutableFile(atPath: cand) { return cand }
        }
        return "adb"
    }

    var helperApkPath: String { packedOr("open-gm-helper.apk", "helper-android/build/open-gm-helper-debug.apk") }
    var voiceApkPath: String { packedOr("open-gm-voice.apk", "mobile-android/build/open-gm-voice-debug.apk") }

    init() {
        resolveRepoPath()
        loadParser()
        loadSavedSettings()
        if helperToken.isEmpty {
            helperToken = generateToken()
            pairingToken = helperToken
        }
        appendLog(&appLogs, hasProject ? "OpenGM ready. Project: \(repoPath)" : "OpenGM ready. Using the copies inside the app.")
        initHostFingerprint()
        startBonjourAdvertising()
        refreshInputDevices()
        audioConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshInputDevices()
                if self.isListeningMic {
                    self.stopMicListening()
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    self.beginAudioCapture()
                }
            }
        }
        startHealthPolling()
        DispatchQueue.main.async { [weak self] in
            self?.startWebManager()
        }
        browser.onProblem = { [weak self] in self?.networkProblem = $0 }
        browser.onChange = { [weak self] in self?.found($0) }
    }

    private func initHostFingerprint() {
        let d = UserDefaults.standard
        if let existing = d.string(forKey: "hostFingerprint"), existing.count == 64 {
            hostFingerprint = existing
        } else {
            var bytes = [UInt8](repeating: 0, count: 32)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            hostFingerprint = bytes.map { String(format: "%02x", $0) }.joined()
            d.set(hostFingerprint, forKey: "hostFingerprint")
        }
    }

    private func localIPv4() -> String {
        var addr = "127.0.0.1"
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = ptr {
                if cur.pointee.ifa_addr.pointee.sa_family == UInt8(AF_INET) {
                    let name = String(cString: cur.pointee.ifa_name)
                    if name == "en0" || name == "en1" {
                        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        getnameinfo(cur.pointee.ifa_addr, socklen_t(cur.pointee.ifa_addr.pointee.sa_len),
                                    &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
                        let ip = String(cString: hostname)
                        if !ip.hasPrefix("127.") { addr = ip; break }
                    }
                }
                ptr = cur.pointee.ifa_next
            }
            freeifaddrs(ifaddr)
        }
        return addr
    }

    private func startBonjourAdvertising() {
        let hostName = Host.current().localizedName ?? "OpenGM-Mac"
        let svc = NetService(domain: "local.", type: "_opengm._tcp.", name: "OpenGM-\(hostName)", port: 18765)
        let txt: [String: Data] = [
            "name": Data(hostName.utf8),
            "ipv4": Data(localIPv4().utf8),
            "mock_port": Data("18765".utf8),
            "manager_port": Data("5001".utf8),
            "pairing": Data("1".utf8),
            "fingerprint": Data(hostFingerprint.utf8)
        ]
        svc.setTXTRecord(NetService.data(fromTXTRecord: txt))
        svc.publish()
        bonjourService = svc
        appendLog(&appLogs, "Bonjour advertising _opengm._tcp. (\(localIPv4()):18765)")
    }

    private func pollPendingPairing() async {
        guard webServerRunning, let url = URL(string: "http://127.0.0.1:5001/api/v1/nearby-pairing/pending") else { return }
        do {
            let (data, resp) = try await URLSession.shared.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = obj["requests"] as? [[String: Any]] else { return }
            pendingPairRequests = arr.compactMap { row in
                guard let id = row["id"] as? String,
                      let name = row["name"] as? String,
                      let address = row["address"] as? String else { return nil }
                return PendingPairRequest(id: id, name: name, address: address)
            }
        } catch {}
    }

    func decidePairing(_ req: PendingPairRequest, allow: Bool) {
        Task {
            guard let url = URL(string: "http://127.0.0.1:5001/api/v1/nearby-pairing/decide") else { return }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = [
                "id": req.id,
                "allow": allow,
                "device_name": req.name,
                "helper_port": activePort,
                "helper_token": activeToken,
                "helper_host": useMockTarget ? "" : activeHost  // empty means "on this Mac"
            ]
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
            _ = try? await URLSession.shared.data(for: request)
            pendingPairRequests.removeAll { $0.id == req.id }
            if allow { phoneReady = true }
            appendLog(&appLogs, "\(allow ? "Approved" : "Denied") nearby pairing for \(req.name) (\(req.address)).")
        }
    }

    private func pairingCall(_ path: String, _ body: [String: Any]) async -> [String: Any] {
        guard let url = URL(string: "http://127.0.0.1:5001/api/v1/nearby-pairing" + path) else { return [:] }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: r) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// Makes a pairing for a phone this Mac is installing on. Installing already proves the owner agreed, so nobody has to press Allow.
    private func pairingForInstall(_ phone: String) async -> Data? {
        let address = localIPv4()
        guard webServerRunning, address != "127.0.0.1", !activeHost.isEmpty else { return nil }
        let name = String(phone.filter { !$0.isNewline }.prefix(64)), proof = generateToken() + generateToken()
        let hash = SHA256.hash(data: Data(proof.utf8)).map { String(format: "%02x", $0) }.joined()
        guard let id = await pairingCall("", ["action": "begin", "name": name, "proof": hash])["id"] as? String else { return nil }
        _ = await pairingCall("/decide", ["id": id, "allow": true, "device_name": name, "helper_port": activePort, "helper_token": activeToken, "helper_host": useMockTarget ? "" : activeHost])
        let r = await pairingCall("", ["action": "check", "id": id, "proof": proof, "claim": true])
        guard r["state"] as? String == "paired" else { return nil }
        let given: [String: Any] = ["host": address, "helper_host": useMockTarget ? address : activeHost, "helper_port": activePort, "helper_token": activeToken,
                                    "manager_url": "", "manager_port": 5001, "manager_token": r["manager_token"] as? String ?? "", "host_name": Host.current().localizedName ?? "OpenGM on your Mac"]
        return try? JSONSerialization.data(withJSONObject: given)
    }

    private func resolveRepoPath() {
        // The project folder sits beside the app, under whatever name it was cloned as.
        let beside = Bundle.main.bundleURL.deletingLastPathComponent()
        let isProject = { (path: String) in FileManager.default.fileExists(atPath: "\(path)/app.py") && FileManager.default.fileExists(atPath: "\(path)/helper-android") }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: beside.path)) ?? []
        let candidates = [ProcessInfo.processInfo.environment["OPENGM_PROJECT"] ?? "", FileManager.default.currentDirectoryPath]
            + names.sorted().map { beside.appendingPathComponent($0).path }
        if let path = candidates.first(where: { !$0.isEmpty && isProject($0) }) { repoPath = path }
    }

    private func loadParser() {
        if let bundled = Bundle.main.url(forResource: "voice-commands", withExtension: "json"),
           let data = try? Data(contentsOf: bundled),
           let p = try? CommandParser(contractData: data) {
            parser = p
            appendLog(&appLogs, "Loaded canonical voice grammar (bundled).")
            return
        }
        let contractURL = URL(fileURLWithPath: "\(repoPath)/contracts/voice-commands.json")
        if let data = try? Data(contentsOf: contractURL), let p = try? CommandParser(contractData: data) {
            parser = p
            appendLog(&appLogs, "Loaded canonical voice grammar.")
        } else {
            appendLog(&appLogs, "Warning: could not load contracts/voice-commands.json")
        }
    }

    private func loadSavedSettings() {
        let d = UserDefaults.standard
        if let h = d.string(forKey: "helperHost"), !h.isEmpty { helperHost = h }
        if let p = d.string(forKey: "helperPort"), !p.isEmpty { helperPort = p }
        if let t = d.string(forKey: "helperToken"), !t.isEmpty { helperToken = t; pairingToken = t }
        if let m = d.string(forKey: "gymModel"), !m.isEmpty { gymModel = m == "gm2s" ? "gm2" : m }  // 2 and 2S were separate choices once
        if let f = d.string(forKey: "firmwareTrack"), !f.isEmpty { firmwareTrack = f }
    }

    func saveSettings() {
        let d = UserDefaults.standard
        d.set(helperHost, forKey: "helperHost")
        d.set(helperPort, forKey: "helperPort")
        d.set(helperToken, forKey: "helperToken")
        d.set(gymModel, forKey: "gymModel")
        d.set(firmwareTrack, forKey: "firmwareTrack")
    }

    @discardableResult
    func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let tok = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return tok
    }

    private func appendLog(_ target: inout String, _ line: String) {
        let ts = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        target += "[\(ts)] \(line)\n"
        if target.count > 40_000 {
            target = String(target.suffix(30_000))
        }
    }

    // MARK: - Managed Servers

    func startWebManager() {
        guard !webServerRunning else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonBin)
        // The watcher ends it when OpenGM is gone, even after a crash. Otherwise it would hold the port and block the next start.
        proc.arguments = ["-c", """
        import os, threading, time
        def watch():
            while os.getppid() != 1:
                time.sleep(1)
            os._exit(0)
        threading.Thread(target=watch, daemon=True).start()
        import app
        app.app.run(debug=False, host='0.0.0.0', port=5001, use_reloader=False)
        """]
        proc.currentDirectoryURL = URL(fileURLWithPath: managerPath)
        proc.environment = ProcessInfo.processInfo.environment.merging(managerEnvironment) { $1 }

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let str = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.appendLog(&self.webLogs, str.trimmingCharacters(in: .newlines))
            }
        }
        proc.terminationHandler = { [weak self] p in
            Task { @MainActor in
                self?.webServerRunning = false
                self?.webStatusText = "Stopped (code \(p.terminationStatus))"
                self?.webProcess = nil
            }
        }
        do {
            try proc.run()
            webProcess = proc
            webServerRunning = true
            webStatusText = "Running on http://127.0.0.1:5001"
            appendLog(&appLogs, "Started Web Manager & GM Hub (PID \(proc.processIdentifier)).")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.managerURL = URL(string: "http://127.0.0.1:5001/gm-hub?t=\(Int(Date().timeIntervalSince1970))")!
            }
        } catch {
            webStatusText = "Failed: \(error.localizedDescription)"
            appendLog(&webLogs, "Launch error: \(error.localizedDescription)")
        }
    }

    func stopWebManager() {
        webProcess?.terminate()
        webProcess = nil
        webServerRunning = false
        webStatusText = "Stopped"
        appendLog(&appLogs, "Stopped Web Manager.")
    }

    func startMockServer() {
        guard !mockServerRunning else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonBin)
        proc.arguments = ["bridge/gm_wifi_bridge.py", "mock-server", "--host", "0.0.0.0", "--port", "18765", "--token", "dev-token"]
        proc.currentDirectoryURL = URL(fileURLWithPath: managerPath)
        proc.environment = ProcessInfo.processInfo.environment.merging(managerEnvironment) { $1 }

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let str = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.appendLog(&self.mockLogs, str.trimmingCharacters(in: .newlines))
            }
        }
        proc.terminationHandler = { [weak self] p in
            Task { @MainActor in
                self?.mockServerRunning = false
                self?.mockStatusText = "Stopped (code \(p.terminationStatus))"
                self?.mockProcess = nil
            }
        }
        do {
            try proc.run()
            mockProcess = proc
            mockServerRunning = true
            useMockTarget = true
            mockStatusText = "Running on http://\(localIPv4()):18765"
            appendLog(&appLogs, "Started Mock Gym Monster (PID \(proc.processIdentifier)).")
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                await self.refreshMachineState()
            }
        } catch {
            mockStatusText = "Failed: \(error.localizedDescription)"
            appendLog(&mockLogs, "Launch error: \(error.localizedDescription)")
        }
    }

    func stopMockServer() {
        mockProcess?.terminate()
        mockProcess = nil
        mockServerRunning = false
        useMockTarget = false  // back to the real one
        mockStatusText = "Stopped"
        appendLog(&appLogs, "Stopped Mock Gym Monster.")
    }

    func shutdownAll() {
        stopMicListening()
        pollTimer?.invalidate()
        bonjourService?.stop()
        webProcess?.terminate()
        mockProcess?.terminate()
        browser.stop()
    }

    // MARK: - Polling & Live State

    private func startHealthPolling() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshMachineState()
                await self?.pollPendingPairing()
                await self?.refreshHelperParts()
                await self?.checkStillConnected()
            }
        }
    }

    func refreshMachineState() async {
        guard !activeHost.isEmpty, let url = URL(string: "http://\(activeHost):\(activePort)/state") else { machineState.reachable = false; return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.8
        if !activeToken.isEmpty { req.setValue(activeToken, forHTTPHeaderField: "X-GM-Token") }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                machineState.reachable = false
                return
            }
            machineState = MachineStateSnapshot(
                mode: obj["mode"] as? String ?? "free_lift",
                weightOn: obj["weight_on"] as? Bool ?? false,
                weightValue: obj["weight_value"] as? Double ?? 0,
                extraWeightValue: obj["extra_weight_value"] as? Double ?? 0,
                unit: obj["unit"] as? String ?? "lbs",
                implement: obj["implement"] as? String ?? "barbell",
                resistanceMode: obj["resistance_mode"] as? String ?? "standard",
                assistance: obj["assistance"] as? String ?? "zero",
                pilatesBands: obj["pilates_bands"] as? [String] ?? [],
                rowingLevel: obj["rowing_level"] as? Int ?? 1,
                exerciseName: obj["exercise_name"] as? String ?? "",
                activeNote: obj["active_note"] as? String ?? "",
                reachable: true,
                controllerReady: obj["controller_ready"] as? Bool ?? false,
                isMock: useMockTarget
            )
        } catch {
            machineState.reachable = false
        }
    }

    // MARK: - Voice & Direct Control

    func parseAndSendUtterance(_ text: String) {
        guard let p = parser else {
            lastVoiceResult = "Voice grammar not loaded."
            return
        }
        let result = p.parse(
            text,
            mode: voiceMode,
            wakeWordEnabled: wakeWordEnabled,
            wakeWord: wakeWord,
            bandKeyword: bandKeyword
        )
        if debugRecording { debugSession.log("utterance:\(text)|matched:\(result.matched)") }
        guard result.matched else {
            lastVoiceResult = "Ignored (\(voiceMode)): \(result.reason ?? "unrecognized")"
            appendLog(&appLogs, lastVoiceResult)
            return
        }
        let summary = result.actions.map { a -> String in
            if !a.bands.isEmpty { return "\(a.action)(\(a.bands.joined(separator: ",")))" }
            return a.action
        }.joined(separator: " → ")
        lastVoiceResult = "Matched: \(summary)"
        appendLog(&appLogs, "Voice → \(summary)")
        Task {
            for act in result.actions {
                var params: [String: Any] = act.params
                if !act.bands.isEmpty { params["bands"] = act.bands }
                await sendCommand(act.action, params: params)
            }
        }
    }

    func sendCommand(_ action: String, params: [String: Any] = [:]) async {
        do {
            _ = try await helperClient.sendCommand(action, params: params)
            await refreshMachineState()
        } catch {
            lastVoiceResult = "Helper unreachable (\(activeHost):\(activePort)): \(error.localizedDescription)"
            appendLog(&appLogs, lastVoiceResult)
        }
    }

    func pushOverlays() async {
        guard let url = URL(string: "http://\(activeHost):\(activePort)/overlays") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(activeToken, forHTTPHeaderField: "X-GM-Token")
        let body: [String: Any] = [
            "stats_bar": overlayStatsBar,
            "exercise_card": overlayExerciseCard,
            "progress_panel": overlayProgressPanel,
            "custom_note_banner": overlayCustomNote
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            _ = try await URLSession.shared.data(for: req)
            appendLog(&appLogs, "Overlays updated on \(activeHost).")
        } catch {
            appendLog(&appLogs, "Failed to update overlays: \(error.localizedDescription)")
        }
    }

    func pushAutoExtraWeight() async {
        guard let url = URL(string: "http://\(activeHost):\(activePort)/auto-extra-weight") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(activeToken, forHTTPHeaderField: "X-GM-Token")
        let body: [String: Any] = [
            "enabled": aewEnabled,
            "target_pct": aewTargetPct,
            "barbell_min": aewBarbellMin,
            "barbell_max": aewBarbellMax,
            "non_barbell_min": aewNonBarbellMin,
            "non_barbell_max": aewNonBarbellMax,
            "unit": machineState.unit
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            _ = try await URLSession.shared.data(for: req)
            appendLog(&appLogs, "Auto Extra Weight updated on \(activeHost).")
        } catch {
            appendLog(&appLogs, "Failed to update Auto Extra Weight: \(error.localizedDescription)")
        }
    }

    // MARK: - Live Mac Microphone (Speech Framework + CoreAudio Input Selection)

    func refreshInputDevices() {
        var propAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &size) == noErr,
              size > 0 else {
            availableInputDevices = []
            return
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &size, &ids) == noErr else {
            availableInputDevices = []
            return
        }
        var found: [AudioInputDevice] = []
        for id in ids {
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var sSize: UInt32 = 0
            if AudioObjectGetPropertyDataSize(id, &streamAddr, 0, nil, &sSize) == noErr, sSize > 0 {
                let ptr = UnsafeMutableRawPointer.allocate(byteCount: Int(sSize), alignment: MemoryLayout<AudioBufferList>.alignment)
                defer { ptr.deallocate() }
                if AudioObjectGetPropertyData(id, &streamAddr, 0, nil, &sSize, ptr) == noErr {
                    let list = UnsafeMutableAudioBufferListPointer(ptr.assumingMemoryBound(to: AudioBufferList.self))
                    let channels = list.reduce(0) { $0 + Int($1.mNumberChannels) }
                    if channels > 0 {
                        var nameAddr = AudioObjectPropertyAddress(
                            mSelector: kAudioObjectPropertyName,
                            mScope: kAudioObjectPropertyScopeGlobal,
                            mElement: kAudioObjectPropertyElementMain
                        )
                        var cfName: Unmanaged<CFString>?
                        var nSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                        if AudioObjectGetPropertyData(id, &nameAddr, 0, nil, &nSize, &cfName) == noErr,
                           let str = cfName?.takeRetainedValue() as String? {
                            found.append(AudioInputDevice(id: id, name: str))
                        }
                    }
                }
            }
        }
        availableInputDevices = found
        if selectedInputDeviceID != 0 && !found.contains(where: { $0.id == selectedInputDeviceID }) {
            selectedInputDeviceID = 0
        }
    }

    func toggleMicListening() {
        if isListeningMic {
            stopMicListening()
        } else {
            startMicListening()
        }
    }

    private func startMicListening() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else {
                    self.lastVoiceResult = "Speech recognition permission not granted."
                    return
                }
                self.beginAudioCapture()
            }
        }
    }

    private func beginAudioCapture() {
        refreshInputDevices()
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.isAvailable else {
            lastVoiceResult = "Speech recognizer unavailable."
            return
        }
        speechRecognizer = recognizer
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = false
        req.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        recognitionRequest = req

        let inputNode = audioEngine.inputNode
        if selectedInputDeviceID != 0, let unit = inputNode.audioUnit {
            var devID = selectedInputDeviceID
            AudioUnitSetProperty(
                unit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }
        let format = inputNode.outputFormat(forBus: 0)
        // Guard against 0 Hz / 0 ch transient format during USB-C RX hot-plug (Hollyland / DJI / BOYA)
        guard format.sampleRate > 0 && format.channelCount > 0 else {
            lastVoiceResult = "Selected mic reported 0 Hz — check USB-C receiver or choose another mic."
            return
        }
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buf, _ in
            req.append(buf)
            if let ch = buf.floatChannelData?[0] {
                let frames = Int(buf.frameLength)
                if frames > 0 {
                    var sum: Float = 0
                    for i in 0..<frames { let s = ch[i]; sum += s * s }
                    let scaled = min(1, sqrt(sum / Float(frames)) * 6)
                    Task { @MainActor [weak self] in self?.micLevel = scaled }
                }
            }
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
            isListeningMic = true
            let micName = availableInputDevices.first(where: { $0.id == selectedInputDeviceID })?.name ?? "System Default"
            lastVoiceResult = "Listening on \(micName)…"
            recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let text = result?.bestTranscription.formattedString, result?.isFinal == true {
                        self.commandInput = text
                        self.parseAndSendUtterance(text)
                        if self.isListeningMic {
                            self.stopMicListening()
                            self.beginAudioCapture()
                        }
                    } else if error != nil && self.isListeningMic {
                        self.stopMicListening()
                    }
                }
            }
        } catch {
            lastVoiceResult = "Mic error: \(error.localizedDescription)"
        }
    }

    func stopMicListening() {
        isListeningMic = false
        micLevel = 0
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
    }

    // MARK: - ADB Wi-Fi Pairing & Provisioning

    /// Output goes to a file: adb leaves a server running that would keep a pipe open forever.
    private func runCommand(_ executable: String, _ args: [String], timeout: TimeInterval = 600, env: [String: String] = [:]) async -> (Int32, String) {
        let cwd = hasProject ? repoPath : NSTemporaryDirectory()
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("opengm-\(UUID().uuidString).log")
                FileManager.default.createFile(atPath: file.path, contents: nil)
                defer { try? FileManager.default.removeItem(at: file) }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: executable)
                p.arguments = args
                p.currentDirectoryURL = URL(fileURLWithPath: cwd)
                p.environment = ProcessInfo.processInfo.environment.merging(["ADB_LIBUSB": "0"].merging(env) { $1 }) { $1 }  // adb's newer USB code crashes when another adb holds a phone
                do {
                    let h = try FileHandle(forWritingTo: file)
                    p.standardOutput = h
                    p.standardError = h
                    try p.run()
                    let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
                    p.waitUntilExit()
                    stop.cancel()
                    let out = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                    cont.resume(returning: (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines)))
                } catch {
                    cont.resume(returning: (-1, error.localizedDescription))
                }
            }
        }
    }

    var pairingScreens: [DiscoveredDevice] { discoveredDevices.filter { $0.serviceType.contains("pairing") } }
    var debuggableDevices: [DiscoveredDevice] { discoveredDevices.filter { $0.serviceType.contains("connect") } }
    var usesKeyboardRoute: Bool { gymModel == "gm2" || firmwareTrack == "3.17" }

    func startLooking() { networkProblem = ""; browser.start(); resumeOpenConnection() }

    /// The Gym Monster can stay connected after it stops announcing itself, so ask adb as well as listening.
    private func resumeOpenConnection() {
        guard connectedDevice.isEmpty, !isBusyADB, let saved = UserDefaults.standard.string(forKey: "helperHost"), !saved.isEmpty else { return }
        lastConnectionCheck = Date()
        Task {
            let (_, list) = await runCommand(adbBin, ["devices"], timeout: 15)
            guard connectedDevice.isEmpty, !isBusyADB else { return }
            let open = list.components(separatedBy: .newlines).compactMap { line -> String? in
                let c = line.split(whereSeparator: \.isWhitespace).map(String.init)
                return c.count == 2 && c[1] == "device" && c[0].hasPrefix(saved + ":") ? String(c[0].dropFirst(saved.count + 1)) : nil
            }.first
            // A machine that is slow to answer can miss the first try, so an announced one gets a few more.
            let announced = open == nil && triedReconnect && reconnectTries < 3 && pairingScreens.isEmpty && debuggableDevices.contains { $0.host == saved }
            guard open != nil || announced else { return }
            if announced { reconnectTries += 1 }
            isBusyADB = true
            helperHost = saved
            await connect(saved, openPort: open)
            if connectedDevice.isEmpty { report("Ready") } else { reconnectTries = 0 }
            isBusyADB = false
        }
    }
    func stopLooking() { if !isBusyADB { browser.stop() } }

    private func found(_ list: [DiscoveredDevice]) {
        guard list != discoveredDevices else { return }
        discoveredDevices = list
        if !list.isEmpty { networkProblem = "" }
        guard !isBusyADB, connectedDevice.isEmpty else { return }
        // Keep what was picked while it is still there; otherwise take the device showing a code.
        if let d = pairingScreens.first(where: { $0.host == helperHost }) ?? pairingScreens.first { choose(d) }
        else if let d = debuggableDevices.first(where: { $0.host == helperHost }) ?? debuggableDevices.first { choose(d) }
        // Paired earlier: pick the connection up again without asking for a code.
        if !triedReconnect, pairingScreens.isEmpty, let saved = UserDefaults.standard.string(forKey: "helperHost"), !saved.isEmpty,
           debuggableDevices.contains(where: { $0.host == saved }) {
            triedReconnect = true
            isBusyADB = true
            Task {
                await connect(saved)
                if connectedDevice.isEmpty { report("Ready") }  // not paired after all; the steps say what to do
                isBusyADB = false
            }
        }
    }

    /// A restart or sleep drops the connection without telling this app, so ask adb now and then.
    private func checkStillConnected() async {
        if connectedDevice.isEmpty, !isBusyADB, selectedTab == "pairing", Date().timeIntervalSince(lastConnectionCheck) > 6 { return resumeOpenConnection() }
        guard !connectedDevice.isEmpty, !isBusyADB, selectedTab == "pairing", Date().timeIntervalSince(lastConnectionCheck) > 8 else { return }
        lastConnectionCheck = Date()
        let serial = "\(helperHost):\(connectPort)"
        let (code, list) = await runCommand(adbBin, ["devices"], timeout: 10)
        guard code == 0, !isBusyADB, !connectedDevice.isEmpty else { return }
        let alive = list.components(separatedBy: .newlines).contains {
            let c = $0.split(whereSeparator: \.isWhitespace).map(String.init)
            return c.count == 2 && c[0] == serial && c[1] == "device"
        }
        if !alive {
            connectedDevice = ""
            connectPort = ""
            triedReconnect = false
            report("Ready")
        }
    }

    private func refreshHelperParts() async {
        guard !useMockTarget, selectedTab == "pairing", !activeHost.isEmpty, let url = URL(string: "http://\(activeHost):\(activePort)/health") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.8
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let c = o["capabilities"] as? [String: Any] else {
            missedAnswers += 1
            if missedAnswers >= 3, !helperParts.isEmpty { helperParts = [:] }  // one slow answer is not a disconnect
            return
        }
        missedAnswers = 0
        let now = c.compactMapValues { $0 as? Bool }
        if now != helperParts { helperParts = now }
        let v = o["version"] as? String ?? ""
        if v != runningHelperVersion { runningHelperVersion = v }
        if !helperInstalled { helperInstalled = true }
        if now["accessibility"] == true, now["touch"] == false, !isBusyADB, !connectedDevice.isEmpty, Date().timeIntervalSince(lastTouchStart) > 15 {
            lastTouchStart = Date()
            await startTouchControl()
        }
        await refreshScan()
    }

    // Scanning Speediance's screens

    struct Scan: Equatable {
        var state = "", step = "", message = "", problems: [String] = []
        var done = 0, total = 0, languages = 0, known = 0, version = 0, mapVersion = 0
        var needed = false
        var running: Bool { state == "running" }
    }
    @Published var scan = Scan()

    private func helperRequest(_ method: String, _ path: String, _ body: [String: Any]? = nil) async -> [String: Any]? {
        guard !useMockTarget, !activeHost.isEmpty, let url = URL(string: "http://\(activeHost):\(activePort)\(path)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 6
        req.setValue(helperToken, forHTTPHeaderField: "X-GM-Token")
        if let body { req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func takeScan(_ o: [String: Any]?) {
        guard let o, let state = o["state"] as? String else { return }
        var s = Scan()
        s.state = state
        s.step = o["step"] as? String ?? ""
        s.message = o["message"] as? String ?? ""
        s.done = o["done"] as? Int ?? 0
        s.total = o["total"] as? Int ?? 0
        s.languages = o["languages"] as? Int ?? 0
        s.known = (o["map_languages"] as? [String])?.count ?? 0
        s.version = o["speediance_version"] as? Int ?? 0
        s.mapVersion = o["map_version"] as? Int ?? 0
        s.needed = o["needs_scan"] as? Bool ?? false
        s.problems = (o["problems"] as? [String: String] ?? [:]).map { "\($0.key): \($0.value)" }.sorted()
        if s != scan { scan = s }
    }

    private func refreshScan() async {
        guard helperParts["accessibility"] == true, !helperIsOld else { return }
        takeScan(await helperRequest("GET", "/scan"))
    }

    func startScan(onlyCurrent: Bool, onlyMissing: Bool = false) {
        Task {
            let o = await helperRequest("POST", "/scan", ["only_current": onlyCurrent, "only_missing": onlyMissing])
            takeScan(o)
            if o?["ok"] as? Bool != true { scan.state = "stopped"; scan.message = o?["detail"] as? String ?? "The Gym Monster did not answer." }
        }
    }

    func stopScan() { Task { takeScan(await helperRequest("DELETE", "/scan")) } }

    func choose(_ d: DiscoveredDevice) {
        helperHost = d.host
        pairPort = pairingScreens.first { $0.host == d.host }?.port ?? ""
        connectPort = debuggableDevices.first { $0.host == d.host }?.port ?? connectPort
    }

    private func tell(_ text: String, failed: Bool = false) { phoneStatus = text; phoneFailed = failed }
    private func report(_ text: String, failed: Bool = false) { adbStatus = text; setupFailed = failed }

    func pairAndConnect() {
        let code = pairCode.filter(\.isNumber), host = helperHost.trimmingCharacters(in: .whitespaces), port = pairPort.trimmingCharacters(in: .whitespaces)
        guard code.count == 6 else { return report("The code has 6 digits.", failed: true) }
        guard !host.isEmpty, !port.isEmpty else {
            return report("The Gym Monster is not showing a code yet. Open \"Pair device with pairing code\" and leave it open.", failed: true)
        }
        saveSettings()
        isBusyADB = true
        report("Pairing with \(host)…")
        Task {
            let (_, out) = await runCommand(adbBin, ["pair", "\(host):\(port)", code], timeout: 30)
            appendLog(&adbLogs, "$ adb pair \(host):\(port) ******\n\(out)")
            if out.localizedCaseInsensitiveContains("successfully paired") {
                pairCode = ""
                await connect(host)
            } else {
                report("Pairing did not work. The code changes each time the box opens, so check it and try again. (\(out.isEmpty ? "no answer from the Gym Monster" : out))", failed: true)
            }
            isBusyADB = false
        }
    }

    /// Wireless debugging drops now and then and adb goes on listing the dead connection as "offline", so throw that one away and dial again.
    private func freshConnection(_ serial: String) async {
        _ = await runCommand(adbBin, ["disconnect", serial], timeout: 10)
        for _ in 0..<5 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            _ = await runCommand(adbBin, ["connect", serial], timeout: 15)
            let (c, state) = await runCommand(adbBin, ["-s", serial, "get-state"], timeout: 10)
            if c == 0, state.contains("device") { return }
        }
    }

    func connectAgain() {
        isBusyADB = true
        Task { await connect(helperHost.trimmingCharacters(in: .whitespaces)); isBusyADB = false }
    }

    private func connect(_ host: String, openPort: String? = nil) async {
        report("Connecting…")
        // The connection port is announced separately and can take a moment to appear after pairing.
        if let openPort { connectPort = openPort }
        else { for _ in 0..<20 where !debuggableDevices.contains(where: { $0.host == host }) { try? await Task.sleep(nanoseconds: 500_000_000) } }
        if openPort == nil, let d = debuggableDevices.first(where: { $0.host == host }) { connectPort = d.port }
        guard !connectPort.isEmpty else {
            return report("Paired, but the connection port was not announced. Type the port from the Wireless debugging page under Advanced, then press Connect.", failed: true)
        }
        let serial = "\(host):\(connectPort)"
        var (_, out) = await runCommand(adbBin, ["connect", serial], timeout: 20)
        if await runCommand(adbBin, ["-s", serial, "get-state"], timeout: 10).0 != 0 {
            _ = await runCommand(adbBin, ["disconnect", serial], timeout: 10)
            (_, out) = await runCommand(adbBin, ["connect", serial], timeout: 20)
        }
        appendLog(&adbLogs, "$ adb connect \(serial)\n\(out)")
        // adb also exits with 0 when connecting fails, so ask the device itself.
        let (c, name) = await runCommand(adbBin, ["-s", serial, "shell", "echo $(getprop ro.product.manufacturer) $(getprop ro.product.model), Android $(getprop ro.build.version.release)"], timeout: 15)
        guard c == 0, !name.isEmpty else {
            connectedDevice = ""
            return report("Could not connect. If this Mac has not been paired yet, enter the code first. (\(out))", failed: true)
        }
        connectedDevice = name
        let (_, pkg) = await runCommand(adbBin, ["-s", serial, "shell", "pm", "list", "packages", "com.opengm.helper"], timeout: 15)
        helperInstalled = pkg.contains("com.opengm.helper")
        saveSettings()
        report("Connected to \(name).")
    }

    /// Switches screen control on without Android's accessibility page, keeping any other service that is on.
    private static let turnOnScreenControl = "s=com.opengm.helper/com.opengm.helper.SpeedianceAccessibilityService; "
        + "c=$(settings get secure enabled_accessibility_services); "
        + "case \"$c\" in *com.opengm.helper/*) ;; null|'') settings put secure enabled_accessibility_services $s;; *) settings put secure enabled_accessibility_services \"$c:$s\";; esac; "
        + "settings put secure accessibility_enabled 1"
    /// Speediance's Android does not let the helper touch the screen, so a small part of the helper runs with this
    /// connection's rights and does it. It ends when the machine restarts; running this again replaces it.
    private static let startTouch = "u=$(pm list packages -U com.opengm.helper | sed -n 's/^package:com.opengm.helper uid://p'); "
        + "p=$(pm path com.opengm.helper | head -1 | cut -d: -f2); [ -n \"$u\" ] && [ -n \"$p\" ] && "
        + "(CLASSPATH=$p setsid app_process / --nice-name=opengm-touch com.opengm.helper.TouchServer $u </dev/null >/dev/null 2>&1 &)"

    private func startTouchControl() async {
        guard !connectedDevice.isEmpty, !connectPort.isEmpty else { return }
        let (c, out) = await runCommand(adbBin, ["-s", "\(helperHost):\(connectPort)", "shell", Self.startTouch], timeout: 15)
        appendLog(&adbLogs, c == 0 ? "touch control started" : "touch control did not start: \(out)")
    }
    private var lastTouchStart = Date.distantPast

    static let helperVersion = "1.3.9"  // the one installHelperAPK() puts on the Gym Monster
    var helperIsOld: Bool { helperInstalled && !runningHelperVersion.isEmpty && runningHelperVersion.compare(Self.helperVersion, options: .numeric) == .orderedAscending }

    func installHelperAPK() {
        let host = helperHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !connectPort.isEmpty else { return report("Pair with the Gym Monster first.", failed: true) }
        let serial = "\(host):\(connectPort)"
        let tok = helperToken.isEmpty ? generateToken() : helperToken
        helperToken = tok
        pairingToken = tok
        saveSettings()
        isBusyADB = true
        report("Installing Open GM Helper…")
        Task {
            var (iCode, iOut) = await runCommand(adbBin, ["-s", serial, "install", "-r", helperApkPath], timeout: 180)
            for _ in 0..<2 where iCode != 0 && (iOut.contains("offline") || iOut.contains("not found") || iOut.contains("closed")) {
                await freshConnection(serial)
                (iCode, iOut) = await runCommand(adbBin, ["-s", serial, "install", "-r", helperApkPath], timeout: 180)
            }
            appendLog(&adbLogs, "$ adb install helper\n\(iOut)")
            if iCode == 0 {
                _ = await runCommand(adbBin, ["-s", serial, "shell", "appops", "set", "com.opengm.helper", "SYSTEM_ALERT_WINDOW", "allow"], timeout: 15)
                // Lets the helper switch itself on from its own button and keep the accidental on/off shortcut away.
                let (gCode, gOut) = await runCommand(adbBin, ["-s", serial, "shell", "pm", "grant", "com.opengm.helper", "android.permission.WRITE_SECURE_SETTINGS"], timeout: 15)
                if gCode != 0 { appendLog(&adbLogs, "helper cannot remove the shortcut: \(gOut)") }
                let (cCode, cOut) = await runCommand(adbBin, ["-s", serial, "shell", Self.turnOnScreenControl], timeout: 15)
                if cCode != 0 { appendLog(&adbLogs, "screen control was not switched on: \(cOut)") }
                let (_, sOut) = await runCommand(adbBin, ["-s", serial, "shell", "am", "start", "--activity-clear-top", "-n", "com.opengm.helper/.SetupActivity", "--es", "pairing_token", tok], timeout: 15)
                appendLog(&adbLogs, "$ launch helper\n\(sOut.replacingOccurrences(of: tok, with: "******"))")
                await startTouchControl()
                lastTouchStart = Date()
                useMockTarget = false
                helperInstalled = true
                report("Installed. Screen control is switched on for you.")
            } else {
                report("Install did not work: \(iOut.components(separatedBy: .newlines).last { !$0.isEmpty } ?? "no answer")", failed: true)
            }
            isBusyADB = false
        }
    }

    func installVoiceAPK() {
        isBusyADB = true
        tell("Looking for your Android phone…")
        Task {
            let (_, list) = await runCommand(adbBin, ["devices"], timeout: 15)
            let gym = helperHost.trimmingCharacters(in: .whitespaces)
            // The Gym Monster is an Android device too, and may be listed twice: by address and by service name.
            let gymNames = Set(discoveredDevices.filter { $0.host == gym }.map(\.serviceName))
            let found = list.components(separatedBy: .newlines).dropFirst().compactMap { line -> String? in
                let c = line.split(whereSeparator: \.isWhitespace).map(String.init)
                guard c.count == 2, c[1] == "device", gym.isEmpty || !c[0].hasPrefix(gym + ":"), !gymNames.contains(where: { c[0].hasPrefix($0) }) else { return nil }
                return c[0]
            }
            var phones: [String] = []
            for serial in found {
                // Never put the phone app on the Gym Monster, however it is listed.
                let (_, model) = await runCommand(adbBin, ["-s", serial, "shell", "getprop", "ro.product.model"], timeout: 10)
                if !model.localizedCaseInsensitiveContains("speediance") { phones.append(serial) }
            }
            if phones.count == 1 {
                let (code, out) = await runCommand(adbBin, ["-s", phones[0], "install", "-r", voiceApkPath], timeout: 180)
                appendLog(&adbLogs, "$ adb install voice app\n\(out)")
                if code == 0 { await pairAndroid(phones[0]) } else { tell("Install did not work: \(out)", failed: true) }
            } else {
                tell(phones.isEmpty ? "No Android phone found. Plug it in and allow USB debugging." : "More than one Android device is connected. Leave only your phone plugged in.", failed: true)
            }
            isBusyADB = false
        }
    }

    private func pairAndroid(_ serial: String) async {
        let (_, model) = await runCommand(adbBin, ["-s", serial, "shell", "getprop", "ro.product.model"], timeout: 10)
        var paired = false
        if let data = await pairingForInstall(model.isEmpty ? "Android phone" : model) {
            let code = data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            let (_, out) = await runCommand(adbBin, ["-s", serial, "shell", "am", "broadcast", "--include-stopped-packages", "-n", "com.opengm.voice/.PairingReceiver", "--es", "pairing", code], timeout: 30)
            paired = out.contains("data=\"paired\"")
        }
        _ = await runCommand(adbBin, ["-s", serial, "shell", "am", "start", "-n", "com.opengm.voice/.MainActivity"], timeout: 15)
        if paired { phoneReady = true }
        tell(paired ? "Open GM is installed and paired on your Android phone." : "Open GM is installed, but it could not pair by itself. Follow the steps on the phone.", failed: !paired)
    }

    // Empty until the apps are in the stores; the buttons in step 5 appear once these are filled in.
    static let appStoreURL = ""
    static let playStoreURL = ""

    /// Building for an iPhone needs Xcode and an Apple developer sign-in, so only someone with this project sees that button.
    var canInstallOnIPhone: Bool {
        FileManager.default.fileExists(atPath: "/Applications/Xcode.app") && FileManager.default.fileExists(atPath: "\(repoPath)/mobile-ios/OpenGMVoice.xcodeproj")
    }

    func installIPhoneApp() {
        isBusyADB = true
        tell("Looking for your iPhone…")
        Task {
            defer { isBusyADB = false }
            let json = FileManager.default.temporaryDirectory.appendingPathComponent("opengm-devices-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: json) }
            _ = await runCommand("/usr/bin/xcrun", ["devicectl", "list", "devices", "--json-output", json.path], timeout: 30)
            let root = (try? Data(contentsOf: json)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let devices = (root?["result"] as? [String: Any])?["devices"] as? [[String: Any]] ?? []
            let phones = devices.compactMap { d -> (id: String, name: String)? in
                guard let h = d["hardwareProperties"] as? [String: Any], h["reality"] as? String == "physical", h["deviceType"] as? String == "iPhone",
                      (d["connectionProperties"] as? [String: Any])?["tunnelState"] as? String == "connected", let id = h["udid"] as? String else { return nil }
                return (id, (d["deviceProperties"] as? [String: Any])?["name"] as? String ?? "iPhone")
            }
            guard phones.count == 1, let phone = phones.first else {
                return tell(phones.isEmpty ? "No iPhone found. Unlock it and plug it into this Mac." : "More than one iPhone is connected. Leave only yours connected.", failed: true)
            }
            tell("Building Open GM for \(phone.name)… this can take a few minutes.")
            // On an external drive with a BuildCache folder, keep the large build there.
            let parts = repoPath.split(separator: "/")
            let external = parts.count > 2 && parts[0] == "Volumes" ? "/Volumes/\(parts[1])/BuildCache" : ""
            let out = FileManager.default.fileExists(atPath: external) ? "\(external)/opengm-ios-device.noindex"  // ".noindex" keeps the build out of Spotlight
                : FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("OpenGM/ios").path
            let (bCode, bOut) = await runCommand("/usr/bin/xcodebuild", ["-project", "mobile-ios/OpenGMVoice.xcodeproj", "-scheme", "OpenGMVoice", "-configuration", "Release",
                                                                        "-destination", "id=\(phone.id)", "-derivedDataPath", out, "-allowProvisioningUpdates", "-quiet", "build"], timeout: 900)
            guard bCode == 0 else {
                appendLog(&adbLogs, "iPhone build failed:\n\(bOut.suffix(3000))")
                let why = bOut.components(separatedBy: .newlines).first { $0.contains("error:") } ?? "see the Logs tab"
                return tell("Could not build the iPhone app: \(why)", failed: true)
            }
            tell("Installing on \(phone.name)…")
            let (iCode, iOut) = await runCommand("/usr/bin/xcrun", ["devicectl", "device", "install", "app", "--device", phone.id, "\(out)/Build/Products/Release-iphoneos/OpenGMVoice.app"], timeout: 180)
            appendLog(&adbLogs, "$ install on iPhone\n\(iOut.suffix(2000))")
            if iCode == 0 {
                let given = await pairingForInstall(phone.name)
                let env = given.flatMap { String(data: $0, encoding: .utf8) }.map { ["DEVICECTL_CHILD_OPENGM_PAIRING": $0] } ?? [:]
                let (lCode, lOut) = await runCommand("/usr/bin/xcrun", ["devicectl", "device", "process", "launch", "--terminate-existing", "--device", phone.id, "com.imobuild.opengmvoice"], timeout: 60, env: env)
                if lCode != 0 {
                    appendLog(&adbLogs, "$ open on iPhone\n\(lOut.suffix(1500))")
                    tell("Open GM is installed but could not open. Unlock the iPhone. If it says Untrusted Developer, allow it in Settings → General → VPN & Device Management. Then press Install again.", failed: true)
                } else if given == nil {
                    tell("Open GM is installed, but it could not pair by itself. Follow the steps on the phone.", failed: true)
                } else {
                    phoneReady = true
                    tell("Open GM is installed and paired on \(phone.name). If the iPhone asks about devices on your network, tap Allow.")
                }
            }
            else {
                let limit = iOut.localizedCaseInsensitiveContains("maximum number")
                tell(limit ? "Your iPhone already has the most apps a free developer account allows. Delete one of them and try again." : "Install did not work. The Logs tab has the details.", failed: true)
            }
        }
    }

    func openQuickPanel() {
        guard !connectPort.isEmpty else { adbStatus = "Enter Connection Port first."; return }
        let serial = "\(helperHost):\(connectPort)"
        Task {
            let (_, out) = await runCommand(adbBin, ["-s", serial, "shell", "cmd", "statusbar", "expand-settings"])
            appendLog(&adbLogs, "$ expand-settings\n\(out)")
            adbStatus = "Sent quick-panel command."
        }
    }

    func dumpUiTree() {
        Task {
            guard let url = URL(string: "http://\(activeHost):\(activePort)/debug/ui-tree") else { return }
            var req = URLRequest(url: url)
            req.setValue(activeToken, forHTTPHeaderField: "X-GM-Token")
            do {
                let (data, _) = try await URLSession.shared.data(for: req)
                uiTreeDump = String(data: data, encoding: .utf8) ?? "{}"
                adbStatus = "UI tree dumped (\(data.count) bytes)."
            } catch {
                uiTreeDump = "Error: \(error.localizedDescription)"
            }
        }
    }

    func rebuildAPKs() {
        isBusyADB = true
        adbStatus = "Rebuilding Android Helper & Voice APKs…"
        Task {
            let (c1, o1) = await runCommand("/bin/bash", ["helper-android/build_apk.sh"])
            appendLog(&adbLogs, "Helper build (\(c1)):\n\(o1.suffix(800))")
            let (c2, o2) = await runCommand("/bin/bash", ["mobile-android/build_apk.sh"])
            appendLog(&adbLogs, "Voice build (\(c2)):\n\(o2.suffix(800))")
            adbStatus = (c1 == 0 && c2 == 0) ? "Both APKs rebuilt and signed!" : "Build failed — see Logs."
            isBusyADB = false
        }
    }

    // MARK: - Utilities

    func copyMCPConfig() {
        let env = managerDataPath.map { ",\n              \"env\": {\"OPENGM_DATA_DIR\": \"\($0)\", \"PYTHONDONTWRITEBYTECODE\": \"1\"}" } ?? ""
        let cfg = """
        {
          "mcpServers": {
            "open-gm-manager": {
              "command": "\(pythonBin)",
              "args": ["\(managerPath)/mcp_server.py"]\(env)
            }
          }
        }
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cfg, forType: .string)
        appendLog(&appLogs, "Copied MCP JSON config to clipboard.")
    }

    /// The project folder, or the folder with your data when there is none.
    func openMainFolder() { openInFinder(hasProject ? repoPath : managerDataPath ?? NSHomeDirectory()) }
    func openAPKFolder() { openInFinder(URL(fileURLWithPath: helperApkPath).deletingLastPathComponent().path) }

    func openInFinder(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func openInBrowser(_ urlString: String) {
        if let u = URL(string: urlString) { NSWorkspace.shared.open(u) }
    }

    // MARK: - Field Debug

    func toggleFieldDebug() {
        if !debugRecording {
            let id = debugSession.start()
            debugRecording = true
            debugExportMessage = "Recording \(id)…"
        } else {
            do {
                let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
                if let zip = try debugSession.stopAndExportZip(to: downloads, deviceInfo: [
                    "model": gymModel,
                    "firmware": firmwareTrack,
                    "target": useMockTarget ? "mock" : activeHost
                ]) {
                    debugExportMessage = "Saved Downloads/\(zip.lastPathComponent)"
                    NSWorkspace.shared.activateFileViewerSelecting([zip])
                }
            } catch {
                debugExportMessage = "Export error: \(error.localizedDescription)"
            }
            debugRecording = false
        }
    }

    func dropDebugMarker() {
        debugSession.addMarker(label: "ignored", note: debugMarkerNote.isEmpty ? "manual tap" : debugMarkerNote)
        debugMarkerNote = ""
        debugExportMessage = "Marker added (\(debugSession.markers.count) total)."
    }
}
