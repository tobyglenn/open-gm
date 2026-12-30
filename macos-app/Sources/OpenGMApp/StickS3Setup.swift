import AppKit
import SwiftUI
import OpenGMVoiceCore

/// Only a fresh, unambiguous scan can offer installation. The installer
/// rechecks the USB identity and the actual chip before backing up or writing.
struct StickS3Event: Decodable {
    enum State: String, Decodable {
        case missing, factory, candidate, checking, saving, writing, verifying, verified, detected, testing, heard, failed
    }
    let state: State
    let message: String
    var token: String? = nil
    var peak: Int? = nil
    var registered: Int? = nil
    var total: Int? = nil
    var cycles: Int? = nil
    var heard: String? = nil
    var issue: Bool? = nil
    var target: String? = nil
    var step: Int? = nil
    /// What an installation replaced and wrote, and what a connected Stick reports.
    var previous: String? = nil
    var installed: String? = nil
    var version: String? = nil
    var latest: String? = nil
    var battery: Int? = nil
    var charging: Bool? = nil

    var micFraction: Double? {
        guard state == .testing, let peak, (0...32768).contains(peak) else { return nil }
        return Double(peak) / 32768
    }

    var installToken: String? {
        guard state == .candidate, let token, token.count == 64,
              token.allSatisfy({ $0.isHexDigit }) else { return nil }
        return token
    }

    var confirmed: Bool { state == .verified || state == .detected || state == .heard }
}

/// Searchable examples of commands handled by the Mac grammar.
struct StickPhrase: Decodable, Identifiable {
    let phrase: String
    let label: String
    let verb: String?
    var id: String { phrase }

    init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        phrase = try row.decode(String.self)
        label = try row.decode(String.self)
        verb = try row.decode(String?.self)
        guard row.isAtEnd, !phrase.isEmpty, !label.isEmpty else {
            throw DecodingError.dataCorruptedError(in: row, debugDescription: "Invalid StickS3 phrase")
        }
    }

    func matches(_ query: String) -> Bool {
        let haystack = [phrase, label, verb?.replacingOccurrences(of: "_", with: " ") ?? ""].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { haystack.localizedCaseInsensitiveContains(String($0)) }
    }

    static func load(from url: URL) throws -> [Self] {
        try JSONDecoder().decode([Self].self, from: Data(contentsOf: url))
    }
}

/// The Stick software numbers worth showing. "Now" is only what the Stick itself reports.
struct StickVersions: Equatable {
    var before: String?
    var installed: String?
    var running: String?
    var latest: String?

    var rows: [(String, String)] {
        if let installed {
            return [("Before", before ?? "Unknown"), ("Installed", installed),
                    ("Running now", running ?? "Waiting for the Stick…")]
        }
        guard let running else { return [] }
        return [("On your Stick", running)] + (latest.map { [("Newest", $0)] } ?? [])
    }

    var note: String? {
        if let installed {
            if let running, running != installed {
                return "The Stick is still running \(running). Unplug it, plug it back in and update again."
            }
            if before == installed { return "It was already up to date. Nothing was replaced." }
            return running == nil ? nil : "Update complete."
        }
        guard let running, let latest else { return nil }
        return running == latest ? "Up to date." : "Choose Update Stick software to install \(latest)."
    }
}

/// Derive the next instruction from what USB actually reports. In particular,
/// a verified image has to reboot into Open GM before the microphone can be tested.
struct StickFlow {
    enum Step: Equatable {
        case looking, connect, power, install, installing, restarting, reset
        case practice, speaking, retry, move, linked, problem
    }
    private(set) var step = Step.looking
    private(set) var event: StickS3Event?
    private(set) var versions = StickVersions()
    private(set) var battery: StickBattery?
    private var verifiedAt: Date?
    private var passed = false

