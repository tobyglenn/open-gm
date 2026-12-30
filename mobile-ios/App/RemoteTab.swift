import SwiftUI

struct RemoteTab: View {
    @ObservedObject var remote: Remote
    @Binding var sheet: Sheet?
    @Binding var mirror: Bool
    let wide: Bool
    let changeDemo: () -> Void
    @State private var confirmDebug = false
    @State private var weightSheet: String?
    @State private var newWeight = ""
    @Environment(\.dynamicTypeSize) private var size

    private let bands: [(String, Color)] = [
        ("yellow", Color(red: 0.59, green: 0.40, blue: 0.02)), ("pink", Color(red: 0.69, green: 0.10, blue: 0.36)),
        ("blue", Color(red: 0.11, green: 0.31, blue: 0.85)), ("orange", Color(red: 0.68, green: 0.25, blue: 0.05)),
        ("green", Color(red: 0.06, green: 0.44, blue: 0.23)), ("purple", Color(red: 0.42, green: 0.13, blue: 0.66))
    ]
    private var mode: String { remote.settings.mode }
    private var on: Bool? { remote.state?["weight_on"] as? Bool }
    private var home: Bool { text("page") == "home" }
    private var lifting: Bool { mode == "free_lift" || mode == "guided" }
    private var pilates: Bool { mode == "pilates" }
    private var rowing: Bool { mode == "rowing" }
    private var connected: Bool { remote.state != nil && remote.state?["controller_ready"] as? Bool != false }
    private var canAdjust: Bool { connected && !remote.working && on != true && !liveRelease }
    private var liveRelease: Bool { !remote.settings.demo && remote.mayBeLoaded }
    private var unit: String { text("unit") ?? "" }
    private var adjustable: Bool { lifting && number(remote.state?["weight_value"]) != nil && !unit.isEmpty }
    private var inWorkout: Bool { mode == "guided" || (text("page") != "lift" && !home) }
    private var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 8), count: size.isAccessibilitySize ? 1 : 2) }

    private func text(_ key: String) -> String? {
        (remote.state?[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    var body: some View {
        VStack(spacing: 14) {
            if !remote.settings.demo {
                if !remote.connectionProblem.isEmpty || remote.state?["controller_ready"] as? Bool == false {
                    connectionIssue
                } else if remote.state == nil {
                    HStack { ProgressView(); Text("Checking the machine…").foregroundStyle(GMTheme.textMuted) }
                } else if remote.state?["touch_ready"] as? Bool == false {
                    touchIssue
                }
            }
            modePicker
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18)) : AnyLayout(VStackLayout(spacing: 14))
            layout {
                VStack(spacing: 14) {
                    machine
                    voice
                    if wide { tools }
                }
                VStack(spacing: 14) {
                    if !home { adjustments }
                    if inWorkout && !home { guidedControls }
                    if let rest = remote.state?["auto_skip_rest"] as? [String: Any] { skipRest(rest) }
                    if !wide { tools }
                    if wide && remote.settings.demo { commandIdeas }
                }
            }
        }
        .alert("Record a debug session?", isPresented: $confirmDebug) {
            Button("Cancel", role: .cancel) {}
            Button("Start recording") { remote.toggleDebug() }
        } message: {
            Text("While listening, this saves voice clips, transcripts and command results on this device. Stop to review sharing options. Nothing is sent automatically.")
        }
        .alert(weightSheet == "set_extra_weight" ? "Set extra weight" : "Set weight",
               isPresented: Binding(get: { weightSheet != nil }, set: { if !$0 { weightSheet = nil } }),
               presenting: weightSheet) { action in
            TextField("Amount in \(unit)", text: $newWeight).keyboardType(.decimalPad)
            Button("Cancel", role: .cancel) {}
            Button("Set") {
                guard let value = amount, canAdjust else { return }
                remote.send(action, ["weight": value, "unit": unit])
            }.disabled(amount == nil || !canAdjust)
        } message: { _ in Text("Enter a positive amount in \(unit). Check the resulting load on the machine.") }
        .onAppear { if remote.micLabel.isEmpty { remote.refreshMicLabel() } }
    }

    private var amount: Double? {
        let value = Double(newWeight.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private var touchIssue: some View {
        GMCard {
            Label("Touch control is off", systemImage: "hand.tap").foregroundStyle(GMTheme.amber).font(.headline)
            Text("It stops when the Gym Monster restarts. Helper 1.4.9 and later brings it back by itself within a few minutes. Until then, only turning the weight on or off can work.")
                .font(.subheadline)
            if PackedHelper.version != nil { BigBtn("Start touch control", GMTheme.surfaceAlt, icon: "hand.tap") { sheet = .machine } }
            else { Text("If it stays off, open OpenGM on your Mac.").font(.footnote).foregroundStyle(GMTheme.textMuted) }
        }
    }

    private var connectionIssue: some View {
        GMCard {
            Label("Check the connection", systemImage: "wifi.exclamationmark").foregroundStyle(GMTheme.amber).font(.headline)
            Text(remote.state?["controller_ready"] as? Bool == false
                 ? "Enable Open GM Helper in Accessibility on your Gym Monster."
                 : remote.connectionProblem).font(.subheadline)
            Text("If you need to release weight, use the machine’s controls.").font(.footnote).foregroundStyle(GMTheme.amber)
            HStack {
                SmallBtn("Reconnect", GMTheme.surfaceAlt) { remote.poll() }
                SmallBtn("Edit pairing", GMTheme.surfaceAlt) { sheet = .devices }
            }
        }
    }

    private var modePicker: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: size.isAccessibilitySize ? 2 : 4), spacing: 6) {
            ForEach(Remote.modes, id: \.0) { id, label in
                let active = mode == id
                Button { remote.open(id) } label: {
                    Text(label).font(.subheadline.weight(active ? .bold : .medium)).multilineTextAlignment(.center)
                        .foregroundStyle(active ? GMTheme.green : GMTheme.textMuted).minimumScaleFactor(0.82)
                        .frame(maxWidth: .infinity, minHeight: 44).padding(.horizontal, 3)
                        .background(active ? GMTheme.green.opacity(0.13) : GMTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(active ? GMTheme.green.opacity(0.65) : GMTheme.stroke))
                }
                .accessibilityIdentifier("mode-" + id).accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    private var machine: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                HStack(spacing: 7) {
                    Circle().fill(badge.1).frame(width: 8, height: 8)
                    Text(badge.0).font(.caption.bold()).foregroundStyle(badge.1)
                }.padding(.horizontal, 11).padding(.vertical, 6).background(badge.1.opacity(0.13), in: Capsule())
                Spacer()
                if remote.working { ProgressView() }
                if lifting {
                    Text([text("implement"), text("resistance_mode")].compactMap { $0.map(pretty) }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(GMTheme.textMuted)
                }
            }
            if home {
                Text("Gym Monster home").font(.title2.bold())
                Text("Open a mode on the machine before changing resistance. Start guided workouts from the machine’s workout list.")
                    .font(.subheadline).foregroundStyle(GMTheme.textMuted)
                let target = mode == "guided" ? "free_lift" : mode
                BigBtn("Open " + (Remote.modes.first(where: { $0.0 == target })?.1 ?? "Free Lift"), GMTheme.green) { remote.open(target) }
                    .disabled(!canAdjust)
            } else {
                if !pilates || remote.state?["pilates_bands"] is [String] {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(displayValue).font(.system(size: wide ? 78 : 60, weight: .bold, design: .rounded)).monospacedDigit()
                            .minimumScaleFactor(0.55).accessibilityIdentifier("weight")
                        Text(rowing ? "level" : pilates ? "bands" : unit).font(.title3.bold()).foregroundStyle(GMTheme.textMuted)
                        Spacer()
                        if let e = number(remote.state?["extra_weight_value"]), lifting {
                            Text("+\(e) extra").font(.subheadline.bold()).foregroundStyle(GMTheme.sky)
                        }
                    }
                } else {
                    Text("Pilates bands").font(.title.bold())
                    Text("Check band colors and count on the machine.").font(.footnote).foregroundStyle(GMTheme.textMuted)
                }
                if let e = text("exercise_name") { Text(e).font(.headline).foregroundStyle(.white) }
                if let b = remote.state?["pilates_bands"] as? [String], !b.isEmpty {
                    Text(b.map(pretty).joined(separator: " · ")).font(.subheadline.bold()).foregroundStyle(GMTheme.sky)
                }
                if let note = text("active_note") {
                    Label(note, systemImage: "note.text").font(.footnote).foregroundStyle(GMTheme.amber)
                }
                HStack(spacing: 10) {
                    if lifting || rowing { stepButton(false) }
                    if on == false && connected && !liveRelease {
                        BigBtn("Turn on", GMTheme.green, icon: "power") { remote.send("turn_on") }.accessibilityIdentifier("turnOn").disabled(remote.working)
                    } else {
                        BigBtn("Turn off", GMTheme.red, icon: "power") { remote.send("turn_off") }.accessibilityIdentifier("turnOff")
                    }
                    if lifting || rowing { stepButton(true) }
                }
            }
            if !remote.settings.demo {
                Label("Keep the machine’s off control within reach.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(GMTheme.amber)
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color(red: 0.08, green: 0.18, blue: 0.19), GMTheme.surface],
                                    startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 21))
        .overlay(RoundedRectangle(cornerRadius: 21).stroke(GMTheme.green.opacity(0.22)))
    }

    private var displayValue: String {
        if pilates { return (remote.state?["pilates_bands"] as? [String]).map { "\($0.count)" } ?? "—" }
        return number(remote.state?[rowing ? "rowing_level" : "weight_value"]) ?? "—"
    }
    private var badge: (String, Color) {
        if !connected { return ("Offline", GMTheme.textMuted) }
        if home { return ("Home", GMTheme.sky) }
        if liveRelease && on != true { return ("Check weight", GMTheme.amber) }
        if let on { return on ? ("Weight on", GMTheme.amber) : ("Weight off", GMTheme.green) }
        return ("Weight unknown", GMTheme.amber)
    }
    private func stepButton(_ up: Bool) -> some View {
        let delta = rowing ? 1 : 5
        let action = (up ? "add_" : "remove_") + (rowing ? "levels" : "weight")
        return BigBtn((up ? "+" : "−") + String(delta), GMTheme.surfaceAlt) {
            remote.send(action, ["delta": delta])
        }
        .accessibilityIdentifier(up ? "increase" : "decrease")
        .accessibilityLabel("\(up ? "Add" : "Remove") \(delta) \(rowing ? "level" : unit)")
        .frame(maxWidth: 82).disabled(!canAdjust)
    }

    private var voice: some View {
        GMCard {
            HStack {
                SectionTitle("Voice control", "waveform", color: GMTheme.sky)
                Spacer()
                Button("Commands") { sheet = .help }.font(.footnote.bold()).foregroundStyle(GMTheme.sky)
                    .accessibilityIdentifier("commands")
            }
            BigBtn(remote.startingMic ? "Cancel" : remote.listening ? "Stop listening" : "Start hands-free listening",
                   remote.listening ? GMTheme.red : GMTheme.sky, icon: remote.listening ? "stop.fill" : "mic.fill") { remote.toggleListening() }
                .accessibilityIdentifier("listen")
            if remote.listening {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(GMTheme.surfaceAlt)
                        Capsule().fill(GMTheme.green).frame(width: max(4, g.size.width * CGFloat(remote.micLevel)))
                    }
                }.frame(height: 5)
            }
            if !remote.lastHeard.isEmpty { Text("Heard “\(remote.lastHeard)”").font(.caption).foregroundStyle(GMTheme.textMuted) }
            if !remote.feedback.isEmpty {
                Text(remote.feedback).font(.footnote).foregroundStyle(remote.feedbackOk ? GMTheme.green : GMTheme.amber)
                    .accessibilityIdentifier("feedback")
            } else {
                Text(remote.settings.wakeRequired ? "Start commands with “\(remote.settings.wakeWord)”." : "Try “\(example)” or type a command below.")
                    .font(.footnote).foregroundStyle(GMTheme.textMuted)
            }
            let n = size.isAccessibilitySize ? 1 : 3
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: n), spacing: 8) {
                ChipBtn("Type", false, icon: "keyboard", tint: GMTheme.sky) { sheet = .typing }.accessibilityIdentifier("type")
                ChipBtn("Voice Guard", remote.settings.voiceGuard) { sheet = .guardian }.accessibilityIdentifier("guard")
                ChipBtn("Settings", false) { sheet = .voice }.accessibilityIdentifier("voiceSettings")
            }
        }
    }
    private var example: String {
        switch mode {
        case "pilates": "add a pink band"
        case "rowing": "add two levels"
        case "guided": "pause workout"
        default: "add five pounds"
        }
    }
    private var adjustments: some View {
        GMCard {
            if pilates {
                SectionTitle("Bands", "circle.grid.2x2.fill")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: size.isAccessibilitySize ? 2 : 3), spacing: 8) {
                    ForEach(bands, id: \.0) { n, color in
                        SmallBtn("+ " + pretty(n), color) { remote.send("add_band", ["bands": [n]]) }.accessibilityIdentifier("band-" + n)
                    }
                }
                SmallBtn("Remove all bands", GMTheme.surfaceAlt) { remote.send("remove_all_bands") }
            } else if rowing {
                SectionTitle("Rowing resistance", "figure.rower")
                Text("Use the level controls or say “add two levels” or “remove one level”.").font(.subheadline).foregroundStyle(GMTheme.textMuted)
            } else {
                SectionTitle("Resistance", "dumbbell.fill")
                if adjustable {
                    HStack {
                        ChipBtn("Set weight", false, icon: "scalemass") { newWeight = ""; weightSheet = "set_weight" }.accessibilityIdentifier("setWeight")
                        if number(remote.state?["extra_weight_value"]) != nil {
                            ChipBtn("Set extra", false, icon: "plus.circle") { newWeight = ""; weightSheet = "set_extra_weight" }
                        }
                    }
                }
                LazyVGrid(columns: columns, spacing: 8) {
                    pick("Barbell", "implement", "barbell", "set_barbell")
                    pick("Dumbbell", "implement", "dumbbell", "set_dumbbell")
                }
                Text("Mode").font(.footnote.bold()).foregroundStyle(GMTheme.textMuted)
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach([("standard", "Standard"), ("chain", "Chain"), ("eccentric", "Eccentric"), ("constant_speed", "Constant speed")], id: \.0) { v, n in
                        pick(n, "resistance_mode", v, "set_mode", ["mode": v])
                    }
                }
                Text("Spotter assistance").font(.footnote.bold()).foregroundStyle(GMTheme.textMuted)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: size.isAccessibilitySize ? 1 : 3), spacing: 8) {
                    ForEach(["zero", "low", "high"], id: \.self) { v in pick(v == "zero" ? "Off" : pretty(v), "assistance", v, "set_assistance", ["level": v]) }
                }
                if on == true { Text("Turn off the weight to adjust resistance.").font(.footnote).foregroundStyle(GMTheme.amber) }
            }
        }.disabled(!canAdjust)
    }

    private func pick(_ label: String, _ key: String, _ value: String, _ action: String, _ params: [String: Any] = [:]) -> some View {
        let selected = text(key) == value
        return SmallBtn(label, selected ? GMTheme.greenDark : GMTheme.surfaceAlt) { remote.send(action, params) }
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? GMTheme.green.opacity(0.7) : .clear))
            .accessibilityIdentifier("pick-" + value).accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The Gym Monster does the skipping itself, so this can be closed afterwards.
    private func skipRest(_ rest: [String: Any]) -> some View {
        let on = rest["enabled"] as? Bool == true
        let unknown = rest["unknown_buttons"] as? [String] ?? []
        return GMCard {
            Toggle(isOn: Binding(get: { on }, set: { remote.setSkipRest($0) })) {
                Text("Auto Skip Rest").font(.headline.bold()).foregroundStyle(.white)
            }.tint(GMTheme.green).disabled(!connected).accessibilityIdentifier("autoSkipRest")
            Text(on ? "Each rest ends about a second after it starts. Be ready for your next set." : "When the rest screen comes up, OpenGM presses End rest and your workout moves on.")
                .font(.footnote).foregroundStyle(GMTheme.textMuted)
            if !unknown.isEmpty || rest["stuck"] as? Bool == true {
                Text(unknown.isEmpty ? "OpenGM pressed End rest twice, but the rest didn’t end. Press it on the Gym Monster." :
                        "OpenGM doesn’t know the button on this rest screen. During a rest, open Mirror, choose Teach, then End rest, and tap it.")
                    .font(.footnote).foregroundStyle(GMTheme.amber)
            }
        }
    }

    private var guidedControls: some View {
        GMCard {
            SectionTitle("Workout controls", "playpause.fill")
            if let step = remote.state?["demo_step"] as? Int, let seconds = remote.state?["demo_seconds"] as? Int {
                let paused = remote.state?["demo_paused"] as? Bool == true
                Text("Step \(step) of 4 · \(seconds) sec\(paused ? " · Paused" : "")").font(.subheadline).foregroundStyle(GMTheme.sky)
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach([("pause", "Pause"), ("resume", "Resume"), ("skip_step", "Skip"), ("previous_screen", "Previous"), ("next_screen", "Next"), ("more_time_15s", "+15 sec")], id: \.0) { action, title in
                    SmallBtn(title, GMTheme.surfaceAlt) { remote.send(action) }
                }
                if mode == "guided" { SmallBtn("Continue training", GMTheme.surfaceAlt) { remote.send("continue_training") } }
            }
        }.disabled(!connected)
    }

    private var tools: some View {
        GMCard {
            SectionTitle("Machine & audio", "rectangle.connected.to.line.below", color: GMTheme.sky)
            LazyVGrid(columns: columns, spacing: 8) {
                ChipBtn("Mirror", false, icon: "rectangle.on.rectangle") { mirror = true }.accessibilityIdentifier("mirrorButton")
                ChipBtn("Overlays", false, icon: "square.stack") { sheet = .overlays }.accessibilityIdentifier("overlays")
                if !remote.settings.demo {
                    ChipBtn("Flip screen", false, icon: "arrow.triangle.2.circlepath") { remote.send("flip_screen") }.disabled(!connected)
                    ChipBtn(remote.audioOn ? "Stop audio" : "Play audio", remote.audioOn, icon: "headphones") { remote.toggleAudio() }
                    ChipBtn("Connection", false, icon: "wifi") { sheet = .connection }
                }
                ChipBtn("Microphone", false, icon: "mic") { sheet = .mic }
                ChipBtn("Field Debug", remote.recording, icon: "record.circle", tint: GMTheme.amber) {
                    if remote.recording { remote.toggleDebug() } else { confirmDebug = true }
                }.accessibilityIdentifier("debug")
            }
            if !remote.settings.demo { SmallBtn("Try Demo Mode", GMTheme.surfaceAlt, action: changeDemo).accessibilityIdentifier("tryDemo") }
            Text(remote.settings.demo ? "Mirror and overlays use a simulated screen. Machine audio and pairing need a live connection." :
                    "Mirror and machine audio need Wi-Fi and screen capture enabled in Open GM Helper.")
                .font(.footnote).foregroundStyle(GMTheme.textMuted)
            Link("Privacy policy", destination: privacyPolicy).font(.footnote.bold()).foregroundStyle(GMTheme.sky)
        }
    }

    private var commandIdeas: some View {
        GMCard {
            SectionTitle("Practice a command", "quote.bubble.fill", color: GMTheme.sky)
            Text("Try an example without the microphone. Only the simulated machine changes.").font(.footnote).foregroundStyle(GMTheme.textMuted)
            ForEach([example, rowing ? "remove one level" : pilates ? "remove all bands" : "set weight to 25 pounds"], id: \.self) { text in
                SmallBtn("“\(text)”", GMTheme.surfaceAlt) {
                    guard remote.settings.demo else { return }
                    remote.type((remote.settings.wakeRequired ? remote.settings.wakeWord + " " : "") + text)
                }
            }
        }
    }
}
