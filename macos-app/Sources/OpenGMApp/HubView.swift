import Charts
import SwiftUI

#if os(macOS)
/// GM Hub: workouts, coach, community, notes, food and access, as a Mac screen.
struct HubView: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var ctrl: AppController
    @StateObject private var hub = HubModel.shared
    @AppStorage("opengm.hubSection") private var section = "today"

    private static let sections = [("today", "Today"), ("calendar", "Calendar"), ("workouts", "Workouts"), ("progress", "Progress"), ("coach", "Coach"), ("community", "Community"),
                                   ("exercises", "Notes"), ("archive", "Archive"), ("food", "Food"), ("machine", "Gym Monster"), ("access", "Access")]

    var body: some View {
        if ctrl.webServerRunning {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 4) {
                            ForEach(Self.sections, id: \.0) { id, name in tab(id, name).fixedSize(horizontal: true, vertical: false) }
                        }.frame(height: 41)
                    }.scrollIndicators(.hidden)
                    Spacer(minLength: 0)
                    if hub.working > 0 { ProgressView().controlSize(.small) }
                }
                .padding(.horizontal, 16).frame(height: 42).background(palette.barBackground)
                palette.cardBorder.opacity(0.6).frame(height: 1)
                Group {
                    switch section {
                    case "calendar": CalendarSection(hub: hub, open: { section = $0 })
                    case "workouts": WorkoutsSection(hub: hub, open: { section = $0 })
                    case "progress": ProgressSection(hub: hub)
                    case "coach": CoachSection(hub: hub)
                    case "community": CommunitySection(hub: hub)
                    case "exercises": ExercisesSection(hub: hub)
                    case "archive": ArchiveSection(hub: hub)
                    case "food": FoodSection(hub: hub)
                    case "machine": MachineSection(hub: hub, ctrl: ctrl)
                    case "access": AccessSection(hub: hub)
                    default: TodaySection(hub: hub, open: { section = $0 })
                    }
                }.id(hub.generation).frame(maxHeight: .infinity).overlay(alignment: .bottom) { if !hub.notice.isEmpty { message } }
            }
            .task {
                await hub.attempt { try await hub.refreshAccount() }
                await hub.watchForSignIn()
            }
            .sheet(isPresented: $hub.signingIn) { SignInSheet(hub: hub).background { QuitsWhileOpen() }.environment(\.gmPalette, palette).tint(palette.accent) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                hub.run { try await hub.refreshAccount() }
            }
            .alert(hub.question?.title ?? "", isPresented: Binding(get: { hub.question != nil }, set: { if !$0 { hub.question = nil } }), presenting: hub.question) { q in
                Button(q.button, role: .destructive) { hub.run(q.action) }
                Button("Cancel", role: .cancel) {}
            }
        } else {
            VStack(spacing: 14) {
                Text("GM Hub needs the Web Manager").gmHeading(18)
                Text("It keeps your workouts, notes and history on this Mac.").foregroundStyle(MacTheme.muted)
                if ctrl.webStarting {
                    ProgressView("Starting Web Manager…")
                } else {
                    if ctrl.webStatusText != "Stopped" { Empty(ctrl.webStatusText) }
                    Button("Start Web Manager") { ctrl.startWebManager() }.buttonStyle(.gm(.primary)).controlSize(.large)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var message: some View {
        HStack(spacing: 14) {
            Label(hub.notice, systemImage: hub.noticeIsBad ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.callout.weight(.medium)).foregroundStyle(hub.noticeIsBad ? MacTheme.amber : MacTheme.green).textSelection(.enabled)
            if hub.noticeIsBad, hub.notice.contains("Speediance"), hub.notice.localizedCaseInsensitiveContains("sign") { SignInButton(hub: hub) }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(palette.cardSurfaceAlt, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.cardBorder))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 5).padding(20).transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func tab(_ id: String, _ name: String) -> some View {
        let on = section == id
        return Button { section = id; hub.notice = "" } label: {
            Text(name).font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(on ? Color.primary : MacTheme.muted).lineLimit(1)
                .padding(.horizontal, 8).frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) { if on { palette.accent.frame(height: 3).clipShape(RoundedRectangle(cornerRadius: 1.5)) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

#endif

// MARK: - Shared pieces

extension View {
    /// No capitals or corrections while typing an email address on a phone.
    func emailEntry() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
        #else
        self
        #endif
    }
}

/// The clipboard on either system.
enum Clipboard {
    static var text: String? {
        #if os(macOS)
        NSPasteboard.general.string(forType: .string)
        #else
        UIPasteboard.general.string
        #endif
    }
}

struct SignInButton: View {
    let hub: HubModel
    var body: some View {
        Button("Sign in to Speediance") { if hub.confirmClosingEditor("Sign in") { hub.signingIn = true } }.buttonStyle(.gm(.primary))
    }
}

struct SignInSheet: View {
    @Environment(\.gmCompact) private var compact
    @Environment(\.gmPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var hub: HubModel
    @AppStorage("opengm.speedianceRegion") private var region = "Global"
    @AppStorage("opengm.speedianceEmail") private var email = ""
    @State private var password = ""
    @State private var problem = ""
    @State private var busy = false
    @FocusState private var focus: String?
    private var ready: Bool { !busy && !password.isEmpty && !email.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sign in to Speediance").gmHeading(18)
            Empty("Use the email and password for your Speediance app.")
            FieldBlock(label: "Email") { TextField("Email", text: $email, prompt: Text(verbatim: "you@example.com")).textContentType(.username).emailEntry().gmField().focused($focus, equals: "email").accessibilityLabel("Email") }
            FieldBlock(label: "Password") { SecureField("Password", text: $password).textContentType(.password).gmField().focused($focus, equals: "password").accessibilityLabel("Password") }
            FieldBlock(label: "Account region") {
                Choice(label: "Account region", selection: $region, options: [("Global", "Global (including US and Asia)"), ("EU", "Europe")])
            }
            if !problem.isEmpty {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(MacTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
            Empty(compact ? "This goes to Speediance over an encrypted connection. Open GM doesn’t save your password."
                    : "Your password goes to Speediance and is not saved. The web version uses the same sign-in.")
            HStack(spacing: 10) {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.gm).keyboardShortcut(.cancelAction).disabled(busy)
                Button(busy ? "Signing in…" : "Sign in", action: signIn).buttonStyle(.gm(.primary)).keyboardShortcut(.defaultAction).disabled(!ready)
            }
        }
        .disabled(busy).padding(24).columnWidth(400).frame(maxHeight: compact ? .infinity : nil, alignment: .top).background(palette.cardSurface).interactiveDismissDisabled(busy)
        .onAppear { focus = email.isEmpty ? "email" : "password" }
    }

    private func signIn() {
        guard ready else { return }
        busy = true; problem = ""
        Task {
            do {
                try await hub.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password, region: region)
                password = ""
                dismiss()
            } catch { problem = error.localizedDescription; focus = "password" }
            busy = false
        }
    }
}

struct Empty: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.callout).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true) }
}

/// One entry in a list, with its actions on the right.
struct Entry<Actions: View>: View {
    @Environment(\.gmCompact) private var compact
    @Environment(\.gmPalette) private var palette
    let title: String
    var detail = ""
    var more = ""
    @ViewBuilder let actions: Actions
    var body: some View {
        Columns(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold)).foregroundStyle(.primary)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(MacTheme.muted) }
                if !more.isEmpty { Text(more).font(.callout).foregroundStyle(.primary) }
            }.fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if !compact { Spacer(minLength: 0) }
            HStack(spacing: 6) { actions }.controlSize(.small).fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(palette.cardSurfaceAlt.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Choices where any number can be on.
struct Chips<Value: Hashable>: View {
    let label: String
    let options: [(Value, String)]
    @Binding var picked: Set<Value>
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(MacTheme.muted)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: options.count == 7 ? 46 : 88), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(options, id: \.0) { value, name in
                    let on = picked.contains(value)
                    Button { if on { picked.remove(value) } else { picked.insert(value) } } label: { Text(name).frame(maxWidth: .infinity) }
                        .buttonStyle(.gm(on ? .primary : .plain)).accessibilityAddTraits(on ? .isSelected : [])
                        .controlSize(options.count == 7 ? .small : .regular)
                }
            }
        }
    }
}

