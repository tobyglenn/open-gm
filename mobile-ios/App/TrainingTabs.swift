import SwiftUI

private struct TrainingHeader: View {
    let title: String
    let subtitle: String
    let loading: Bool
    let refresh: (() -> Void)?
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.subheadline).foregroundStyle(GMTheme.textMuted)
            }
            Spacer()
            if loading { ProgressView() }
            else if let refresh {
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise").font(.headline).foregroundStyle(GMTheme.green)
                        .frame(width: 44, height: 44).background(GMTheme.surfaceAlt, in: Circle())
                }.accessibilityLabel("Refresh")
            }
        }
    }
}

private struct Tile: View {
    let title: String
    let value: String
    var color: Color = .white
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.footnote).foregroundStyle(GMTheme.textMuted)
            Text(value).font(.title3.bold().monospacedDigit()).foregroundStyle(color).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

private struct ManagerMessage: View {
    let message: String
    var body: some View {
        if !message.isEmpty {
            Text(message).font(.subheadline).foregroundStyle(GMTheme.amber).frame(maxWidth: .infinity, alignment: .leading)
                .padding(13).background(GMTheme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
        }
    }
}

struct DashboardTab<Nearby: View>: View {
    @ObservedObject var remote: Remote
    let wide: Bool
    @ViewBuilder let nearby: Nearby
    @Environment(\.dynamicTypeSize) private var size
    private var today: [String: Any] { remote.dashboard?["today"] as? [String: Any] ?? [:] }
    private var stats: [String: Any] { remote.dashboard?["stats"] as? [String: Any] ?? [:] }
    private var unit: String { remote.dashboard?["unit"] as? String ?? "" }
    private var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 12), count: size.isAccessibilitySize ? 1 : 2) }

    var body: some View {
        TrainingHeader(title: "Dashboard", subtitle: "Your last seven days of training", loading: remote.loadingDashboard) {
            Task { await remote.refreshDashboard() }
        }
        .task { await remote.refreshDashboard() }
        ManagerMessage(message: remote.dashboardNote)
        if !remote.settings.demo {
            if !remote.dashboardNote.isEmpty, remote.pairing.managerReady, !remote.away, PhoneHub.available {
                BigBtn("Use this device instead", GMTheme.green, icon: "iphone") { remote.usePhone(true) }.accessibilityIdentifier("usePhone")
            }
            HubLinks(remote: remote) { if remote.onPhone { nearby } }
        }
        if remote.dashboard != nil {
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18)) : AnyLayout(VStackLayout(spacing: 14))
            layout {
                VStack(spacing: 14) {
                    todayCard
                    weeklyCard
                    if wide { bests }
                }
                VStack(spacing: 14) {
                    TrainingCalendar(remote: remote)
                    muscles
                    if !wide { bests }
                }
            }
        }
    }

    private var todayCard: some View {
        GMCard {
            HStack {
                SectionTitle("Today", "calendar")
                Spacer()
                if let streak = number(stats["streak_days"]), streak != "0" {
                    Label("\(streak)-day streak", systemImage: "flame.fill")
                        .font(.caption.bold()).foregroundStyle(GMTheme.amber)
                        .padding(.horizontal, 10).padding(.vertical, 6).background(GMTheme.amber.opacity(0.13), in: Capsule())
                }
            }
            Text("Total volume").font(.subheadline).foregroundStyle(GMTheme.textMuted)
            HStack(alignment: .firstTextBaseline) {
                Text(number(today["volume"]) ?? "—").font(.system(size: 49, weight: .bold, design: .rounded)).foregroundStyle(GMTheme.green)
                    .minimumScaleFactor(0.55).accessibilityIdentifier("todayVolume")
                Text(unit).font(.title3.bold()).foregroundStyle(GMTheme.textMuted)
            }
            Divider()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: size.isAccessibilitySize ? 1 : 3), alignment: .leading, spacing: 10) {
                Tile(title: "Sessions", value: number(today["sessions"]) ?? "—")
                Tile(title: "Minutes", value: number(today["duration_min"]) ?? "—")
                Tile(title: "Calories", value: number(today["calories"]) ?? "—")
            }
        }
    }

    private var weeklyCard: some View {
        GMCard {
            SectionTitle("Last 7 days", "chart.bar.fill", color: GMTheme.sky)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                Tile(title: "Sessions", value: number(stats["sessions_this_week"]) ?? "—")
                Tile(title: "Volume", value: "\(number(stats["volume_this_week"]) ?? "—") \(unit)")
                Tile(title: "Minutes", value: number(stats["duration_min_this_week"]) ?? "—")
                Tile(title: "Calories", value: number(stats["calories_this_week"]) ?? "—")
            }
        }
    }

    private var muscles: some View {
        let counts = stats["sets_per_muscle"] as? [String: Int] ?? [:]
        let sorted = counts.keys.sorted { a, b in
            let first = counts[a] ?? 0, second = counts[b] ?? 0
            return first == second ? a < b : first > second
        }
        let largest = max(1, counts.values.max() ?? 1)
        return GMCard {
            SectionTitle("Sets by muscle", "figure.strengthtraining.traditional")
            if sorted.isEmpty {
                Text("Sets appear here after you log a strength workout in Open Manager.").font(.subheadline).foregroundStyle(GMTheme.textMuted)
            }
            ForEach(sorted, id: \.self) { name in
                let count = counts[name] ?? 0
                VStack(spacing: 6) {
                    HStack {
                        Text(pretty(name)).font(.subheadline)
                        Spacer()
                        Text("\(count) sets").font(.footnote.monospacedDigit()).foregroundStyle(GMTheme.textMuted)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(GMTheme.surfaceAlt)
                            Capsule().fill(LinearGradient(colors: [GMTheme.green.opacity(0.65), GMTheme.green], startPoint: .leading, endPoint: .trailing))
                                .frame(width: g.size.width * CGFloat(max(0, count)) / CGFloat(largest))
                        }
                    }.frame(height: 7)
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private var bests: some View {
        let records = stats["prs"] as? [String: Any] ?? [:]
        return GMCard {
            SectionTitle("Personal bests", "trophy.fill", color: GMTheme.amber)
            if records.isEmpty {
                Text("New records will appear here when you beat a previous lift.").font(.subheadline).foregroundStyle(GMTheme.textMuted)
            }
            ForEach(records.keys.sorted(), id: \.self) { key in
                HStack {
                    Text(key).font(.subheadline)
                    Spacer()
                    Text("\(number(records[key]) ?? "—") \(unit)").font(.subheadline.bold()).foregroundStyle(GMTheme.green)
                }.accessibilityElement(children: .combine)
            }
        }
    }
}

struct CoachTab: View {
    @ObservedObject var remote: Remote
    let wide: Bool
    @FocusState private var editing: Bool
    @State private var confirmClaude = false
    @State private var pendingDraft = ""
    @State private var pendingSession = UUID()

    private var cannotSend: Bool {
        remote.coachDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        remote.loadingCoach || remote.sendingCoach || (!remote.settings.demo && !remote.coachCanSend)
    }

    var body: some View {
        TrainingHeader(title: "Coach", subtitle: remote.settings.demo ? "Try a conversation with sample replies" : remote.onPhone ? "Your conversation on this device" : "Your Open Manager conversation",
                       loading: remote.loadingCoach || remote.sendingCoach, refresh: remote.settings.demo ? nil : {
                           Task { await remote.refreshCoach() }
                       })
        .task { await remote.refreshCoach() }
        if !remote.settings.demo, !remote.onPhone { WorkoutBuilderEntry(remote: remote) }
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18)) : AnyLayout(VStackLayout(spacing: 14))
        layout {
            if remote.coach.isEmpty || wide { suggestions }
            VStack(spacing: 14) {
                if !remote.coach.isEmpty {
                    ForEach(Array(remote.coach.enumerated()), id: \.offset) { _, turn in
                        VStack(alignment: .leading, spacing: 7) {
                            Label(turn.mine ? "You" : "Coach", systemImage: turn.mine ? "person.fill" : "waveform")
                                .font(.caption.bold()).foregroundStyle(turn.mine ? GMTheme.green : GMTheme.sky)
                            Text(turn.text).font(.body).textSelection(.enabled)
                        }
                        .padding(15).frame(maxWidth: .infinity, alignment: .leading)
                        .background(turn.mine ? GMTheme.greenDark.opacity(0.56) : GMTheme.surface, in: RoundedRectangle(cornerRadius: 17))
                        .padding(turn.mine ? .leading : .trailing, 28)
                    }
                }
                ManagerMessage(message: remote.coachNote)
                composer.id("compose")
            }
        }
    }

    private var suggestions: some View {
        GMCard {
            SectionTitle("What changed this week?", "bubble.left.and.text.bubble.right.fill", color: GMTheme.sky)
            Text(remote.settings.demo ? "Pick a prompt or type your own. These examples stay on your device and leave your plan unchanged." :
                    "Tell Coach about your schedule, sleep or recent training. Review the response before changing your routine.")
                .font(.subheadline).foregroundStyle(GMTheme.textMuted)
            ForEach(SampleTraining.prompts, id: \.self) { prompt in
                Button {
                    remote.coachDraft = prompt
                    if remote.settings.demo { remote.sendCoach() }
                    else { editing = true }
                } label: {
                    HStack {
                        Text(prompt).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "arrow.up.right").foregroundStyle(GMTheme.green)
                    }.frame(minHeight: 44).padding(.horizontal, 12).background(GMTheme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain).disabled(remote.loadingCoach || remote.sendingCoach)
            }
        }
    }

    private var composer: some View {
        GMCard {
            if !remote.settings.demo {
                Text("Send saves your message \(remote.onPhone ? "on this device" : "to Open Manager") and can change your plan. It does not contact Claude.")
                    .font(.footnote).foregroundStyle(GMTheme.textMuted)
            }
            TextField("Ask about your week…", text: $remote.coachDraft, axis: .vertical).focused($editing).lineLimit(2...6)
                .padding(12).background(GMTheme.bg, in: RoundedRectangle(cornerRadius: 12))
                .disabled(remote.sendingCoach).accessibilityIdentifier("message")
            BigBtn(remote.sendingCoach ? "Sending…" : "Send", GMTheme.green, icon: "paperplane.fill") {
                editing = false; remote.sendCoach()
            }
            .disabled(cannotSend)
            .accessibilityIdentifier("sendCoach")
            if !remote.settings.demo && remote.claudeAvailable {
                BigBtn("Send with Claude", GMTheme.surfaceAlt, icon: "paperplane") {
                    editing = false
                    pendingDraft = remote.coachDraft
                    pendingSession = remote.sessionID
                    confirmClaude = true
                }
                .disabled(cannotSend)
                .accessibilityIdentifier("sendClaude")
                .alert("Share this message with Anthropic?", isPresented: $confirmClaude) {
                    Button("Cancel", role: .cancel) { pendingDraft = "" }
                    Button("Share once") {
                        defer { pendingDraft = "" }
                        guard pendingSession == remote.sessionID, pendingDraft == remote.coachDraft else { return }
                        remote.sendCoach(usingClaude: true)
                    }
                } message: {
                    Text("Open Manager will send this message, recent chat, Coach settings and plan details to Anthropic for a Claude reply. These can include sensitive training or injury details. This choice applies to this message only.")
                }
            }
            Text("Training suggestions are for general fitness. Stop if you feel pain.").font(.caption).foregroundStyle(GMTheme.textMuted)
        }
    }
}

