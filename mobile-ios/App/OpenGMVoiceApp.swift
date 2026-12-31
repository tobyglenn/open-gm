import SwiftUI
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

enum GMTheme {
    static let bg = Color(red: 11/255, green: 17/255, blue: 23/255)
    static let surface = Color(red: 20/255, green: 27/255, blue: 36/255)
    static let surfaceAlt = Color(red: 30/255, green: 39/255, blue: 52/255)
    static let stroke = Color(red: 44/255, green: 56/255, blue: 72/255)
    static let green = Color(red: 65/255, green: 222/255, blue: 151/255)
    static let greenDark = Color(red: 19/255, green: 78/255, blue: 43/255)
    static let red = Color(red: 220/255, green: 38/255, blue: 38/255)
    static let sky = Color(red: 0.45, green: 0.78, blue: 1)
    static let blue = Color(red: 59/255, green: 130/255, blue: 246/255)
    static let amber = Color(red: 245/255, green: 158/255, blue: 11/255)
    static let textMuted = Color(red: 168/255, green: 181/255, blue: 199/255)
}

@main
struct OpenGMVoiceApp: App {
    @StateObject private var remote = Remote.shared
    var body: some Scene {
        WindowGroup {
            RootView(remote: remote).preferredColorScheme(.dark)
        }
    }
}

enum Sheet: String, Identifiable { case devices, machine, voice, guardian, connection, overlays, typing, mic, help; var id: String { rawValue } }