/// A drop-down in the app's own style.
struct Choice<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var body: some View {
        Menu {
            Picker(label, selection: $selection) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }.pickerStyle(.inline).labelsHidden()
        } label: {
            Text("\(options.first { $0.0 == selection }?.1 ?? label)  \(Image(systemName: "chevron.up.chevron.down"))")
        }.menuStyle(.button).buttonStyle(.gm).menuIndicator(.hidden).fixedSize().accessibilityLabel(label)
    }
}

/// Finds a Speediance exercise while you type.
struct ExerciseField: View {
    @ObservedObject var hub: HubModel
    let prompt: String
    @Binding var name: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(prompt, text: $name).gmField()
            if name.count > 1, hub.library[name] == nil {
                let found = hub.library.keys.filter { $0.localizedCaseInsensitiveContains(name) }.sorted { ($0.count, $0) < ($1.count, $1) }.prefix(6)
                ForEach(Array(found), id: \.self) { n in Button(n) { name = n }.buttonStyle(.gm).controlSize(.small) }
                if found.isEmpty { Empty(hub.library.isEmpty ? "Sign in to Speediance to see its exercises." : "No exercise has that name.") }
            }
        }
    }
}

// MARK: - Today

struct TodaySection: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var hub: HubModel
    let open: (String) -> Void
    @State private var metric = "body_weight"
    @State private var hovered: Date?
    @State private var allCardio = false
    @State private var title = ""
    @State private var kind = "run"
    @State private var minutes = ""
    @State private var km = ""
    @State private var calories = ""
    @State private var date = Date()
    @State private var newMetric = "body_weight"
    @State private var value = ""

    static let metrics: [(String, String)] = [
        ("body_weight", "Body weight"), ("body_fat", "Body fat (%)"), ("resting_hr", "Resting heart rate"), ("hrv", "Heart rate variability"), ("sleep_hours", "Sleep (hours)"),
        ("sleep_score", "Sleep score"), ("recovery", "Recovery score"), ("vo2max", "VO₂ max"), ("steps", "Steps"), ("crf", "Fitness (CRF)"), ("strength_score", "Strength score"),
        ("wellness_monitor", "Wellness Monitor"), ("wellness_age", "Wellness age")]

    private func reload() async { await hub.attempt { try await hub.load("dashboard", "health/summary", "activities") } }

    var body: some View {
        let d = hub["dashboard"], s = d["stats"], h = hub["health/summary"], ready = h["readiness"], unit = d["unit"].text
        Page {
            if hub.syncing { Empty(hub.syncNote.isEmpty ? "Checking for new sessions…" : hub.syncNote) }
            if hub.loaded("account"), !hub.connected {
                MacCard {
                    Columns(spacing: 12, align: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Bring in your Speediance workouts").gmHeading(16)
                            Empty("Sign in with your Speediance account. You can also log activities and measurements here without signing in.")
                        }
                        Spacer(minLength: 0)
                        SignInButton(hub: hub)
                    }
                }
            }
            CardRow {
                MacCard(title: "Readiness") {
                    if ready["score"].exists {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(ready["score"].count).font(.system(size: 40, weight: .bold).width(.expanded))
                            Text("of 100").foregroundStyle(MacTheme.muted)
                        }
                        LoadStack(fraction: ready["score"].number / 100, color: palette.accent, plates: 20, height: 18)
                    }
                    if ready["label"].exists { Text(ready["label"].text).font(.callout.weight(.semibold)) }
                    Empty(ready["reasons"].texts.joined(separator: "\n")).lineSpacing(3)
                    Empty("A rule of thumb from sleep, heart signals and recent training. Not medical advice.")
                }.columnWidth(max: 340)
                MacCard(title: "Last 7 days") {
                    FigureRow {
                        figure("Sessions", s["sessions_this_week"].count)
                        figure("Minutes", s["duration_min_this_week"].count)
                        figure("Volume (\(unit.isEmpty ? "kg" : unit))", s["volume_this_week"].count)
                        figure("Calories", s["calories_this_week"].count)
                    }
                    let best = s["prs"].dict.sorted { $0.key < $1.key }
                    Text(best.isEmpty ? "No new bests this week." : "New bests: " + best.map { "\($0.key) \($0.value.short) \(unit)" }.joined(separator: ", ")).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Button("See all progress") { open("progress") }.buttonStyle(.gm)
                }
            }

            CardRow {
                MacCard(title: "Body and recovery") {
                    let have = Self.metrics.filter { h["series"].dict[$0.0] != nil }
                    if have.isEmpty { Empty("Nothing here yet. Sync the phone app or record a measurement below.") } else {
                        let shown = have.contains { $0.0 == metric } ? metric : have[0].0
                        Choice(label: "Measurement", selection: Binding(get: { shown }, set: { metric = $0 }), options: have)
                        chart(h["series"][shown].list.compactMap { p in J.date(p[0].text).map { ($0, p[1].number) } }, unit: h["metrics"][shown]["unit"].text)
                    }
                }
                MacCard(title: "Cardio") {
                    let own = hub["activities"]["activities"].list.filter { ["run", "ride", "walk", "hike", "row", "rowing", "swim", "cardio"].contains($0["activity_type"].text) }
                    if own.isEmpty { Empty("Runs, rides and walks appear here after a sync from Apple Health or Health Connect.") }
                    ForEach(allCardio ? own : Array(own.prefix(3)), id: \.["id"].int) { a in
                        Entry(title: a["title"].text, detail: facts(a)) {
                            Button("Delete") { hub.ask("Delete this activity?", "Delete") { _ = try await hub.api("activities/\(a["id"].int)", "DELETE"); await reload() } }.buttonStyle(.gm)
                        }
                    }
                    if own.count > 3 { Button(allCardio ? "Show fewer" : "Show all \(own.count)") { allCardio.toggle() }.buttonStyle(.gm).controlSize(.small) }
                }
            }

            CardRow {
                MacCard(title: "Log an activity") {
                    TextField("Evening run", text: $title).gmField()
                    HStack(spacing: 10) {
                        Choice(label: "Kind", selection: $kind, options: [("run", "Run"), ("ride", "Ride"), ("walk", "Walk"), ("row", "Row"), ("strength", "Strength")])
                        DatePicker("Date", selection: $date, displayedComponents: .date).labelsHidden()
                    }
                    HStack(spacing: 10) {
                        FieldBlock(label: "Minutes") { TextField("30", text: $minutes).gmField() }
                        FieldBlock(label: "Kilometers") { TextField("5", text: $km).gmField() }
                        FieldBlock(label: "Calories") { TextField("300", text: $calories).gmField() }
                    }
                    Button("Add activity") {
                        hub.run {
                            _ = try await hub.api("activities", "POST", ["title": title, "activity_type": kind, "duration_min": decimal(minutes), "calories": decimal(calories), "distance_m": decimal(km) * 1000, "activity_date": J.iso(date)])
                            title = ""; minutes = ""; km = ""; calories = ""; hub.say("Activity added."); await reload()
                        }
                    }.buttonStyle(.gm(.primary)).disabled(title.isEmpty)
                }
                MacCard(title: "Record a measurement") {
                    Choice(label: "Measurement", selection: $newMetric, options: Self.metrics.map { ($0.0, $0.0 == "body_weight" && !unit.isEmpty ? "\($0.1) (\(unit))" : $0.1) })
                    TextField("Value", text: $value).gmField()
                    Button("Save measurement") {
                        hub.run {
                            _ = try await hub.api("health/metrics", "POST", ["metric_key": newMetric, "value": decimal(value), "unit": newMetric == "body_weight" ? unit : ""])
                            value = ""; hub.say("Measurement saved."); await reload()
                        }
                    }.buttonStyle(.gm(.primary)).disabled(Double(value.replacingOccurrences(of: ",", with: ".")) == nil)
                    Empty("The phone app brings these in from Apple Health or Health Connect. Open it and tap Sync health.")
                }
            }
        }.task {
            await reload()
            await hub.attempt {
                try await hub.refreshAccount()
                if hub.connected {
                    try await hub.syncHistory(again: false) { try await hub.load("dashboard", "health/summary", "activities") }
                }
            }
        }
    }

    private func figure(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(size: 24, weight: .bold).width(.expanded).monospacedDigit())
            Text(name).font(.callout).foregroundStyle(MacTheme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func facts(_ a: J) -> String {
        let meters = a["distance_m"].number, minutes = a["duration_min"].number
        var parts = [a["activity_date"].day]
        if meters > 0 { parts.append((meters / 1000).formatted(.number.precision(.fractionLength(2))) + " km") }
        if minutes > 0 { parts.append(a["duration_min"].count + " min") }
        if meters > 0, minutes > 0, a["activity_type"].text != "ride" { let p = Int((minutes * 60 / (meters / 1000)).rounded()); parts.append(String(format: "%d:%02d per km", p / 60, p % 60)) }
        if a["source"].exists, a["source"].text != "manual" { parts.append("from " + a["source"].text.replacingOccurrences(of: "_", with: " ")) }
        return parts.joined(separator: ", ")
    }

    private func chart(_ points: [(Date, Double)], unit: String) -> some View {
        let near = hovered.flatMap { h in points.min { abs($0.0.timeIntervalSince(h)) < abs($1.0.timeIntervalSince(h)) } }
        return Chart {
            ForEach(points, id: \.0) { LineMark(x: .value("Date", $0.0), y: .value("Value", $0.1)).foregroundStyle(palette.accent).lineStyle(.init(lineWidth: 2, lineCap: .round, lineJoin: .round)) }
            if points.count == 1 { PointMark(x: .value("Date", points[0].0), y: .value("Value", points[0].1)).foregroundStyle(palette.accent) }
            if let near {
                RuleMark(x: .value("Date", near.0)).foregroundStyle(MacTheme.muted.opacity(0.5)).annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                    Text("\(near.1.formatted(.number.precision(.fractionLength(0...1)))) \(unit), \(near.0.formatted(.dateTime.month(.abbreviated).day()))")
                        .font(.caption.weight(.semibold)).padding(6).background(palette.cardSurfaceAlt, in: RoundedRectangle(cornerRadius: 5))
                }
                PointMark(x: .value("Date", near.0), y: .value("Value", near.1)).foregroundStyle(palette.accent)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false)).chartXSelection(value: $hovered).frame(height: 170).padding(.top, 18)
    }
}