struct HealthTab: View {
    @ObservedObject var remote: Remote
    let wide: Bool
    @State private var confirmSync = false
    @State private var syncSession = UUID()
    @Environment(\.dynamicTypeSize) private var size

    private var metrics: [String: [String: Any]] { remote.health?["metrics"] as? [String: [String: Any]] ?? [:] }
    private var series: [String: [[Any]]] { remote.health?["series"] as? [String: [[Any]]] ?? [:] }
    private var busy: Bool { remote.loadingHealth || remote.uploadingHealth }

    var body: some View {
        TrainingHeader(title: "Health", subtitle: remote.settings.demo ? "Example readings from the past week" : remote.onPhone ? "Kept on this device" : "Your Open Manager summary",
                       loading: busy) { Task { await remote.refreshHealth() } }
            .task { await remote.refreshHealth() }
        ManagerMessage(message: remote.healthNote)
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18)) : AnyLayout(VStackLayout(spacing: 14))
        layout {
            VStack(spacing: 14) {
                if remote.health != nil { readiness }
                if wide { sync }
            }
            VStack(spacing: 14) {
                if !metrics.isEmpty { metricCards }
                if !wide { sync }
            }
        }
        .alert(remote.onPhone ? "Read Apple Health?" : "Share with Open Manager?", isPresented: $confirmSync) {
            Button("Cancel", role: .cancel) {}
            Button(remote.onPhone ? "Read" : "Read and send") {
                let id = syncSession
                Task { await remote.syncHealth(to: id) }
            }
        } message: {
            Text(remote.onPhone ? "The last 30 days of allowed Health data are kept in Open GM on this device." : "Send the last 30 days of allowed Health data to \(remote.managerBase ?? "your selected manager")? This server will store the imported data.")
        }
    }

    private var readiness: some View {
        let ready = remote.health?["readiness"] as? [String: Any] ?? [:]
        let score = (ready["score"] as? NSNumber)?.doubleValue
        let color = (score ?? 0) >= 75 ? GMTheme.green : (score ?? 0) >= 50 ? GMTheme.sky : GMTheme.amber
        return GMCard {
            SectionTitle("Readiness", "heart.fill", color: Color(red: 1, green: 0.45, blue: 0.53))
            if let score, score.isFinite {
                let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 18))
                layout {
                    ZStack {
                        Circle().stroke(GMTheme.surfaceAlt, lineWidth: 10)
                        Circle().trim(from: 0, to: min(1, max(0, score / 100))).stroke(color, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text(number(score) ?? "—").font(.system(size: 36, weight: .bold, design: .rounded)).foregroundStyle(color)
                            .accessibilityIdentifier("readinessScore")
                    }.frame(width: 104, height: 104).padding(7)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ready["label"] as? String ?? "Readiness").font(.title2.bold())
                        Text("Estimate out of 100").font(.footnote).foregroundStyle(GMTheme.textMuted)
                    }
                }
            } else { Text("Not enough data yet").font(.headline) }
            ForEach(ready["reasons"] as? [String] ?? [], id: \.self) { reason in
                Text(reason).font(.subheadline).foregroundStyle(GMTheme.textMuted)
            }
            Text("Use how you feel to guide training. This score is not a medical assessment.")
                .font(.caption).foregroundStyle(GMTheme.textMuted)
        }
    }

    private var metricCards: some View {
        let labels = ["hrv": "Heart rate variability", "resting_hr": "Resting heart rate", "sleep_hours": "Sleep",
                      "body_weight": "Weight", "body_fat": "Body fat", "vo2max": "VO₂ max"]
        return GMCard {
            SectionTitle("Latest readings", "chart.xyaxis.line", color: GMTheme.sky)
            ForEach(metrics.keys.sorted(), id: \.self) { key in
                let data = metrics[key] ?? [:]
                let values = (series[key] ?? []).compactMap { ($0.last as? NSNumber)?.doubleValue }.filter(\.isFinite)
                let unit = data["unit"] as? String ?? ""
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(labels[key] ?? pretty(key)).font(.subheadline).foregroundStyle(GMTheme.textMuted)
                        Text((number(data["value"]) ?? "—") + (key == "steps" ? "" : " \(unit)"))
                            .font(.title3.bold().monospacedDigit())
                        if let date = data["recorded_at"] as? String { Text(String(date.prefix(10))).font(.caption).foregroundStyle(GMTheme.textMuted) }
                    }
                    Spacer()
                    if values.count > 1 && !size.isAccessibilitySize {
                        Sparkline(values: Array(values.suffix(30))).frame(width: wide ? 130 : 95, height: 40).accessibilityHidden(true)
                    }
                }.accessibilityElement(children: .combine)
                if key != metrics.keys.sorted().last { Divider() }
            }
        }
    }

    private var sync: some View {
        GMCard {
            SectionTitle("Apple Health", "heart.text.square.fill", color: GMTheme.sky)
            if remote.settings.demo {
                Text("No Health data is read or sent in Demo Mode. Connect Open Manager to choose what to import.")
                    .font(.subheadline).foregroundStyle(GMTheme.textMuted)
            } else {
                Text("Read workouts, sleep, steps, distance, active calories, heart and body measurements from the last 30 days. Only data you allow is \(remote.onPhone ? "read, and it stays on this device" : "sent to your Open Manager"). Nothing is written to Apple Health.")
                    .font(.footnote).foregroundStyle(GMTheme.textMuted)
                if !remote.onPhone { Text(remote.managerBase ?? "").font(.footnote.monospaced()).textSelection(.enabled) }
                BigBtn(remote.uploadingHealth ? "Syncing…" : "Sync from Apple Health", GMTheme.sky, icon: "arrow.triangle.2.circlepath") {
                    syncSession = remote.sessionID
                    confirmSync = true
                }.disabled(busy).accessibilityIdentifier("syncHealth")
            }
            Link("Privacy policy", destination: privacyPolicy).font(.footnote.bold()).foregroundStyle(GMTheme.sky)
        }
    }
}

private struct Sparkline: View {
    let values: [Double]
    var body: some View {
        Canvas { context, size in
            guard let low = values.min(), let high = values.max(), values.count > 1 else { return }
            var path = Path()
            for (index, value) in values.enumerated() {
                let x = 4 + (size.width - 8) * CGFloat(index) / CGFloat(values.count - 1)
                let y = high == low ? size.height / 2 : 4 + (size.height - 8) * (high - value) / (high - low)
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(GMTheme.sky), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            if let last = path.currentPoint {
                context.fill(Path(ellipseIn: CGRect(x: last.x - 3.5, y: last.y - 3.5, width: 7, height: 7)), with: .color(GMTheme.sky))
            }
        }
    }
}
