import SwiftUI
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

enum GMTheme {
    static let bg = Color(red: 11/255, green: 17/255, blue: 23/255)
    static let surface = Color(red: 20/255, green: 27/255, blue: 36/255)
    static let surfaceAlt = Color(red: 30/255, green: 39/255, blue: 52/255)
    static let stroke = Color(red: 44/255, green: 56/255, blue: 72/255)
    static let green = Color(red: 34/255, green: 197/255, blue: 94/255)
    static let greenDark = Color(red: 19/255, green: 78/255, blue: 43/255)
    static let red = Color(red: 220/255, green: 38/255, blue: 38/255)
    static let blue = Color(red: 59/255, green: 130/255, blue: 246/255)
    static let amber = Color(red: 245/255, green: 158/255, blue: 11/255)
    static let textMuted = Color(red: 148/255, green: 163/255, blue: 184/255)
}

@main
struct OpenGMVoiceApp: App {
    @StateObject private var remote = Remote.shared
    var body: some Scene {
        WindowGroup {
            RootView(remote: remote).preferredColorScheme(.dark)
                .onOpenURL { url in if url.host == "listen" { Task { await remote.startListening() } } }
        }
    }
}

private enum Sheet: String, Identifiable { case devices, voice, guardian, connection, overlays, typing, mic, help; var id: String { rawValue } }

struct RootView: View {
    @ObservedObject var remote: Remote
    @StateObject private var discovery = HostDiscovery()
    @State private var tab = "remote"
    @State private var sheet: Sheet?
    @State private var mirror = false

    var body: some View {
        ZStack {
            GMTheme.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Open GM").font(.title2.bold()).foregroundStyle(.white)
                        Text("Hands-free Speediance remote").font(.caption).foregroundStyle(GMTheme.textMuted)
                    }
                    Spacer()
                    Button { sheet = .devices } label: {
                        Text(pill.0).font(.caption.bold()).foregroundStyle(pill.1).padding(.horizontal, 12).padding(.vertical, 7)
                            .background(pill.1.opacity(0.16)).overlay(Capsule().stroke(pill.1, lineWidth: 1)).clipShape(Capsule())
                    }
                }.padding(.horizontal, 18).padding(.vertical, 10)
                if remote.recording {
                    HStack {
                        Text("Recording").font(.caption.bold())
                        Spacer()
                        Button("It missed me") { remote.markMissed() }.font(.caption.bold()).padding(.horizontal, 12).padding(.vertical, 8).background(.black.opacity(0.3)).clipShape(Capsule())
                        Button("Stop and send") { remote.toggleDebug() }.font(.caption.bold()).padding(.horizontal, 12).padding(.vertical, 8).background(.black.opacity(0.3)).clipShape(Capsule())
                    }.foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 8).background(GMTheme.red)
                }
                ScrollView {
                    VStack(spacing: 12) {
                        switch tab {
                        case "remote": RemoteTab(remote: remote, discovery: discovery, sheet: $sheet, mirror: $mirror)
                        case "dashboard": DashboardTab(remote: remote)
                        case "coach": CoachTab(remote: remote)
                        default: HealthTab(remote: remote)
                        }
                    }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 16)
                }.scrollDismissesKeyboard(.interactively)
                HStack {
                    tabButton("remote", "Remote", "mic.fill")
                    tabButton("dashboard", "Dashboard", "chart.bar.fill")
                    tabButton("coach", "Coach", "figure.strengthtraining.traditional")
                    tabButton("health", "Health", "heart.fill")
                }.padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 6).background(Color(red: 17/255, green: 24/255, blue: 34/255))
            }
        }
        .onAppear { discovery.start(); remote.refreshMicLabel() }
        .onDisappear { discovery.stop() }
        .sheet(item: $sheet, onDismiss: { remote.cancelEnroll() }) { s in
            NavigationStack {
                Group {
                    switch s {
                    case .devices: DevicesSheet(remote: remote, discovery: discovery, sheet: $sheet)
                    case .voice: VoiceSheet(remote: remote)
                    case .guardian: GuardSheet(remote: remote)
                    case .connection: ConnectionSheet(remote: remote)
                    case .overlays: OverlaySheet(remote: remote)
                    case .typing: TypeSheet(remote: remote)
                    case .help: HelpSheet(remote: remote)
                    case .mic: MicSheet(remote: remote)
                    }
                }.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { sheet = nil } } }
            }.preferredColorScheme(.dark)
        }
        .sheet(item: $remote.shareFile) { f in ShareSheet(url: f.url) }
        .fullScreenCover(isPresented: $mirror) { MirrorView(remote: remote) }
    }

    private var pill: (String, Color) {
        if remote.settings.demo { return ("● Demo", GMTheme.amber) }
        if remote.state != nil { return ("● \(remote.linkName ?? remote.pairing.host_name)", GMTheme.green) }
        if remote.isSetUp { return ("○ Reconnecting", GMTheme.textMuted) }
        return discovery.hosts.isEmpty ? ("○ Connect", GMTheme.textMuted) : ("● \(discovery.hosts.count) found", GMTheme.amber)
    }

    private func tabButton(_ id: String, _ label: String, _ icon: String) -> some View {
        let active = tab == id
        return Button {
            tab = id
            if id == "dashboard" { Task { await remote.refreshDashboard() } }
            if id == "health" { Task { await remote.refreshHealth() } }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 16))
                Text(label).font(.caption2.weight(active ? .bold : .regular))
                Capsule().fill(active ? GMTheme.green : .clear).frame(width: 20, height: 3)
            }
            .foregroundStyle(active ? GMTheme.green : GMTheme.textMuted).frame(maxWidth: .infinity).padding(.vertical, 6)
            .background(active ? GMTheme.green.opacity(0.12) : .clear).clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