func decimal(_ s: String) -> Double {
    guard let value = Double(s.replacingOccurrences(of: ",", with: ".")), value.isFinite else { return 0 }
    return value
}

// MARK: - Coach

struct CoachSection: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var hub: HubModel
    @State private var message = ""
    @State private var waiting = ""
    @State private var goal = "muscle"
    @State private var minutes = "45"
    @State private var avoid = ""
    @State private var days: Set<Int> = []
    @State private var blocked: Set<Int> = []
    @State private var injuries: Set<String> = []

    private static let ideas = ["Plan next week", "I slept badly, make today lighter", "Skip my next session", "My knee hurts", "How am I doing?", "What do you remember?"]
    private static let week = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private static let body = ["shoulder", "elbow", "wrist", "back", "knee", "hip", "ankle", "neck"]

    private func reload() async {
        await hub.attempt {
            try await hub.load("coach", "coach/chat")
            let m = hub["coach"]["memory"]
            goal = m["goal"].text; minutes = m["minutes"].text; avoid = m["avoid"].texts.joined(separator: ", ")
            days = Set(m["days"].ints); blocked = Set(m["blocked_days"].ints); injuries = Set(m["injuries"].texts)
        }
    }

    private func tell(_ text: String, withClaude: Bool = false) {
        guard waiting.isEmpty, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let claude = hub["coach"]["claude"]
        guard hub["coach"].exists, !claude["on"].bool || claude["requires_consent"].bool else {
            hub.say("Update Open Manager before sending coach messages to keep them private.", bad: true)
            return
        }
        waiting = text; message = ""
        hub.run {
            defer { waiting = "" }
            var body: [String: Any] = ["message": text]
            if withClaude { body["use_claude"] = true }
            _ = try await hub.api("coach/chat", "POST", body)
            await reload()
        }
    }

    var body: some View {
        let c = hub["coach"], chat = hub["coach/chat"]["messages"].list
        Page {
            Columns {
                MacCard(title: "Coach") {
                    #if os(macOS)
                    Button("Connect AI for voice workouts") {
                        if let url = URL(string: HubModel.web + "/gm-hub#voice-builder") { NSWorkspace.shared.open(url) }
                    }.buttonStyle(.gm).disabled(HubModel.web.isEmpty)
                    Empty("Choose a provider in Open Manager on this Mac to build workouts by voice on your phone.")
                    #endif
                    ScrollViewReader { reader in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) {
                                if chat.isEmpty, waiting.isEmpty { Empty("Tell the coach your days and time, or what changed. It remembers injuries, movements you dislike, and days you are never free.") }
                                ForEach(Array(chat.enumerated()), id: \.offset) { _, m in bubble(m["content"].text, mine: m["role"].text == "user") }
                                if !waiting.isEmpty { bubble(waiting, mine: true); Empty("Thinking…") }
                                Color.clear.frame(height: 1).id("end")
                            }
                        }
                        .frame(height: chat.isEmpty && waiting.isEmpty ? 85 : 295)
                        .onChange(of: chat.count) { withAnimation { reader.scrollTo("end") } }
                        .onChange(of: waiting) { withAnimation { reader.scrollTo("end") } }
                    }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                        ForEach(Self.ideas, id: \.self) { i in Button { tell(i) } label: { Text(i).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }.buttonStyle(.gm).controlSize(.small) }
                    }
                    HStack(spacing: 8) {
                        TextField("I slept badly, make tomorrow lighter", text: $message).gmField().onSubmit { tell(message) }
                        Button("Send") { tell(message) }.buttonStyle(.gm(.primary)).disabled(message.isEmpty || !waiting.isEmpty)
                    }
                    Empty("Send uses the coach built into Open GM.")
                    if c["claude"]["available"].bool && c["claude"]["on"].bool && c["claude"]["requires_consent"].bool {
                        Button("Send this message to Claude…") {
                            let text = message
                            hub.ask("Send this message, the last six chat messages, your coach settings and plan names to Anthropic? Your API account will be billed.", "Send to Claude") {
                                guard message == text else { return }
                                tell(text, withClaude: true)
                            }
                        }.buttonStyle(.gm).disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !waiting.isEmpty)
                    }
                    if !chat.isEmpty {
                        Button("Clear chat") { hub.ask("Clear the whole chat?", "Clear") { _ = try await hub.api("coach/chat", "DELETE"); await reload() } }.buttonStyle(.gm).controlSize(.small)
                    }
                }.columnWidth(max: 420)

                VStack(spacing: 16) {
                    plan(c)
                    MacCard(title: "What the coach remembers") {
                        VStack(alignment: .leading, spacing: 12) {
                            FieldBlock(label: "Goal") { GMSegment(selection: $goal, options: [("muscle", "Muscle"), ("strength", "Strength"), ("endurance", "Endurance")]) }
                            FieldBlock(label: "Longest session (minutes)") { TextField("45", text: $minutes).gmField() }.frame(maxWidth: 160)
                        }
                        Chips(label: "Days you can train", options: Array(Self.week.enumerated()).map { ($0.offset, $0.element) }, picked: $days)
                        Chips(label: "Days that are never free", options: Array(Self.week.enumerated()).map { ($0.offset, $0.element) }, picked: $blocked)
                        Chips(label: "Go easy on", options: Self.body.map { ($0, $0.capitalized) }, picked: $injuries)
                        FieldBlock(label: "Movements to leave out, separated by commas") { TextField("deadlift, burpee", text: $avoid).gmField() }
                        Button("Save") {
                            hub.run {
                                _ = try await hub.api("coach/memory", "PUT", ["goal": goal, "minutes": Int(minutes) ?? 45, "avoid": avoid.components(separatedBy: ","), "days": days.sorted(), "blocked_days": blocked.sorted(), "injuries": injuries.sorted()])
                                hub.say("Saved. It applies from the next plan on."); await reload()
                            }
                        }.buttonStyle(.gm(.primary))
                    }
                }
            }
        }.task { await reload() }
    }

    private func bubble(_ text: String, mine: Bool) -> some View {
        Text(text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(10)
            .background(mine ? palette.accent.opacity(0.22) : palette.cardSurfaceAlt, in: RoundedRectangle(cornerRadius: 10))
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading).padding(mine ? .leading : .trailing, 30)
    }

    private func plan(_ c: J) -> some View {
        let p = c["plan"], sessions = p["sessions"].list, unsaved = c["unsaved"].bool
        return MacCard(title: "This plan") {
            if sessions.isEmpty {
                if c.exists, !c["connected"].bool {
                    Empty("Sign in to Speediance first, so the coach can see your exercises and history.")
                    SignInButton(hub: hub)
                } else { Empty("No plan yet. Ask for one, such as “Plan next week, 3 days, 45 minutes”.") }
            }
            if !sessions.isEmpty {
                Button(unsaved ? "Save to Speediance" : "Saved to Speediance") {
                    hub.run {
                        let n = try await hub.api("coach/plan/save", "POST")["saved"].int
                        hub.say(n > 0 ? "\(n) workout\(n > 1 ? "s" : "") saved and scheduled in Speediance." : "Your calendar is up to date."); await reload()
                    }
                }.buttonStyle(.gm(.primary)).disabled(!unsaved || hub.working > 0)
            }
            ForEach(Array(sessions.enumerated()), id: \.offset) { _, s in PlanDay(session: s, unit: p["unit"].text) }
        }
    }
}