struct RootView: View {
    @ObservedObject var remote: Remote
    @StateObject private var discovery = HostDiscovery()
    @State private var tab = "remote"
    @State private var sheet: Sheet?
    @State private var mirror = false
    @State private var listenRequest = false
    @State private var confirmDemoChange = false
    @State private var requestSession: UUID?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(spacing: 0) {
            header
            if remote.recording { recordingBar }
            if remote.settings.demo { demoBar }
            if !remote.settings.demo && remote.mayBeLoaded {
                HStack {
                    Label(remote.state?["weight_on"] as? Bool == true ? "Weight on" : "Check weight on machine",
                          systemImage: "exclamationmark.triangle.fill").font(.subheadline.bold())
                    Spacer()
                    Button("Turn off") { remote.send("turn_off") }
                        .buttonStyle(.borderedProminent).tint(GMTheme.red).controlSize(.large)
                        .accessibilityIdentifier("release")
                }
                .padding(.horizontal, 18).padding(.vertical, 6).background(GMTheme.red.opacity(0.16))
            }
            if remote.listening && tab != "remote" {
                Button { remote.stopListening() } label: {
                    Label("Listening · Stop microphone", systemImage: "mic.fill")
                        .font(.subheadline.bold()).foregroundStyle(GMTheme.amber)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            GeometryReader { geo in
                let wide = geo.size.width >= 760 && !size.isAccessibilitySize
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 14) {
                            if tab == "remote" {
                                if remote.isSetUp {
                                    RemoteTab(remote: remote, sheet: $sheet, mirror: $mirror, wide: wide, changeDemo: changeDemo)
                                } else {
                                    Welcome(remote: remote, sheet: $sheet, wide: wide)
                                }
                            } else if !remote.managerReady {
                                ManagerSetup(remote: remote, discovery: discovery, tab: tab, sheet: $sheet, demo: changeDemo)
                            } else {
                                switch tab {
                                case "dashboard": DashboardTab(remote: remote, wide: wide) { NearbyHubs(remote: remote, discovery: discovery, sheet: $sheet) }
                                case "coach": CoachTab(remote: remote, wide: wide)
                                default: HealthTab(remote: remote, wide: wide)
                                }
                            }
                        }
                        .padding(.horizontal, wide ? 28 : 16).padding(.vertical, 14)
                        .frame(maxWidth: 1080).frame(maxWidth: .infinity)
                    }
                    .id(tab + remote.sessionID.uuidString)
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: remote.coach.count) {
                        if tab == "coach" { DispatchQueue.main.async { scroll.scrollTo("compose", anchor: .bottom) } }
                    }
                }
            }
            HStack(spacing: 6) {
                tabButton("remote", "Remote", "waveform")
                tabButton("dashboard", "Dashboard", "chart.bar.fill")
                tabButton("coach", "Coach", "bubble.left.and.text.bubble.right.fill")
                tabButton("health", "Health", "heart.fill")
            }
            .frame(maxWidth: 760).padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity).background(GMTheme.surface)
            .overlay(alignment: .top) { Divider() }
        }
        .background(GMTheme.bg.ignoresSafeArea())
        .privacySensitive()
        .overlay {
            if scenePhase != .active {
                GMTheme.bg.ignoresSafeArea()
                    .overlay { Label("Open GM", systemImage: "waveform").font(.title.bold()).foregroundStyle(GMTheme.green) }
            }
        }
        .onAppear { remote.becameActive() }
        .onChange(of: scenePhase) { if scenePhase == .active { remote.becameActive() } }
        .onChange(of: remote.sessionID) { mirror = false; if sheet != .machine { sheet = nil };   // setup makes the new pairing itself
            listenRequest = false; confirmDemoChange = false }
        .onOpenURL { url in
            if url.scheme == "opengm", url.host == "listen", !remote.listening {
                requestSession = remote.sessionID
                listenRequest = true
            }
        }
        .alert("Start listening?", isPresented: $listenRequest) {
            Button("Cancel", role: .cancel) {}
            Button("Start listening") { if requestSession == remote.sessionID { remote.toggleListening() } }
        } message: { Text("Another app asked to start hands-free commands. They can change real resistance when a machine is connected.") }
        .alert(remote.settings.demo ? "Leave Demo Mode?" : "Start Demo Mode?", isPresented: $confirmDemoChange) {
            Button("Cancel", role: .cancel) {}
            Button(remote.settings.demo ? "Leave demo" : "Start demo") { remote.setDemo(!remote.settings.demo) }
        } message: {
            Text(remote.settings.demo ? "Listening will stop. Your saved connections will be restored, so new commands can control real equipment." :
                    "Finish your set and turn the weight off on the machine first. Listening and any unsaved debug recording will stop.")
        }
        .sheet(item: $sheet, onDismiss: { remote.cancelEnroll(); discovery.stop() }) { selection in
            NavigationStack {
                Group {
                    switch selection {
                    case .devices: DevicesSheet(remote: remote, discovery: discovery, sheet: $sheet)
                    case .machine: MachineSetupSheet(remote: remote)
                    case .voice: VoiceSheet(remote: remote)
                    case .guardian: GuardSheet(remote: remote)
                    case .connection: ConnectionSheet(remote: remote)
                    case .overlays: OverlaySheet(remote: remote)
                    case .typing: TypeSheet(remote: remote)
                    case .help: HelpSheet(remote: remote)
                    case .mic: MicSheet(remote: remote)
                    }
                }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { sheet = nil }.accessibilityIdentifier("doneSheet") } }
            }
            .preferredColorScheme(.dark)
        }
        .sheet(item: $remote.shareFile, onDismiss: { remote.removeSharedFile() }) { f in ShareSheet(url: f.url) }
        .fullScreenCover(isPresented: $mirror) { MirrorView(remote: remote) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform").font(.title3.bold()).foregroundStyle(GMTheme.green)
                .frame(width: 36, height: 36).background(GMTheme.green.opacity(0.13), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            Text("Open GM").font(.title2.bold()).foregroundStyle(.white)
            Spacer(minLength: 4)
            Button {
                if remote.settings.demo { changeDemo() } else { sheet = .devices }
            } label: {
                Label(pill.0, systemImage: pill.1).font(.caption.bold()).foregroundStyle(pill.2)
                    .padding(.horizontal, 12).padding(.vertical, 8).background(pill.2.opacity(0.11), in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("connection")
        }
        .padding(.horizontal, 18).padding(.vertical, 6).frame(maxWidth: 1080)
    }

    private func changeDemo() {
        if !remote.settings.demo, remote.changingConnectionUnsafe {
            remote.say("Wait for the command to finish and turn the weight off first.", false)
        } else if remote.pairing != Pairing() || remote.recording || remote.listening || remote.working || remote.audioOn {
            confirmDemoChange = true
        } else { remote.setDemo(!remote.settings.demo) }
    }

    private var recordingBar: some View {
        HStack {
            Label("Recording", systemImage: "record.circle.fill").font(.caption.bold())
            Spacer()
            Button("Mark missed") { remote.markMissed() }.buttonStyle(.bordered)
            Button("Stop & share") { remote.toggleDebug() }.buttonStyle(.bordered)
        }.font(.caption.bold()).foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 8).background(GMTheme.red)
    }

    private var demoBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "play.circle.fill").accessibilityHidden(true)
            Text(tab == "remote" ? "Demo Mode · Controls are simulated" : "Demo Mode · Sample data only")
                .font(.caption.weight(.semibold))
            Spacer()
        }.foregroundStyle(GMTheme.amber).padding(.horizontal, 18).padding(.vertical, 8)
            .frame(maxWidth: 1080).frame(maxWidth: .infinity).background(GMTheme.amber.opacity(0.10))
    }

    private var pill: (String, String, Color) {
        if remote.settings.demo { return ("Leave demo", "xmark", GMTheme.amber) }
        if remote.state != nil, remote.linkName == "Wi-Fi" {
            return remote.pairing.helper_encrypted ? ("Encrypted Wi-Fi", "lock.fill", GMTheme.green) : ("Original Wi-Fi", "wifi", GMTheme.amber)
        }
        if remote.state != nil { return (remote.linkName ?? "Connected", remote.linkName == "Bluetooth" ? "dot.radiowaves.left.and.right" : "wifi", GMTheme.green) }
        if remote.isSetUp { return ("Reconnecting", "wifi.exclamationmark", GMTheme.amber) }
        if remote.pairing.managerReady { return ("Manager", "link", GMTheme.green) }
        return ("Connect", "link", GMTheme.green)
    }

    private func tabButton(_ id: String, _ label: String, _ icon: String) -> some View {
        let active = tab == id
        return Button { tab = id } label: {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold)).frame(height: 22)
                Text(id == "dashboard" && size.isAccessibilitySize ? "Stats" : label)
                    .font(.caption2.weight(active ? .bold : .medium)).minimumScaleFactor(0.8)
            }
            .foregroundStyle(active ? GMTheme.green : GMTheme.textMuted)
            .frame(maxWidth: .infinity, minHeight: 48).padding(.vertical, 3)
            .background(active ? GMTheme.green.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 12))
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier("tab-" + id).accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

