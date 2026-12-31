import SwiftUI
import UniformTypeIdentifiers

/// The training month: what is planned, what was done, and workouts to drag onto a day.
struct CalendarSection: View {
    @Environment(\.gmPalette) private var palette
    @Environment(\.gmCompact) private var compact
    @ObservedObject var hub: HubModel
    let open: (String) -> Void
    @AppStorage("opengm.weekStartsOn") private var weekStart = Calendar.current.firstWeekday == 1 ? 1 : 2   // 1 is Sunday, 2 is Monday
    @State private var month = J.iso(Date()).prefix(7).description
    @State private var picked = J.iso(Date())
    @State private var target = ""
    @State private var sets: [String: String] = [:]

    private var today: String { J.iso(Date()) }
    private var path: String { "calendar?month=\(month)" }
    private var workouts: [J] { hub["workouts"]["workouts"].list }

    private func reload() async {
        await hub.attempt {
            try await hub.refreshAccount()
            if hub.connected { try await hub.load(path, "workouts") }
            else { try await hub.load(path) }
        }
    }

    private func select(_ day: String) async {
        let targetMonth = String(day.prefix(7))
        picked = day
        if targetMonth == month { await reload() }
        else { month = targetMonth }  // the month task fetches it
    }

    /// The days to show, with nil for the empty places before the first.
    private var days: [String?] {
        guard let first = J.date(month + "-01"), let count = Calendar(identifier: .gregorian).range(of: .day, in: .month, for: first)?.count else { return [] }
        let lead = (Calendar(identifier: .gregorian).component(.weekday, from: first) - weekStart + 7) % 7
        return Array(repeating: nil, count: lead) + (1...count).map { "\(month)-" + String(format: "%02d", $0) }
    }

    private func turn(_ by: Int) {
        guard let d = J.date(month + "-01"), let next = Calendar(identifier: .gregorian).date(byAdding: .month, value: by, to: d) else { return }
        month = String(J.iso(next).prefix(7))
        picked = today.hasPrefix(month) ? today : month + "-01"
    }

    // MARK: Changing the plan

    private func schedule(_ code: String, _ day: String, _ on: Bool = true, from: String? = nil) async throws {
        var change: [String: Any] = ["date": day, "code": code, "scheduled": on]
        if let from, from >= today { change["from_date"] = from }
        let answer = try await hub.api("calendar", "POST", change)
        guard answer["saved"].bool else { throw HubError(errorDescription: "Speediance did not confirm the calendar change. Refresh before trying again.") }
    }

    /// What was dragged: "new|code|" from the list, or "move|code|day" from another day.
    private func drop(_ text: String, on day: String) -> Bool {
        let p = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 3, ["new", "move"].contains(p[0]), !p[1].isEmpty else { return false }
        guard day >= today else { hub.say("Pick today or a later day.", bad: true); return false }
        guard hub.connected, J.date(day) != nil else { return false }
        if p[0] == "new" {
            guard workouts.contains(where: { $0["code"].text == p[1] }) else { return false }
            add(p[1], day)
        } else if p[2] != day {
            let planned = hub[path]["days"][p[2]]["planned"].list
            guard planned.contains(where: { $0["yours"].bool && $0["code"].text == p[1] && $0["status"].text != "done" }) else { return false }
            move(p[1], from: p[2], to: day)
        }
        return true
    }

    private func add(_ code: String, _ day: String) {
        hub.run { try await schedule(code, day); hub.say("Added to \(J(day).day)."); await select(day) }
    }

    private func move(_ code: String, from: String, to: String) {
        hub.run {
            // Open Manager checks both dates before removing an existing booking.
            do { try await schedule(code, to, from: from) }
            catch { await reload(); throw error }
            hub.say(from < today ? "Added to \(J(to).day)." : "Moved to \(J(to).day).")
            await select(to)
        }
    }

    private func remove(_ p: J, _ day: String) {
        hub.ask("Take \(p["title"].text) off \(J(day).day)?", "Take it off") { try await schedule(p["code"].text, day, false); hub.say("Taken off the calendar."); await reload() }
    }