private struct PlanDay: View {
    let session: J
    let unit: String
    @State private var open: Bool

    init(session: J, unit: String) {
        self.session = session; self.unit = unit
        _open = State(initialValue: session["date"].text >= J.iso(Date()) && session["status"].text != "skipped")
    }

    var body: some View {
        let status = session["status"].text
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(session["exercises"].list.enumerated()), id: \.offset) { _, e in
                    let first = e["sets"][0]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e["name"].text).font(.callout.weight(.medium))
                        Text("\(e["sets"].list.count) × \(first["reps"].text)" + (e["preset_id"].int == -1 ? " at \(first["weight"].short) \(unit)" : "") + (e["unilateral"].bool ? " each side" : "") + ", rest \(first["rest"].text) s").font(.callout).foregroundStyle(MacTheme.muted)
                        if e["why"].exists { Text(e["why"].text).font(.caption).foregroundStyle(MacTheme.muted) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8).padding(.leading, 6)
        } label: {
            HStack {
                Text((J.date(session["date"].text)?.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) ?? "") + ", " + session["focus"].text)
                    .font(.callout.weight(.semibold)).strikethrough(status == "skipped")
                Spacer()
                Text((session["minutes"].int > 0 ? "about \(session["minutes"].int) min, " : "") + (["draft": "not saved yet", "saved": "on your calendar"][status] ?? status)).font(.caption).foregroundStyle(MacTheme.muted)
            }.contentShape(Rectangle()).onTapGesture { withAnimation { open.toggle() } }
        }
    }
}