    mutating func update(_ next: StickS3Event, scanning: Bool, now: Date = Date()) {
        if scanning, let verifiedAt, next.issue != true, next.state == .missing || next.state == .candidate {
            // The old boot port can linger while the new one enumerates.
            if now.timeIntervalSince(verifiedAt) < 10 { return }
            if next.state == .candidate {
                step = .reset
                return
            }
        }
        event = next
        switch next.state {
        case .missing:
            versions.running = nil
            battery = nil
            verifiedAt = nil
            step = next.issue == true ? .problem : (passed ? .move : .connect)
        case .factory:
            verifiedAt = nil
            passed = false
            step = .power
        case .candidate:
            passed = false
            step = next.installToken == nil ? .problem : .install
        case .checking, .saving, .writing, .verifying:
            if !scanning {
                versions = StickVersions()
                passed = false
                verifiedAt = nil
                step = .installing
            }
        case .verified:
            versions = StickVersions(before: next.previous, installed: next.installed)
            verifiedAt = now
            step = .restarting
        case .detected:
            if scanning {
                versions.running = next.version
                versions.latest = next.latest
                battery = StickBattery(percent: next.battery, charging: next.charging)
            }
            verifiedAt = nil
            passed = false
            step = scanning ? .practice : .retry
        case .testing:
            passed = false
            step = .speaking
        case .heard:
            passed = true
            step = .move
        case .failed:
            verifiedAt = nil
            passed = false
            step = .problem
        }
    }

    /// Something Stick-like is on this Mac's USB, whatever it runs.
    var onMac: Bool {
        switch step {
        case .practice, .retry, .speaking, .installing, .restarting, .reset, .power, .install: true
        case .move: event?.state != .missing
        case .looking, .connect, .linked, .problem: false
        }
    }

    func display(linked: Bool) -> Step {
        if linked && (step == .connect || step == .move) { return .linked }
        return step
    }
}

@MainActor
final class StickS3Setup: ObservableObject {
    static let shared = StickS3Setup()
    @Published private(set) var flow = StickFlow()
    @Published private(set) var busy = false
    var event: StickS3Event? { flow.event }
    var installing: Bool { busy && (operation == "install" || operation == "update") }
    let phrases: [StickPhrase]
    /// The Stick software inside this app.
    let latest: String?
    private var sheetOpen = false
    enum Request { case update, practice, commands }
    /// What the card's button asked for. The window starts it once the Stick is ready.
    var request: Request?
    /// The software this Mac last saw on a working Stick. Empty if it never said.
    @Published private(set) var remembered = UserDefaults.standard.string(forKey: "stickSoftware")
    private let resources: URL
    private var operation = ""
    private var process: Process?
    private var stopped = false
    private var practiceSpeech: StickSpeech?
    private var practiceStep = 1
    private var feedback = ""

    private func practiceProgress(peak: Int? = nil) {
        var next = StickS3Event(state: .testing, message: feedback)
        next.target = practiceStep == 1 ? "turn the weights off" : "turn the weights on"
        next.step = practiceStep
        next.peak = peak
        flow.update(next, scanning: false)
    }

    // This path has no access to the paired Helper or any command sender.
    private func preparePractice(_ child: Process, input: Pipe) async throws {
        let grammar = try CommandParser(contractData: Data(contentsOf: resources.appendingPathComponent("voice-commands.json")))
        let engine = try await StickSpeech.make()
        practiceSpeech = engine
        practiceStep = 1
        feedback = ""
        engine.onWords = { [weak self, weak child] ears, _ in
            guard let self, let child, self.process === child, child.isRunning, !self.stopped,
                  self.flow.step == .speaking else { return }
            let match = StickMatch.decide(ears, parser: grammar, mode: "free_lift", unit: "lbs", band: "band")
            let state = match.actions.isEmpty ? "missed" : "practice"
            try? input.fileHandleForWriting.write(contentsOf: Data((match.feedback(state) + "\n").utf8))
            self.feedback = match.actions.isEmpty ? "No match. Try again." : "Heard “\(match.text)”."
            if match.actions.map(\.action) == [self.practiceStep == 1 ? "turn_off" : "turn_on"] {
                if self.practiceStep == 2 {
                    self.flow.update(.init(state: .heard, message: "Both phrases matched. Nothing sent."), scanning: false)
                    Task { @MainActor [weak child] in
                        try? await Task.sleep(for: .milliseconds(200))
                        if child?.isRunning == true { child?.terminate() }
                    }
                    return
                }
                self.practiceStep = 2
            }
            self.practiceProgress()
        }
        engine.onProblem = { [weak self] problem in
            self?.feedback = problem
        }
    }