func number(_ v: Any?) -> String? {
    guard let value = (v as? NSNumber)?.doubleValue, value.isFinite else { return nil }
    return value.formatted(.number.precision(.fractionLength(0...1)))
}

func pretty(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst().replacingOccurrences(of: "_", with: " ") }

let privacyPolicy = URL(string: "https://github.com/tobyglenn/open-gm/blob/main/docs/PRIVACY.md")!

private struct Welcome: View {
    @ObservedObject var remote: Remote
    @Binding var sheet: Sheet?
    let wide: Bool
    var body: some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18)) : AnyLayout(VStackLayout(spacing: 14))
        layout {
            VStack(alignment: .leading, spacing: 18) {
                WaveformArt().frame(height: wide ? 148 : 94).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Hands-free training").font(.largeTitle.bold()).foregroundStyle(.white)
                    Text("Control your Gym Monster with your voice. Try the controls and practice commands before connecting your equipment.")
                        .font(.subheadline).foregroundStyle(Color.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                }
                BigBtn("Try Demo Mode", GMTheme.green, icon: "play.fill") { remote.setDemo(true) }
                    .accessibilityIdentifier("tryDemo")
                Text("No machine, account or permissions needed to explore.")
                    .font(.footnote).foregroundStyle(GMTheme.textMuted)
            }
            .padding(wide ? 26 : 20).frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [Color(red: 0.06, green: 0.21, blue: 0.20), GMTheme.surface], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(GMTheme.green.opacity(0.22)))
            VStack(spacing: 14) {
                GMCard {
                    SectionTitle("Connect your gym", "link")
                    Text(PackedHelper.version == nil ? "Install Open GM Helper on the machine using a computer. Then pair over your home Wi-Fi or use the code from the helper." :
                            "New machine? Set it up from here. If the helper is already on it, connect with its code.")
                        .font(.subheadline).foregroundStyle(GMTheme.textMuted)
                    if PackedHelper.version != nil {
                        BigBtn("Set up a Gym Monster", GMTheme.surfaceAlt, icon: "wrench.and.screwdriver") { sheet = .machine }.accessibilityIdentifier("setUpMachine")
                    }
                    BigBtn("Set up a connection", GMTheme.surfaceAlt, icon: "wifi") { sheet = .devices }
                    Link("Setup guide", destination: URL(string: "https://github.com/tobyglenn/open-gm/blob/main/docs/SETUP_WIFI_PAIRING.md")!)
                        .font(.footnote.bold()).foregroundStyle(GMTheme.sky).frame(minHeight: 38)
                }
                GMCard {
                    Label("Keep the off control in reach", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.bold()).foregroundStyle(GMTheme.amber)
                    Text("Commands can change real resistance. Always use the machine’s own controls if a command is missed.")
                        .font(.footnote).foregroundStyle(GMTheme.textMuted)
                }
                if !remote.feedback.isEmpty { Text(remote.feedback).font(.footnote).foregroundStyle(GMTheme.amber) }
                HStack {
                    Button("Voice commands") { sheet = .help }
                    Spacer()
                    Link("Privacy policy", destination: privacyPolicy)
                }.font(.footnote.bold()).foregroundStyle(GMTheme.sky).frame(minHeight: 44)
                Text("Open GM is an independent project and is unaffiliated with Speediance.")
                    .font(.caption).foregroundStyle(GMTheme.textMuted).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct WaveformArt: View {
    var body: some View {
        Canvas { context, size in
            let count = 51
            let step = size.width / CGFloat(count)
            for index in 0..<count {
                let x = Double(index) / Double(count - 1)
                let envelope = pow(max(0, sin(Double.pi * x)), 1.2)
                let amp = 0.08 + 0.9 * envelope * abs(cos(5 * Double.pi * x + 0.4)) * (0.78 + 0.22 * sin(44 * x))
                let h = max(3, size.height * amp)
                let rect = CGRect(x: CGFloat(index) * step + step * 0.22, y: (size.height - h) / 2, width: step * 0.56, height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: step * 0.28), with: .color(GMTheme.green.opacity(0.28 + 0.72 * envelope)))
            }
        }
    }
}