// MARK: - Community

struct CommunitySection: View {
    @ObservedObject var hub: HubModel
    @State private var search = ""
    @State private var kind = ""
    @State private var sort = "new"
    @State private var what = ""
    @State private var title = ""
    @State private var about = ""
    @State private var author = ""
    @State private var tags = ""
    @State private var details: [Int: J] = [:]
    @State private var reporting: Int?
    @State private var reason = ""

    private var list: String { "community?q=\(HubModel.escape(search))&kind=\(kind)&sort=\(sort == "mine" ? "new" : sort)&mine=\(sort == "mine" ? 1 : 0)" }
    private func reload() async { await hub.attempt { try await hub.load(list) } }
    private var shareable: [(String, String)] {
        hub["workouts"]["workouts"].list.map { ("w:" + $0["code"].text, $0["name"].text) } + hub["workouts/archive"]["workouts"].list.map { ("a:" + $0["id"].text, $0["name"].text + " (archive)") }
            + hub["exercises/mine"]["exercises"].list.map { ("e:" + $0["id"].text, $0["name"].text + " (my exercise)") }
    }

    var body: some View {
        let items = hub[list]["items"].list
        Page {
            Columns(spacing: 10, align: .center) {
                TextField("Search workouts and exercises", text: $search).gmField().columnWidth(max: 320)
                GMSegment(selection: $kind, options: [("", "All"), ("workout", "Workouts"), ("exercise", "Exercises")]).columnWidth(270)
                GMSegment(selection: $sort, options: [("new", "Newest"), ("popular", "Most copied"), ("mine", "Mine")]).columnWidth(330)
            }
            if hub.loaded(list), items.isEmpty { MacCard { Empty(search.isEmpty ? "Nothing here yet. Be the first to share a workout." : "Nothing matches “\(search)”.") } }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16, alignment: .top)], spacing: 16) { ForEach(items, id: \.["id"].int) { item($0) } }
            MacCard(title: "Share something", subtitle: hub.onPhone ? "This device is its own Hub, so only you see what you put here. Connect to a computer or a shared Open Manager to share with others."
                    : "Everyone who uses this Open Manager can see and copy it. Your account name and email are never shown.") {
                if shareable.isEmpty { Empty("You have nothing to share yet. Make a workout, or save one of your own exercises, first.") } else {
                    Choice(label: "Pick a workout or exercise", selection: $what, options: shareable)
                    TextField("Title", text: $title).gmField()
                    TextField("Who is it for, and how hard is it?", text: $about, axis: .vertical).gmField()
                    HStack(spacing: 10) {
                        TextField("Name to show (optional)", text: $author).gmField()
                        TextField("Tags, separated by commas", text: $tags).gmField()
                    }
                    Button("Share") {
                        hub.run {
                            let id = String(what.dropFirst(2)); var b: [String: Any] = ["kind": what.hasPrefix("e") ? "exercise" : "workout", "title": title, "description": about, "author": author, "tags": tags.components(separatedBy: ",")]
                            if what.hasPrefix("w") { b["code"] = id } else { b[what.hasPrefix("a") ? "archive_id" : "my_exercise_id"] = Int(id) ?? 0 }
                            _ = try await hub.api("community", "POST", b)
                            what = ""; title = ""; about = ""; tags = ""; hub.say("Shared."); await reload()
                        }
                    }.buttonStyle(.gm(.primary)).disabled(what.isEmpty || title.isEmpty)
                }
            }
        }
        .task(id: list) { try? await Task.sleep(for: .milliseconds(search.isEmpty ? 0 : 250)); if !Task.isCancelled { await reload() } }
        .task {
            try? await hub.load("exercises/mine", "workouts/archive")
            try? await hub.load("workouts")   // only answers when signed in to Speediance
        }
        .onChange(of: what) { if let n = shareable.first(where: { $0.0 == what })?.1 { title = n.replacingOccurrences(of: " (archive)", with: "").replacingOccurrences(of: " (my exercise)", with: "") } }
        .alert("What is wrong with it?", isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } })) {
            TextField("Reason", text: $reason)
            Button("Report") { if let id = reporting { hub.run { _ = try await hub.api("community/\(id)/report", "POST", ["reason": reason]); reason = ""; hub.say("Thanks. It is hidden once five people report it.") } } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func item(_ i: J) -> some View {
        let id = i["id"].int, n = i["copies"].int
        return MacCard {
            VStack(alignment: .leading, spacing: 3) {
                Text(i["title"].text).gmHeading()
                Text("\(i["kind"].text == "exercise" ? "Exercise" : "\(i["exercise_count"].int) exercises") by \(i["author"].text), copied \(n) time\(n == 1 ? "" : "s")").font(.caption).foregroundStyle(MacTheme.muted)
            }
            if !i["description"].text.isEmpty { Text(i["description"].text).font(.callout).fixedSize(horizontal: false, vertical: true) }
            if let d = details[id] {
                ForEach(Array(d["exercises"].list.enumerated()), id: \.offset) { _, e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e["name"].text).font(.callout.weight(.medium))
                        Text(e["sets"].list.map { $0["unit"].text == "sec" ? "\($0["reps"].text) s" : "\($0["reps"].text) × \($0["weight"].short)" }.joined(separator: ", ") + (e["preset_id"].int == -1 ? " " + d["unit"].text : " (rep max)")).font(.caption).foregroundStyle(MacTheme.muted)
                        if !e["cues"].text.isEmpty { Text(e["cues"].text).font(.caption).foregroundStyle(MacTheme.muted) }
                    }
                }
            } else { Empty(i["exercises"].texts.joined(separator: ", ")) }
            if !i["tags"].list.isEmpty { Empty(i["tags"].texts.map { "#" + $0 }.joined(separator: " ")) }
            HStack(spacing: 6) {
                Button("Copy to my account") {
                    hub.run {
                        let x = try await hub.api("community/\(id)/copy", "POST", [:])
                        hub.say(x["workout"].exists ? "“\(x["workout"]["name"].text)” is now in your workouts." : "“\(x["exercise"]["name"].text)” is now one of your exercises."); await reload()
                    }
                }.buttonStyle(.gm(.primary))
                Button(details[id] == nil ? "See sets" : "Hide sets") {
                    if details[id] != nil { details[id] = nil } else { hub.run { details[id] = try await hub.api("community/\(id)")["payload"] } }
                }.buttonStyle(.gm)
                if i["mine"].bool {
                    Button("Take down") { hub.ask("Take this down? Copies people made stay with them.", "Take down") { _ = try await hub.api("community/\(id)", "DELETE"); await reload() } }.buttonStyle(.gm)
                } else { Button("Report") { reporting = id }.buttonStyle(.gm) }
            }.controlSize(.small)
        }
    }
}