private func number(_ v: Any?) -> String? { (v as? Double).map { $0 == $0.rounded() ? String(Int($0)) : String(format: "%.1f", $0) } }
private func pretty(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst().replacingOccurrences(of: "_", with: " ") }

/// Shown until the phone is paired, for people who got the app from the App Store.
private struct PairingSteps: View {
    @ObservedObject var remote: Remote
    @ObservedObject var discovery: HostDiscovery
    @Binding var sheet: Sheet?
    var body: some View {
        let macs = discovery.hosts.filter { $0.kind == "opengm_mac" }
        GMCard {
            Text("Pair this phone").font(.headline).foregroundStyle(.white)
            step(1, "On your Mac, open OpenGM. Keep the Mac and this phone on the same Wi-Fi.")
            step(2, macs.isEmpty ? "Your Mac's name will appear here. Tap it." : "Tap your Mac:")
            ForEach(macs) { m in BigBtn(m.name, GMTheme.green) { Task { await remote.requestNearbyPair(m) } } }
            if macs.isEmpty {
                HStack(spacing: 8) { ProgressView(); Text("Looking for your Mac…").font(.caption).foregroundStyle(GMTheme.textMuted) }
                Text("Nothing after a minute? In iPhone Settings, open Open GM and turn on Local Network.").font(.caption).foregroundStyle(GMTheme.textMuted)
            }
            step(3, "On the Mac, press Allow next to this phone's name.")
            if !remote.feedback.isEmpty { Text(remote.feedback).font(.footnote).foregroundStyle(remote.feedbackOk ? GMTheme.green : GMTheme.amber) }
            Button("No Mac? Enter the details by hand") { sheet = .devices }.font(.footnote)
        }
    }
    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.caption.bold()).foregroundStyle(.white).frame(width: 22, height: 22).background(GMTheme.surfaceAlt).clipShape(Circle())
            Text(text).font(.subheadline).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