    init(resources: URL = Bundle.main.resourceURL ?? Bundle.main.bundleURL) {
        self.resources = resources
        phrases = (try? StickPhrase.load(from: resources.appendingPathComponent("StickS3/phrases.json"))) ?? []
        latest = Self.version(in: (try? Data(contentsOf: resources.appendingPathComponent("StickS3/opengm-sticks3.bin"))) ?? Data())
    }

    /// The image carries the exact line the Stick will report.
    static func version(in image: Data) -> String? {
        guard let start = image.range(of: Data("\nVERSION ".utf8))?.upperBound,
              let end = image[start...].firstIndex(of: 10), end - start <= 7 else { return nil }
        let text = String(decoding: image[start..<end], as: UTF8.self)
        return StickSummary.number(text) == nil ? nil : text
    }

    func scan() { run(["scan"]) }

    func remember(_ version: String?) {
        let next = version ?? remembered ?? ""
        guard next != remembered else { return }
        remembered = next
        UserDefaults.standard.set(next, forKey: "stickSoftware")
    }

    private static func ports() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []).filter { $0.hasPrefix("cu.usbmodem") }.sorted()
    }

    /// Keeps the status honest while the setup window is closed. Only looks at USB,
    /// and only asks a Stick that already runs Open GM how it is.
    func watchQuietly() async {
        var seen: [String]?
        var next = Date.distantFuture
        while !Task.isCancelled {
            if sheetOpen {
                seen = nil
            } else if !busy {
                let ports = Self.ports()
                if ports != seen {
                    seen = ports
                    next = Date().addingTimeInterval(4)  // USB names can arrive after the port
                    scan()
                } else if Date() >= next || flow.step == .restarting {
                    next = flow.onMac ? Date().addingTimeInterval(120) : .distantFuture
                    scan()
                }
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    // A mode change can remove then replace the port or reuse its name.
    // Recheck transient results even if USB enumeration finishes late.
    func watchPorts() async {
        sheetOpen = true
        defer { sheetOpen = false; request = nil }
        var seen: [String: UInt64]?
        var retry = Date.distantPast
        if !busy && ![.restarting, .reset].contains(flow.step) { flow = StickFlow() }
        while !Task.isCancelled {
            let files = FileManager.default
            if let names = try? files.contentsOfDirectory(atPath: "/dev") {
                var ports = [String: UInt64]()
                for name in names where name.hasPrefix("cu.usbmodem") {
                    let attributes = try? files.attributesOfItem(atPath: "/dev/" + name)
                    ports[name] = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
                }
                let changed = ports != seen
                if changed && operation == "guide" && seen != nil { stopPractice() }
                if !busy && flow.step == .practice {
                    if request == .update { updateStick() } else if request == .practice { practice() }
                    request = nil
                }
                let retrying = [.restarting, .reset, .connect].contains(flow.step) || flow.event?.issue == true
                if !busy && (changed || (retrying && Date() >= retry)) {
                    seen = ports
                    retry = Date().addingTimeInterval(flow.step == .restarting ? 1 : 4)
                    scan()
                }
            }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        }
    }

    func practice() {
        guard [.practice, .retry, .move].contains(flow.step), event?.state != .missing else { return }
        run(["guide"])
    }

    func stopPractice() {
        guard operation == "guide" else { return }
        stopped = true
        if process?.isRunning == true { process?.terminate() }
    }

    func updateStick() {
        guard [.practice, .retry].contains(flow.step) else { return }
        run(["update"])
    }

    func install(confirmedToken: String) {
        guard flow.step == .install, event?.installToken == confirmedToken else { return }
        run(["install", confirmedToken])
    }

    private func run(_ args: [String]) {
        guard !busy else { return }
        operation = args[0]
        let scanning = operation == "scan"
        stopped = false
        busy = true
        if installing {
            flow.update(.init(state: .checking, message: ""), scanning: false)
        }
        let python = resources.appendingPathComponent("python/bin/python3")
        let script = resources.appendingPathComponent("StickS3/sticks3_setup.py")
        Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Open GM StickS3 USB setup")
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                practiceSpeech?.reset()
                practiceSpeech = nil
                process = nil
                operation = ""
                busy = false
                if stopped { scan() }
            }
            guard !stopped else { return }
            guard FileManager.default.isExecutableFile(atPath: python.path),
                  FileManager.default.fileExists(atPath: script.path) else {
                flow.update(.init(state: .failed, message: "Install the complete Open GM Mac app to use StickS3 setup."), scanning: false)
                return
            }
            let child = Process(), pipe = Pipe(), input = Pipe()
            process = child
            child.executableURL = python
            child.arguments = ["-I", "-B", script.path] + args
            child.currentDirectoryURL = script.deletingLastPathComponent()
            child.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            child.standardOutput = pipe
            child.standardError = FileHandle.nullDevice
            var last: StickS3Event?
            do {
                if operation == "guide" {
                    child.standardInput = input
                    flow.update(.init(state: .testing, message: "Preparing English speech recognition…"), scanning: false)
                    do { try await preparePractice(child, input: input) }
                    catch {
                        flow.update(.init(state: .failed, message: error.localizedDescription), scanning: false)
                        return
                    }
                    guard !stopped else { return }
                }
                try child.run()
                defer { if child.isRunning { child.terminate() } }
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    if !stopped, let engine = practiceSpeech, flow.step == .speaking,
                       let batch = try? JSONDecoder().decode(StickBatch.self, from: Data(line.utf8)) {
                        try engine.push(batch)
                        let peak = batch.pcm.withUnsafeBytes { raw in
                            raw.bindMemory(to: Int16.self).reduce(0) { max($0, abs(Int($1))) }
                        }
                        practiceProgress(peak: peak)
                        continue
                    }
                    if !stopped, let update = try? JSONDecoder().decode(StickS3Event.self, from: Data(line.utf8)) {
                        last = update
                        flow.update(update, scanning: scanning)
                    }
                }
                while child.isRunning { try await Task.sleep(for: .milliseconds(50)) }
                if stopped || last?.state == .failed || flow.step == .move { return }
                if child.terminationStatus == 0, let last,
                   last.confirmed || last.state == .missing || last.state == .factory || last.installToken != nil { return }
            } catch { /* Show one actionable recovery step below. */ }
            flow.update(.init(state: .failed, message: "The USB connection stopped. Reconnect the Stick to this Mac."), scanning: false)
        }
    }
}