// MARK: - Notes and my own exercises

struct ExercisesSection: View {
    @ObservedObject var hub: HubModel
    @State private var noteName = ""
    @State private var note = ""
    @State private var name = ""
    @State private var base = ""
    @State private var cues = ""
    @State private var sets = "3"
    @State private var reps = "10"
    @State private var weight = "20"
    @State private var rest = "60"

    private let notes = "exercises/prefs?notes_only=1"
    private func reload() async { await hub.attempt { try await hub.load(notes, "exercises/mine", "helper/config") } }

    private var pushed: String {
        let c = hub["helper/config"], p = c["last_push"]
        return !c["host"].exists ? "Set up your Gym Monster on the Wi-Fi Pairing page, and your notes go there by themselves." : !p.exists ? "Notes are sent as soon as you save them."
            : p["ok"].bool ? "The last change reached the machine." : "The machine did not answer last time. It gets everything on the next change, or press Send to machine now."
    }

    var body: some View {
        Page {
            CardRow {
                MacCard(title: "Notes on the Gym Monster", subtitle: "A note pops up on the machine when that exercise starts.") {
                    ExerciseField(hub: hub, prompt: "Exercise", name: $noteName)
                    TextField("Elbows in, pause at the bottom", text: $note, axis: .vertical).lineLimit(2...5).padding(.vertical, 6).gmField()
                    HStack(spacing: 8) {
                        Button("Save note") {
                            hub.run {
                                let id = hub[notes]["items"].list.first { $0["exercise_name"].text == noteName }?["exercise_id"].text
                                let to = try id ?? hub.exerciseID(noteName)
                                _ = try await hub.api("exercises/\(HubModel.escape(to))/note", "PUT", ["exercise_name": noteName, "note": note])
                                noteName = ""; note = ""; hub.say("Note saved."); try await Task.sleep(for: .milliseconds(600)); await reload()
                            }
                        }.buttonStyle(.gm(.primary)).disabled(noteName.isEmpty || note.isEmpty)
                        Button("Send to machine now") {
                            hub.run { let r = try await hub.api("helper/notes/sync", "POST"); hub.say("\(r["synced_count"].int) notes and \(r["exercises"].int) exercises sent to the machine."); await reload() }
                        }.buttonStyle(.gm)
                    }
                    Empty(pushed)
                    ForEach(hub[notes]["items"].list, id: \.["exercise_id"].text) { p in
                        let title = p["exercise_name"].exists ? p["exercise_name"].text : hub.library.first { $0.value == p["exercise_id"].text }?.key ?? p["exercise_id"].text
                        Entry(title: title, more: p["note"].text) {
                            Button("Edit") { noteName = title; note = p["note"].text }.buttonStyle(.gm)
                            Button("Delete") { hub.ask("Delete the note for \(title)?", "Delete") { _ = try await hub.api("exercises/\(HubModel.escape(p["exercise_id"].text))/note", "PUT", ["note": ""]); await reload() } }.buttonStyle(.gm)
                        }
                    }
                }
                MacCard(title: "My own exercises", subtitle: "Give a library exercise your own name, cues and starting sets. The machine still shows its library name.") {
                    TextField("Paused bench press", text: $name).gmField()
                    ExerciseField(hub: hub, prompt: "Based on this library exercise", name: $base)
                    TextField("Cues", text: $cues, axis: .vertical).gmField()
                    HStack(spacing: 10) {
                        FieldBlock(label: "Sets") { TextField("3", text: $sets).gmField() }
                        FieldBlock(label: "Reps") { TextField("10", text: $reps).gmField() }
                        FieldBlock(label: "Weight") { TextField("20", text: $weight).gmField() }
                        FieldBlock(label: "Rest (s)") { TextField("60", text: $rest).gmField() }
                    }
                    Button("Save exercise") {
                        hub.run {
                            let one: [String: Any] = ["reps": Int(reps) ?? 10, "weight": decimal(weight), "rest": Int(rest) ?? 60]
                            _ = try await hub.api("exercises/mine", "POST", ["name": name, "base_id": try hub.exerciseID(base), "cues": cues, "sets": Array(repeating: one, count: min(max(Int(sets) ?? 3, 1), 20))])
                            name = ""; base = ""; cues = ""; hub.say("Exercise saved. Find it in the workout builder."); await reload()
                        }
                    }.buttonStyle(.gm(.primary)).disabled(name.isEmpty || base.isEmpty)
                    ForEach(hub["exercises/mine"]["exercises"].list, id: \.["id"].int) { e in
                        let first = e["sets"][0]
                        Entry(title: e["name"].text, detail: "Based on \(e["base_name"].text), \(e["sets"].list.count) × \(first["reps"].text) at \(first["weight"].short) \(e["unit"].text)", more: e["cues"].text) {
                            Button("Delete") { hub.ask("Delete this exercise? Workouts that use it stay as they are.", "Delete") { _ = try await hub.api("exercises/mine/\(e["id"].int)", "DELETE"); await reload() } }.buttonStyle(.gm)
                        }
                    }
                }
            }
        }.task { await reload(); await hub.attempt { try await hub.loadLibrary() } }
    }
}

// MARK: - Archive

struct ArchiveSection: View {
    @ObservedObject var hub: HubModel
    private func reload() async { await hub.attempt { try await hub.load("workouts/archive") } }