private struct ManagerSetup: View {
    @ObservedObject var remote: Remote
    @ObservedObject var discovery: HostDiscovery
    let tab: String
    @Binding var sheet: Sheet?
    let demo: () -> Void
    var body: some View {
        let titles = ["dashboard": "See your training", "coach": "Plan your week", "health": "Follow your recovery"]
        let symbols = ["dashboard": "chart.bar.fill", "coach": "bubble.left.and.text.bubble.right.fill", "health": "heart.fill"]
        GMCard {
            Image(systemName: symbols[tab] ?? "link").font(.largeTitle).foregroundStyle(GMTheme.green).padding(.bottom, 10)
            Text(titles[tab] ?? "Open Manager").font(.title.bold())
            Text("Your workouts and history come from Open GM on your Mac or PC. If it’s signed in to Speediance, this phone is too. If not, you can sign in here once it’s connected.")
                .font(.subheadline).foregroundStyle(GMTheme.textMuted)
            if remote.nearbyName != nil { PairingCode(remote: remote) } else {
                ForEach(computers) { h in BigBtn("Connect to \(h.name)", GMTheme.green, icon: "desktopcomputer") { remote.requestNearbyPair(h) } }
                if computers.isEmpty {
                    HStack(spacing: 10) { ProgressView(); Text("Looking for Open GM on this Wi-Fi…").font(.subheadline) }.accessibilityIdentifier("lookingForHub")
                    Text("Open it on your computer. It appears here by itself.").font(.footnote).foregroundStyle(GMTheme.textMuted)
                }
                if !remote.feedbackOk, !remote.feedback.isEmpty { Text(remote.feedback).font(.footnote).foregroundStyle(GMTheme.amber) }
                BigBtn("Enter an address instead", GMTheme.surfaceAlt, icon: "link") { sheet = .devices }
                BigBtn("Try Demo Mode", GMTheme.surfaceAlt, icon: "play.fill", action: demo)
            }
        }.frame(maxWidth: 570)
        .onAppear { discovery.start() }
        .onChange(of: sheet) { if sheet == nil { discovery.start() } }
        .onDisappear { if sheet == nil { discovery.stop() } }
    }
    private var computers: [DiscoveredHost] { discovery.hosts.filter { $0.kind == "opengm_mac" } }
}

private struct PairingCode: View {
    @ObservedObject var remote: Remote
    var body: some View {
        if let name = remote.nearbyName {
            if let code = remote.nearbyCode {
                Text(code).font(.largeTitle.monospaced().bold()).frame(maxWidth: .infinity).padding(.vertical, 6).accessibilityIdentifier("pairCode")
                Text("Type this code into Open GM on \(name). You only do this once.").font(.subheadline)
            } else { HStack(spacing: 10) { ProgressView(); Text("Connecting to \(name)…") } }
            BigBtn("Cancel", GMTheme.surfaceAlt) { remote.cancelNearby() }
        }
    }
}

/// On the Dashboard of a phone that is its own Hub: a computer to share with, or back to the paired one.
private struct NearbyHubs: View {
    @ObservedObject var remote: Remote
    @ObservedObject var discovery: HostDiscovery
    @Binding var sheet: Sheet?
    private var computers: [DiscoveredHost] { discovery.hosts.filter { $0.kind == "opengm_mac" } }
    var body: some View {
        Group {
            if remote.away {
                GMCard {
                    Text("Showing what’s on this device, because your computer can’t be reached.").font(.subheadline).foregroundStyle(GMTheme.textMuted)
                    BigBtn("Try the computer again", GMTheme.surfaceAlt, icon: "arrow.clockwise") { remote.usePhone(false) }
                }
            } else if remote.nearbyName != nil || !computers.isEmpty {
                GMCard {
                    SectionTitle("Open GM is on a computer nearby", "desktopcomputer", color: GMTheme.sky)
                    if remote.nearbyName != nil { PairingCode(remote: remote) } else {
                        Text("Connect to share its training data. If either one is signed in to Speediance, the other is too.")
                            .font(.subheadline).foregroundStyle(GMTheme.textMuted)
                        ForEach(computers) { h in BigBtn("Connect to \(h.name)", GMTheme.surfaceAlt, icon: "desktopcomputer") { remote.requestNearbyPair(h) } }
                        if !remote.feedbackOk, !remote.feedback.isEmpty { Text(remote.feedback).font(.footnote).foregroundStyle(GMTheme.amber) }
                    }
                }
            } else { Color.clear.frame(height: 0) }
        }
        .onAppear { if !remote.away { discovery.start() } }
        .onChange(of: sheet) { if sheet == nil, !remote.away { discovery.start() } }
        .onDisappear { if sheet == nil { discovery.stop() } }
    }
}