/// Side view, with the printed label upright and the USB-C end on the right.
private struct StickButtonGuide: View {
    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color(white: 0.23))
                Rectangle().fill(.black.opacity(0.7)).frame(height: 2)
                HStack(spacing: 6) {
                    Spacer()
                    HStack(spacing: 0) {
                        Text("STICK ").fontWeight(.light)
                        Text(" S3 ").bold().italic().background(Color(red: 0, green: 0.53, blue: 0.78))
                    }
                    .font(.title3).foregroundStyle(.white).background(Color(white: 0.27))
                    .offset(y: -9)
                    RoundedRectangle(cornerRadius: 5).fill(Color(white: 0.12))
                        .frame(width: 20, height: 35)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.green, lineWidth: 3))
                        .padding(.trailing, 25)
                }
            }.frame(width: 210, height: 60)
            Label("Power", systemImage: "arrow.left").font(.headline)
            Spacer()
            Link("See photo", destination: URL(string: "https://m5stack-doc.oss-cn-shenzhen.aliyuncs.com/1207/stickS3_button.png")!)
        }
        .padding(.vertical, 2)
    }
}

struct StickS3Sheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var setup = StickS3Setup.shared
    @ObservedObject var ctrl: AppController
    @State private var opening = false
    @State private var machineMessage = ""
    @State private var showCommands = false
    @State private var keepCommands = false
    @State private var search = ""
    let continuePairing: () -> Void

    private var step: StickFlow.Step {
        return setup.flow.display(linked: ctrl.machineState.reachable && !ctrl.useMockTarget &&
                                  ctrl.machineState.stick != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("M5 Stick", systemImage: "waveform").font(.title2.bold())
                Spacer()
                if !setup.installing && step != .speaking {
                    Button(showCommands ? "Back" : "Voice commands") {
                        showCommands.toggle()
                        keepCommands = showCommands
                    }.buttonStyle(.link)
                }
            }
            Divider()
            if showCommands {
                voiceGuide
            } else {
                ScrollView {
                    StickInstruction(step: step, event: setup.event, versions: setup.flow.versions) {
                        controls
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 8)
                }.id(step)
            }
            Divider()
            HStack {
                if !setup.installing && !showCommands && step != .speaking {
                    Menu("Help") {
                        Button("Check connection again") { setup.scan() }
                        Link("Power button photo", destination: URL(string: "https://m5stack-doc.oss-cn-shenzhen.aliyuncs.com/1207/stickS3_button.png")!)
                        let folder = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent("Library/Application Support/Open GM/StickS3 Backups")
                        if FileManager.default.fileExists(atPath: folder.path) {
                            Button("Show saved copies") { NSWorkspace.shared.open(folder) }
                        }
                    }.fixedSize()
                }
                Spacer()
                Button(step == .linked ? "Done" : "Close") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(setup.installing)
            }
        }
        .padding(24)
        .frame(width: 565, height: showCommands ? 625 : 450)
        .interactiveDismissDisabled(setup.installing)
        .onAppear { showCommands = setup.request == .commands; keepCommands = showCommands }
        .task { await setup.watchPorts() }
        .onDisappear { setup.stopPractice() }
        .onChange(of: setup.flow.step) { _, next in
            if next != .speaking && !keepCommands { showCommands = false }
        }
    }

    @ViewBuilder private var controls: some View {
        switch step {
        case .install:
            if let token = setup.event?.installToken {
                Button("Install Open GM") { setup.install(confirmedToken: token) }
                    .buttonStyle(.gm(.primary)).disabled(setup.busy)
            }
        case .practice, .retry:
            Button(step == .retry ? "Try again" : "Start voice check") {
                if ctrl.isListeningMic { ctrl.stopMicListening() }
                setup.practice()
            }.buttonStyle(.gm(.primary)).disabled(setup.busy)
            Button("Update Stick software") { setup.updateStick() }
                .buttonStyle(.gm).disabled(setup.busy)
        case .speaking:
            Button("Stop voice check") { setup.stopPractice() }.buttonStyle(.gm)
        case .power:
            EmptyView()
        case .problem:
            Button("Try again") { setup.scan() }.buttonStyle(.gm(.primary)).disabled(setup.busy)
        case .move, .connect:
            if step == .move || ctrl.helperInstalled {
                DisclosureGroup("Help connecting to the Gym Monster") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Use a data cable and Helper 1.4.8 or later. On the machine, allow USB access and choose Always use if offered.")
                        Text("To open Helper, return to the Speediance home screen with resistance off.")
                        Button("Open Helper on Gym Monster") {
                            opening = true
                            Task {
                                machineMessage = await ctrl.showStickSetupOnMachine()
                                opening = false
                            }
                        }.buttonStyle(.gm).disabled(ctrl.isBusyADB || opening || ctrl.useMockTarget)
                        if !machineMessage.isEmpty { Text(machineMessage) }
                        Button("Set up Helper") { dismiss(); continuePairing() }.buttonStyle(.link)
                    }.font(.callout).padding(.top, 6)
                }
            }
        case .linked:
            if let reading = ctrl.machineState.stick { StickStatus(reading: reading, ctrl: ctrl) }
        default: EmptyView()
        }
    }

    private var voiceGuide: some View {
        let matches = setup.phrases.filter { $0.matches(search) }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Plug the Stick into your Gym Monster. Leave Open GM running on your Mac on the same Wi-Fi. The Helper forwards USB microphone audio to the Mac over encrypted Wi-Fi.")
            Text("When **Listening** and **Linked** appear, say **“turn the weights on”** or **“turn the weights off”** once. A clear match sends the request immediately. No wake word, confirmation or button is needed.")
            Text("Nearby speech can trigger commands. Keep the machine’s own stop within reach for immediate release. Unplug the Stick to stop USB control.")
                .foregroundStyle(MacTheme.amber)
            DisclosureGroup("Limits and status messages") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("“Stop” and “too heavy” request weights off. “Harder” and “easier” change rowing by one level. “Heavier” and “lighter” adjust the weight by five pounds.")
                    Text("Start with resistance off. Set 5–150 lb in steps of 5, adjust by 1, 2, 5, 10, 15 or 20 lb, or set 5–30 lb extra in Chain or Eccentric mode. Commands depend on the current workout and visible controls.")
                    Text("Standby pauses audio automatically. Waking the Gym Monster starts a fresh connection. If the Stick stays lit, plug it into the Mac and choose Update Stick software. **Linked: unknown** or **Linked: no reading** means USB is connected and the weight state is unavailable.")
                    Text("The screen is informational. **Sent** means the request went to Helper. **Done** means Helper verified it. **Not verified** means the result is unknown. **No match** means no new command was sent. The last recognized phrase or action stays visible.")
                }.font(.callout).padding(.top, 4)
            }
            HStack {
                TextField("Search phrases or actions, e.g. 40, yellow, spotter", text: $search).gmField()
                if !search.isEmpty {
                    Button("Clear") { search = "" }.buttonStyle(.gm)
                }
                Text("\(matches.count) of \(setup.phrases.count)").monospacedDigit().foregroundStyle(.secondary)
            }
            if setup.phrases.isEmpty {
                Text("The bundled phrase list is missing. Install the complete Open GM Mac app to browse it.")
                Spacer()
            } else if matches.isEmpty {
                Text("No matching phrases. Try a shorter search, such as “weight”.")
                Spacer()
            } else {
                List(matches) { row in
                    HStack {
                        Text(row.phrase).textSelection(.enabled)
                        Spacer()
                        Text(row.label).foregroundStyle(.secondary)
                    }.padding(.vertical, 3)
                }.listStyle(.inset).id(search)
            }
        }
    }
}