    var body: some View {
        let all = hub["workouts/archive"]["workouts"].list
        Page {
            MacCard(title: "Archive", subtitle: "Speediance keeps 50 workouts. The archive has no limit. Keep a copy with More on the Workouts page, and bring it back here.") {
                if all.isEmpty { Empty("The archive is empty.") }
                ForEach(all, id: \.["id"].int) { w in
                    let id = w["id"].int
                    Entry(title: w["name"].text, detail: w["exercises"].list.map { e in e["name"].exists ? e["name"].text : e["title"].exists ? e["title"].text : "#" + e["groupId"].text }.joined(separator: ", ")) {
                        Button("Put in Speediance") { hub.run { _ = try await hub.api("workouts/archive/\(id)/push", "POST"); hub.say("It is in your Speediance workouts.") } }.buttonStyle(.gm(.primary))
                        Button("Delete") { hub.ask("Delete this from the archive? This cannot be undone.", "Delete") { _ = try await hub.api("workouts/archive/\(id)", "DELETE"); await reload() } }.buttonStyle(.gm)
                    }
                }
            }
        }.task { await reload() }
    }
}

// MARK: - Food

struct FoodSection: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var hub: HubModel
    @State private var text = ""
    private var path: String { "nutrition/entries?date=" + J.iso(Date()) }
    private func reload() async { await hub.attempt { try await hub.load(path) } }

    private func add() {
        guard !text.isEmpty else { return }
        hub.run {
            var e = try await hub.api("nutrition/describe", "POST", ["text": text]).v as? [String: Any] ?? [:]
            e["entry_date"] = J.iso(Date())
            _ = try await hub.api("nutrition/entries", "POST", e)
            text = ""
            if J(e)["calories"].number == 0 { hub.say("Saved, but none of these foods are in the built-in list, so it counts as 0.", bad: true) }
            await reload()
        }
    }

    var body: some View {
        let r = hub[path], t = r["totals"], g = r["targets"]
        Page {
            MacCard(title: "Food today") {
                FigureRow(spacing: 28) {
                    goal("Calories", t["calories"], g["calories"], "")
                    goal("Protein", t["protein_g"], g["protein_g"], " g")
                    goal("Carbs", t["carbs_g"], g["carbs_g"], " g")
                    goal("Fat", t["fat_g"], g["fat_g"], " g")
                }
                HStack(spacing: 8) {
                    TextField("2 eggs and toast with coffee", text: $text).gmField().onSubmit(add)
                    Button("Add", action: add).buttonStyle(.gm(.primary)).disabled(text.isEmpty)
                }
                Empty("Calories and protein are rough estimates from a small built-in food list.")
                ForEach(r["entries"].list, id: \.["id"].int) { e in
                    Entry(title: e["description"].text, detail: "\(e["calories"].count) kcal, \(e["protein_g"].count) g protein") {
                        Button("Delete") { hub.run { _ = try await hub.api("nutrition/entries/\(e["id"].int)", "DELETE"); await reload() } }.buttonStyle(.gm)
                    }
                }
            }
        }.task { await reload() }
    }

    private func goal(_ name: String, _ now: J, _ target: J, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.callout).foregroundStyle(MacTheme.muted)
            Text(now.count + unit).font(.system(size: 22, weight: .bold).width(.expanded).monospacedDigit())
            LoadStack(fraction: target.number > 0 ? min(1, now.number / target.number) : 0, color: palette.accent, plates: 14, height: 14)
            Text("of \(target.count)\(unit)").font(.caption).foregroundStyle(MacTheme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

// MARK: - Gym Monster

/// Files to keep or open elsewhere. A phone hands them to its share sheet.
struct ExportsCard: View {
    @ObservedObject var hub: HubModel
    private static let exports = [("exports/sets.csv", "Every set", "sets.csv"), ("exports/history.csv", "Sessions", "history.csv"), ("exports/workouts.csv", "Archive", "workouts.csv"), ("exports/nutrition.csv", "Food", "nutrition.csv"),
                                  ("exports/garmin.tcx", "Garmin", "garmin.tcx"), ("exports/home-assistant", "Home Assistant", "home-assistant.json"), ("calendar.ics", "Calendar", "calendar.ics"), ("openapi.json", "API description", "openapi.json")]

    var body: some View {
        MacCard(title: "Take your data with you") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(Self.exports, id: \.0) { path, name, file in Button { hub.export(path, as: file) } label: { Text(name).frame(maxWidth: .infinity) }.buttonStyle(.gm).help("Saves \(file)") }
            }
        }
    }
}

/// Shows how a sentence is understood, without sending it.
struct VoiceCheckCard: View {
    @ObservedObject var hub: HubModel
    @State private var sentence = ""
    @State private var mode = "free_lift"
    @State private var wake = false
    @State private var understood: J?

    var body: some View {
        MacCard(title: "Check a voice command", subtitle: "Shows how a sentence is understood. Nothing is sent to the machine.") {
            Columns(spacing: 12, align: .center) {
                GMSegment(selection: $mode, options: [("free_lift", "Free Lift"), ("guided", "Guided"), ("pilates", "Pilates"), ("rowing", "Rowing")]).columnWidth(max: 380)
                SwitchRow("Needs “Fred” first", isOn: $wake).columnWidth(max: 200)
            }
            HStack(spacing: 8) {
                TextField("Change 5 to 10 pounds and then turn on", text: $sentence).gmField().onSubmit(parse)
                Button("Check", action: parse).buttonStyle(.gm(.primary)).disabled(sentence.isEmpty)
            }
            if let u = understood {
                let list = u["actions"].exists ? u["actions"].list : u["commands"].list
                if list.isEmpty { Text(u["reason"].text == "too_many_actions" ? "That is too many commands in one sentence." : wake && !sentence.localizedCaseInsensitiveContains("fred") ? "Say “Fred” first." : "Not understood. The Gym Monster would do nothing.").font(.callout).foregroundStyle(MacTheme.amber) }
                ForEach(Array(list.enumerated()), id: \.offset) { i, a in
                    let extra = a["params"].dict.filter { $0.value.exists && !$0.value.text.isEmpty }.sorted { $0.key < $1.key }.map { "\($0.key.replacingOccurrences(of: "_", with: " ")) \($0.value.text)" }.joined(separator: ", ")
                    Text("\(i + 1). \(a["action"].text.replacingOccurrences(of: "_", with: " "))" + (extra.isEmpty ? "" : " (\(extra))")).font(.callout)
                }
            }
        }
    }

    private func parse() {
        guard !sentence.isEmpty else { return }
        hub.run { understood = try await hub.api("voice/parse", "POST", ["utterance": sentence, "mode": mode, "wake_word_enabled": wake]) }
    }
}

#if os(macOS)
private struct MachineSection: View {
    @ObservedObject var hub: HubModel
    @ObservedObject var ctrl: AppController