private struct RemoteTab: View {
    @ObservedObject var remote: Remote
    @ObservedObject var discovery: HostDiscovery
    @Binding var sheet: Sheet?
    @Binding var mirror: Bool
    private let bands: [(String, Color)] = [("yellow", Color(red: 0.63, green: 0.38, blue: 0.03)), ("pink", Color(red: 0.75, green: 0.09, blue: 0.36)), ("blue", Color(red: 0.11, green: 0.31, blue: 0.85)),
                                            ("orange", Color(red: 0.76, green: 0.25, blue: 0.05)), ("green", Color(red: 0.08, green: 0.5, blue: 0.24)), ("purple", Color(red: 0.42, green: 0.13, blue: 0.66))]
    private func text(_ k: String) -> String? { (remote.state?[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    private func send(_ a: String, _ p: [String: Any] = [:]) { if remote.isSetUp { remote.send(a, p) } else { sheet = .devices } }

    var body: some View {
        let s = remote.state, on = s?["weight_on"] as? Bool, home = s?["page"] as? String == "home", mode = remote.settings.mode, rowing = mode == "rowing", pilates = mode == "pilates", lifting = mode == "free_lift" || mode == "guided"
        if !remote.isSetUp { PairingSteps(remote: remote, discovery: discovery, sheet: $sheet) }
        GMCard {
            HStack(spacing: 8) {
                let badge: (String, Color) = s == nil ? ("Offline", GMTheme.textMuted) : on == true ? ("Weight on", GMTheme.green) : on == false ? ("Weight off", GMTheme.amber) : home ? ("On the home page", GMTheme.textMuted) : ("Weight state not readable", GMTheme.textMuted)
                Text(badge.0).font(.caption.bold()).foregroundStyle(badge.1).padding(.horizontal, 10).padding(.vertical, 4)
                    .background(badge.1.opacity(0.16)).overlay(Capsule().stroke(badge.1, lineWidth: 1)).clipShape(Capsule())
                Text((remote.settings.mode == "pilates" ? [] : [text("implement"), text("resistance_mode")]).compactMap { $0.map(pretty) }.joined(separator: " · ")).font(.caption).foregroundStyle(GMTheme.textMuted)
                Spacer()
            }
            if !pilates || s?["pilates_bands"] is [String] { HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(pilates ? (s?["pilates_bands"] as? [String]).map { "\($0.count)" } ?? "--" : number(s?[rowing ? "rowing_level" : "weight_value"]) ?? "--").font(.system(size: 54, weight: .bold, design: .rounded)).foregroundStyle(.white).accessibilityIdentifier("weight")
                Text(rowing ? "level" : pilates ? "bands" : text("unit") ?? "").font(.title3).foregroundStyle(GMTheme.textMuted)
                if let e = number(s?["extra_weight_value"]), e != "0" { Text("+\(e) extra").font(.subheadline.bold()).foregroundStyle(GMTheme.blue).padding(.leading, 8) }
                Spacer()
            } }
            if let e = text("exercise_name") { Text(e).font(.subheadline.bold()).foregroundStyle(.white) }
            if let b = s?["pilates_bands"] as? [String], !b.isEmpty { Text("Bands: " + b.map(pretty).joined(separator: " · ")).font(.caption.bold()).foregroundStyle(.yellow) }
            if let n = text("active_note") {
                Text("Note: \(n)").font(.caption).foregroundStyle(.yellow).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(GMTheme.amber.opacity(0.15)).clipShape(RoundedRectangle(cornerRadius: 10))
            }
            if s?["controller_ready"] as? Bool == false { Text("Turn on screen control in Open GM Helper on the Gym Monster.").font(.caption).foregroundStyle(GMTheme.amber) }
            HStack(spacing: 10) {
                if home { BigBtn("Open " + (mode == "pilates" ? "Pilates" : rowing ? "Rowing" : "Free Lift"), GMTheme.green) { remote.open(mode == "guided" ? "free_lift" : mode) } } else {
                if lifting { BigBtn("−5", GMTheme.surfaceAlt) { send("remove_weight", ["delta": 5]) }.frame(maxWidth: 80) }
                BigBtn(on == true ? "Turn off" : "Turn on", on == true ? GMTheme.red : GMTheme.green) { send(on == true ? "turn_off" : "turn_on") }
                if lifting { BigBtn("+5", GMTheme.surfaceAlt) { send("add_weight", ["delta": 5]) }.frame(maxWidth: 80) }
                }
            }
        }
        GMCard {
            BigBtn(remote.listening ? "Listening. Tap to stop" : "Start hands-free listening", remote.listening ? GMTheme.red : GMTheme.blue) { remote.toggleListening() }
            if remote.listening {
                GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(GMTheme.surfaceAlt); Capsule().fill(GMTheme.green).frame(width: max(4, g.size.width * CGFloat(remote.micLevel))) } }.frame(height: 5)
            }
            if !remote.lastHeard.isEmpty { Text("Heard: \(remote.lastHeard)").font(.caption).foregroundStyle(GMTheme.textMuted) }
            if !remote.feedback.isEmpty { Text(remote.feedback).font(.footnote).foregroundStyle(remote.feedbackOk ? GMTheme.green : GMTheme.amber).accessibilityIdentifier("feedback") }
            HStack(spacing: 8) {
                ChipBtn("Voice settings", false) { sheet = .voice }
                ChipBtn(remote.settings.voiceGuard ? "Voice Guard on" : "Voice Guard", remote.settings.voiceGuard) { sheet = .guardian }
                ChipBtn("Type", false) { sheet = .typing }
            }
            HStack(spacing: 8) {
                ChipBtn("What can I say?", false) { sheet = .help }
                ChipBtn("Mic: \(remote.micLabel)", false) { sheet = .mic }
            }
        }
        GMCard {
            HStack(spacing: 6) {
                ForEach(Remote.modes, id: \.0) { id, label in
                    let active = mode == id
                    Button { remote.open(id) } label: {
                        Text(label).font(.caption.weight(active ? .bold : .regular)).foregroundStyle(active ? .white : GMTheme.textMuted).frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(active ? GMTheme.greenDark : GMTheme.surfaceAlt).overlay(RoundedRectangle(cornerRadius: 10).stroke(active ? GMTheme.green : .clear, lineWidth: 1)).clipShape(RoundedRectangle(cornerRadius: 10))
                    }.accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            if mode == "pilates" {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 8) { ForEach(bands, id: \.0) { n, c in SmallBtn("+ " + pretty(n), c) { send("add_band", ["bands": [n]]) } } }
                SmallBtn("Remove all bands", GMTheme.surfaceAlt) { send("remove_all_bands") }
            } else if rowing {
                HStack(spacing: 8) { SmallBtn("Level −1", GMTheme.surfaceAlt) { send("remove_levels", ["delta": 1]) }; SmallBtn("Level +1", GMTheme.surfaceAlt) { send("add_levels", ["delta": 1]) } }
            } else {
                HStack(spacing: 8) { pick("Barbell", "implement", "barbell", "set_barbell"); pick("Dumbbell", "implement", "dumbbell", "set_dumbbell") }
                HStack(spacing: 8) { ForEach([("standard", "Standard"), ("chain", "Chain"), ("eccentric", "Eccentric"), ("constant_speed", "Constant")], id: \.0) { v, n in pick(n, "resistance_mode", v, "set_mode", ["mode": v]) } }
                HStack(spacing: 8) { ForEach(["zero", "low", "high"], id: \.self) { v in pick(pretty(v) + " assist", "assistance", v, "set_assistance", ["level": v]) } }
            }
            if !inWorkout { SmallBtn("Flip the Gym Monster's screen", GMTheme.surfaceAlt) { send("flip_screen") } } else {
            HStack(spacing: 8) { SmallBtn("Pause", GMTheme.surfaceAlt) { send("pause") }; SmallBtn("Resume", GMTheme.surfaceAlt) { send("resume") }; SmallBtn("Skip", GMTheme.surfaceAlt) { send("skip_step") } }
            HStack(spacing: 8) { SmallBtn("Previous", GMTheme.surfaceAlt) { send("previous_screen") }; SmallBtn("Next", GMTheme.surfaceAlt) { send("next_screen") }; SmallBtn("Flip", GMTheme.surfaceAlt) { send("flip_screen") } }
            if mode == "guided" || mode == "pilates" { HStack(spacing: 8) { SmallBtn("+15 s", GMTheme.surfaceAlt) { send("more_time_15s") }; if mode == "guided" { SmallBtn("Continue training", GMTheme.surfaceAlt) { send("continue_training") } } } }
            }
        }
        HStack(spacing: 8) {
            ChipBtn("Mirror", false) { mirror = true }
            ChipBtn(remote.audioOn ? "Audio on" : "Audio to headphones", remote.audioOn) { remote.toggleAudio() }
            ChipBtn("Overlays", false) { sheet = .overlays }
            Spacer()
        }
        HStack(spacing: 8) {
            ChipBtn("Field Debug", remote.recording, tint: GMTheme.red) { remote.toggleDebug() }
            ChipBtn("Connection", false) { sheet = .connection }
            ChipBtn(remote.settings.demo ? "Leave demo" : "Demo Mode", remote.settings.demo) { remote.settings.demo.toggle(); remote.poll() }
            Spacer()
        }
    }
    /// Speediance's Free Lift and home pages have no pause, skip or next, so those buttons only show for workouts.
    private var inWorkout: Bool { remote.settings.mode == "guided" || (text("page") != "lift" && text("page") != "home") }
    private func pick(_ label: String, _ key: String, _ value: String, _ action: String, _ params: [String: Any] = [:]) -> SmallBtn {
        SmallBtn(label, text(key) == value ? GMTheme.greenDark : GMTheme.surfaceAlt) { send(action, params) }
    }
}

private struct DashboardTab: View {
    @ObservedObject var remote: Remote
    var body: some View {
        if let d = remote.dashboard {
            let today = d["today"] as? [String: Any] ?? [:], stats = d["stats"] as? [String: Any] ?? [:]
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                StatCard(label: "Today's volume", value: number(today["volume"]) ?? "0")
                StatCard(label: "Today's sessions", value: number(today["sessions"]) ?? "0")
                StatCard(label: "Streak", value: (number(stats["streak_days"]) ?? "0") + " d")
                StatCard(label: "Volume this week", value: number(stats["volume_this_week"]) ?? "0")
            }
        } else {
            GMCard { Text(!remote.managerNote.isEmpty ? remote.managerNote : remote.managerBase == nil ? "Pair with Open Manager to see your training." : "Loading…").font(.subheadline).foregroundStyle(GMTheme.textMuted) }
        }
        BigBtn("Refresh", GMTheme.surfaceAlt) { Task { await remote.refreshDashboard() } }
    }
}