/// One current action. The separate command reference never drives setup.
struct StickInstruction<Controls: View>: View {
    let step: StickFlow.Step
    let event: StickS3Event?
    var versions = StickVersions()
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch step {
            case .looking:
                ProgressView("Looking for your Stick…")
            case .connect:
                heading("Mac setup", "Connect the Stick to this Mac", "cable.connector")
                Text("Use a USB-C data cable. This screen will change when the Mac finds your Stick.")
            case .power:
                heading("Stick connected", "Hold the side button", "button.programmable")
                StickButtonGuide()
                Text("Hold the button beside the blue S3 label. Release it when the green light starts blinking.")
                Text("Leave the cable connected. The screen may go dark.").foregroundStyle(.secondary)
            case .install:
                heading("Download mode detected", "Install Open GM on your Stick", "arrow.down.circle")
                Text("Check that the label says **STICK S3**. Installation replaces the current software and settings if an update is needed.")
                Text("Keep the Stick connected until it restarts.").foregroundStyle(.secondary)
            case .installing:
                heading("Mac setup", "Setting up your Stick", "arrow.down.circle")
                HStack {
                    ProgressView().controlSize(.small)
                    Text(event?.state == .verifying ? "Verifying installation…" :
                         event?.state == .writing ? "Installing Open GM…" : "Preparing your Stick…")
                }
                Text("Leave it plugged in. This can take a few minutes.")
            case .restarting:
                heading("Software verified", "Your Stick is restarting", "checkmark.circle")
                ProgressView("Waiting for the Stick to reconnect…")
            case .reset:
                heading("Software verified", "Press Power once", "arrow.clockwise")
                StickButtonGuide()
                Text("Release the side button right away. Leave the cable connected.")
            case .practice:
                heading("Open GM is installed", "Test hands-free control", "mic")
                Text("Test both phrases from workout distance. Turn off other voice remotes. During workouts keep this Mac awake on the same Wi-Fi as your Gym Monster.")
                Text("Practice sends audio over USB to this Mac. The machine won’t change.").foregroundStyle(.secondary)
            case .speaking:
                let phrase = event?.target
                heading("Practice · \(event?.step ?? 1) of 2", phrase.map { "Say “\($0)”" } ?? "Getting ready…", "waveform")
                if let level = event?.micFraction {
                    ProgressView(value: level) { Text("Stick microphone") }
                        .accessibilityValue(Text("\(Int(level * 100)) percent"))
                }
                if let message = event?.message, !message.isEmpty {
                    Text(message)
                } else {
                    Text("Speak normally. No wake word or button needed.")
                }
                Text("Practice only · USB microphone → Mac").foregroundStyle(.secondary)
            case .retry:
                heading("Practice only", "Let’s try that again", "mic")
                Text(event?.message ?? "Move a little closer and speak clearly.")
                Text("Keep the Stick on this Mac until it recognizes both phrases.").foregroundStyle(.secondary)
            case .move:
                heading("Both phrases matched", "Connect the Stick to your Gym Monster", "cable.connector")
                Text("Leave Open GM running on this Mac on the same Wi-Fi. Turn resistance off and keep the handles clear. Move the USB cable to the machine. Allow USB access if asked.")
                Text("Voice commands can change resistance immediately. Keep the physical stop control in reach.")
            case .linked:
                heading("Gym Monster", "Your Stick is connected", "checkmark.circle")
                Text("Standby pauses voice control automatically. Wake the Gym Monster to reconnect. Use the machine’s stop for immediate release.")
            case .problem:
                heading("Setup paused", "Check the connection", "exclamationmark.triangle")
                Text(event?.message ?? "Reconnect your Stick.")
            }
            if [.restarting, .reset, .practice, .move].contains(step) { versionTable }
            if step == .practice {
                if let battery = StickBattery(percent: event?.battery, charging: event?.charging) {
                    StickBatteryLabel(battery: battery)
                }
                Text("To turn the Stick off, tap its blue bar three times. It keeps charging while it’s plugged in and off. Press Power to turn it on.")
                    .foregroundStyle(.secondary)
            }
            controls()
        }
        .font(.body)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var versionTable: some View {
        if !versions.rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Stick software").font(.callout.weight(.semibold))
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                    ForEach(versions.rows, id: \.0) { row in
                        GridRow {
                            Text(row.0).foregroundStyle(.secondary)
                            Text(row.1).fontWeight(.semibold).monospacedDigit().textSelection(.enabled)
                        }
                    }
                }
                if let note = versions.note { Text(note) }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func heading(_ status: String, _ title: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(status, systemImage: icon).font(.callout.weight(.semibold))
                .foregroundStyle(step == .problem || step == .retry ? MacTheme.amber : MacTheme.blue)
            Text(title).font(.system(size: 24, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }
}