private struct DevicesSheet: View {
    @ObservedObject var remote: Remote
    @ObservedObject var discovery: HostDiscovery
    @Binding var sheet: Sheet?
    @State private var draft = Pairing()
    @State private var port = "8765"
    @State private var problem = ""
    @State private var forget = false
    @State private var scanning = false
    @State private var editedCode = false
    @State private var editedWiFi = false

    var body: some View {
        Form {
            Section {
                if let name = remote.nearbyName {
                    if let code = remote.nearbyCode {
                        Text(code).font(.title.monospaced().bold()).textSelection(.enabled)
                        Text("Enter this code on \(name) only if you started this request. Never send it to anyone.")
                    } else { HStack { ProgressView(); Text("Connecting to \(name)…") } }
                    Button("Cancel request") { remote.cancelNearby() }
                } else {
                    if !scanning { Button("Find nearby devices", systemImage: "wifi") { scanning = true; discovery.start() } }
                    if scanning && discovery.hosts.isEmpty {
                        HStack { ProgressView(); Text("Looking on this Wi-Fi…") }
                        Text("Open Open GM on your Mac or PC and allow Local Network access in Settings. You can enter the details below instead.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(discovery.hosts) { h in
                        Button {
                            if h.kind == "opengm_mac" { remote.requestNearbyPair(h, encrypted: editedWiFi ? draft.helper_encrypted : nil) }
                            else {
                                if draft.helper_host != h.address { draft.helper_token = "" }
                                draft.helper_host = h.address; port = "8765"; draft.host_name = h.name
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(h.name).font(.headline)
                                Text(h.kind == "opengm_mac" ? "Computer · Tap to request pairing" : "Android device · Check the address and enter the helper code")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(h.address).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !remote.feedbackOk && !remote.feedback.isEmpty { Text(remote.feedback).font(.footnote).foregroundStyle(GMTheme.amber) }
            } header: { Text("Nearby pairing") } footer: { Text("Only connect to devices you recognize on a trusted home network.") }

            Section {
                Picker("Machine Wi-Fi", selection: Binding(get: { draft.helper_encrypted }, set: { draft.helper_encrypted = $0; editedWiFi = true })) {
                    Text("Original").tag(false)
                    Text("Encrypted").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(remote.nearbyName != nil || remote.changingConnectionUnsafe)
                .accessibilityIdentifier("machineWiFi")
                if draft.helper_encrypted {
                    Text("Encrypted uses verified HTTPS with Open GM Helper 1.4 or later. It never falls back to Original.")
                        .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("encryptedWiFiNotice")
                } else {
                    Text("Original works with Helper 1.3.9. Use trusted home Wi-Fi only. The pairing code, commands, overlay notes, screen and audio travel unencrypted.")
                        .font(.footnote).foregroundStyle(GMTheme.amber).accessibilityIdentifier("originalWiFiNotice")
                }
                TextField("Local address or host name", text: $draft.helper_host).keyboardType(.URL)
                    .accessibilityIdentifier("helperHost")
                LabeledContent("Port") {
                    TextField("8765", text: $port).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("helperPort")
                }
                SecureField("Pairing code", text: Binding(get: { draft.helper_token }, set: { draft.helper_token = $0; editedCode = true }))
                    .accessibilityIdentifier("helperToken")
            } header: { Text("Gym Monster") } footer: {
                Text("Use the address and code from Open GM Helper. For Bluetooth only, enter just the code and confirm system pairing with Helper 1.4 or later. Open Manager always uses HTTPS.")
            }

            Section {
                TextField("https://example.com/opengm", text: $draft.manager_url).keyboardType(.URL).accessibilityIdentifier("managerURL")
                SecureField("API token", text: $draft.manager_token)
                    .accessibilityIdentifier("managerToken")
            } header: { Text("Open Manager · Optional") } footer: {
                Text("For Dashboard, Coach and Health, enter the HTTPS address and complete token from Open Manager’s Access page. For a new address, use a new token.")
                if remote.pairing.needsSecurePairing { Text("Update Open Manager and pair again to use HTTPS.") }
            }

            if PackedHelper.version != nil {
                Section { Button("Machine setup and care", systemImage: "wrench.and.screwdriver") { sheet = .machine }.accessibilityIdentifier("machineCare") }
            }
            if remote.pairing != Pairing() {
                Section { Button("Forget this pairing", role: .destructive) { forget = true } }
            }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled().navigationTitle("Connect")
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                if !problem.isEmpty {
                    Text(problem).font(.footnote).foregroundStyle(GMTheme.amber).accessibilityIdentifier("setupProblem")
                }
                BigBtn("Save connection", GMTheme.green) { save() }
                    .disabled(remote.nearbyName != nil || remote.changingConnectionUnsafe)
                    .accessibilityIdentifier("saveConnection")
            }
            .padding(.horizontal, 20).padding(.vertical, 10).background(.regularMaterial)
        }
        .onAppear {
            draft = remote.pairing
            draft.manager_url = remote.managerBase ?? draft.manager_url
            port = String(draft.helper_port)
        }
        .onDisappear { remote.cancelNearby(); discovery.stop() }
        .alert("Forget this pairing?", isPresented: $forget) {
            Button("Cancel", role: .cancel) {}
            Button("Forget pairing", role: .destructive) {
                do { try remote.forgetPairing(); sheet = nil } catch { problem = error.localizedDescription }
            }
        } message: { Text("This removes saved access to the machine and Open Manager from this device and stops listening. Turn off any active weight directly on the machine first.") }
    }

    private func save() {
        do {
            guard remote.state?["weight_on"] as? Bool != true else { throw LinkError("Turn off the weight before changing your connection.") }
            var p = draft
            p.host = ""
            p.helper_port = p.helper_host.isEmpty ? 8765 : Int(port) ?? 0
            let previous = remote.pairing
            if !editedCode, !previous.helper_token.isEmpty, previous.helper_token == p.helper_token,
               (previous.helper_host != p.helper_host || previous.helper_port != p.helper_port) {
                throw LinkError("Clear the existing pairing code and enter the code from your new machine.")
            }
            p.host_name = ""
            if p.manager_token.trimmingCharacters(in: .whitespacesAndNewlines) != previous.manager_token ||
                p.managerAddress != previous.managerAddress || p.manager_url.isEmpty {
                p.manager_pin = nil
            }
            let valid = try p.validated()
            if !previous.manager_token.isEmpty, valid.managerAddress != previous.managerAddress,
               previous.manager_token == valid.manager_token {
                throw LinkError("Enter a new API token for the new Open Manager address.")
            }
            try remote.savePairing(valid)
            sheet = nil
        } catch { problem = error.localizedDescription }
    }
}

private struct VoiceSheet: View {
    @ObservedObject var remote: Remote
    @State private var say = ""
    @State private var does = ""
    @State private var problem = ""
    var body: some View {
        Form {
            Section {
                Toggle("Wake word", isOn: $remote.settings.wakeRequired)
                if remote.settings.wakeRequired { TextField("fred", text: $remote.settings.wakeWord) }
            } footer: {
                Text(remote.settings.wakeRequired ? "Start each command, including stop, with the wake word. A blank field uses Fred." :
                        "Listening accepts commands without a wake word. Turn this on to reduce accidental commands.")
            }
            Section {
                Toggle("Sounds after each command", isOn: $remote.settings.beeps)
                Toggle("Ring Mode (turn left, turn right)", isOn: $remote.settings.ringMode)
                Toggle("Predefined workout (continue training)", isOn: $remote.settings.predefined)
                Toggle("Guided Pilates (15 more seconds)", isOn: $remote.settings.guidedPilates)
                HStack { Text("Word for a Pilates band"); TextField("band", text: $remote.settings.bandKeyword).multilineTextAlignment(.trailing) }
            }
            Section("Your own phrases") {
                ForEach(remote.settings.customPhrases.keys.sorted(), id: \.self) { k in
                    LabeledContent("\"\(k)\"", value: remote.settings.customPhrases[k] ?? "")
                        .swipeActions { Button("Remove", role: .destructive) { remote.settings.customPhrases[k] = nil } }
                }
                TextField("When I say… (heavy day)", text: $say)
                TextField("do… (set weight to 100 pounds)", text: $does)
                if !problem.isEmpty { Text(problem).font(.footnote).foregroundStyle(GMTheme.amber) }
                Button("Add phrase") {
                    let a = say.trimmingCharacters(in: .whitespaces).lowercased(), b = does.trimmingCharacters(in: .whitespaces).lowercased()
                    let works = Remote.modes.contains { remote.parser.parse(b, mode: $0.0, ringMode: true).matched }
                    let reserved = Remote.modes.contains { remote.parser.parse(a, mode: $0.0, ringMode: true).matched }
                    if a.isEmpty { problem = "Enter the words you want to say." }
                    else if reserved { problem = "That phrase is already a command. Choose different words." }
                    else if !works { problem = "\"\(b)\" is not a command. Write it the way you would say it." }
                    else { remote.settings.customPhrases[a] = b; say = ""; does = ""; problem = "" }
                }
            }
            Section { Link("Privacy policy", destination: privacyPolicy) } footer: {
                Text("English voice commands use on-device recognition. Field Debug can save clips for you to share. Siri uses Apple’s own speech settings.")
            }
        }.textInputAutocapitalization(.never).navigationTitle("Voice settings")
    }
}

private struct GuardSheet: View {
    @ObservedObject var remote: Remote
    var body: some View {
        Form {
            Section {
                Text("Voice Guard compares spoken commands with your saved voiceprint. Stop, pause and cancel bypass this check. Typed controls, buttons and Siri use their own controls.")
                Text("A recording or a similar voice can still pass. Keep the machine’s off control in reach.").font(.footnote).foregroundStyle(GMTheme.amber)
            }
            if remote.hasVoiceprint { Toggle("Only my voice", isOn: $remote.settings.voiceGuard) }
            Section {
                Text(remote.hasVoiceprint ? "Your voice is saved for this microphone." : "Record three sentences with the microphone you train with (\(remote.micLabel)).")
                if !remote.enrollPrompt.isEmpty { Text(remote.enrollPrompt).font(.title3.bold()) }
                if remote.enrolling { Button("Cancel recording") { remote.cancelEnroll() } }
                else {
                    Button(remote.hasVoiceprint ? "Record again" : "Record my voice") { Task { await remote.enroll() } }
                    if remote.hasVoiceprint { Button("Delete my voiceprint", role: .destructive) { remote.deleteVoiceprint() } }
                }
            }
        }.navigationTitle("Voice Guard")
    }
}

private struct ConnectionSheet: View {
    @ObservedObject var remote: Remote
    var body: some View {
        Form {
            Picker("Connection", selection: $remote.settings.connection) {
                Text("Wi-Fi with Bluetooth backup").tag("hybrid")
                Text("Bluetooth with Wi-Fi backup").tag("bluetooth")
                if remote.wifiAvailable { Text("Wi-Fi only").tag("wifi") }
            }.pickerStyle(.inline).labelsHidden().disabled(remote.working || remote.state?["weight_on"] as? Bool == true)
            Section { LabeledContent("Now using", value: remote.linkName ?? "Not connected") } footer: {
                Text("Switching stops listening and audio. Mirror and machine audio always need Wi-Fi. Turn the weight off before changing your connection.")
            }
        }.navigationTitle("Connection")
    }
}

private struct OverlaySheet: View {
    @ObservedObject var remote: Remote
    @State private var config: [String: Any]?
    @State private var note = "Loading…"
    @State private var saving = false
    private func flag(_ k: String) -> Binding<Bool> {
        Binding(get: { config?[k] as? Bool ?? false }, set: { put([k: $0]) })
    }
    private func low(_ k: String, _ side: String) -> Binding<Bool> {
        Binding(get: { (config?[k] as? String ?? "").hasPrefix("bottom") }, set: { put([k: ($0 ? "bottom_" : "top_") + side]) })
    }
    private func put(_ change: [String: Any]) {
        guard !saving else { return }
        let route = remote.link!, previous = config
        saving = true
        config?.merge(change) { _, new in new }
        note = "Saving…"
        Task {
            defer { saving = false }
            let result = try? await route.request("PUT", "/overlays", body: change)
            guard result?["ok"] as? Bool == true else { config = previous; note = "Could not save. Check the connection."; return }
            if let latest = result?["overlays"] as? [String: Any] { config = latest }
            note = remote.settings.demo ? "Updated in this demo." : "Saved"
        }
    }
    var body: some View {
        Form {
            Section { Text(remote.settings.demo ? "Practice changing the cards. No machine is contacted." : "Cards shown on the Gym Monster.").font(.footnote) }
            if config != nil {
                Section {
                    Toggle("Stats bar", isOn: flag("stats_bar"))
                    Toggle("Current exercise", isOn: flag("exercise_card"))
                    Toggle("Progress trends", isOn: flag("progress_panel"))
                    Toggle("My exercise notes", isOn: flag("custom_note_banner"))
                    Toggle("Exercise card at the bottom", isOn: low("exercise_corner", "left"))
                    Toggle("Progress at the bottom", isOn: low("progress_corner", "right"))
                }.disabled(saving)
            }
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }.navigationTitle("Overlays")
        .task {
            let value = try? await remote.link.request("GET", "/overlays")
            guard value?["stats_bar"] is Bool else { note = "Could not read overlays. Check your pairing."; return }
            config = value
            note = ""
        }
    }
}

/// Everything the app understands in each mode, with examples. Other everyday wordings work too.
private struct HelpSheet: View {
    @ObservedObject var remote: Remote
    @State private var mode = "free_lift"
    var body: some View {
        Form {
            Section {
                Picker("Mode", selection: $mode) { ForEach(Remote.modes, id: \.0) { Text($0.1).tag($0.0) } }.pickerStyle(.segmented)
            } footer: {
                Text((remote.settings.wakeRequired ? "Start with \"\(remote.settings.wakeWord.capitalized)\". " : "") + "These are examples. Other everyday ways of saying the same thing work too, with \"please\" and \"can you\" if you like.")
            }
            ForEach(remote.parser.help.filter { $0.modes?.contains(mode) != false }, id: \.title) { h in
                Section(h.title) { ForEach(h.say, id: \.self) { Text("\u{201C}\($0)\u{201D}") } }
            }
        }.navigationTitle("What can I say?").onAppear { mode = remote.settings.mode }
    }
}

private struct TypeSheet: View {
    @ObservedObject var remote: Remote
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    var body: some View {
        Form {
            TextField("Enter a command", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("typedCommand")
            if remote.settings.wakeRequired { Text("Begin with “\(remote.settings.wakeWord)”.").font(.footnote) }
            if !remote.settings.demo { Text("Running a command can change real resistance.").font(.footnote).foregroundStyle(GMTheme.amber) }
            Button(remote.settings.demo ? "Run in demo" : "Run on machine") { remote.type(text); dismiss() }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("runTyped")
        }.navigationTitle("Type a command")
    }
}

private struct MicSheet: View {
    @ObservedObject var remote: Remote
    @State private var chosen: String?
    var body: some View {
        Form {
            Picker("Microphone", selection: Binding(get: { chosen }, set: { chosen = $0; remote.mic.preferredInput = $0; remote.refreshMicLabel() })) {
                Text("Automatic (USB, then Bluetooth)").tag(String?.none)
                ForEach(remote.mic.inputs(), id: \.uid) { p in Text(HotMic.label(p)).tag(Optional(p.uid)) }
            }.pickerStyle(.inline).labelsHidden()
            Section { Text("Wireless mic receivers on USB-C and Bluetooth microphones both work. A Bluetooth headset microphone puts your music in call quality; choose the iPhone microphone to keep stereo sound.").font(.footnote) }
        }.navigationTitle("Microphone").onAppear { chosen = remote.mic.preferredInput }
    }
}

// MARK: - Reusable controls

struct SectionTitle: View {
    let title: String
    let icon: String
    let color: Color
    init(_ title: String, _ icon: String, color: Color = GMTheme.green) { self.title = title; self.icon = icon; self.color = color }
    var body: some View {
        Label { Text(title).font(.headline.bold()).foregroundStyle(.white) } icon: {
            Image(systemName: icon).foregroundStyle(color).font(.headline)
        }.accessibilityAddTraits(.isHeader)
    }
}

struct GMCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GMTheme.surface, in: RoundedRectangle(cornerRadius: 19))
            .overlay(RoundedRectangle(cornerRadius: 19).stroke(GMTheme.stroke, lineWidth: 1))
    }
}

struct BigBtn: View {
    let label: String
    let bg: Color
    let icon: String?
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    init(_ label: String, _ bg: Color, icon: String? = nil, action: @escaping () -> Void) {
        self.label = label; self.bg = bg; self.icon = icon; self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).accessibilityHidden(true) }
                Text(label).multilineTextAlignment(.center)
            }
            .font(.subheadline.bold())
            .foregroundStyle(bg == GMTheme.green || bg == GMTheme.sky ? GMTheme.bg : .white)
            .padding(.horizontal, 8).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(bg, in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain).opacity(enabled ? 1 : 0.45)
    }
}

struct SmallBtn: View {
    let label: String
    let bg: Color
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    init(_ label: String, _ bg: Color, action: @escaping () -> Void) { self.label = label; self.bg = bg; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(label).font(.footnote.weight(.semibold)).foregroundStyle(.white)
                .multilineTextAlignment(.center).padding(.horizontal, 5).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(bg, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).opacity(enabled ? 1 : 0.45)
    }
}

struct ChipBtn: View {
    let label: String
    let icon: String?
    let active: Bool
    let tint: Color
    let action: () -> Void
    init(_ label: String, _ active: Bool, icon: String? = nil, tint: Color = GMTheme.green, action: @escaping () -> Void) {
        self.label = label; self.icon = icon; self.active = active; self.tint = tint; self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).foregroundStyle(tint).accessibilityHidden(true) }
                Text(label).multilineTextAlignment(.center)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(active ? tint : .white)
            .padding(.horizontal, 8).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 44)
            .background(active ? tint.opacity(0.15) : GMTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }
}
