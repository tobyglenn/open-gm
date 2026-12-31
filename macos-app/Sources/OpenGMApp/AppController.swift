import CryptoKit
import Foundation
import AppKit
import OpenGMVoiceCore
import Speech
import AVFoundation
import CoreAudio
import AudioToolbox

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

struct MachineStateSnapshot: Equatable {
    var mode: String = "offline"
    var weightOn: Bool = false
    var weightKnown: Bool = false   // false on Speediance pages that show no weight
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
    var touchReady: Bool = true   // older helpers do not say
    var stick: StickReading?
    var skipRest: SkipRest?
    var isMock: Bool = false
}

@MainActor
final class AppController: ObservableObject {
    // Repo & binary paths
    @Published var repoPath: String = ""
    @Published var selectedTab: String = "overview"
    @Published var showStickSetup = false

    // Managed background servers
    @Published var webServerRunning = false
    @Published var webStarting = false
    @Published var advertising = false
    private var managerPort = 5001
    @Published var mockServerRunning = false
    @Published var webStatusText = "Stopped"
    @Published var mockStatusText = "Stopped"

    // Connection / Pairing state
    @Published var gymModel: String = "gm1"
    @Published var firmwareTrack: String = "3.16"
    @Published var useMockTarget: Bool = false { didSet { if oldValue != useMockTarget { targetChanged() } } }
    @Published var helperHost: String = "" {
        didSet {
            guard oldValue != helperHost else { return }
            connectedDevice = ""
            if !oldValue.isEmpty { connectPort = "" }
            targetChanged()
        }
    }
    @Published var helperPort: String = "8765" { didSet { if oldValue != helperPort { targetChanged() } } }
    @Published private(set) var helperEncrypted: Bool
    private let wifiPreferences: UserDefaults
    private var sharingHelper = false
    private var changedWifiMode = false
    private var pendingWifiRestore = false
    var wifiLabel: String { helperEncrypted ? "Encrypted Wi-Fi" : "Original Wi-Fi" }

    func setHelperEncrypted(_ encrypted: Bool) {
        guard helperEncrypted != encrypted else { return }
        helperEncrypted = encrypted
        wifiPreferences.set(encrypted, forKey: "helperEncrypted")
        targetChanged()
        changedWifiMode = true
        guard !activeToken.isEmpty else { return }
        let target = targetGeneration
        Task {
            // Update the manager even if the newly selected mode cannot
            // connect. Its notes and overlays must never keep the old mode.
            await shareConnection()
            guard target == targetGeneration else { return }
            let connected = await refreshMachineState()
            guard target == targetGeneration else { return }
            if useMockTarget { mockStatusText = connected ? "Connected over \(wifiLabel)" : "Simulation not connected" }
            if !connected {
                report(encrypted ? "Encrypted Wi-Fi did not connect. Check the helper version and pairing code. Original Wi-Fi was not tried."
                                 : "Original Wi-Fi did not connect. Check the helper address, code and Wi-Fi setting.", failed: true)
            } else { report("Connected over \(wifiLabel).") }
        }
    }
    @Published var pairPort: String = ""
    @Published var connectPort: String = "" { didSet { if oldValue != connectPort { connectedDevice = "" } } }
    @Published var pairCode: String = ""
    private var trustedHelper: TrustedHelper?
    @Published var helperToken: String = "" { didSet { if oldValue != helperToken { targetChanged() } } }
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
    private var runningHelperBuild = 0
    private var missedAnswers = 0
    private var sharedConnection = ""
    @Published var hubConnected = false  // GM Hub has the same Gym Monster connection as this app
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
    @Published var commandInput: String = ""
    @Published var lastVoiceResult: String = ""
    @Published var commandWarning = false
    private let commands = MachineCommands()
    private let stickRelay = StickRelay()
    @Published private(set) var stickStatus = ""
    @Published private(set) var stickPaused = false
    var stickAvailable: Bool { machineState.reachable && machineState.stick?.mic == true && !useMockTarget }

    func openStick(_ request: StickS3Setup.Request? = nil) {
        if request == .practice, isListeningMic { stopMicListening() }
        StickS3Setup.shared.request = request
        selectedTab = "pairing"
        showStickSetup = true
    }

    func pauseStick(_ pause: Bool) {
        stickPaused = pause
        if !pause { stopMicListening() }
        syncStick()
    }

    private func syncStick() {
        guard stickAvailable, !activeToken.isEmpty, let parser else {
            if machineState.reachable && machineState.stick == nil { stickPaused = false }
            stickRelay.stop()
            stickStatus = ""
            return
        }
        guard !stickPaused else {
            stickRelay.stop()
            stickStatus = "Stick microphone paused"
            return
        }
        guard !stickRelay.running else { return }
        stopMicListening()
        let link = HelperClient(host: activeHost, port: activePort, token: activeToken, encrypted: true)
        stickRelay.start(link, status: { [weak self] in self?.stickStatus = $0 }, parse: { [weak self] ears in
            guard let self, self.stickAvailable else { return StickMatch(text: "Disconnected", actions: []) }
            return StickMatch.decide(ears, parser: parser, mode: self.machineState.mode,
                                     unit: self.machineState.unit, band: self.bandKeyword)
        }, send: { [weak self] origin in
            guard let self, self.stickRelay.current(origin) else { return }
            self.commandInput = origin.match.text
            self.runCommands(origin.match.actions.map(MachineCommands.Step.init), origin: origin)
        })
    }

    private var targetGeneration = 0
    private var stateReading = 0
    private var micGeneration = 0
    @Published var isListeningMic: Bool = false
    @Published var availableInputDevices: [AudioInputDevice] = []
    @Published private(set) var micChoice = MicChoice.load()
    @Published private var systemInputID: AudioDeviceID = 0
    private var capturingMicID: AudioDeviceID = 0
    private var micPinned = false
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
    private var nearbyTransport: ManagerTransport?
    private var pollingPhones = false
    private var handledPhones: Set<String> = []
    @Published private(set) var approvingPhones: Set<String> = []
    @Published private(set) var approvalErrors: [String: String] = [:]
    private var mockToken = ""

    private var webProcess: ManagerProcess?
    private var mockProcess: Process?
    private var parser: CommandParser?
    private var pollTimer: Timer?

    // Mac live microphone speech recognition
    private var speechRecognizer: SFSpeechRecognizer?
    private var phrases: PhraseListener?
    private let audioEngine = AVAudioEngine()
    private var audioConfigObserver: NSObjectProtocol?

    var activeHost: String { useMockTarget ? "127.0.0.1" : helperHost.trimmingCharacters(in: .whitespaces) }
    var activePort: Int { Int(useMockTarget ? "18765" : helperPort) ?? 0 }
    var activeToken: String {
        if useMockTarget { return mockServerRunning ? mockToken : "" }
        guard !pendingWifiRestore, let trustedHelper, activeHost == trustedHelper.host,
              helperPort == trustedHelper.port, helperToken == trustedHelper.token else { return "" }
        return trustedHelper.token
    }
    private var warmHelper: HelperClient?
    var helperClient: HelperClient {
        let host = activeHost, port = activePort, token = activeToken
        if let current = warmHelper, current.host == host, current.port == port,
           current.token == token, current.encrypted == helperEncrypted { return current }
        warmHelper?.close()
        let client = HelperClient(host: host, port: port, token: token, encrypted: helperEncrypted)
        warmHelper = client
        return client
    }

