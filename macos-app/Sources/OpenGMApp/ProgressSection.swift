import Charts
import SwiftUI

/// Finished training: weekly totals, training days, records and every session set by set.
struct ProgressSection: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var hub: HubModel
    @AppStorage("opengm.progressWeeks") private var weeks = 12
    @State private var measure = "volume"
    @State private var table = false
    @State private var hoveredWeek: Date?
    @State private var search = ""
    @State private var exercise = ""
    @State private var exMeasure = "top_weight"
    @State private var hoveredSession: Date?
    @State private var shown = 10
    @State private var opened: Set<String> = []
    @State private var details: [String: J] = [:]

    private static let names = ["volume": "Volume", "minutes": "Time", "calories": "Calories", "sessions": "Sessions", "top_weight": "Top weight", "one_rep_max": "Estimated one-rep max"]
    private static let ranges = [(8, "8 weeks"), (12, "12 weeks"), (26, "6 months"), (52, "1 year")]

    private var path: String { "history/analytics?weeks=\(weeks)" }
    private var data: J { hub[path] }
    private var unit: String { data["unit"].text }
    private var exPath: String { "history/exercises/" + HubModel.escape(exercise) }
    private var connected: Bool { hub["account"]["connected"].bool }

    private func say(_ n: Double, _ k: String) -> String {
        let x = n.formatted(.number.precision(.fractionLength(0...1)))
        return switch k { case "sessions": n == 1 ? "1 session" : x + " sessions"; case "minutes": x + " min"; case "calories": x + " kcal"; default: x + " " + unit }
    }

    private func load() async throws {
        try await hub.load(path, "history/sessions", "account")
        if exercise.isEmpty { exercise = data["records"][0]["exercise_id"].text }
        if !exercise.isEmpty { try await hub.load(exPath) }
    }

    var body: some View {
        Page {
            Columns(spacing: 10, align: .center) {
                Text("Progress").gmHeading(18)
                Text(hub.syncNote.isEmpty ? (hub.syncing ? "Checking for new sessions." : data["synced_to"].exists ? "Up to date through \(data["synced_to"].day)." : "") : hub.syncNote).font(.callout).foregroundStyle(MacTheme.muted)
                Spacer()
                Choice(label: "Period", selection: $weeks, options: Self.ranges)
                if connected { Button("Sync from Speediance") { hub.run { try await hub.syncHistory(again: true, then: load) } }.buttonStyle(.gm(.primary)).disabled(hub.syncing) }
                else if hub.loaded("account") { SignInButton(hub: hub) }
            }
            tiles
            weekly
            CardRow {
                MacCard(title: "Training days, last 12 months") { HeatMap(data: data["heatmap"]) }
                MacCard(title: "Sets per muscle, " + (Self.ranges.first { $0.0 == weeks }?.1 ?? "")) {
                    let rows = data["muscles"].dict.map { ($0.key, $0.value.number) }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }
                    if rows.isEmpty { Empty("No sets in this period yet.") } else { RankedBars(rows: rows, unit: "sets") }
                }.columnWidth(320)
            }
            Columns { records.columnWidth(340); oneExercise }
            sessions
        }
        .task(id: weeks) { await hub.attempt { try await load(); if connected { try await hub.syncHistory(again: false, then: load) } } }
    }

    // MARK: Totals

    /// Compares full weeks only, so the current week does not look like a drop.
    private var tiles: some View {
        let full = data["weeks"].list.dropLast(), now = full.suffix(4), before = full.dropLast(4).suffix(4)
        return MacCard(title: "Last 4 full weeks") {
            FigureRow {
                ForEach(["sessions", "minutes", "volume", "calories"], id: \.self) { k in
                    let a = now.reduce(0) { $0 + $1[k].number }, b = before.reduce(0) { $0 + $1[k].number }, pct = b > 0 ? Int(((a - b) / b * 100).rounded()) : nil
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Int(a.rounded()).formatted()).font(.system(size: 24, weight: .bold).width(.expanded).monospacedDigit())
                        Text(k == "volume" ? "Volume (\(unit.isEmpty ? "kg" : unit))" : k == "minutes" ? "Minutes" : Self.names[k] ?? "").font(.callout).foregroundStyle(MacTheme.muted)
                        Text(pct == nil ? "Nothing earlier to compare" : pct == 0 ? "Same as the 4 weeks before" : "\(pct! > 0 ? "Up" : "Down") \(abs(pct!))% on the 4 weeks before").font(.caption).foregroundStyle(MacTheme.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var weekly: some View {
        let rows = data["weeks"].list.compactMap { w in J.date(w["week"].text).map { (day: $0, w: w) } }
        let near = hoveredWeek.flatMap { h in rows.min { abs($0.day.timeIntervalSince(h)) < abs($1.day.timeIntervalSince(h)) } }
        return MacCard {
            Columns(spacing: 8, align: .center) {
                Text("\(Self.names[measure] ?? "") per week").gmHeading()
                Spacer()
                Button(table ? "Show the chart" : "Show as a table") { table.toggle() }.buttonStyle(.gm).controlSize(.small)
                GMSegment(selection: $measure, options: [("volume", "Volume"), ("minutes", "Time"), ("calories", "Calories"), ("sessions", "Sessions")]).columnWidth(330)
            }
            if !rows.contains(where: { $0.w["sessions"].int > 0 }) { Empty(hub.loaded(path) ? "No training in this period yet." : "Loading your history.") }
            else if table {
                SetTable(heads: ["Week of", "Sessions", "Minutes", "Calories", "Volume (\(unit))"], rows: rows.reversed().map { r in [r.w["week"].day] + ["sessions", "minutes", "calories", "volume"].map { r.w[$0].count } })
            } else {
                Chart {
                    ForEach(rows, id: \.day) { r in
                        // Placed by number of days, so a bar is centered on its week whatever day your calendar starts on.
                        BarMark(x: .value("Week", r.day), y: .value(Self.names[measure] ?? "", r.w[measure].number), width: .fixed(weeks > 26 ? 9 : weeks > 12 ? 18 : 28))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)).foregroundStyle(palette.accent.opacity(near == nil || near?.day == r.day ? 1 : 0.45))
                    }
                    if let near {
                        RuleMark(x: .value("Week", near.day)).foregroundStyle(.clear).annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) { tip("\(say(near.w[measure].number, measure)), week of \(near.w["week"].day)") }
                    }
                }
                .chartXScale(domain: (rows.first?.day ?? Date()).addingTimeInterval(-4 * 86400)...(rows.last?.day ?? Date()).addingTimeInterval(4 * 86400))
                .chartXAxis { AxisMarks(values: rows.map(\.day).enumerated().filter { ($0.offset - rows.count + 1) % max(1, rows.count / 6) == 0 }.map(\.element)) { AxisValueLabel(format: .dateTime.month(.abbreviated).day(), anchor: .top) } }
                .chartXSelection(value: $hoveredWeek).frame(height: 190).padding(.top, 18)
                .accessibilityLabel("\(Self.names[measure] ?? "") per week").accessibilityHint("Show it as a table to read each week.")
            }
        }
    }

    private func tip(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).lineLimit(2).frame(maxWidth: 320).fixedSize().padding(6).background(palette.cardSurfaceAlt, in: RoundedRectangle(cornerRadius: 5))
    }

    // MARK: Records

    private var records: some View {
        let all = data["records"].list, rows = all.filter { search.isEmpty || $0["name"].text.localizedCaseInsensitiveContains(search) }
        return MacCard(title: "Personal records", subtitle: "Pick an exercise to see every session of it.") {
            TextField("Search exercises", text: $search).gmField()
            if rows.isEmpty { Empty(all.isEmpty ? "Records appear after your first sync." : "No exercise matches.") }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rows, id: \.["exercise_id"].text) { r in
                        let id = r["exercise_id"].text
                        Button { exercise = id; hub.run { try await hub.load(exPath) } } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r["name"].text).font(.callout.weight(.medium)).lineLimit(1)
                                    Text([r["muscle"].text, r["weight_date"].text.isEmpty ? "" : r["weight_date"].day].filter { !$0.isEmpty }.joined(separator: ", ")).font(.caption).foregroundStyle(MacTheme.muted)
                                }
                                Spacer(minLength: 0)
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(r["weight"].number > 0 ? "\(r["weight"].short) \(unit) × \(r["weight_reps"].int)" : "Timed").font(.callout.monospacedDigit())
                                    if r["one_rep_max"].number > 0 { Text("est. max \(r["one_rep_max"].short)").font(.caption).foregroundStyle(MacTheme.muted) }
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6).background(id == exercise ? palette.cardSurfaceAlt : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(id == exercise ? .isSelected : [])
                    }
                }
            }.frame(height: rows.isEmpty ? 0 : 400)
        }
    }

    private var oneExercise: some View {
        let one = exercise.isEmpty ? J() : hub[exPath], all = one["sessions"].list
        let points = all.enumerated().compactMap { i, s in J.date(s["date"].text).map { (id: i, day: $0, s: s) } }
        let near = hoveredSession.flatMap { h in points.min { abs($0.day.timeIntervalSince(h)) < abs($1.day.timeIntervalSince(h)) } }
        return MacCard {
            Columns(spacing: 8, align: .center) {
                Text(one["name"].exists ? one["name"].text : "Exercise").gmHeading().lineLimit(1)
                Spacer()
                GMSegment(selection: $exMeasure, options: [("top_weight", "Top weight"), ("one_rep_max", "Est. max"), ("volume", "Volume")]).columnWidth(310)
            }
            if points.isEmpty { Empty(exercise.isEmpty ? "Pick an exercise from the records." : "Loading.") } else {
                Chart {
                    ForEach(points, id: \.id) { LineMark(x: .value("Date", $0.day), y: .value(Self.names[exMeasure] ?? "", $0.s[exMeasure].number)).foregroundStyle(palette.accent).lineStyle(.init(lineWidth: 2, lineCap: .round, lineJoin: .round)) }
                    if points.count == 1 { PointMark(x: .value("Date", points[0].day), y: .value("Value", points[0].s[exMeasure].number)).foregroundStyle(palette.accent) }
                    if let near {
                        RuleMark(x: .value("Date", near.day)).foregroundStyle(MacTheme.muted.opacity(0.5)).annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) { tip("\(say(near.s[exMeasure].number, exMeasure)), \(near.s["date"].day)") }
                        PointMark(x: .value("Date", near.day), y: .value("Value", near.s[exMeasure].number)).foregroundStyle(palette.accent)
                    }
                }
                .chartYScale(domain: .automatic(includesZero: exMeasure == "volume")).chartXSelection(value: $hoveredSession).frame(height: 210).padding(.top, 18)
                .accessibilityLabel("\(Self.names[exMeasure] ?? "") over time").accessibilityHint("Every session is in the table below.")
                ScrollView {
                    SetTable(heads: ["Date", "Workout", "Sets", "Top", "Est. max", "Volume"], rows: all.reversed().map { [$0["date"].day, $0["title"].text, setText($0["sets"].list), $0["top_weight"].short, $0["one_rep_max"].short, $0["volume"].count] }, wide: 2)
                }.frame(height: 220)
            }
        }
    }

    // MARK: Sessions

    private var sessions: some View {
        let all = hub["history/sessions"]["sessions"].list
        return MacCard(title: "Sessions, set by set") {
            if all.isEmpty { Empty(connected ? "No sessions yet. Sync from Speediance to bring them in." : "Sign in to Speediance to bring in your finished sessions.") }
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(all.prefix(shown), id: \.["id"].text) { s in
                    let id = s["id"].text, open = opened.contains(id)
                    VStack(alignment: .leading, spacing: 10) {
                        Button { toggle(s, id) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(MacTheme.muted).rotationEffect(.degrees(open ? 90 : 0))
                                Columns(spacing: 3, align: .center) {
                                    Text(s["title"].text).font(.callout.weight(.semibold))
                                    Spacer(minLength: 0)
                                    Text(facts(s)).font(.callout).foregroundStyle(MacTheme.muted)
                                }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityHint(open ? "Folds the sets" : "Shows the sets")
                        if open {
                            if s["source"].text != "speediance" { Empty("This activity has no sets.") }
                            else if let d = details[id] { SetTable(heads: ["Exercise", "Set", "Reps", "Target", "Weight (\(unit))"], rows: Self.rows(d), wide: 0) }
                            else { ProgressView().controlSize(.small) }
                        }
                    }.padding(10).background(open ? palette.cardSurfaceAlt.opacity(0.55) : .clear, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if all.count > shown { Button("Show more") { shown += 20 }.buttonStyle(.gm) }
        }
    }

    private func toggle(_ s: J, _ id: String) {
        if opened.contains(id) { opened.remove(id); return }
        opened.insert(id)
        guard s["source"].text == "speediance", details[id] == nil else { return }
        hub.run { do { details[id] = try await hub.api("history/sessions/" + HubModel.escape(id)) } catch { opened.remove(id); throw error } }
    }

    private func facts(_ s: J) -> String {
        [s["activity_date"].day, s["duration_min"].number > 0 ? s["duration_min"].count + " min" : "", s["volume"].number > 0 ? s["volume"].count + " " + unit : "",
         s["distance_m"].number > 0 ? (s["distance_m"].number / 1000).formatted(.number.precision(.fractionLength(1))) + " km" : "", s["calories"].number > 0 ? s["calories"].count + " kcal" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private static func rows(_ d: J) -> [[String]] {
        d["exercises"].list.flatMap { e in
            e["sets"].list.enumerated().map { i, s in
                let reps = s["reps"].int, sec = s["seconds"].number, target = s["target"].number
                return [i == 0 ? e["name"].text : "", "\(i + 1) \(s["side"].text)", reps > 0 && sec > 0 ? "\(reps) in \(s["seconds"].short) s" : reps > 0 ? "\(reps)" : "\(s["seconds"].short) s",
                        target > 0 ? s["target"].short + (sec > 0 ? " s" : "") : "None", s["weight"].number > 0 ? s["weight"].short : "None"]
            }
        }
    }
}

/// A plain table. The wide column takes the spare room and may wrap.
struct SetTable: View {
    @Environment(\.gmPalette) private var palette
    @Environment(\.gmCompact) private var compact
    let heads: [String]
    let rows: [[String]]
    var wide = -1
    var body: some View {
        if compact { ScrollView(.horizontal) { table } } else { table }
    }
    private var table: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 7) {
            GridRow { ForEach(heads.indices, id: \.self) { i in cell(heads[i], i).font(.caption.weight(.medium)).foregroundStyle(MacTheme.muted) } }
            Divider().overlay(palette.cardBorder)
            ForEach(rows.indices, id: \.self) { r in GridRow { ForEach(rows[r].indices, id: \.self) { i in cell(rows[r][i], i).font(.callout.monospacedDigit()) } } }
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }
    @ViewBuilder private func cell(_ s: String, _ i: Int) -> some View {
        if compact {
            // Wider than the phone, so it scrolls sideways; long text wraps inside its own column.
            if s.count > 22 { Text(s).fixedSize(horizontal: false, vertical: true).frame(width: 170, alignment: .leading) } else { Text(s).lineLimit(1).fixedSize() }
        } else if wide == -1 || i == wide { Text(s).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) } else { Text(s).lineLimit(1).fixedSize() }
    }
}

/// A year of days, a column per week. The more minutes trained, the stronger the color.
private struct HeatMap: View {
    @Environment(\.gmPalette) private var palette
    let data: J
    @State private var hovered: String?

    var body: some View {
        let days = data["days"].dict, first = J.date(data["start"].text), last = data["end"].text
        let minutes = { (d: J) in max(d["minutes"].number, d["sessions"].number) }
        let most = max(days.values.map(minutes).max() ?? 1, 1)
        if let first {
            // Seven square rows under a line of month names, as wide as the card.
            Color.clear.aspectRatio(53 / 7.0, contentMode: .fit).padding(.top, 16).overlay { GeometryReader { g in
                let step = g.size.width / 53
                Canvas { ctx, _ in
                    var named = ""
                    for w in 0..<53 {
                        for d in 0..<7 {
                            guard let day = Calendar.current.date(byAdding: .day, value: w * 7 + d, to: first) else { continue }
                            let key = J.iso(day)
                            if key > last { continue }
                            let x = days[key].map { minutes($0) / most } ?? 0, box = CGRect(x: CGFloat(w) * step, y: 16 + CGFloat(d) * step, width: step - 2, height: step - 2)
                            ctx.fill(Path(roundedRect: box, cornerRadius: 2), with: .color(x == 0 ? palette.cardSurfaceAlt : palette.accent.opacity(0.35 + 0.65 * (x * 4).rounded(.up) / 4 - 0.16)))
                            if hovered == key { ctx.stroke(Path(roundedRect: box, cornerRadius: 2), with: .color(.primary), lineWidth: 1.5) }
                            let month = day.formatted(.dateTime.month(.abbreviated))
                            if d == 0, month != named {
                                if w < 51, !(named.isEmpty && Calendar.current.component(.day, from: day) > 14) { ctx.draw(Text(month).font(.system(size: 10)).foregroundStyle(MacTheme.muted), at: CGPoint(x: box.minX, y: 0), anchor: .topLeading) }
                                named = month
                            }
                        }
                    }
                }
                .onContinuousHover { phase in
                    guard case .active(let p) = phase, p.y >= 16, let day = Calendar.current.date(byAdding: .day, value: Int(p.x / step) * 7 + min(6, Int((p.y - 16) / step)), to: first), J.iso(day) <= last else { hovered = nil; return }
                    hovered = J.iso(day)
                }
            } }
            .accessibilityElement().accessibilityLabel("\(days.count) training days in the last 12 months")
            Text(line(days)).font(.callout).foregroundStyle(MacTheme.muted)
        } else { Empty("Your training days appear here.") }
    }

    private func line(_ days: [String: J]) -> String {
        guard let hovered else { return "\(days.count) training days. A stronger color means more minutes." }
        guard let d = days[hovered] else { return "\(J(hovered).day): rest" }
        return "\(J(hovered).day): \(d["sessions"].int) session\(d["sessions"].int == 1 ? "" : "s"), \(d["minutes"].count) min"
    }
}