private struct CoachTab: View {
    @ObservedObject var remote: Remote
    @State private var draft = ""
    var body: some View {
        GMCard {
            if remote.coach.isEmpty { Text("Tell Coach about your week: days you can train, what hurts, how you slept, or a session you skipped.").font(.subheadline).foregroundStyle(GMTheme.textMuted) }
            ForEach(Array(remote.coach.enumerated()), id: \.offset) { _, m in
                Text(m.text).font(.subheadline).foregroundStyle(.white).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(m.mine ? GMTheme.greenDark : GMTheme.surfaceAlt).clipShape(RoundedRectangle(cornerRadius: 14)).padding(m.mine ? .leading : .trailing, 32)
            }
        }
        GMCard {
            TextField("I slept badly, make tomorrow lighter", text: $draft, axis: .vertical).padding(12).background(GMTheme.bg).clipShape(RoundedRectangle(cornerRadius: 10)).foregroundStyle(.white)
            BigBtn("Send", GMTheme.green) {
                let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { draft = ""; Task { await remote.askCoach(t) } }
            }
        }
    }
}

private struct HealthTab: View {
    @ObservedObject var remote: Remote
    var body: some View {
        let ready = remote.health?["readiness"] as? [String: Any]
        GMCard {
            Text("Readiness").font(.caption).foregroundStyle(GMTheme.textMuted)
            Text(number(ready?["score"]).map { "\($0) · \(ready?["label"] as? String ?? "")" } ?? "Not enough data yet").font(.title2.bold()).foregroundStyle(.white)
            ForEach(ready?["reasons"] as? [String] ?? [], id: \.self) { Text($0).font(.footnote).foregroundStyle(GMTheme.textMuted) }
        }
        let metrics = remote.health?["metrics"] as? [String: [String: Any]] ?? [:]
        ForEach(metrics.keys.sorted(), id: \.self) { k in
            GMCard { HStack {
                Text(["hrv": "Heart rate variability", "resting_hr": "Resting heart rate", "sleep_hours": "Sleep"][k] ?? pretty(k)).font(.subheadline).foregroundStyle(.white)
                Spacer()
                Text("\(number(metrics[k]?["value"]) ?? "--") \(metrics[k]?["unit"] as? String ?? "")").font(.subheadline.bold()).foregroundStyle(GMTheme.green)
            } }
        }
        if !remote.managerNote.isEmpty { Text(remote.managerNote).font(.footnote).foregroundStyle(GMTheme.amber) }
        Text("Reads workouts, sleep, steps, distance, active calories, heart and body measurements from the last 30 days, and sends them to your Open Manager\(remote.managerBase.map { " at \($0)" } ?? ""). Nothing goes to the makers of this app.")
            .font(.footnote).foregroundStyle(GMTheme.textMuted)
        Link("Privacy policy", destination: privacyPolicy).font(.footnote)
        BigBtn("Sync from Apple Health", GMTheme.blue) { Task { await remote.syncHealth() } }
    }
}