    private func targetChanged() {
        stickRelay.stop()
        stickStatus = ""
        stickPaused = false
        warmHelper?.close()
        warmHelper = nil
        pendingWifiRestore = false
        changedWifiMode = false
        targetGeneration &+= 1
        commands.cancel()
        micGeneration &+= 1
        if isListeningMic { stopMicListening() }
        machineState = MachineStateSnapshot()
        helperParts.removeAll()
        runningHelperVersion = ""
        runningHelperBuild = 0
        sharedConnection = ""
        hubConnected = false
        lastVoiceResult = ""
        commandWarning = false
        careStatus = ""; careFailed = false; careFailures = 0; nextCare = .distantPast
    }

    private func helperURL(_ path: String) -> URL? {
        let base = helperClient.baseURL
        guard base.scheme == "http", !activeToken.isEmpty else { return nil }
        return URL(string: path, relativeTo: base)?.absoluteURL
    }

    // With the project folder beside it, the app runs that copy and its data. Otherwise it uses the copies packed inside itself.
    private static let packed = Bundle.main.resourceURL?.path ?? ""
    var hasProject: Bool { !repoPath.isEmpty }
    private var projectPython: String? {
        hasProject && Self.complete("\(repoPath)/.venv") ? "\(repoPath)/.venv/bin/python" : nil
    }
    /// Without every package the Hub still opens, but phones can't reach it. The copy inside the app has them all.
    nonisolated static func complete(_ venv: String) -> Bool {
        let files = FileManager.default
        guard files.isExecutableFile(atPath: venv + "/bin/python") else { return false }
        return (try? files.contentsOfDirectory(atPath: venv + "/lib"))?.contains { version in
            version.hasPrefix("python") && ["flask", "requests", "cryptography"].allSatisfy {
                files.fileExists(atPath: "\(venv)/lib/\(version)/site-packages/\($0)/__init__.py")
            }
        } ?? false
    }
    var managerPath: String { projectPython != nil || !FileManager.default.fileExists(atPath: "\(Self.packed)/OpenManager/app.py") ? repoPath : "\(Self.packed)/OpenManager" }
    var pythonBin: String {
        let inside = "\(Self.packed)/python/bin/python3"
        return projectPython ?? (FileManager.default.isExecutableFile(atPath: inside) ? inside : "/opt/homebrew/bin/python3")
    }
    /// Where Open Manager keeps its data. nil means the project folder, as it always was.
    var managerDataPath: String? {
        if let given = ProcessInfo.processInfo.environment["OPENGM_DATA_DIR"], !given.isEmpty { return given }
        if managerPath == repoPath { return nil }
        if hasProject { return repoPath }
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

    init(startServices: Bool = true, wifiPreferences: UserDefaults = .standard) {
        self.wifiPreferences = wifiPreferences
        helperEncrypted = wifiPreferences.bool(forKey: "helperEncrypted")
        // An offscreen UI test supplies its own model, manager and preferences.
        guard startServices else { return }
        resolveRepoPath()
        loadParser()
        loadSavedSettings()
        if helperToken.isEmpty {
            helperToken = generateToken()
        }
        appendLog(&appLogs, hasProject ? "OpenGM ready. Project: \(repoPath)" : "OpenGM ready. Using the copies inside the app.")
        refreshInputDevices()
        audioConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshInputDevices()
                if self.isListeningMic { self.restartListening() }
            }
        }
        MicHardware.watch { [weak self] in Task { @MainActor in self?.refreshInputDevices() } }
        startHealthPolling()
        DispatchQueue.main.async { [weak self] in
            self?.startWebManager()
        }
        browser.onProblem = { [weak self] in self?.networkProblem = $0 }
        browser.onChange = { [weak self] in self?.found($0) }
    }

    private func localIPv4() -> String {
        var addr = "127.0.0.1"
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = ptr {
                if let address = cur.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) {
                    let name = String(cString: cur.pointee.ifa_name)
                    if name == "en0" || name == "en1" {
                        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        getnameinfo(address, socklen_t(address.pointee.sa_len),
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

    private func publishTransport(for process: ManagerProcess) async {
        let base = HubModel.web
        guard let url = URL(string: base + "/api/v1/nearby-pairing/transport") else { return }
        let reply = try? await HubModel.session.data(for: URLRequest(url: url, timeoutInterval: 5))
        guard webProcess === process, process.running, webServerRunning, base == HubModel.web else { return }
        guard let (data, response) = reply, (response as? HTTPURLResponse)?.statusCode == 200,
              let transport = ManagerTransport.read(data, excluding: managerPort) else {
            webStatusText = "Running on this Mac. Secure phone pairing is unavailable. Restart Web Manager to retry."
            return
        }
        nearbyTransport = transport
        let hostName = Host.current().localizedName ?? "OpenGM-Mac"
        let address = localIPv4()
        let svc = NetService(domain: "local.", type: "_opengm._tcp.", name: "OpenGM-\(hostName)", port: Int32(transport.port))
        let txt = transport.record(name: hostName, address: address)
        guard svc.setTXTRecord(NetService.data(fromTXTRecord: txt)) else {
            webStatusText = "Running on this Mac. Open Access and exports to pair your phone manually."
            return
        }
        svc.publish()
        bonjourService = svc
        advertising = true
        appendLog(&appLogs, "Published secure phone pairing through Bonjour.")
    }

    private func pollPendingPairing() async {
        guard let transport = nearbyTransport, webServerRunning, !pollingPhones,
              let url = URL(string: HubModel.web + "/api/v1/nearby-pairing/pending") else { return }
        pollingPhones = true
        defer { pollingPhones = false }
        guard let (data, response) = try? await HubModel.session.data(for: URLRequest(url: url, timeoutInterval: 4)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONDecoder().decode(PendingPairList.self, from: data),
              nearbyTransport == transport else { return }
        let requests = list.requests.filter { $0.requiresCode && !handledPhones.contains($0.id) }
        handledPhones.formIntersection(list.requests.map(\.id))
        pendingPairRequests = requests
        approvalErrors = approvalErrors.filter { id, _ in requests.contains { $0.id == id } }
    }

    private var phoneHelper: TrustedHelper? {
        guard machineState.reachable else { return nil }
        return TrustedHelper(host: activeHost, port: String(activePort), token: activeToken, encrypted: helperEncrypted)
    }

    var phoneAccess: String {
        if phoneHelper == nil { return "Manager access only" }
        return (useMockTarget ? "Manager and pretend machine" : "Manager and Gym Monster controls") + " · " + wifiLabel
    }

    func decidePairing(_ req: PendingPairRequest, allow: Bool, code: String = "") {
        guard let transport = nearbyTransport, webServerRunning, pendingPairRequests.contains(req),
              !approvingPhones.contains(req.id),
              let body = req.decision(allow: allow, code: code, helper: phoneHelper) else { return }
        approvingPhones.insert(req.id)
        approvalErrors[req.id] = nil
        Task {
            defer { approvingPhones.remove(req.id) }
            let result = await pairingCall("/decide", body)
            guard transport == nearbyTransport else { return }
            guard result["state"] as? String == (allow ? "approved" : "denied") else {
                approvalErrors[req.id] = "Check the code on this phone. If it expired, start pairing again."
                return
            }
            handledPhones.insert(req.id)
            pendingPairRequests.removeAll { $0.id == req.id }
            if allow { phoneReady = true }
            appendLog(&appLogs, allow ? "Approved a verified phone." : "Denied a phone request.")
        }
    }

    private func pairingCall(_ path: String, _ body: [String: Any]) async -> [String: Any] {
        guard nearbyTransport != nil, webServerRunning, let process = webProcess, process.running,
              let url = URL(string: HubModel.web + "/api/v1/nearby-pairing" + path) else { return [:] }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await HubModel.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              process === webProcess, process.running else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// A cable install is authorized locally. Never give a phone the desktop's
    /// HTTP listener, and never fall back to a previously saved helper.
    private func pairingForInstall(_ phone: String) async -> Data? {
        let address = localIPv4(), target = targetGeneration
        guard let transport = nearbyTransport, address != "127.0.0.1" else { return nil }
        let helper = phoneHelper
        let name = String(phone.filter { !$0.isNewline }.prefix(64)), proof = generateToken() + generateToken()
        let hash = SHA256.hash(data: Data(proof.utf8)).map { String(format: "%02x", $0) }.joined()
        guard let id = await pairingCall("", ["action": "begin", "name": name, "proof": hash])["id"] as? String,
              transport == nearbyTransport, targetGeneration == target else { return nil }
        let local = PendingPairRequest(id: id, name: name, address: "127.0.0.1", requiresCode: false)
        guard let decision = local.decision(allow: true, helper: helper),
              await pairingCall("/decide", decision)["state"] as? String == "approved",
              transport == nearbyTransport, target == targetGeneration else { return nil }
        let result = await pairingCall("", ["action": "check", "id": id, "proof": proof, "claim": true])
        guard result["state"] as? String == "paired", let token = result["manager_token"] as? String,
              transport == nearbyTransport, target == targetGeneration,
              let given = transport.credentials(address: address, name: Host.current().localizedName ?? "Open GM on your Mac",
                                                token: token, helper: helper) else { return nil }
        return try? JSONSerialization.data(withJSONObject: given)
    }

    private func resolveRepoPath() {
        // The project folder sits beside the app, under whatever name it was cloned as.
        let beside = Bundle.main.bundleURL.deletingLastPathComponent()
        let isProject = { (path: String) in FileManager.default.fileExists(atPath: "\(path)/app.py") && FileManager.default.fileExists(atPath: "\(path)/helper-android") }
        // A downloaded app must never execute a random neighbouring project's Python.
        // A local development build can explicitly name its adjacent checkout.
        if let value = ProcessInfo.processInfo.environment["OPENGM_PROJECT"], !value.isEmpty, isProject(value) {
            repoPath = value
        } else if let name = Bundle.main.object(forInfoDictionaryKey: "OpenGMDevelopmentProject") as? String,
                  name == URL(fileURLWithPath: name).lastPathComponent, !name.isEmpty,
                  isProject(beside.appendingPathComponent(name).path) {
            repoPath = beside.appendingPathComponent(name).path
        } else if !FileManager.default.fileExists(atPath: "\(Self.packed)/OpenManager/app.py") {
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            repoPath = [cwd.path, cwd.deletingLastPathComponent().path].first(where: isProject) ?? ""
        }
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

    func loadSavedSettings() {
        let d = wifiPreferences
        if let h = d.string(forKey: "helperHost"), !h.isEmpty { helperHost = h }
        if let p = d.string(forKey: "helperPort"), !p.isEmpty { helperPort = p }
        if let t = d.string(forKey: "helperToken"), !t.isEmpty { helperToken = t }
        trustedHelper = TrustedHelper(host: helperHost, port: helperPort, token: helperToken)
        // Do not prewarm an old HTTP connection while the Manager is starting.
        pendingWifiRestore = trustedHelper != nil
        if let m = d.string(forKey: "gymModel"), !m.isEmpty { gymModel = m == "gm2s" ? "gm2" : m }  // 2 and 2S were separate choices once
        if let f = d.string(forKey: "firmwareTrack"), !f.isEmpty { firmwareTrack = f }
    }

    func saveSettings() {
        let d = wifiPreferences
        if let trustedHelper {
            d.set(trustedHelper.host, forKey: "helperHost")
            d.set(trustedHelper.port, forKey: "helperPort")
            d.set(trustedHelper.token, forKey: "helperToken")
        }
        d.set(gymModel, forKey: "gymModel")
        d.set(firmwareTrack, forKey: "firmwareTrack")
    }

    func useHelperCode() {
        helperHost = helperHost.trimmingCharacters(in: .whitespacesAndNewlines)
        helperToken = helperToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let helper = TrustedHelper(host: helperHost, port: helperPort, token: helperToken) else {
            return report("Check the local address and pairing code shown in Open GM Helper.", failed: true)
        }
        useMockTarget = false
        pendingWifiRestore = false
        let previous = trustedHelper
        trustedHelper = helper
        let target = targetGeneration
        report("Checking the pairing code…")
        Task {
            let connected = await refreshMachineState()
            guard target == targetGeneration else { return }
            if connected {
                saveSettings()
                report("Connected to Open GM Helper.")
            } else {
                trustedHelper = previous
                report("The helper did not accept this connection. Check its address and pairing code.", failed: true)
            }
        }
    }

    @discardableResult
    func generateToken() -> String {
        let key = SymmetricKey(size: .bits256)
        let tok = key.withUnsafeBytes { Data($0) }.base64EncodedString()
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
        guard !webServerRunning, !webStarting else { return }
        if let test = ProcessInfo.processInfo.environment["OPENGM_MANAGER_URL"], !test.isEmpty {
            do {
                let url = try ManagerProcess.testingAddress(test)
                managerPort = URL(string: url)?.port ?? 5001
                HubModel.configure(url)
                webStatusText = "Using a local test server"
                webServerRunning = true
                Task { await restoreManagerWifiMode() }
            } catch { webStatusText = error.localizedDescription }
            return
        }
        let proc = ManagerProcess()
        webProcess = proc
        webStarting = true
        webStatusText = "Starting…"
        let environment = ProcessInfo.processInfo.environment.merging(managerEnvironment) { $1 }
        Task { [self] in
            guard webProcess === proc else { return }
            do {
                let port = try await proc.start(python: pythonBin, folder: managerPath,
                    environment: environment, nearby: true, log: { [weak self] line in
                        guard let self else { return }
                        self.appendLog(&self.webLogs, line)
                    }, stopped: { [weak self] process, status in
                        guard let self, self.webProcess === process else { return }
                        self.clearWebManager("Stopped (code \(status)). Check the Web Manager log and try again")
                    })
                guard webProcess === proc, proc.running else { proc.stop(); return }
                managerPort = port
                HubModel.configure("http://127.0.0.1:\(port)")
                webStarting = false
                webStatusText = "Running on \(HubModel.web)"
                webServerRunning = true
                await restoreManagerWifiMode()
                guard webProcess === proc, proc.running else { return }
                await publishTransport(for: proc)
                guard webProcess === proc, proc.running else { return }
                appendLog(&appLogs, "Started Web Manager & GM Hub (PID \(proc.pid)).")
            } catch {
                guard webProcess === proc else { return }
                clearWebManager(error.localizedDescription)
                appendLog(&webLogs, "Launch error: \(error.localizedDescription)")
            }
        }
    }

    private func clearWebManager(_ status: String) {
        webProcess = nil
        webStarting = false
        webServerRunning = false
        webStatusText = status
        nearbyTransport = nil
        pendingPairRequests.removeAll()
        approvingPhones.removeAll()
        handledPhones.removeAll()
        approvalErrors.removeAll()
        bonjourService?.stop()
        bonjourService = nil
        advertising = false
        sharedConnection = ""
        hubConnected = false
        HubModel.configure("")
    }

    func stopWebManager() {
        guard HubModel.shared.confirmClosingEditor("Stop Web Manager") else { return }
        let proc = webProcess
        clearWebManager("Stopped")
        proc?.stop()
        appendLog(&appLogs, "Stopped Web Manager.")
    }

    func startMockServer() {
        guard mockProcess == nil else { return }
        let proc = Process(), input = Pipe()
        proc.executableURL = URL(fileURLWithPath: pythonBin)
        proc.arguments = ["-I", "-B", "-u", "bridge/gm_wifi_bridge.py", "mock-server",
                          "--host", "0.0.0.0", "--port", "18765", "--token-stdin"]
        proc.currentDirectoryURL = URL(fileURLWithPath: managerPath)
        proc.environment = ManagerProcess.childEnvironment(ProcessInfo.processInfo.environment.merging(managerEnvironment) { $1 })
        proc.standardInput = input
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] p in
            Task { @MainActor in
                guard let self, self.mockProcess === p else { return }
                self.mockServerRunning = false
                self.mockToken = ""
                self.targetChanged()
                self.mockStatusText = "Stopped. Check that Python has cryptography installed and both mock ports are free."
                self.mockProcess = nil
            }
        }
        let token = generateToken()
        do {
            try proc.run()
            try input.fileHandleForWriting.write(contentsOf: Data((token + "\n").utf8))
            try input.fileHandleForWriting.close()
            mockProcess = proc
            mockToken = token
            mockServerRunning = true
            if useMockTarget { targetChanged() } else { useMockTarget = true }
            mockStatusText = "Starting simulation…"
            appendLog(&appLogs, "Started the pretend Gym Monster (PID \(proc.processIdentifier)).")
            Task {
                for _ in 0..<5 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard mockProcess === proc, proc.isRunning, useMockTarget else { return }
                    if await refreshMachineState(), mockProcess === proc {
                        mockStatusText = "Connected over \(wifiLabel)"
                        return
                    }
                }
                if mockProcess === proc { mockStatusText = "The simulation did not respond. Stop and restart it." }
            }
        } catch {
            if proc.isRunning { proc.terminate() }
            mockStatusText = "Could not start the simulation."
            appendLog(&mockLogs, "Check the bundled Python and try again.")
        }
    }

    func stopMockServer() {
        mockProcess?.terminate()
        mockProcess = nil
        mockServerRunning = false
        mockToken = ""
        // Stopping a simulation must never silently arm the real machine.
        if useMockTarget { targetChanged() }
        mockStatusText = "Stopped"
        appendLog(&appLogs, "Stopped Mock Gym Monster.")
    }

    func shutdownAll() {
        stickRelay.stop()
        commands.cancel()
        warmHelper?.close()
        warmHelper = nil
        stopMicListening()
        pollTimer?.invalidate()
        bonjourService?.stop()
        webProcess?.stop()
        mockProcess?.terminate()
        browser.stop()
        if gymServerStart != nil {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: adbBin)
            p.arguments = ["kill-server"]
            p.environment = ProcessInfo.processInfo.environment.merging(Self.gymServer) { $1 }
            try? p.run()
        }
    }

    // MARK: - Polling & Live State

    private func startHealthPolling() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                if self?.pendingWifiRestore == true { await self?.restoreManagerWifiMode() }
                await self?.refreshMachineState()
                await self?.shareConnection()
                await self?.pollPendingPairing()
                await self?.refreshHelperParts()
                await self?.checkStillConnected()
                await self?.careForHelper()
            }
        }
    }

    private func managerWifiSettings(at url: URL) async -> ManagerWifiSettings? {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        guard let (data, answer) = try? await HubModel.session.data(for: request),
              (answer as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(ManagerWifiSettings.self, from: data)
    }

    /// Adopt a selection made in this Manager only for the same paired
    /// endpoint. Never transfer a pairing code to a newly entered address.
    func restoreManagerWifiMode() async {
        let target = targetGeneration, manager = HubModel.web
        guard webServerRunning, !useMockTarget, !sharingHelper, !changedWifiMode,
              pendingWifiRestore || !activeToken.isEmpty,
              let url = URL(string: manager + "/api/v1/helper/config"),
              let saved = await managerWifiSettings(at: url),
              target == targetGeneration, manager == HubModel.web, webServerRunning,
              !sharingHelper, !changedWifiMode else { return }
        pendingWifiRestore = false
        guard saved.matches(activeHost, port: activePort), saved.encrypted != helperEncrypted else { return }
        helperEncrypted = saved.encrypted
        wifiPreferences.set(saved.encrypted, forKey: "helperEncrypted")
        targetChanged()
    }

    /// Gives the Web Manager the connection this app uses, so GM Hub never needs pairing of its own.
    private func shareConnection() async {
        guard webServerRunning else { sharedConnection = ""; if hubConnected { hubConnected = false }; return }
        let target = targetGeneration, manager = HubModel.web
        let now = "\(activeHost):\(activePort):\(helperEncrypted):\(activeToken)"
        guard !sharingHelper, machineState.reachable || changedWifiMode, now != sharedConnection,
              let helper = TrustedHelper(host: activeHost, port: String(activePort), token: activeToken, encrypted: helperEncrypted),
              let url = URL(string: manager + "/api/v1/helper/config") else { return }
        sharingHelper = true
        defer {
            sharingHelper = false
            if changedWifiMode && target != targetGeneration { Task { await shareConnection() } }
        }
        if helper.encrypted {
            // Older managers ignore an unknown mode flag. Do not pass them a
            // helper token when the owner has requested encrypted traffic.
            guard await managerWifiSettings(at: url) != nil else { return }
        }
        guard target == targetGeneration, webServerRunning, HubModel.web == manager else { return }
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: helper.managerFields)
        guard let (data, answer) = try? await HubModel.session.data(for: req), (answer as? HTTPURLResponse)?.statusCode == 200,
              let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              receipt["saved"] as? Bool == true,
              let saved = await managerWifiSettings(at: url),
              saved.matches(helper.host, port: activePort), saved.encrypted == helper.encrypted else { return }
        guard target == targetGeneration, webServerRunning, manager == HubModel.web else { return }
        changedWifiMode = false
        sharedConnection = now
        hubConnected = true
    }

    @discardableResult func refreshMachineState() async -> Bool {
        stateReading &+= 1
        let reading = stateReading, target = targetGeneration
        defer { if reading == stateReading && target == targetGeneration { syncStick() } }
        guard let url = helperURL("/state") else { machineState.reachable = false; return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.8
        do {
            let (data, resp) = try await helperClient.data(for: req)
            guard reading == stateReading, target == targetGeneration else { return false }
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj.keys.contains("mode"), obj.keys.contains("weight_on"), obj["error"] == nil else {
                machineState.reachable = false
                return false
            }
            machineState = MachineStateSnapshot(
                mode: obj["mode"] as? String ?? "free_lift",
                weightOn: obj["weight_on"] as? Bool ?? false,
                weightKnown: obj["weight_on"] is Bool && obj["weight_value"] is Double,
                weightValue: obj["weight_value"] as? Double ?? 0,
                extraWeightValue: obj["extra_weight_value"] as? Double ?? 0,
                unit: obj["unit"] as? String ?? "lbs",
                implement: obj["implement"] as? String ?? "",
                resistanceMode: obj["resistance_mode"] as? String ?? "",
                assistance: obj["assistance"] as? String ?? "zero",
                pilatesBands: obj["pilates_bands"] as? [String] ?? [],
                rowingLevel: obj["rowing_level"] as? Int ?? 1,
                exerciseName: obj["exercise_name"] as? String ?? "",
                activeNote: obj["active_note"] as? String ?? "",
                reachable: true,
                controllerReady: obj["controller_ready"] as? Bool ?? false,
                touchReady: obj["touch_ready"] as? Bool ?? true,
                stick: useMockTarget ? nil : StickReading(obj["sticks3"]),
                skipRest: SkipRest(obj["auto_skip_rest"]),
                isMock: useMockTarget
            )
            return true
        } catch {
            if reading == stateReading, target == targetGeneration { machineState.reachable = false }
            return false
        }
    }

    // MARK: - Voice & Direct Control

    /// No amounts: a hint of "fifteen" turns a spoken "ten" into fifteen.
    static let speechHints = ["stop", "turn the weights on", "turn the weights off", "turn on the weights", "turn off the weights", "set the weights to", "heavier", "lighter", "spotter", "add", "remove", 
                              "turn on", "turn off", "pounds", "kilos"]

    /// Each recogniser offers several readings.
    /// "turn_on" or "turn_off" when these words are only that.
    private func quick(_ ears: [[String]]) -> String? {
        guard case .use(let text) = Hearing.decide(ears, command: does) else { return nil }
        return parse(text).flatMap { StickMatch.quick($0.actions) }
    }

    /// `did` was already sent at a pause in the same phrase.
    func heard(_ ears: [[String]], after did: String? = nil) {
        if let did {
            var match = StickMatch(text: "", actions: [])
            if case .use(let text) = Hearing.decide(ears, command: does) { match = StickMatch(text: text, actions: parse(text)?.actions ?? []) }
            guard let rest = match.after(did, ears), !rest.actions.isEmpty else { return }
            commandInput = rest.text
            runCommands(rest.actions.map(MachineCommands.Step.init))
            return
        }
        switch Hearing.decide(ears, command: does) {
        case .use(let text), .nothing(let text?):
            commandInput = text
            parseAndSendUtterance(text)
        case .unsure(let a, let b):
            commandInput = a
            lastVoiceResult = "That sounded like “\(a)” or “\(b)”. Nothing changed. Say it again."
            commandWarning = true
        case .nothing(nil): break
        }
    }

    private func parse(_ text: String) -> ParseResult? {
        parser?.parse(text, mode: voiceMode, wakeWordEnabled: wakeWordEnabled, wakeWord: wakeWord, bandKeyword: bandKeyword, defaultUnit: machineState.unit)
    }
    private func does(_ text: String) -> String? { parse(text)?.does }

    #if DEBUG
    func wouldDo(_ ears: [[String]]) -> String {
        if parser == nil { loadParser() }
        switch Hearing.decide(ears, command: does) {
        case .use(let text): return does(text) ?? ""
        case .unsure(let a, let b): return "unsure: \(a) or \(b)"
        case .nothing: return "not a command"
        }
    }
    #endif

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
            bandKeyword: bandKeyword,
            defaultUnit: machineState.unit
        )
        if debugRecording { debugSession.log("utterance:\(text)|matched:\(result.matched)") }
        guard result.matched else {
            lastVoiceResult = "Ignored (\(voiceMode)): \(result.reason ?? "unrecognized")" + (Hearing.tip(text).map { ". " + $0 } ?? "")
            appendLog(&appLogs, lastVoiceResult)
            return
        }
        let summary = result.actions.map { a -> String in
            if !a.bands.isEmpty { return "\(a.action)(\(a.bands.joined(separator: ",")))" }
            return a.action
        }.joined(separator: " → ")
        lastVoiceResult = "Matched: \(summary)"
        appendLog(&appLogs, "Voice → \(summary)")
        runCommands(result.actions.map(MachineCommands.Step.init))
    }

    func sendCommand(_ action: String, params: [String: Any] = [:]) {
        runCommands([.init(action, params)])
    }

    private func runCommands(_ steps: [MachineCommands.Step], origin: StickOrigin? = nil) {
        let client = helperClient, target = targetGeneration
        guard client.baseURL.scheme == "http", !client.token.isEmpty else {
            lastVoiceResult = "Connect to your Gym Monster first."
            commandWarning = true
            return
        }
        Task(priority: steps.contains { $0.action == "turn_off" } ? .high : .userInitiated) {
            guard target == targetGeneration else { return }
            await commands.run(steps, send: { step, stillCurrent in
                guard target == targetGeneration else { throw CancellationError() }
                if step.action == "turn_on" {
                    // Never use an old screen reading to enable real resistance.
                    let fresh = await refreshMachineState()
                    guard target == targetGeneration else { throw CancellationError() }
                    guard fresh, machineState.reachable, machineState.weightKnown, !machineState.weightOn,
                          machineState.isMock || machineState.controllerReady else {
                        throw LinkError("Check the weight and controller on the machine before turning it on.")
                    }
                }
                guard stillCurrent() else { throw CancellationError() }
                let data: Data
                if let origin {
                    guard stickAvailable, stickRelay.current(origin) else { throw CancellationError() }
                    stickRelay.report("sent", origin)
                    data = try await origin.send(step)
                } else {
                    data = try await client.sendCommand(step.action, params: step.params)
                }
                guard target == targetGeneration else { throw CancellationError() }
                guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw LinkError("No confirmation from the machine. Check its screen.")
                }
                return reply
            }, message: { line, warning in
                if let origin {
                    guard stickRelay.current(origin) else { return }
                    stickRelay.report(warning ? "failed" : "done", origin)
                    stickStatus = "“\(origin.match.text)” · " + line
                }
                lastVoiceResult = line
                commandWarning = warning
                appendLog(&appLogs, line)
            })
            if target == targetGeneration { await refreshMachineState() }
        }
    }

    private func updateHelper(_ name: String, request: URLRequest) async {
        let target = targetGeneration
        do {
            let (data, response) = try await helperClient.data(for: request)
            guard target == targetGeneration else { return }
            let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard (response as? HTTPURLResponse)?.statusCode == 200, reply?["ok"] as? Bool == true else {
                throw LinkError("The helper did not confirm the change.")
            }
            lastVoiceResult = "\(name) updated."
            commandWarning = false
        } catch {
            guard target == targetGeneration else { return }
            lastVoiceResult = "\(name) could not be updated. \(error.localizedDescription)"
            commandWarning = true
        }
        appendLog(&appLogs, lastVoiceResult)
    }

    func pushOverlays() async {
        guard let url = helperURL("/overlays") else { lastVoiceResult = "Connect to your Gym Monster first."; commandWarning = true; return }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "stats_bar": overlayStatsBar,
            "exercise_card": overlayExerciseCard,
            "progress_panel": overlayProgressPanel,
            "custom_note_banner": overlayCustomNote
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: body) else {
            lastVoiceResult = "Check the values and try again."; commandWarning = true; return
        }
        req.httpBody = encoded
        await updateHelper("Overlays", request: req)
    }

    func setSkipRest(_ on: Bool) async {
        guard let url = helperURL("/auto-skip-rest") else { lastVoiceResult = "Connect to your Gym Monster first."; commandWarning = true; return }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{\"enabled\":\(on)}".utf8)
        await updateHelper("Auto Skip Rest", request: req)
        await refreshMachineState()
    }

    func pushAutoExtraWeight() async {
        guard let url = helperURL("/auto-extra-weight") else { lastVoiceResult = "Connect to your Gym Monster first."; commandWarning = true; return }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "enabled": aewEnabled,
            "target_pct": aewTargetPct,
            "barbell_min": aewBarbellMin,
            "barbell_max": aewBarbellMax,
            "non_barbell_min": aewNonBarbellMin,
            "non_barbell_max": aewNonBarbellMax,
            "unit": machineState.unit
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: body) else {
            lastVoiceResult = "Check the values and try again."; commandWarning = true; return
        }
        req.httpBody = encoded
        await updateHelper("Auto Extra Weight", request: req)
    }

    // MARK: - Live Mac Microphone (Speech Framework + CoreAudio Input Selection)

    func refreshInputDevices() {
        let found = MicHardware.devices()
        var choice = micChoice
        choice.noticed(found, before: availableInputDevices)
        if found != availableInputDevices { availableInputDevices = found }
        if choice != micChoice {
            micChoice = choice
            choice.save()
        }
        let standard = MicHardware.defaultInput
        if standard != systemInputID { systemInputID = standard }
        followMic()
    }

    /// nil goes back to automatic.
    func chooseMic(_ device: AudioInputDevice?) {
        micChoice.choose(device)
        micChoice.save()
        followMic()
    }

    var micName: String {
        micChoice.active(availableInputDevices)?.name ??
            availableInputDevices.first { $0.id == systemInputID }?.name ?? "No microphone connected"
    }

    private var micID: AudioDeviceID { micChoice.active(availableInputDevices)?.id ?? systemInputID }

    private func followMic() {
        if isListeningMic, capturingMicID != micID { restartListening() }
    }

    private func restartListening() {
        stopMicListening()
        let generation = micGeneration
        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if micGeneration == generation { beginAudioCapture() }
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
        if stickAvailable { pauseStick(true) }
        micGeneration &+= 1
        let generation = micGeneration
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self, self.micGeneration == generation else { return }
                guard status == .authorized else {
                    self.lastVoiceResult = "Speech recognition permission not granted."
                    return
                }
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    self.lastVoiceResult = "Allow microphone access in System Settings to listen."
                    return
                }
                guard self.micGeneration == generation else { return }
                self.beginAudioCapture()
            }
        }
    }

    private func beginAudioCapture() {
        guard !stickRelay.running else { return }
        refreshInputDevices()
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.isAvailable else {
            lastVoiceResult = "Speech recognizer unavailable."
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            lastVoiceResult = "On-device English speech recognition is unavailable. Use the buttons or type a command."
            commandWarning = true
            return
        }
        speechRecognizer = recognizer
        phrases?.stop()
        let listener = PhraseListener(recognise: PhraseListener.onDevice(recognizer, hints: [wakeWord] + Self.speechHints))
        let generation = micGeneration
        var did = ""
        listener.onEarly = { [weak self] words in
            guard let self, self.isListeningMic, self.micGeneration == generation, let command = self.quick(words) else { return nil }
            return { did = command; self.heard(words) }
        }
        listener.onPhrase = { [weak self, weak listener] words in
            guard let self, self.isListeningMic, self.micGeneration == generation else { return }
            self.heard(words, after: listener?.continued == true ? did : nil)
        }
        listener.onProblem = { [weak self] text in
            guard let self, self.isListeningMic, self.micGeneration == generation else { return }
            self.lastVoiceResult = text
            self.commandWarning = true
        }
        phrases = listener

        let inputNode = audioEngine.inputNode
        capturingMicID = micID
        // Leave macOS's own input alone until a different one was needed.
        if capturingMicID != 0, micPinned || micChoice.active(availableInputDevices) != nil, let unit = inputNode.audioUnit {
            var devID = capturingMicID
            micPinned = true
            let set = AudioUnitSetProperty(
                unit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            guard set == noErr else {
                phrases = nil
                lastVoiceResult = "This Mac couldn’t use \(micName). Connect it again or pick another microphone."
                commandWarning = true
                return
            }
        }
        let format = inputNode.outputFormat(forBus: 0)
        // Guard against 0 Hz / 0 ch transient format during USB-C RX hot-plug (Hollyland / DJI / BOYA)
        guard format.sampleRate > 0 && format.channelCount > 0 else {
            lastVoiceResult = "Selected mic reported 0 Hz — check USB-C receiver or choose another mic."
            return
        }
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buf, _ in
            listener.hear(buf)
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
            lastVoiceResult = "Listening on \(micName)…"
        } catch {
            stopMicListening()
            lastVoiceResult = "Mic error: \(error.localizedDescription)"
        }
    }

    func stopMicListening() {
        micGeneration &+= 1
        guard isListeningMic || phrases != nil else { return }
        isListeningMic = false
        micLevel = 0
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        phrases?.stop()
        phrases = nil
    }

    // MARK: - ADB Wi-Fi Pairing & Provisioning

    /// Output goes to a file: adb leaves a server running that would keep a pipe open forever.
    private func runCommand(_ executable: String, _ args: [String], timeout: TimeInterval = 600, env: [String: String] = [:]) async -> (Int32, String) {
        let cwd = hasProject ? repoPath : NSTemporaryDirectory()
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("opengm-\(UUID().uuidString).log")
                FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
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

    /// The Gym Monster gets an adb server of this app's own. macOS decides who may use the local network by which app started
    /// a program, so a shared server left behind by some other app can be refused while this app is allowed.
    /// It stays off USB: looking through plugged-in phones can hold it up for half a minute, longer than any command waits.
    private static let gymServer = ["ANDROID_ADB_SERVER_PORT": "15137", "ADB_USB": "0", "ADB_EMU": "0", "ADB_MDNS_AUTO_CONNECT": "0"]
    private var gymServerStart: Task<Void, Never>?
    private func gymADB(_ args: [String], timeout: TimeInterval = 600) async -> (Int32, String) {
        if gymServerStart == nil {
            gymServerStart = Task {
                _ = await runCommand(adbBin, ["kill-server"], timeout: 10, env: Self.gymServer)  // one left by an earlier run
                _ = await runCommand(adbBin, ["start-server"], timeout: 20, env: Self.gymServer)
            }
        }
        await gymServerStart?.value
        return await runCommand(adbBin, args, timeout: timeout, env: Self.gymServer)
    }

    // MARK: - Looking after the helper

    @Published var careStatus = ""
    @Published var careFailed = false
    private var nextCare = Date.distantPast
    private var careFailures = 0
    private var lookingForPairing = false

    private func readForCare() async -> HelperCare.Reading? {
        guard let h = await helperRequest("GET", "/health"), let parts = h["capabilities"] as? [String: Any],
              let state = await helperRequest("GET", "/state") else { return nil }
        let on = parts.compactMapValues { $0 as? Bool }
        let scan = on["accessibility"] == true ? await helperRequest("GET", "/scan") : nil
        helperParts = on
        runningHelperVersion = h["version"] as? String ?? ""
        runningHelperBuild = h["build"] as? Int ?? 0
        helperInstalled = true
        return .init(version: runningHelperVersion, build: runningHelperBuild, accessibility: on["accessibility"] == true, touch: on["touch"] == true,
                     canOpen: on["remote_care"] == true, selfCare: on["self_care"] == true, page: state["page"] as? String, weightOn: state["weight_on"] as? Bool,
                     scanning: scan?["state"] as? String == "running")
    }

    private func makeCare() -> HelperCare {
        let host = activeHost, target = targetGeneration
        return HelperCare(machine: .init(
            adb: { await self.gymADB($0, timeout: $1) },
            open: { on in
                guard target == self.targetGeneration else { return false }
                return await self.helperRequest("POST", "/debugging", ["enabled": on])?["ok"] as? Bool == true
            },
            endpoints: { target == self.targetGeneration ? self.debuggableDevices.filter { $0.host == host }.map(\.endpoint).reversed() : [] },
            read: { target == self.targetGeneration ? await self.readForCare() : nil }
        ), apk: helperApkPath, packed: Self.helperBuild, startTouch: Self.startTouch, turnOnScreenControl: Self.turnOnScreenControl)
    }

    func showStickSetupOnMachine() async -> String {
        guard !useMockTarget, !activeToken.isEmpty, !isBusyADB else {
            return "Connect your real Gym Monster in Wi-Fi Pairing and wait for any update to finish."
        }
        let target = targetGeneration
        isBusyADB = true
        defer {
            isBusyADB = false
            if !lookingForPairing { browser.stop() }
        }
        guard let current = await readForCare(), target == targetGeneration, current.canOpen,
              current.page == "home", current.safeToUpdate, !current.scanning,
              current.build > 0 else {
            return "Wake the machine and return to Speediance home with resistance off. Wait for the helper to update and try again."
        }
        if !browser.running { browser.start() }
        do {
            try await makeCare().run(.showStickSetup)
            return "Plug in your Stick. If Android asks, allow Open GM Helper to access it."
        } catch { return error.localizedDescription }
    }

    /// Runs with the polling, whichever tab is open.
    func careForHelper() async {
        guard !useMockTarget, !isBusyADB, machineState.reachable, Date() >= nextCare else { return }
        let host = activeHost, target = targetGeneration, key = "lastDebugConnection \(host)"
        nextCare = Date().addingTimeInterval(HelperCare.delay(afterFailures: careFailures))
        guard let reading = await readForCare(), target == targetGeneration, !isBusyADB else { return }
        guard let job = HelperCare.job(reading, packed: Self.helperBuild, lastConnection: UserDefaults.standard.object(forKey: key) as? Date) else {
            careFailures = 0; careFailed = false; careStatus = ""
            return
        }
        isBusyADB = true
        if !browser.running { browser.start() }
        careFailed = false
        careStatus = job == .update ? "Updating the helper on your Gym Monster…" : job == .touch ? "Starting touch control again…" : ""
        let care = makeCare()
        do {
            try await care.run(job)
            careFailures = 0
            careStatus = ""
            UserDefaults.standard.set(Date(), forKey: key)
            appendLog(&adbLogs, job == .update ? "helper updated to \(Self.helperVersion)" : job == .touch ? "touch control started again" : "pairing kept fresh")
        } catch {
            careFailures += 1
            careFailed = true
            careStatus = error.localizedDescription
            appendLog(&adbLogs, "helper care: \(error.localizedDescription)")
        }
        nextCare = Date().addingTimeInterval(HelperCare.delay(afterFailures: careFailures))
        isBusyADB = false
        if !lookingForPairing { browser.stop() }
    }

    #if DEBUG
    /// The same care as in the running app, without its window, web server or saved settings.
    func careForLiveTest(repo: String, host: String, token: String) async throws {
        repoPath = repo
        helperHost = host
        helperToken = token
        guard let helper = TrustedHelper(host: host, port: "8765", token: token) else { throw LinkError("Bad address or code.") }
        trustedHelper = helper
        browser.onChange = { [weak self] in self?.discoveredDevices = $0 }
        isBusyADB = false
        guard await refreshMachineState() else { throw LinkError("The helper did not answer.") }
        await careForHelper()
        await refreshMachineState()
        _ = await runCommand(adbBin, ["kill-server"], timeout: 10, env: Self.gymServer)
    }
    #endif

    var pairingScreens: [DiscoveredDevice] { discoveredDevices.filter { $0.serviceType.contains("pairing") } }
    var debuggableDevices: [DiscoveredDevice] { discoveredDevices.filter { $0.serviceType.contains("connect") } }
    var usesKeyboardRoute: Bool { gymModel == "gm2" || firmwareTrack == "3.17" }

    func startLooking() { lookingForPairing = true; networkProblem = ""; browser.start(); resumeOpenConnection() }

    /// The Gym Monster can stay connected after it stops announcing itself, so ask adb as well as listening.
    private func resumeOpenConnection() {
        guard connectedDevice.isEmpty, !isBusyADB, let saved = UserDefaults.standard.string(forKey: "helperHost"), !saved.isEmpty else { return }
        lastConnectionCheck = Date()
        Task {
            let (_, list) = await gymADB(["devices"], timeout: 15)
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
    func stopLooking() { lookingForPairing = false; if !isBusyADB { browser.stop() } }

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
        let (code, list) = await gymADB(["devices"], timeout: 10)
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
        guard !useMockTarget, selectedTab == "pairing" || helperParts.isEmpty, !activeHost.isEmpty, let url = helperURL("/health") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.8
        let target = targetGeneration
        guard let (data, answer) = try? await helperClient.data(for: req), (answer as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["status"] as? String == "ok",
              let c = o["capabilities"] as? [String: Any] else {
            guard target == targetGeneration else { return }
            missedAnswers += 1
            if missedAnswers >= 3, !helperParts.isEmpty { helperParts = [:] }  // one slow answer is not a disconnect
            return
        }
        guard target == targetGeneration else { return }
        missedAnswers = 0
        let now = c.compactMapValues { $0 as? Bool }
        if now != helperParts { helperParts = now }
        let v = o["version"] as? String ?? ""
        runningHelperBuild = o["build"] as? Int ?? 0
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
        guard !useMockTarget, !activeHost.isEmpty, let url = helperURL(path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 6
        if let body { req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        let target = targetGeneration
        guard let (data, response) = try? await helperClient.data(for: req), target == targetGeneration,
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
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
        guard helperParts["accessibility"] == true, helperCanScan else { return }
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
        if d.host != helperHost {
            connectedDevice = ""
            connectPort = ""
            helperInstalled = false
        }
        helperHost = d.host
        pairPort = pairingScreens.first { $0.host == d.host }?.port ?? ""
        connectPort = debuggableDevices.first { $0.host == d.host }?.port ?? connectPort
    }

    private func tell(_ text: String, failed: Bool = false) { phoneStatus = text; phoneFailed = failed }
    private func report(_ text: String, failed: Bool = false) { adbStatus = text; setupFailed = failed }

    func pairAndConnect() {
        let code = pairCode.filter(\.isNumber), host = helperHost.trimmingCharacters(in: .whitespaces), port = pairPort.trimmingCharacters(in: .whitespaces)
        guard code.count == 6 else { return report("The code has 6 digits.", failed: true) }
        guard let endpoint = HelperInstaller.serial(host: host, port: port) else {
            return report("The Gym Monster is not showing a code yet. Open \"Pair device with pairing code\" and leave it open.", failed: true)
        }
        saveSettings()
        isBusyADB = true
        report("Pairing with \(host)…")
        Task {
            let (status, response) = await gymADB(["pair", endpoint, code], timeout: 30)
            let out = response.replacingOccurrences(of: code, with: "******")
            appendLog(&adbLogs, "$ adb pair \(host):\(port) ******\n\(out)")
            if status == 0, out.localizedCaseInsensitiveContains("successfully paired") {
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
        _ = await gymADB(["disconnect", serial], timeout: 10)
        for _ in 0..<5 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            _ = await gymADB(["connect", serial], timeout: 15)
            let (c, state) = await gymADB(["-s", serial, "get-state"], timeout: 10)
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
        guard let serial = HelperInstaller.serial(host: host, port: connectPort) else {
            return report("Check the local address and connection port on your Gym Monster.", failed: true)
        }
        var (_, out) = await gymADB(["connect", serial], timeout: 20)
        if await gymADB(["-s", serial, "get-state"], timeout: 10).0 != 0 {
            _ = await gymADB(["disconnect", serial], timeout: 10)
            (_, out) = await gymADB(["connect", serial], timeout: 20)
        }
        appendLog(&adbLogs, "$ adb connect \(serial)\n\(out)")
        // adb also exits with 0 when connecting fails, so ask the device itself.
        let (c, name) = await gymADB(["-s", serial, "shell", "echo $(getprop ro.product.manufacturer) $(getprop ro.product.model), Android $(getprop ro.build.version.release)"], timeout: 15)
        guard c == 0, !name.isEmpty else {
            connectedDevice = ""
            return report("Could not connect. If this Mac has not been paired yet, enter the code first. (\(out))", failed: true)
        }
        guard host == helperHost.trimmingCharacters(in: .whitespaces), serial == HelperInstaller.serial(host: host, port: connectPort) else {
            connectedDevice = ""
            return report("The target changed. Connect to the selected machine again.", failed: true)
        }
        connectedDevice = name
        UserDefaults.standard.set(Date(), forKey: "lastDebugConnection \(host)")
        if let helper = TrustedHelper(host: host, port: helperPort, token: helperToken) { trustedHelper = helper }
        let (_, pkg) = await gymADB(["-s", serial, "shell", "pm", "list", "packages", "com.opengm.helper"], timeout: 15)
        helperInstalled = pkg.contains("com.opengm.helper")
        saveSettings()
        report("Connected to \(name).")
    }

    /// Switches screen control on without Android's accessibility page, keeping any other service that is on.
    /// Android can undo it while it is still noticing a new app, so this looks again and repeats.
    private static let turnOnScreenControl = "s=com.opengm.helper/com.opengm.helper.SpeedianceAccessibilityService; "
        + "for i in 1 2 3 4; do c=$(settings get secure enabled_accessibility_services); "
        + "case \"$c\" in *com.opengm.helper/*) ;; null|'') settings put secure enabled_accessibility_services $s;; *) settings put secure enabled_accessibility_services \"$c:$s\";; esac; "
        + "settings put secure accessibility_enabled 1; sleep 2; case \"$(settings get secure enabled_accessibility_services)\" in *com.opengm.helper/*) exit 0;; esac; done; exit 1"
    /// Speediance's Android does not let the helper touch the screen, so a small part of the helper runs with this
    /// connection's rights and does it. It ends when the machine restarts; running this again replaces it.
    private static let startTouch = "u=$(pm list packages -U com.opengm.helper | sed -n 's/^package:com.opengm.helper uid://p'); "
        + "p=$(pm path com.opengm.helper | head -1 | cut -d: -f2); [ -n \"$u\" ] && [ -n \"$p\" ] && "
        + "(CLASSPATH=$p setsid app_process / --nice-name=opengm-touch com.opengm.helper.TouchServer $u </dev/null >/dev/null 2>&1 &)"

    private func startTouchControl() async {
        guard !connectedDevice.isEmpty, let serial = HelperInstaller.serial(host: helperHost, port: connectPort) else { return }
        let (c, out) = await gymADB(["-s", serial, "shell", Self.startTouch], timeout: 15)
        appendLog(&adbLogs, c == 0 ? "touch control started" : "touch control did not start: \(out)")
    }
    private var lastTouchStart = Date.distantPast

    static let helperVersion = Bundle.main.object(forInfoDictionaryKey: "OpenGMHelperVersion") as? String ?? "1.0.0"
    static let helperBuild = Int(Bundle.main.object(forInfoDictionaryKey: "OpenGMHelperBuild") as? String ?? "") ?? 32
    /// Too old to be updated from here, so it needs Wireless debugging turned on by hand one last time.
    var helperIsOld: Bool {
        helperInstalled && !runningHelperVersion.isEmpty && helperParts["remote_care"] != true
            && runningHelperBuild < Self.helperBuild
    }
    private var helperCanScan: Bool { runningHelperBuild > 0 }

    func installHelperAPK() {
        let host = helperHost.trimmingCharacters(in: .whitespaces)
        guard !isBusyADB, !connectedDevice.isEmpty, let serial = HelperInstaller.serial(host: host, port: connectPort) else {
            return report("Pair with the Gym Monster first.", failed: true)
        }
        let tok = helperToken.isEmpty ? generateToken() : helperToken
        guard let helper = TrustedHelper(host: host, port: helperPort, token: tok) else {
            return report("Check the helper code or select Make a new one.", failed: true)
        }
        helperToken = tok
        isBusyADB = true
        report("Installing Open GM Helper…")
        let target = targetGeneration
        Task {
            defer { isBusyADB = false }
            var (iCode, iOut) = await gymADB(["-s", serial, "install", "-r", helperApkPath], timeout: 180)
            for _ in 0..<2 where iCode != 0 && (iOut.contains("offline") || iOut.contains("not found") || iOut.contains("closed")) {
                await freshConnection(serial)
                (iCode, iOut) = await gymADB(["-s", serial, "install", "-r", helperApkPath], timeout: 180)
            }
            appendLog(&adbLogs, "$ adb install helper\n\(iOut)")
            guard target == targetGeneration else { return report("The target changed. Check the selected machine before continuing.", failed: true) }
            if HelperInstaller.installed(iCode, iOut) {
                helperInstalled = true
                _ = await gymADB(["-s", serial, "shell", "appops", "set", "com.opengm.helper", "SYSTEM_ALERT_WINDOW", "allow"], timeout: 15)
                // Lets the helper switch itself on from its own button and keep the accidental on/off shortcut away.
                let (gCode, gOut) = await gymADB(["-s", serial, "shell", "pm", "grant", "com.opengm.helper", "android.permission.WRITE_SECURE_SETTINGS"], timeout: 15)
                if gCode != 0 { appendLog(&adbLogs, "helper cannot remove the shortcut: \(gOut)") }
                let (cCode, cOut) = await gymADB(["-s", serial, "shell", Self.turnOnScreenControl], timeout: 15)
                if cCode != 0 { appendLog(&adbLogs, "screen control was not switched on: \(cOut)") }
                guard target == targetGeneration else { return report("The target changed. Check the selected machine before continuing.", failed: true) }
                let (sCode, sOut) = await gymADB(["-s", serial, "shell", "am", "start", "--activity-clear-top", "-n", "com.opengm.helper/.SetupActivity", "--es", "pairing_token", tok], timeout: 15)
                appendLog(&adbLogs, "$ launch helper\n\(sOut.replacingOccurrences(of: tok, with: "******"))")
                guard target == targetGeneration, HelperInstaller.launched(sCode, sOut) else {
                    return report("The helper installed, but setup did not open. Check the machine and try Install again.", failed: true)
                }
                trustedHelper = helper
                saveSettings()
                await startTouchControl()
                lastTouchStart = Date()
                useMockTarget = false
                report(cCode == 0 ? "Helper installed. Checking screen control on the Gym Monster." :
                       "Helper installed. Turn on screen control in Open GM Helper on the Gym Monster.", failed: cCode != 0)
            } else {
                report("Install did not work: \(iOut.components(separatedBy: .newlines).last { !$0.isEmpty } ?? "no answer")", failed: true)
            }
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
                if HelperInstaller.installed(code, out) { await pairAndroid(phones[0]) } else { tell("Install did not work: \(out)", failed: true) }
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
                let (lCode, _) = await runCommand("/usr/bin/xcrun", ["devicectl", "device", "process", "launch", "--terminate-existing", "--device", phone.id, "com.imobuild.opengmvoice"], timeout: 60, env: env)
                if lCode != 0 {
                    appendLog(&adbLogs, "Could not open Open GM on the selected iPhone.")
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
            let (_, out) = await gymADB(["-s", serial, "shell", "cmd", "statusbar", "expand-settings"])
            appendLog(&adbLogs, "$ expand-settings\n\(out)")
            adbStatus = "Sent quick-panel command."
        }
    }

    func dumpUiTree() {
        Task {
            guard let url = helperURL("/debug/ui-tree") else { return }
            let req = URLRequest(url: url), target = targetGeneration
            do {
                let (data, response) = try await helperClient.data(for: req)
                guard targetGeneration == target, (response as? HTTPURLResponse)?.statusCode == 200 else { return }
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
        var server: [String: Any] = ["command": pythonBin, "args": ["-B", managerPath + "/mcp_server.py"]]
        if let data = managerDataPath { server["env"] = ["OPENGM_DATA_DIR": data] }
        let config = ["mcpServers": ["open-gm-manager": server]]
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let cfg = String(data: data, encoding: .utf8) else { return }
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
                    "target": useMockTarget ? "mock" : "machine"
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