    // MARK: Page

    var body: some View {
        let data = hub[path], all = data["days"].dict
        Page {
            Columns {
                MacCard {
                    HStack(spacing: 8) {
                        if let first = J.date(month + "-01") {
                            ViewThatFits(in: .horizontal) {
                                Text(first.formatted(.dateTime.month(.wide).year())).gmHeading(18).fixedSize()
                                Text(first.formatted(.dateTime.month(.abbreviated).year())).gmHeading(16).fixedSize()
                            }
                        }
                        Spacer()
                        if !compact { Choice(label: "First day of the week", selection: $weekStart, options: [(2, "Starts Monday"), (1, "Starts Sunday")]) }
                        Button("Today") { month = String(today.prefix(7)); picked = today }.buttonStyle(.gm)
                        Button { turn(-1) } label: { Image(systemName: "chevron.left") }.buttonStyle(.gm).accessibilityLabel("Previous month").help("Previous month")
                        Button { turn(1) } label: { Image(systemName: "chevron.right") }.buttonStyle(.gm).accessibilityLabel("Next month").help("Next month")
                    }
                    let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(0..<7, id: \.self) { i in
                            Text(Calendar.current.shortStandaloneWeekdaySymbols[(weekStart - 1 + i) % 7]).font(.caption.weight(.medium)).foregroundStyle(MacTheme.muted).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 7)
                        }
                        ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                            if let day { cell(day, all[day] ?? J()) } else { Color.clear.frame(height: compact ? 54 : 92) }
                        }
                    }
                    Empty(summary(all))
                    if compact { Choice(label: "First day of the week", selection: $weekStart, options: [(2, "Starts Monday"), (1, "Starts Sunday")]).controlSize(.small) }
                }
                VStack(spacing: 16) {
                    detail(all[picked] ?? J(), unit: data["unit"].text)
                    MacCard(title: "Your workouts", subtitle: workouts.isEmpty ? nil : compact ? "Tap one to see its exercises. To plan it, pick a day above, then Add a workout." : "Click to see exercises or drag onto a day.") {
                        if workouts.isEmpty { Empty(hub["account"]["connected"].bool || !hub.loaded("account") ? "No workouts yet." : "Sign in to Speediance to see your workouts and plan them.") }
                        if hub.loaded("account"), !hub["account"]["connected"].bool { SignInButton(hub: hub) }
                        ForEach(workouts, id: \.["code"].text) { w in
                            WorkoutPreviewLink(hub: hub, code: w["code"].text, name: w["name"].text) {
                                HStack(spacing: 8) {
                                    if !compact { Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(MacTheme.muted) }
                                    Text(w["name"].text).font(.callout.weight(.medium)).lineLimit(1)
                                    Spacer(minLength: 0)
                                    Text("\(w["minutes"].count) min").font(.caption).foregroundStyle(MacTheme.muted)
                                }
                            }
                            .padding(.horizontal, 10).frame(height: compact ? 44 : 32).background(palette.cardSurfaceAlt, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle()).draggable("new|\(w["code"].text)|")
                        }
                        Button("Edit workouts") { open("workouts") }.buttonStyle(.gm)
                    }
                }.columnWidth(290)
            }
        }
        .task(id: month) { await reload() }
        .task(id: "\(picked) \(hub.loaded(path))") { await loadSets(all[picked]?["done"].list ?? []) }
    }

    private struct Line { var title: String, icon: String, word: String, color: Color, drag: String? = nil }
    private func line(_ p: J, _ day: String) -> Line {
        let m = Self.mark(p), mine = p["yours"].bool && p["code"].exists
        return Line(title: p["title"].text, icon: m.icon, word: m.word.lowercased(), color: m.color, drag: mine ? "move|\(p["code"].text)|\(day)" : nil)
    }

    private func cell(_ day: String, _ d: J) -> some View {
        let isToday = day == today, isPicked = day == picked, plans = d["planned"].list, done = d["done"].list
        // A plan that was done shows once, as done.
        let open = plans.filter { $0["status"].text != "done" }
        let rows: [Line] = done.map { Line(title: $0["title"].text, icon: "checkmark", word: "done", color: MacTheme.green) } + open.map { line($0, day) }
        let spoken = rows.isEmpty ? ", nothing" : rows.map { ", \($0.title) \($0.word)" }.joined()
        return VStack(alignment: .leading, spacing: 3) {
            Text(String(Int(day.suffix(2)) ?? 0)).font(.caption.weight(isToday ? .bold : .medium).monospacedDigit()).foregroundStyle(isToday ? MacTheme.ink : MacTheme.muted)
                .frame(minWidth: 18, minHeight: 18).background(isToday ? palette.accent : .clear, in: RoundedRectangle(cornerRadius: 5))
            if compact, !rows.isEmpty {
                HStack(spacing: 2) {
                    ForEach(Array(rows.prefix(rows.count > 3 ? 2 : 3).enumerated()), id: \.offset) { _, r in Image(systemName: r.icon).font(.system(size: 9, weight: .bold)).foregroundStyle(r.color) }
                    if rows.count > 3 { Text("+").font(.caption2).foregroundStyle(MacTheme.muted) }
                }.frame(maxWidth: .infinity)
            }
            if !compact { ForEach(Array(rows.prefix(rows.count > 3 ? 2 : 3).enumerated()), id: \.offset) { _, r in
                let line = HStack(spacing: 2) {
                    Image(systemName: r.icon).font(.system(size: 8, weight: .bold)).foregroundStyle(r.color)
                    Text(r.title).font(.system(size: 11)).lineLimit(rows.count == 1 ? 3 : 1)
                        .minimumScaleFactor(0.9).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.horizontal, 2).padding(.vertical, 2).frame(minHeight: 18)
                    .background(palette.cardSurfaceAlt, in: RoundedRectangle(cornerRadius: 4)).help(r.title)
                if let drag = r.drag { line.draggable(drag) } else { line }
            } }
            if !compact, rows.count > 3 { Text("\(rows.count - 2) more").font(.system(size: 10)).foregroundStyle(MacTheme.muted).padding(.leading, 5) }
            Spacer(minLength: 0)
        }
        .padding(5).frame(maxWidth: .infinity, minHeight: compact ? 54 : 92, maxHeight: compact ? 54 : 92, alignment: .topLeading)
        .background(target == day ? palette.accent.opacity(0.22) : palette.detailBackground.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isPicked || target == day ? palette.accent : palette.cardBorder.opacity(0.6), lineWidth: isPicked ? 1.5 : 1))
        .contentShape(Rectangle()).onTapGesture { picked = day }
        .dropDestination(for: String.self) { items, _ in drop(items.first ?? "", on: day) } isTargeted: { on in if on { target = day } else if target == day { target = "" } }
        .accessibilityElement(children: .ignore).accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton).accessibilityAction { picked = day }
        .accessibilityLabel(J(day).day + spoken)
    }

    static func mark(_ p: J) -> (icon: String, word: String, color: Color) {
        switch p["status"].text {
        case "done": ("checkmark", "Done", MacTheme.green)
        case "different": ("arrow.left.arrow.right", "You did something else", MacTheme.amber)
        case "missed": ("xmark", "Missed", MacTheme.red)
        default: ("circle", p["yours"].bool ? "Planned" : "Planned by a Speediance program", MacTheme.muted)
        }
    }

    private func detail(_ d: J, unit: String) -> some View {
        MacCard(title: J.date(picked)?.formatted(.dateTime.weekday(.wide).month(.wide).day()) ?? picked) {
            let plans = d["planned"].list, done = d["done"].list
            if plans.isEmpty, done.isEmpty { Empty(picked < today ? "Nothing planned or done." : "Nothing planned yet.") }
            ForEach(Array(plans.enumerated()), id: \.offset) { _, p in
                let m = Self.mark(p), code = p["code"].text, yours = p["yours"].bool && !code.isEmpty
                VStack(alignment: .leading, spacing: 8) {
                    let title = Text(p["title"].text).font(.callout.weight(.semibold))
                    if yours || (!code.isEmpty && workouts.contains { $0["code"].text == code }) {
                        WorkoutPreviewLink(hub: hub, code: code, name: p["title"].text) { title }
                    } else { title }
                    Label(m.word, systemImage: m.icon).font(.caption).foregroundStyle(m.color == MacTheme.muted ? MacTheme.muted : m.color)
                    if yours, picked >= today, p["status"].text != "done" {
                        HStack(spacing: 6) {
                            Menu("Move to") { ForEach(1..<8, id: \.self) { n in moveItem(code, n) } }.menuStyle(.button).buttonStyle(.gm).menuIndicator(.hidden).fixedSize()
                            Button("Take off") { remove(p, picked) }.buttonStyle(.gm)
                        }.controlSize(.small)
                    } else if yours, p["status"].text == "missed" { Button("Do it today") { add(code, today) }.buttonStyle(.gm).controlSize(.small) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(palette.cardSurfaceAlt.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            }
            ForEach(Array(done.enumerated()), id: \.offset) { _, x in
                VStack(alignment: .leading, spacing: 4) {
                    Label(x["title"].text, systemImage: "checkmark").font(.callout.weight(.semibold)).foregroundStyle(MacTheme.green)
                    let facts = [x["duration_min"].number > 0 ? x["duration_min"].count + " min" : "", x["volume"].number > 0 ? x["volume"].count + " " + unit : "", x["calories"].number > 0 ? x["calories"].count + " kcal" : ""].filter { !$0.isEmpty }
                    if !facts.isEmpty { Text(facts.joined(separator: ", ")).font(.caption).foregroundStyle(MacTheme.muted) }
                    if let text = sets[x["id"].text], !text.isEmpty { Text(text).font(.caption).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(palette.cardSurfaceAlt.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            }
            if picked >= today, !workouts.isEmpty {
                Menu("Add a workout") { ForEach(workouts, id: \.["code"].text) { w in Button(w["name"].text) { add(w["code"].text, picked) } } }
                    .menuStyle(.button).buttonStyle(.gm(.primary)).menuIndicator(.hidden).fixedSize()
            }
        }
    }

    private func moveItem(_ code: String, _ n: Int) -> some View {
        let from = picked, d = Calendar(identifier: .gregorian).date(byAdding: .day, value: n, to: J.date(from) ?? Date()) ?? Date()
        return Button(d.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) { move(code, from: from, to: J.iso(d)) }
    }

    private func loadSets(_ done: [J]) async {
        for x in done where x["source"].text == "speediance" && sets[x["id"].text] == nil {
            guard let s = try? await hub.api("history/sessions/" + HubModel.escape(x["id"].text)) else { continue }
            sets[x["id"].text] = s["exercises"].list.map { "\($0["name"].text): \(setText($0["sets"].list))" }.joined(separator: "\n")
        }
    }

    private func summary(_ all: [String: J]) -> String {
        let plans = all.values.flatMap { $0["planned"].list }, done = all.values.reduce(0) { $0 + $1["done"].list.count }
        let n = { (s: String) in plans.filter { $0["status"].text == s }.count }
        return ["\(done) completed this month."] .joined() + [(n("done"), "done as planned"), (n("different"), "swapped for something else"), (n("missed"), "missed"), (n("planned"), "still ahead")]
            .filter { $0.0 > 0 }.map { " \($0.0) \($0.1)." }.joined()
    }
}

/// Finished sets in one line, as "10 × 40, 8 × 42.5, L 12 in 20 s".
func setText(_ sets: [J]) -> String {
    sets.map { s in
        let side = s["side"].text.isEmpty ? "" : s["side"].text + " ", reps = s["reps"].int, sec = s["seconds"].number
        return side + (reps > 0 && sec > 0 ? "\(reps) in \(s["seconds"].short) s" : reps > 0 ? "\(reps) × \(s["weight"].short)" : "\(s["seconds"].short) s")
    }.joined(separator: ", ")
}
