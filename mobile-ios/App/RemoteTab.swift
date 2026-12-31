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
    private var scene: MachineScene { MachineScene(remote.state) }
    private var progress: WorkoutProgress { WorkoutProgress(remote.state) }
    private var on: Bool? { remote.state?["weight_on"] as? Bool }
    private var pilates: Bool { scene == .pilates }
    private var rowing: Bool { scene == .rowing }
    private var connected: Bool { scene != .offline }
    private var canAdjust: Bool { connected && !remote.working && on != true && !liveRelease }
    private var liveRelease: Bool { !remote.settings.demo && remote.mayBeLoaded }
    private var unit: String { text("unit") ?? "" }
    private var adjustable: Bool { number(remote.state?["weight_value"]) != nil && !unit.isEmpty }
    /// Speediance's own Free Lift page, also when it is set to Pilates or rowing, has no pause, skip or next.
    private var onLiftPage: Bool { text("page") == "lift" }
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
            if remote.settings.demo { demoPicker }
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18)) : AnyLayout(VStackLayout(spacing: 14))
            layout {
                VStack(spacing: 14) {
                    machine
                    if wide { voice; tools }
                }
                VStack(spacing: 14) {
                    details
                    if !wide { voice; tools }
                    if wide && remote.settings.demo { commandIdeas }
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: scene)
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

    /// Cards that belong to what the machine is showing, most useful first.
    @ViewBuilder private var details: some View {
        switch scene {
        case .offline, .other: EmptyView()
        case .home: skipRest
        case .lift: adjustments; totals; skipRest
        case .set: totals; skipRest
        case .rest: totals; skipRest
        case .pilates: bandControls; if !onLiftPage { workoutControls }
        case .rowing: totals; if !onLiftPage { workoutControls }
        case .workout: workoutControls; totals; if adjustable { adjustments }; skipRest
        }
    }

    private var demoPicker: some View {
        Menu {
            ForEach([("home", "Home page"), ("free_lift", "Free Lift"), ("rest", "Rest"), ("pilates", "Pilates"), ("rowing", "Rowing"), ("guided", "Guided workout")], id: \.0) { id, name in
                Button(name) { remote.showDemo(id) }.accessibilityIdentifier("demo-" + id)
            }
        } label: {
            HStack {
                Text("Practice screen").foregroundStyle(GMTheme.textMuted)
                Spacer()
                Text(look.title).fontWeight(.semibold)
                Image(systemName: "chevron.up.chevron.down").font(.footnote)
            }.font(.subheadline).foregroundStyle(GMTheme.sky).padding(.horizontal, 16).frame(minHeight: 44)
                .background(GMTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        }.accessibilityIdentifier("demoScreen")
    }

    private var look: (title: String, icon: String, color: Color) {
        switch scene {
        case .offline: ("Not connected", "wifi.slash", GMTheme.textMuted)
        case .home: ("Home page", "house.fill", GMTheme.sky)
        case .lift: ("Free Lift", "dumbbell.fill", GMTheme.green)
        case .set: ("Your set", "bolt.fill", GMTheme.amber)
        case .rest: ("Rest", "timer", GMTheme.sky)
        case .pilates: ("Pilates", "figure.pilates", Color(red: 0.96, green: 0.55, blue: 0.78))
        case .rowing: ("Rowing", "figure.rower", GMTheme.sky)
        case .workout: ("Guided workout", "play.fill", GMTheme.green)
        case .other: ("No workout screen", "display", GMTheme.textMuted)
        }
    }

    /// The top card: what the machine is doing, and the one or two things to do about it.
    private var machine: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: look.icon).font(.headline).foregroundStyle(look.color)
                Text(look.title).font(.headline).foregroundStyle(.white).accessibilityAddTraits(.isHeader).accessibilityIdentifier("scene")
                Spacer()
                if remote.working { ProgressView() }
                if scene != .home && scene != .offline {
                    HStack(spacing: 7) {
                        Circle().fill(badge.1).frame(width: 8, height: 8)
                        Text(badge.0).font(.caption.bold()).foregroundStyle(badge.1)
                    }.padding(.horizontal, 11).padding(.vertical, 6).background(badge.1.opacity(0.13), in: Capsule())
                }
            }
            switch scene {
            case .offline:
                Text("This fills in as soon as your Gym Monster answers.").font(.subheadline).foregroundStyle(GMTheme.textMuted)
                turnOff
            case .home: homeStart
            case .lift:
                exerciseLine
                weightLine(large: true)
                loadLine
                noteLine
                powerRow(steps: true)
            case .set:
                exerciseLine
                if let reps = progress.reps {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        big("\(reps)").accessibilityIdentifier("reps").contentTransition(.numericText())
                        Text(progress.target.map { "of \($0) reps" } ?? "reps").font(.title3.bold()).foregroundStyle(GMTheme.textMuted)
                    }
                    if let target = progress.target { ProgressView(value: Double(min(reps, target)), total: Double(target)).tint(GMTheme.green) }
                }
                if number(remote.state?["weight_value"]) != nil || progress.reps == nil { weightLine(large: progress.reps == nil) }
                noteLine
                turnOff
            case .rest: rest
            case .pilates:
                if let bands = remote.state?["pilates_bands"] as? [String] {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        big("\(bands.count)").accessibilityIdentifier("weight")
                        Text(bands.count == 1 ? "band" : "bands").font(.title3.bold()).foregroundStyle(GMTheme.textMuted)
                    }
                    if !bands.isEmpty { Text(bands.map(pretty).joined(separator: " · ")).font(.subheadline.bold()).foregroundStyle(look.color) }
                } else {
                    Text("Check band colors and count on the machine.").font(.subheadline).foregroundStyle(GMTheme.textMuted)
                }
                powerRow(steps: false)
            case .rowing:
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    big(number(remote.state?["rowing_level"]) ?? "—").accessibilityIdentifier("weight")
                    Text("level").font(.title3.bold()).foregroundStyle(GMTheme.textMuted)
                }
                powerRow(steps: true)
            case .workout:
                exerciseLine
                if adjustable { weightLine(large: true) }
                noteLine
                powerRow(steps: adjustable)
            case .other:
                Text("The Gym Monster is asleep or on a screen OpenGM doesn’t know. The right controls appear when you open Speediance’s home page or a workout.")
                    .font(.subheadline).foregroundStyle(GMTheme.textMuted)
                turnOff
                SmallBtn("See the machine’s screen", GMTheme.surfaceAlt) { mirror = true }
            }
            if onLiftPage && on == false && !remote.settings.demo { switcher }
            if !remote.settings.demo && scene != .home {
                Label("Keep the machine’s off control within reach.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(GMTheme.amber)
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [look.color.opacity(0.16), GMTheme.surface], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 21))
        .background(GMTheme.surface, in: RoundedRectangle(cornerRadius: 21))
        .overlay(RoundedRectangle(cornerRadius: 21).stroke(look.color.opacity(0.3)))
    }

    private func big(_ value: String) -> some View {
        Text(value).font(.system(size: wide ? 78 : 64, weight: .bold, design: .rounded)).monospacedDigit().minimumScaleFactor(0.55).foregroundStyle(.white)
    }

    @ViewBuilder private var exerciseLine: some View {
        if let name = progress.exercise {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.title3.bold()).foregroundStyle(.white).accessibilityIdentifier("exercise")
                if let set = progress.set, let sets = progress.sets { Text("Set \(set) of \(sets)").font(.subheadline).foregroundStyle(GMTheme.textMuted) }
            }
        }
    }

    private func weightLine(large: Bool) -> some View {
        let value = number(remote.state?["weight_value"]) ?? "—"
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            if large { big(value).accessibilityIdentifier("weight") }
            else { Text(value).font(.title2.bold()).monospacedDigit().foregroundStyle(.white).accessibilityIdentifier("weight") }
            Text(unit).font(large ? .title3.bold() : .headline).foregroundStyle(GMTheme.textMuted)
            Spacer()
            if let e = number(remote.state?["extra_weight_value"]) { Text("+\(e) extra").font(.subheadline.bold()).foregroundStyle(GMTheme.sky) }
        }
    }

    @ViewBuilder private var loadLine: some View {
        let parts = [text("implement"), text("resistance_mode")].compactMap { $0.map(pretty) }
        if !parts.isEmpty { Text(parts.joined(separator: " · ")).font(.footnote).foregroundStyle(GMTheme.textMuted) }
    }

    @ViewBuilder private var noteLine: some View {
        if let note = text("active_note") { Label(note, systemImage: "note.text").font(.footnote).foregroundStyle(GMTheme.amber) }
    }

    /// In every layout, also when the machine can't be read.
    private var turnOff: some View {
        BigBtn("Turn off", GMTheme.red, icon: "power") { remote.send("turn_off") }.accessibilityIdentifier("turnOff")
    }

    private func powerRow(steps: Bool) -> some View {
        HStack(spacing: 10) {
            if steps { stepButton(false) }
            if on == false && connected && !liveRelease {
                BigBtn("Turn on", GMTheme.green, icon: "power") { remote.send("turn_on") }.accessibilityIdentifier("turnOn").disabled(remote.working)
            } else { turnOff }
            if steps { stepButton(true) }
        }
    }

    private static let places = [("free_lift", "Free Lift", "dumbbell.fill"), ("pilates", "Pilates", "figure.pilates"), ("rowing", "Rowing", "figure.rower")]

    @ViewBuilder private var homeStart: some View {
        Text("What are you doing today?").font(.title2.bold()).foregroundStyle(.white)
        Text("Pick one here, or start a workout on the Gym Monster. This page follows along.").font(.subheadline).foregroundStyle(GMTheme.textMuted)
        ForEach(Self.places, id: \.0) { id, name, icon in
            Button { remote.open(id) } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon).frame(width: 28).foregroundStyle(GMTheme.green)
                    Text(name).font(.headline).foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(GMTheme.textMuted)
                }.padding(.horizontal, 14).frame(minHeight: 52).background(GMTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 14)).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!canAdjust).accessibilityLabel("Open \(name)").accessibilityIdentifier("open-" + id)
        }
        if liveRelease { turnOff }
        else { SmallBtn("Turn off weight", GMTheme.surfaceAlt) { remote.send("turn_off") }.accessibilityIdentifier("turnOff") }
    }

    @ViewBuilder private var rest: some View {
        if let next = progress.next {
            Text("Up next").font(.footnote.bold()).foregroundStyle(GMTheme.textMuted)
            Text(next).font(.title2.bold()).foregroundStyle(.white).accessibilityIdentifier("next")
        } else {
            Text("Catch your breath").font(.title2.bold()).foregroundStyle(.white)
        }
        if (remote.state?["auto_skip_rest"] as? [String: Any])?["enabled"] as? Bool == true {
            Text("Auto Skip Rest is ending this rest. Be ready for your next set.").font(.subheadline).foregroundStyle(GMTheme.textMuted)
        }
        BigBtn("End rest now", GMTheme.sky, icon: "forward.fill") { remote.send("end_rest") }.disabled(remote.working).accessibilityIdentifier("endRest")
        turnOff
    }

    private var switcher: some View {
        Menu {
            ForEach(Self.places.filter { $0.0 != mode }, id: \.0) { id, name, icon in
                Button { remote.open(id) } label: { Label(name, systemImage: icon) }
            }
        } label: { Label("Switch the machine to…", systemImage: "arrow.left.arrow.right").font(.footnote.bold()).foregroundStyle(GMTheme.sky).frame(minHeight: 44) }
            .disabled(!canAdjust).accessibilityIdentifier("switchMode")
    }

    @ViewBuilder private var totals: some View {
        let all = [progress.volume.map { ("Volume", Int($0.rounded()).formatted() + (unit.isEmpty ? "" : " " + unit)) },
                   progress.calories.map { ("Calories", Int($0.rounded()).formatted()) }, progress.clock.map { ("Time", $0) }].compactMap { $0 }
        if !all.isEmpty {
            GMCard {
                SectionTitle("This workout", "chart.bar.fill", color: GMTheme.sky)
                let row = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top))
                row {
                    ForEach(all, id: \.0) { name, value in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(value).font(.title3.bold()).monospacedDigit().foregroundStyle(.white).minimumScaleFactor(0.7).lineLimit(1)
                            Text(name).font(.caption).foregroundStyle(GMTheme.textMuted)
                        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private var badge: (String, Color) {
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
    private var bandControls: some View {
        GMCard {
            SectionTitle("Add a band", "circle.grid.2x2.fill", color: look.color)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: size.isAccessibilitySize ? 2 : 3), spacing: 8) {
                ForEach(bands, id: \.0) { n, color in
                    SmallBtn("+ " + pretty(n), color) { remote.send("add_band", ["bands": [n]]) }.accessibilityIdentifier("band-" + n)
                }
            }
            SmallBtn("Remove all bands", GMTheme.surfaceAlt) { remote.send("remove_all_bands") }
        }.disabled(!canAdjust)
    }

    private var adjustments: some View {
        GMCard {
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
        }.disabled(!canAdjust)
    }

    private func pick(_ label: String, _ key: String, _ value: String, _ action: String, _ params: [String: Any] = [:]) -> some View {
        let selected = text(key) == value
        return SmallBtn(label, selected ? GMTheme.greenDark : GMTheme.surfaceAlt) { remote.send(action, params) }
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? GMTheme.green.opacity(0.7) : .clear))
            .accessibilityIdentifier("pick-" + value).accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The Gym Monster does the skipping itself, so this can be closed afterwards.
    @ViewBuilder private var skipRest: some View {
        if let rest = remote.state?["auto_skip_rest"] as? [String: Any] { skipRestCard(rest) }
    }

    private func skipRestCard(_ rest: [String: Any]) -> some View {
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

    private var workoutControls: some View {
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
                if scene == .workout { SmallBtn("Continue training", GMTheme.surfaceAlt) { remote.send("continue_training") } }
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