    private static let overlays = [("stats_bar", "Stats bar"), ("exercise_card", "Current exercise card"), ("progress_panel", "Progress panel with weight and volume trends"), ("custom_note_banner", "Your notes")]

    private func reload() async { await hub.attempt { try await hub.load("helper/overlays") } }

    var body: some View {
        let o = hub["helper/overlays"], live = ctrl.machineState.reachable
        Page {
            MachineReadout(state: ctrl.machineState) {
                if live { Button("Open Voice Remote") { ctrl.selectedTab = "voice" }.buttonStyle(.gm) }
                else { Button("Set up your Gym Monster") { ctrl.selectedTab = "pairing" }.buttonStyle(.gm(.primary)) }
            }
            if live, ctrl.hubConnected, o.exists {
                MacCard(title: "On the Gym Monster's screen") {
                    ForEach(Self.overlays, id: \.0) { key, name in
                        SwitchRow(name, isOn: Binding(get: { o[key].bool }, set: { on in hub.run { _ = try await hub.api("helper/overlays", "PUT", [key: on]); try await hub.load("helper/overlays") } }))
                    }
                }
            }
            VoiceCheckCard(hub: hub)
        }.task(id: ctrl.hubConnected) { if ctrl.hubConnected { await reload() } }
    }
}

// MARK: - Access and exports

private struct AccessSection: View {
    @ObservedObject var hub: HubModel
    @State private var kind = "calendar"
    @State private var label = ""
    @State private var key = ""
    @State private var made = ""
    @State private var madeKind = ""

    private static let kinds = [("calendar", "Calendar feed, for Apple or Google Calendar"), ("full", "Script: read and change"), ("read", "Script: read only"),
                                ("link", "AI assistant by private address: read and change"), ("link_read", "AI assistant by private address: read only")]

    private func reload() async { await hub.attempt { try await hub.load("tokens", "coach") } }
    private func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string); hub.say("Copied.") }
    private func describe(_ t: J) -> String {
        let s = t["scopes"].texts
        let what = s.contains("calendar") ? "Calendar feed" : (s.contains("link") ? "Private address" : "Token") + (s.contains("write") ? ", read and change" : ", read only")
        return "\(what), made \(t["created_at"].day)" + (t["last_used_at"].exists ? ", last used \(t["last_used_at"].day)" : ", never used")
    }

    var body: some View {
        let claude = hub["coach"]["claude"], tokens = hub["tokens"]["tokens"].list
        Page {
            CardRow {
                MacCard(title: "Give something access") {
                    Choice(label: "Kind of access", selection: $kind, options: Self.kinds)
                    HStack(spacing: 8) {
                        TextField("What is it for?", text: $label).gmField()
                        Button("Create") {
                            hub.run {
                                let t = try await hub.api("tokens", "POST", ["kind": kind, "label": label])
                                made = t["url"].exists ? t["url"].text : t["token"].text; madeKind = kind; label = ""; await reload()
                            }
                        }.buttonStyle(.gm(.primary)).disabled(label.isEmpty)
                    }
                    if !made.isEmpty {
                        Text("Copy this now. It is shown only once.").font(.callout.weight(.semibold)).foregroundStyle(MacTheme.amber)
                        Text(made).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        HStack(spacing: 8) {
                            Button("Copy") { copy(made) }.buttonStyle(.gm(.primary))
                            if madeKind == "calendar", let u = URL(string: made.replacingOccurrences(of: "https:", with: "webcal:").replacingOccurrences(of: "http:", with: "webcal:")) { Button("Open in Calendar") { NSWorkspace.shared.open(u) }.buttonStyle(.gm) }
                            Button("Hide it") { made = "" }.buttonStyle(.gm)
                        }
                        if madeKind == "calendar" { Empty("In Google Calendar, choose Other calendars, then From URL.") }
                    }
                }
                MacCard(title: "What has access") {
                    if tokens.isEmpty { Empty("Nothing yet.") }
                    ForEach(tokens, id: \.["id"].int) { t in
                        Entry(title: t["label"].text, detail: describe(t)) {
                            Button("Revoke") { hub.ask("Revoke \(t["label"].text)? Whatever uses it stops working at once.", "Revoke") { _ = try await hub.api("tokens/\(t["id"].int)", "DELETE"); await reload() } }.buttonStyle(.gm)
                        }
                    }
                }
            }
            MacCard(title: "Pair a phone") {
                Text("On the same Wi-Fi, choose this Mac on your phone. Enter its code on the Overview page. For manual setup, use the secure address and phone token from Open Manager.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Open secure phone setup") {
                    if let url = URL(string: HubModel.web + "/gm-hub#access") { NSWorkspace.shared.open(url) }
                }.buttonStyle(.gm)
            }
            ExportsCard(hub: hub)
            CardRow {
                MacCard(title: "Connect Claude or ChatGPT") {
                    Text("Claude Desktop can start Open GM's own server on this Mac. Copy the setup text on the Overview page; it needs no token.").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text("Assistants that accept a header, such as Claude Code, use a “read and change” token with this address:").font(.callout).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text(HubModel.web + "/mcp").font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        Button("Copy") { copy(HubModel.web + "/mcp") }.buttonStyle(.gm).controlSize(.small)
                    }
                    Empty("Assistants that take only an address must be able to reach it, so that works once Open Manager is on the web. Anyone who has a private address can use it, so treat it like a password.")
                }
                MacCard(title: "Optional Claude API key") {
                    if claude["on"].bool {
                        Text("Key saved. Only a message you choose to send to Claude shares context with Anthropic. Each request uses your paid API account.").font(.callout).fixedSize(horizontal: false, vertical: true)
                        Button("Turn off and delete the key") { hub.ask("Turn this off and delete the key?", "Turn off") { _ = try await hub.api("coach/key", "DELETE"); await reload() } }.buttonStyle(.gm)
                    } else if claude["available"].bool && claude["requires_consent"].bool {
                        Text("Save your encrypted API key to offer a separate Claude button in Coach. Each use asks before sharing your message, the last six messages, coach settings and plan names with Anthropic. Your API account is billed.").font(.callout).fixedSize(horizontal: false, vertical: true)
                        SecureField("Claude API key", text: $key).gmField()
                        Button("Save key") { hub.run { defer { key = "" }; _ = try await hub.api("coach/key", "PUT", ["key": key]); hub.say("Key saved. The built-in coach remains the default."); await reload() } }.buttonStyle(.gm(.primary)).disabled(key.isEmpty)
                    } else {
                        Empty("The coach already works without this. To let it understand freer wording, the optional anthropic package has to be installed where the Web Manager runs. Then you can add your key here.")
                    }
                }
            }
        }.task { await reload() }
    }
}
#endif