// MARK: - Sheets

private let privacyPolicy = URL(string: "https://github.com/tobyglenn/open-gm/blob/main/docs/PRIVACY.md")!

private struct DevicesSheet: View {
    @ObservedObject var remote: Remote
    @ObservedObject var discovery: HostDiscovery
    @Binding var sheet: Sheet?
    @State private var draft = Pairing()
    @State private var url = ""
    var body: some View {
        Form {
            Section("On this Wi-Fi") {
                if discovery.hosts.isEmpty { Text("Nothing found yet. Open OpenGM on your Mac on the same Wi-Fi, or enter the details below.").font(.footnote).foregroundStyle(.secondary) }
                ForEach(discovery.hosts) { h in
                    Button {
                        if h.kind == "opengm_mac" { sheet = nil; Task { await remote.requestNearbyPair(h) } }
                        else { draft.helper_host = h.address; draft.helper_port = 8765; draft.host_name = h.name }
                    } label: { VStack(alignment: .leading) { Text(h.name).font(.headline); Text(h.kind == "opengm_mac" ? "Mac. Tap to pair" : "Gym Monster. Tap, then enter its pairing code").font(.caption).foregroundStyle(.secondary) } }
                }
            }
            Section("Gym Monster") {
                TextField("Address, or empty for Bluetooth only", text: $draft.helper_host)
                TextField("Port", value: $draft.helper_port, format: .number.grouping(.never)).keyboardType(.numberPad)
                TextField("Pairing code", text: $draft.helper_token)
                Text("The address and code are shown in Open GM Helper on the Gym Monster.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Open Manager (dashboard, coach, health)") {
                TextField("https://example.com/opengm", text: $url).keyboardType(.URL)
                TextField("API token", text: $draft.manager_token)
            }
            Section {
                Button("Save") {
                    draft.manager_url = url.trimmingCharacters(in: .whitespaces)
                    if draft.host_name.isEmpty || draft.host_name == "Not paired" { draft.host_name = draft.helper_host.isEmpty ? "Gym Monster" : draft.helper_host }
                    remote.pairing = draft; remote.savePairing(); sheet = nil
                }
                if remote.pairing != Pairing() { Button("Forget this pairing", role: .destructive) { remote.forgetPairing(); sheet = nil } }
            }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled().navigationTitle("Connect")
        .onAppear { draft = remote.pairing; url = remote.managerBase ?? "" }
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
                if remote.settings.wakeRequired { TextField("Wake word", text: $remote.settings.wakeWord) }
            } footer: { Text("Only listen to sentences that start with \"\(remote.settings.wakeWord)\".") }
            Section {
                Toggle("Sounds after each command", isOn: $remote.settings.beeps)
                Toggle("Follow the machine's mode", isOn: $remote.settings.followMachine)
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
                    if a.isEmpty { problem = "Enter the words you want to say." }
                    else if !works { problem = "\"\(b)\" is not a command. Write it the way you would say it." }
                    else { remote.settings.customPhrases[a] = b; say = ""; does = ""; problem = "" }
                }
            }
            Section { Link("Privacy policy", destination: privacyPolicy) } footer: { Text("Speech is recognized on this iPhone. Your voice is not sent anywhere.") }
        }.textInputAutocapitalization(.never).navigationTitle("Voice settings")
    }
}

private struct GuardSheet: View {
    @ObservedObject var remote: Remote
    var body: some View {
        Form {
            Section { Text("Checks that it is you before any command runs, except stop, pause and cancel, which work for everyone. It keeps other people nearby from changing your weight. It is not a lock: a recording or a similar voice can get through.").font(.footnote) }
            if remote.hasVoiceprint { Toggle("Only my voice", isOn: $remote.settings.voiceGuard) }
            Section {
                Text(remote.hasVoiceprint ? "Your voice is saved for this microphone." : "Record three sentences with the microphone you train with (\(remote.micLabel)).")
                if !remote.enrollPrompt.isEmpty { Text(remote.enrollPrompt).font(.title3.bold()) }
                Button(remote.hasVoiceprint ? "Record again" : "Record my voice") { Task { await remote.enroll() } }
                if remote.hasVoiceprint { Button("Delete my voiceprint", role: .destructive) { remote.deleteVoiceprint() } }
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
                Text("Wi-Fi only").tag("wifi")
            }.pickerStyle(.inline).labelsHidden()
            Section { LabeledContent("Now using", value: remote.linkName ?? "not connected") } footer: { Text("If one drops, commands switch to the other. Mirror and audio always need Wi-Fi.") }
        }.navigationTitle("Connection")
    }
}

private struct OverlaySheet: View {
    @ObservedObject var remote: Remote
    @State private var config: [String: Any]?
    @State private var note = "Loading…"
    private func flag(_ k: String) -> Binding<Bool> { Binding(get: { config?[k] as? Bool ?? true }, set: { config?[k] = $0; put([k: $0]) }) }
    private func low(_ k: String, _ side: String) -> Binding<Bool> { Binding(get: { (config?[k] as? String ?? "").hasPrefix("bottom") }, set: { let v = ($0 ? "bottom_" : "top_") + side; config?[k] = v; put([k: v]) }) }
    private func put(_ o: [String: Any]) { Task { note = (try? await remote.link.request("PUT", "/overlays", body: o))?["ok"] as? Bool == true ? "Saved" : "Could not save" } }
    var body: some View {
        Form {
            Section { Text("Cards shown over Speediance on the Gym Monster itself.").font(.footnote) }
            if config != nil {
                Toggle("Stats bar", isOn: flag("stats_bar")); Toggle("Current exercise", isOn: flag("exercise_card")); Toggle("Progress trends", isOn: flag("progress_panel")); Toggle("My exercise notes", isOn: flag("custom_note_banner"))
                Toggle("Exercise card at the bottom", isOn: low("exercise_corner", "left")); Toggle("Progress at the bottom", isOn: low("progress_corner", "right"))
            }
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }.navigationTitle("Overlays")
        .task { config = try? await remote.link.request("GET", "/overlays"); note = config == nil ? "Not connected to the Gym Monster." : "" }
    }
}

/// Everything the app understands in each mode, with examples. Other everyday wordings work too.
private struct HelpSheet: View {
    @ObservedObject var remote: Remote
    @State private var mode = ""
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
        }.navigationTitle("What can I say?").onAppear { if mode.isEmpty { mode = remote.settings.mode } }
    }
}

private struct TypeSheet: View {
    @ObservedObject var remote: Remote
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    var body: some View {
        Form {
            TextField("change 5 to 10 pounds and then turn on", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Run") { remote.type(text); dismiss() }.disabled(text.isEmpty)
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

// MARK: - Reusable Dark Components

struct GMCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GMTheme.surface)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(GMTheme.stroke, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct StatCard: View {
    let label: String
    let value: String
    var body: some View {
        GMCard {
            Text(label).font(.caption).foregroundStyle(GMTheme.textMuted)
            Text(value).font(.title.bold()).foregroundStyle(.white)
        }
    }
}

struct BigBtn: View {
    let label: String
    let bg: Color
    let action: () -> Void
    init(_ label: String, _ bg: Color, action: @escaping () -> Void) {
        self.label = label; self.bg = bg; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(bg)
                .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }
}

struct SmallBtn: View {
    let label: String
    let bg: Color
    let action: () -> Void
    init(_ label: String, _ bg: Color, action: @escaping () -> Void) {
        self.label = label; self.bg = bg; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(bg)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct ChipBtn: View {
    let label: String
    let active: Bool
    var tint: Color = GMTheme.green
    let action: () -> Void
    init(_ label: String, _ active: Bool, tint: Color = GMTheme.green, action: @escaping () -> Void) {
        self.label = label; self.active = active; self.tint = tint; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.caption.bold())
                .foregroundStyle(active ? tint : GMTheme.textMuted)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(active ? tint.opacity(0.18) : GMTheme.surfaceAlt)
                .overlay(Capsule().stroke(active ? tint : Color.white.opacity(0.08), lineWidth: 1))
                .clipShape(Capsule())
        }
    }
}
