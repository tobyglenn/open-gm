import SwiftUI

// MARK: - A workout being edited

struct WorkoutSet: Identifiable, Equatable {
    var id = UUID()
    var reps: Int
    var weight: Double
    var rest: Int
    var mode = 1
    var unit = "reps"

    init(reps: Int, weight: Double, rest: Int) { self.reps = reps; self.weight = weight; self.rest = rest }
    init(_ j: J) throws {
        func value(_ key: String, default fallback: Double? = nil) -> Double? {
            guard j[key].exists, !j[key].text.isEmpty else { return fallback }
            return Double(j[key].text.replacingOccurrences(of: ",", with: "."))
        }
        guard let r = value("reps"), (1...9999).contains(r), r == r.rounded(),
              let w = value("weight", default: 0), (0...250).contains(w),
              let pause = value("rest", default: 60), (0...600).contains(pause), pause == pause.rounded(),
              let m = value("mode", default: 1), (1...3).contains(m), m == m.rounded() else {
            throw HubError(errorDescription: "A set has an invalid target, weight, rest time or resistance mode.")
        }
        reps = Int(r); weight = w; rest = Int(pause); mode = Int(m)
        unit = j["unit"].text == "sec" ? "sec" : "reps"
    }
    var copy: WorkoutSet { var s = self; s.id = UUID(); return s }
    var body: [String: Any] { ["reps": reps, "weight": weight, "rest": rest, "mode": mode, "unit": unit] }
}

/// What a set may hold: the same limits as the web builder.
struct SetRules {
    var weight: ClosedRange<Double>, step: Double, reps: ClosedRange<Double>, rest: ClosedRange<Double>
    var start: (weight: Double, reps: Int, rest: Int)
}

struct WorkoutItem: Identifiable, Equatable {
    var id = UUID()
    let exerciseID: String
    let name: String
    let muscle: String
    let oneSide: Bool
    let unavailable: Bool
    let barbell: Bool
    let vita: Bool
    let goal: String      // reps, sec or kcal; empty when each set can choose
    let presets: [Int]
    let coaches: [Coach]
    let cable: Int?
    let met: Double
    var coach: Int?
    var preset = -1
    var sets: [WorkoutSet] = []

    struct Coach: Equatable { let id: Int, name: String }
    static let presetNames = [-1: "Your own weights", 0: "Rep maximum", 1: "Gain muscle", 3: "Stamina", 5: "Strength"]

    /// From what the server knows about an exercise.
    init(facts f: J) {
        unavailable = f["unavailable"].bool
        exerciseID = f["exercise_id"].text; name = f["name"].text; muscle = f["muscle"].text; oneSide = f["one_side_at_a_time"].bool
        barbell = f["barbell"].bool; vita = f["vita"].bool; goal = f["goal"].text
        presets = f["presets"].ints.filter { Self.presetNames[$0] != nil && $0 != -1 }
        coaches = f["coaches"].list.map { Coach(id: $0["id"].int, name: $0["name"].text) }
        cable = Int(f["cable_position"].text)
        met = f["met"].number > 0 ? f["met"].number : 5
        let preferred = f["preferred_variant_id"].int
        coach = coaches.first(where: { $0.id == preferred })?.id ?? coaches.first?.id
    }

    func rules(_ lbs: Bool) -> SetRules {
        let most: ClosedRange<Double>? = goal == "kcal" ? 1...9999 : goal == "sec" ? 1...3600 : nil
        var r: SetRules
        switch preset {
        case 0: r = SetRules(weight: 1...250, step: 1, reps: 1...99, rest: 0...300, start: (10, 10, 60))
        case 1: r = SetRules(weight: 9...13, step: 1, reps: 8...12, rest: 45...120, start: (13, 12, 60))
        case 3: r = SetRules(weight: 15...20, step: 1, reps: 13...20, rest: 30...180, start: (17, 15, 45))
        case 5: r = SetRules(weight: 4...9, step: 1, reps: 2...8, rest: 60...180, start: (7, 6, 90))
        default:
            let w: ClosedRange<Double> = lbs ? (oneSide ? 8...110 : 15...220) : oneSide ? 3.5...50 : barbell ? 7...100 : 3.5...100
            r = SetRules(weight: w, step: lbs ? 1 : 0.5, reps: 1...99, rest: 0...300, start: (min(max(10, w.lowerBound), w.upperBound), 10, 60))
        }
        if vita { r.weight = 1...10; r.step = 1; r.start.weight = 5 }
        if let most { r.reps = most; if preset == -1, goal == "sec" { r.start.reps = 30 } }
        return r
    }

    /// Three sets at the weight Speediance suggests.
    mutating func fillStart(_ lbs: Bool, suggested: Double) {
        let r = rules(lbs), w = suggested > 0 ? min(max((suggested / r.step).rounded() * r.step, r.weight.lowerBound), r.weight.upperBound) : r.start.weight
        sets = (0..<(oneSide ? 6 : 3)).map { _ in
            var set = WorkoutSet(reps: r.start.reps, weight: w, rest: r.start.rest)
            if goal == "sec" { set.unit = "sec" }
            return set
        }
    }

    func unit(_ s: WorkoutSet) -> String { goal.isEmpty ? s.unit : goal }
    var body: [String: Any] {
        var b: [String: Any] = ["exercise_id": exerciseID, "name": name, "preset_id": preset, "both_sides_listed": true, "sets": sets.map(\.body)]
        if let coach { b["variant_id"] = coach }
        return b
    }
}

struct WorkoutDraft: Equatable {
    let editingSession = UUID()
    var id: Int?
    var name = "Custom workout"
    var items: [WorkoutItem] = []
    var body: [String: Any] { ["name": name.trimmingCharacters(in: .whitespaces).isEmpty ? "Custom workout" : name, "exercises": items.map(\.body)] }

    var volume: Double { items.reduce(0) { t, x in t + (x.vita || x.preset != -1 ? 0 : x.sets.reduce(0) { $0 + (x.unit($1) == "reps" ? Double($1.reps) * $1.weight : 0) }) } }
    private func active(_ x: WorkoutItem) -> Double { x.sets.reduce(0) { $0 + (x.unit($1) == "sec" ? Double($1.reps) : x.unit($1) == "reps" ? Double($1.reps) * 3 : 0) } }
    var restSeconds: Double { items.reduce(0) { $0 + $1.sets.reduce(0) { $0 + Double($1.rest) } } }
    var seconds: Double { restSeconds + items.reduce(0) { $0 + active($1) } }
    var calories: Double { items.reduce(0) { $0 + $1.met * 70 * active($1) / 3600 } }
    var muscles: [(String, Int)] {
        var n: [String: Int] = [:]
        for x in items { n[x.muscle.isEmpty ? "Other" : x.muscle, default: 0] += x.oneSide ? (x.sets.count + 1) / 2 : x.sets.count }
        return n.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
    }
}

extension HubModel {
    var lbs: Bool { self["account"]["unit"].text == "lbs" }

    static func convert(_ w: Double, from: String, lbs: Bool) -> Double {
        guard !from.isEmpty, (from == "lbs") != lbs else { return w }
        return lbs ? (w * 2.2).rounded() : (w / 2.2 * 2).rounded() / 2
    }

    static func restoredItem(_ e: J, facts: J, unit: String, lbs: Bool) throws -> WorkoutItem {
        let source = unit.lowercased()
        guard ["", "kg", "lbs"].contains(source) else { throw HubError(errorDescription: "Use kg or lbs as the workout unit.") }
        var details = facts
        if facts["unavailable"].bool {
            let name = e["name"].text.isEmpty ? e["title"].text : e["name"].text
            let id = e["exercise_id"].exists ? e["exercise_id"].text : e["id"].text
            guard !name.isEmpty else { throw HubError(errorDescription: "This workout has an exercise that is not in your Speediance library.") }
            details = J(["exercise_id": id, "name": name, "unavailable": true, "vita": e["level"].bool,
                         "one_side_at_a_time": e["one_side_at_a_time"].bool || e["isUnilateralExpanded"].bool])
        }
        var x = WorkoutItem(facts: details)
        let preset = e["preset_id"].exists ? e["preset_id"] : e["preset"]
        if preset.exists {
            guard let value = Int(preset.text), value >= -1 else { throw HubError(errorDescription: "Check the exercise preset.") }
            x.preset = value
        }
        let variant = e["variant_id"].exists ? e["variant_id"] : e["selectedVariantId"]
        if variant.exists {
            guard let value = Int(variant.text), value > 0 else { throw HubError(errorDescription: "Check the selected coach.") }
            x.coach = value
        }
        x.sets = try e["sets"].list.map {
            var set = try WorkoutSet($0)
            if x.goal == "sec" { set.unit = "sec" }
            if x.preset == -1, !x.vita { set.weight = convert(set.weight, from: source, lbs: lbs) }
            let maxReps = x.goal == "kcal" ? 9999 : set.unit == "sec" ? 3600 : 999
            guard set.reps <= maxReps, (0...250).contains(set.weight),
                  !x.vita || ((1...10).contains(set.weight) && set.weight.rounded() == set.weight),
                  x.preset == -1 || set.weight.rounded() == set.weight else {
                throw HubError(errorDescription: "Check the sets for \(x.name).")
            }
            return set
        }
        if x.oneSide, !e["both_sides_listed"].bool, !e["isUnilateralExpanded"].bool { x.sets = x.sets.flatMap { [$0, $0.copy] } }
        guard !x.sets.isEmpty else { throw HubError(errorDescription: "\(x.name) has no sets.") }
        return x
    }

    /// Builds editable exercises from a saved workout or an exported file.
    func items(from list: [J], unit: String) async throws -> [WorkoutItem] {
        let id = { (e: J) in e["exercise_id"].exists ? e["exercise_id"].text : e["id"].text }
        guard list.count <= 50 else { throw HubError(errorDescription: "Speediance allows 50 exercises in one workout.") }
        guard list.allSatisfy({ (Int(id($0)) ?? 0) > 0 }) else { throw HubError(errorDescription: "A workout is missing an exercise number.") }
        var facts: [String: J] = [:]
        try await withThrowingTaskGroup(of: (String, J).self) { group in
            for one in Set(list.map(id)) { group.addTask {
                do { return (one, try await self.api("exercises/" + HubModel.escape(one))) }
                catch let e as HubError where e.status == 404 { return (one, J(["unavailable": true])) }
            } }
            for try await (one, f) in group { facts[one] = f }
        }
        return try list.map { e in
            guard let f = facts[id(e)] else { throw HubError(errorDescription: "An exercise in this workout was not found.") }
            return try Self.restoredItem(e, facts: f, unit: unit, lbs: lbs)
        }
    }

    func startDraft(_ d: WorkoutDraft) { draft = d; savedDraft = d }

    func edit(_ code: String) async throws {
        guard !openingWorkout, !savingWorkout else { return }
        openingWorkout = true
        defer { openingWorkout = false }
        try await load("account")
        let w = try await api("workouts/" + Self.escape(code))
        guard w["id"].int > 0 else { throw HubError(errorDescription: "Speediance did not return a workout ID. Refresh the list and try again.") }
        startDraft(WorkoutDraft(id: w["id"].int, name: w["name"].text, items: try await items(from: w["exercises"].list, unit: w["unit"].text)))
    }

    /// The same file the web version makes, plus the weight unit.
    static func file(name: String, unit: String, items: [WorkoutItem]) -> [String: Any] {
        ["name": name, "unit": unit, "exercises": items.map { x in
            var row: [String: Any] = ["id": Int(x.exerciseID) ?? 0, "title": x.name, "preset": x.preset, "isUnilateralExpanded": x.oneSide, "sets": x.sets.map(\.body)]
            if let coach = x.coach { row["variant_id"] = coach }
            if x.vita { row["level"] = true }
            if x.unavailable { row["unavailable"] = true }
            row["both_sides_listed"] = true
            return row
        }]
    }

    func saveFile(_ content: Any, as name: String) throws {
        #if os(iOS)
        try share(try JSONSerialization.data(withJSONObject: content, options: [.prettyPrinted, .sortedKeys]), as: name)
        #else
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-")
        guard panel.runModal() == .OK, let file = panel.url else { return }
        try JSONSerialization.data(withJSONObject: content, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
        say("Saved \(file.lastPathComponent).")
        #endif
    }

    func importWorkouts(_ data: Data?) async throws {
        guard !openingWorkout, !savingWorkout else { return }
        openingWorkout = true
        defer { openingWorkout = false }
        guard (data?.count ?? 0) <= 8 * 1024 * 1024 else { throw HubError(errorDescription: "Choose a workout file of 8 MB or less.") }
        let j = J(data.flatMap { try? JSONSerialization.jsonObject(with: $0) }), all = j["exercises"].exists ? [j] : j.list
        guard !all.isEmpty, all.allSatisfy({ !$0["exercises"].list.isEmpty }) else { throw HubError(errorDescription: "That is not an Open GM workout.") }
        try await load("account")
        if all.count == 1 {
            var d = WorkoutDraft(name: all[0]["name"].exists ? all[0]["name"].text : "Custom workout")
            let empty = d
            d.items = try await items(from: all[0]["exercises"].list, unit: all[0]["unit"].text)
            savedDraft = empty
            draft = d
            return
        }
        try await load("workouts")
        guard all.count + self["workouts"]["workouts"].list.count <= 50 else {
            throw HubError(errorDescription: "These workouts would exceed Speediance’s limit of 50. Import fewer workouts or archive some first.")
        }
        ask("Add these \(all.count) workouts to your Speediance account?", "Add \(all.count) workouts") {
            var n = 0
            defer { self.run { try await self.load("workouts") } }
            for w in all {
                do {
                    let d = WorkoutDraft(name: w["name"].text, items: try await self.items(from: w["exercises"].list, unit: w["unit"].text))
                    guard !d.items.contains(where: \.unavailable) else { throw HubError(errorDescription: "Import this workout on its own to review unavailable exercises.") }
                    let response = try await self.api("workouts", "POST", d.body)
                    guard response["saved"].bool, response["id"].int > 0 else { throw HubError(errorDescription: "Check My Workouts before trying again. The save was not confirmed.") }
                    n += 1
                } catch { throw HubError(errorDescription: "Added \(n) of \(all.count). \(w["name"].text): \(error.localizedDescription)") }
            }
            self.say("Added \(n) workouts.")
        }
    }
}

// MARK: - Read-only preview, independent of the editor and exercise library

struct WorkoutPreviewRow {
    let name: String
    let sets: Int

    static func rows(_ workout: J) throws -> [Self] {
        guard workout["exercises"].v is [Any] else {
            throw HubError(errorDescription: "Open Manager did not return the exercise list.")
        }
        return workout["exercises"].list.map { exercise in
            let name = exercise["name"].text.trimmingCharacters(in: .whitespacesAndNewlines)
            return Self(name: name.isEmpty ? "Exercise" : name, sets: exercise["sets"].list.count)
        }
    }
}

struct WorkoutPreviewLink<Label: View>: View {
    let hub: HubModel
    let code: String
    let name: String
    @ViewBuilder let label: Label
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 8) {
                label.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(MacTheme.muted)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(code.isEmpty)
        .help("View exercises in \(name)").accessibilityLabel("View exercises in \(name)")
        .sheet(isPresented: $showing) { WorkoutPreview(hub: hub, code: code, name: name).background { QuitsWhileOpen() } }
    }
}

private struct WorkoutPreview: View {
    @Environment(\.gmCompact) private var compact
    let hub: HubModel
    let code: String
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [WorkoutPreviewRow]?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(name).gmHeading(18)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.gm).keyboardShortcut(.cancelAction)
            }
            if let rows {
                Text("\(rows.count) exercise\(rows.count == 1 ? "" : "s")").foregroundStyle(MacTheme.muted)
                if rows.isEmpty { Empty("No exercises in this workout.") }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            Divider()
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text("\(index + 1)").monospacedDigit().foregroundStyle(MacTheme.muted).frame(width: 24, alignment: .trailing)
                                Text(row.name).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                if row.sets > 0 {
                                    Text("\(row.sets) set\(row.sets == 1 ? "" : "s")").foregroundStyle(MacTheme.muted).fixedSize()
                                }
                            }.accessibilityElement(children: .combine)
                        }
                    }.textSelection(.enabled).padding(.trailing, 12)
                }
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }.buttonStyle(.gm)
            } else {
                ProgressView("Loading exercises…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(22).frame(width: compact ? nil : 500, height: compact ? nil : 520, alignment: .topLeading)
        .frame(maxWidth: compact ? .infinity : nil, maxHeight: compact ? .infinity : nil, alignment: .topLeading)
        .task(id: attempt) {
            failure = nil
            do {
                let workout = try await hub.api("workouts/" + HubModel.escape(code))
                rows = try WorkoutPreviewRow.rows(workout)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

// MARK: - The list

struct WorkoutsSection: View {
    @Environment(\.gmCompact) private var compact
    @ObservedObject var hub: HubModel
    let open: (String) -> Void
    @State private var picking = false

    private var list: [J] { hub["workouts"]["workouts"].list }
    private func reload() async { await hub.attempt { try await hub.load("account"); if hub["account"]["connected"].bool { try await hub.load("workouts") } } }

    var body: some View {
        if hub.draft != nil {
            WorkoutEditor(hub: hub, draft: Binding(get: { hub.draft ?? WorkoutDraft() }, set: { if hub.draft != nil { hub.draft = $0 } }))
        } else {
            Page {
                Columns(spacing: 10, align: .center) {
                    HStack(spacing: 10) {
                    Text("Your workouts").gmHeading(18)
                    if !list.isEmpty { Text("\(list.count) of 50").font(.callout).foregroundStyle(list.count >= 50 ? MacTheme.amber : MacTheme.muted) }
                    }
                    Spacer(minLength: 0)
                    if hub["account"]["connected"].bool { HStack(spacing: 10) {
                        Menu("Import") {
                            Button("From a file") { pickFile() }
                            Button("From the clipboard") { hub.run { try await hub.importWorkouts(Clipboard.text?.data(using: .utf8)) } }
                        }.menuStyle(.button).buttonStyle(.gm).menuIndicator(.hidden).fixedSize()
                        if !list.isEmpty { Button("Export all") { exportAll() }.buttonStyle(.gm) }
                        Button("New workout") { hub.startDraft(WorkoutDraft()) }.buttonStyle(.gm(.primary))
                    } }
                }
                if hub.loaded("account"), !hub["account"]["connected"].bool {
                    MacCard { Empty("Sign in to Speediance to build workouts and save them to your account."); SignInButton(hub: hub) }
                } else if hub.loaded("workouts"), list.isEmpty {
                    MacCard { Empty("No workouts yet. Build one, or ask Coach to plan your week."); Button("Ask Coach") { open("coach") }.buttonStyle(.gm) }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16)], spacing: 16) {
                    ForEach(list, id: \.["code"].text) { w in card(w) }
                }
            }.disabled(hub.openingWorkout).task { await reload() }
            #if os(iOS)
            .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { result in
                hub.run {
                    let url = try result.get(), allowed = url.startAccessingSecurityScopedResource()
                    defer { if allowed { url.stopAccessingSecurityScopedResource() } }
                    try await read(url)
                }
            }
            #endif
        }
    }

    private func card(_ w: J) -> some View {
        let code = w["code"].text, name = w["name"].text, n = w["exercises"].int
        return MacCard {
            WorkoutPreviewLink(hub: hub, code: code, name: name) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).gmHeading()
                    Text("\(n) exercise\(n == 1 ? "" : "s"), about \(w["minutes"].count) min")
                        .font(.callout).foregroundStyle(MacTheme.muted)
                }
            }
            HStack(spacing: 8) {
                Button("Edit") { hub.run { try await hub.edit(code) } }.buttonStyle(.gm(.primary))
                Button("Plan it") { open("calendar") }.buttonStyle(.gm).help("Opens the calendar, where you can put it on a day.")
                Menu("More") {
                    Button("Keep a copy in the archive") { hub.run { _ = try await hub.api("workouts/archive/from-speediance", "POST", ["code": code]); hub.say("\(name) is in the archive.") } }
                    Button("Export to a file") { hub.run {
                        let one = try await hub.api("workouts/" + HubModel.escape(code))
                        try hub.saveFile(HubModel.file(name: name, unit: one["unit"].text, items: try await hub.items(from: one["exercises"].list, unit: one["unit"].text)), as: name + ".json")
                    } }
                    Button("Share with the community") { open("community") }
                    Divider()
                    Button("Delete", role: .destructive) {
                        hub.ask("Delete \(name) from your Speediance account? This cannot be undone.", "Delete") {
                            let receipt = try await hub.api("workouts/\(w["id"].int)", "DELETE")
                            guard receipt["deleted"].bool else { throw HubError(errorDescription: "Deletion was not confirmed. Refresh your workouts.") }
                            hub.say("\(name) deleted."); await reload()
                        }
                    }
                }.menuStyle(.button).buttonStyle(.gm).menuIndicator(.hidden).fixedSize()
            }
        }
    }

    private func pickFile() {
        #if os(iOS)
        picking = true
        #else
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        hub.run { try await read(url) }
        #endif
    }

    private func read(_ url: URL) async throws {
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 8 * 1024 * 1024 else {
            throw HubError(errorDescription: "Choose a workout file of 8 MB or less.")
        }
        try await hub.importWorkouts(try Data(contentsOf: url))
    }

    private func exportAll() {
        hub.run {
            var out: [Any] = []
            for w in list {
                let one = try await hub.api("workouts/" + HubModel.escape(w["code"].text))
                out.append(HubModel.file(name: one["name"].text, unit: one["unit"].text, items: try await hub.items(from: one["exercises"].list, unit: one["unit"].text)))
            }
            try hub.saveFile(out, as: "Open GM workouts.json")
        }
    }
}

// MARK: - The builder

private struct WorkoutEditor: View {
    @Environment(\.gmCompact) private var compact
    @State private var adding = false
    @Environment(\.gmPalette) private var palette
    @ObservedObject var hub: HubModel
    @Binding var draft: WorkoutDraft
    private var saving: Bool { hub.savingWorkout }

    private var changed: Bool { draft != hub.savedDraft }
    private var unavailable: Bool { draft.items.contains(where: \.unavailable) }

    var body: some View {
        VStack(spacing: 0) {
            Columns(spacing: 10, align: .center) {
                TextField("Workout name", text: $draft.name).font(.system(size: 15, weight: .semibold)).gmField().columnWidth(max: 300)
                Text(facts).font(.callout).foregroundStyle(MacTheme.muted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .help("Time and calories are estimates.")
                if !compact { Spacer(minLength: 0) }
                HStack(spacing: 10) {
                Button("Close") { if changed { hub.ask("Close without saving your changes?", "Close without saving") { hub.draft = nil } } else { hub.draft = nil } }.buttonStyle(.gm).disabled(saving)
                Button(saving ? "Saving" : "Save to Speediance") { save() }.buttonStyle(.gm(.primary)).disabled(saving || draft.items.isEmpty || !changed || unavailable)
                    .help(unavailable ? "Remove or replace unavailable exercises before saving." : "Save to your Speediance account.")
                    .keyboardShortcut("s", modifiers: .command)
                }
            }.padding(.horizontal, compact ? 16 : 24).padding(.vertical, 12)
            if unavailable {
                Columns(spacing: 8, align: .center) {
                    Label("This workout contains unavailable exercises. Remove or replace them before saving.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(MacTheme.amber)
                    Spacer(minLength: 0)
                    Button("Export a copy") { hub.run { try hub.saveFile(HubModel.file(name: draft.name, unit: hub.lbs ? "lbs" : "kg", items: draft.items), as: draft.name + ".json") } }.buttonStyle(.gm)
                }.padding(.horizontal, 24).padding(.bottom, 10)
            }
            palette.cardBorder.opacity(0.6).frame(height: 1)
            HStack(spacing: 0) {
                if !compact {
                    ExerciseLibrary(hub: hub, draft: $draft).frame(width: 300)
                    palette.cardBorder.opacity(0.6).frame(width: 1)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if draft.items.isEmpty { MacCard(title: "Add your first exercise") { Empty((compact ? "Tap Add exercises below. " : "Pick exercises on the left. ") + "Each one starts with three sets at the weight Speediance suggests.") } }
                        ForEach(Array(draft.items.enumerated()), id: \.element.id) { i, x in
                            ItemCard(hub: hub, item: item(x), place: i, count: draft.items.count, move: { move(i, to: $0) }, remove: { draft.items.removeAll { $0.id == x.id } })
                        }
                        if !draft.items.isEmpty { balance }
                    }.padding(compact ? 16 : 20)
                }.scrollDismissesKeyboard(.interactively)
            }
            if compact {
                Button("Add exercises") { adding = true }.buttonStyle(.gm(.primary)).controlSize(.large).padding(.vertical, 10)
                    .frame(maxWidth: .infinity).background(palette.barBackground)
            }
        }
        .sheet(isPresented: $adding) { picker }
    }

    /// The phone's exercise list. It stays open, so several can be added in a row.
    private var picker: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(draft.items.count) in this workout").gmHeading()
                Spacer()
                Button("Done") { adding = false }.buttonStyle(.gm(.primary))
            }.padding([.horizontal, .top], 16)
            ExerciseLibrary(hub: hub, draft: $draft)
            if hub.noticeIsBad, !hub.notice.isEmpty { Text(hub.notice).font(.callout).foregroundStyle(MacTheme.amber).padding(16) }
        }.background(palette.detailBackground).environment(\.gmCompact, true)
    }

    private var facts: String {
        var p = ["\(draft.items.count) of 50 exercises"]
        if draft.seconds > 0 { p.append("about \(max(1, Int((draft.seconds / 60).rounded()))) min, \(Int((draft.restSeconds / 60).rounded())) of it rest") }
        if draft.volume > 0 { p.append("\(Int(draft.volume.rounded()).formatted()) \(hub.lbs ? "lbs" : "kg")") }
        if draft.calories >= 1 { p.append("\(Int(draft.calories.rounded())) kcal") }
        return p.joined(separator: ", ")
    }

    private var balance: some View {
        MacCard(title: "Sets per muscle") { RankedBars(rows: draft.muscles.map { ($0.0, Double($0.1)) }, unit: "sets") }
    }

    private func item(_ x: WorkoutItem) -> Binding<WorkoutItem> {
        Binding(get: { draft.items.first { $0.id == x.id } ?? x }, set: { new in if let i = draft.items.firstIndex(where: { $0.id == x.id }) { draft.items[i] = new } })
    }

    private func move(_ from: Int, to: Int) {
        guard draft.items.indices.contains(from), draft.items.indices.contains(to) else { return }
        withAnimation(.easeOut(duration: 0.2)) { let x = draft.items.remove(at: from); draft.items.insert(x, at: to) }
    }

    private func save() {
        guard !saving, changed, !draft.items.isEmpty, !unavailable else { return }
        hub.savingWorkout = true
        let sent = draft
        hub.run {
            defer { hub.savingWorkout = false }
            let r = try await hub.api(sent.id.map { "workouts/\($0)" } ?? "workouts", sent.id == nil ? "POST" : "PUT", sent.body)
            guard r["saved"].bool, r["id"].int > 0, sent.id == nil || sent.id == r["id"].int else {
                throw HubError(errorDescription: "Check My Workouts before trying again. The save was not confirmed.")
            }
            // Keep anything typed while it was saving.
            if var now = hub.draft { now.id = r["id"].exists ? r["id"].int : now.id; hub.draft = now }
            var kept = sent; kept.id = hub.draft?.id; hub.savedDraft = kept
            if hub.draft == kept { hub.draft = nil }
            hub.say("\(r["name"].text) saved to Speediance.")
            try await hub.load("workouts")
        }
    }
}

extension View {
    func numberEntry() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}

/// A number you type. The value always stays inside its limits; what you type is tidied when you leave the field.
private struct NumberField: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step = 1.0
    @State private var text = ""
    @FocusState private var focused: Bool

    private var shown: String { value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }
    var body: some View {
        TextField(label, text: $text).monospacedDigit().numberEntry().gmField().focused($focused).accessibilityLabel(label)
            .help("\(range.lowerBound.formatted()) to \(range.upperBound.formatted(.number.grouping(.never)))")
            .onAppear { text = shown }
            .onChange(of: value) { if !focused { text = shown } }
            .onChange(of: focused) { if !focused { text = shown } }
            .onChange(of: text) {
                guard focused, text != shown, let n = Double(text.replacingOccurrences(of: ",", with: ".")), n.isFinite else { return }
                value = min(max((n / step).rounded() * step, range.lowerBound), range.upperBound)
            }
    }
}

private struct ItemCard: View {
    @Environment(\.gmCompact) private var compact
    @Environment(\.gmPalette) private var palette
    @ObservedObject var hub: HubModel
    @Binding var item: WorkoutItem
    let place: Int
    let count: Int
    let move: (Int) -> Void
    let remove: () -> Void
    @State private var past: [J]?
    @State private var showPast = false

    private var weightLabel: String { item.vita ? "Level" : item.preset != -1 ? "Rep max" : hub.lbs ? "Weight (lbs)" : "Weight (kg)" }
    private var detail: String {
        var p = [item.muscle]
        if let c = item.cable { p.append("cable at " + (c == 10 ? "platform" : c == 0 ? "the top" : "position \(c)")) }
        if item.oneSide { p.append("one side at a time") }
        return p.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var body: some View {
        MacCard {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) { Text(item.name).gmHeading(); Text(detail).font(.callout).foregroundStyle(MacTheme.muted) }
                Spacer(minLength: 0)
                Group {
                    Button { move(place - 1) } label: { Image(systemName: "chevron.up") }.disabled(place == 0).help("Move up").accessibilityLabel("Move \(item.name) up")
                    Button { move(place + 1) } label: { Image(systemName: "chevron.down") }.disabled(place == count - 1).help("Move down").accessibilityLabel("Move \(item.name) down")
                    Menu {
                        Button("Move to the top") { move(0) }.disabled(place == 0)
                        Button("Move to the bottom") { move(count - 1) }.disabled(place == count - 1)
                        Button("What I did before") { showPast = true; hub.run { past = try await hub.api("history/exercises/" + HubModel.escape(item.exerciseID))["sessions"].list } }
                        #if os(macOS)
                        Button("Video and details on the web") { hub.openWeb("/exercise/" + HubModel.escape(item.exerciseID)) }
                        #endif
                        Divider()
                        Button("Remove", role: .destructive, action: remove)
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.button).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(item.name)")
                        .popover(isPresented: $showPast) { history }
                }.buttonStyle(.gm)
            }
            if item.unavailable {
                HStack {
                    Label("No longer in the Speediance library. The original sets are shown below.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(MacTheme.amber)
                    Spacer()
                    Button("Remove exercise", role: .destructive, action: remove).buttonStyle(.gm)
                }
            }
            if !item.presets.isEmpty || item.coaches.count > 1 {
                HStack(spacing: 8) {
                    if !item.presets.isEmpty {
                        Choice(label: "Goal", selection: Binding(get: { item.preset }, set: { setPreset($0) }), options: ([-1] + item.presets).map { ($0, WorkoutItem.presetNames[$0] ?? "") })
                    }
                    if item.coaches.count > 1 { Choice(label: "Coach", selection: $item.coach, options: item.coaches.map { (Optional($0.id), "Coach " + $0.name) }) }
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text("Set").frame(width: 46, alignment: .leading)
                    Text(item.goal == "sec" ? "Seconds" : item.goal == "kcal" ? "Calories" : "Reps").frame(maxWidth: .infinity, alignment: .leading)
                    Text(weightLabel).frame(maxWidth: .infinity, alignment: .leading)
                    Text("Rest (s)").frame(maxWidth: .infinity, alignment: .leading)
                    if !compact { Text("Resistance") }
                    Text("").frame(width: compact ? 36 : 22)
                }.font(.caption.weight(.medium)).foregroundStyle(MacTheme.muted)
                ForEach(Array(item.sets.enumerated()), id: \.element.id) { i, s in row(i, s) }
            }.disabled(item.unavailable)
            if !item.unavailable { Button("Add a set") { add() }.buttonStyle(.gm).controlSize(.small) }
        }
    }

    private func row(_ i: Int, _ s: WorkoutSet) -> some View {
        let r = item.rules(hub.lbs), set = binding(s), name = item.oneSide ? "\(i / 2 + 1) \(i % 2 == 0 ? "left" : "right")" : "\(i + 1)"
        return GridRow {
            Text(name).font(.callout.monospacedDigit()).foregroundStyle(MacTheme.muted).lineLimit(1).fixedSize()
            HStack(spacing: 6) {
                NumberField(label: "Reps, set \(name)", value: Binding(get: { Double(set.wrappedValue.reps) }, set: { set.wrappedValue.reps = Int($0) }), range: item.unit(s) == "sec" ? 1...3600 : r.reps)
                if item.goal.isEmpty, compact { if s.unit == "sec" { Text("s").font(.caption).foregroundStyle(MacTheme.muted) } }
                else if item.goal.isEmpty { Button(s.unit == "sec" ? "sec" : "reps") { set.wrappedValue.unit = s.unit == "sec" ? "reps" : "sec"
                    if s.unit == "sec" { set.wrappedValue.reps = Int(min(max(Double(s.reps), r.reps.lowerBound), r.reps.upperBound)) } }.buttonStyle(.gm).controlSize(.small).fixedSize().help("Switch between reps and seconds") }
            }
            NumberField(label: "\(weightLabel), set \(name)", value: set.weight, range: r.weight, step: r.step)
            NumberField(label: "Rest in seconds, set \(name)", value: Binding(get: { Double(set.wrappedValue.rest) }, set: { set.wrappedValue.rest = Int($0) }), range: r.rest)
            if compact { setMenu(i, set, name) } else {
            Choice(label: "Resistance, set \(name)", selection: set.mode, options: [(1, "Standard"), (2, "Chains"), (3, "Eccentric")])
            if !item.oneSide || i % 2 == 0 {
                Button { drop(i) } label: { Image(systemName: "xmark").font(.caption).foregroundStyle(MacTheme.muted).frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .buttonStyle(.plain).disabled(item.sets.count <= (item.oneSide ? 2 : 1)).help("Remove this set").accessibilityLabel("Remove set \(i / (item.oneSide ? 2 : 1) + 1)")
            } else { Text("").frame(width: 22) }
            }
        }
    }

    /// On a phone, the resistance and the rarer choices for a set share one button.
    private func setMenu(_ i: Int, _ set: Binding<WorkoutSet>, _ name: String) -> some View {
        Menu {
            Picker("Resistance", selection: set.mode) { Text("Standard").tag(1); Text("Chains").tag(2); Text("Eccentric").tag(3) }
            if item.goal.isEmpty { Picker("Count", selection: set.unit) { Text("Reps").tag("reps"); Text("Seconds").tag("sec") } }
            Button("Remove this set", role: .destructive) { drop(i) }.disabled(item.sets.count <= (item.oneSide ? 2 : 1))
        } label: {
            Text(set.wrappedValue.mode == 2 ? "CH" : set.wrappedValue.mode == 3 ? "EC" : "•••").font(.caption.weight(.bold)).foregroundStyle(MacTheme.muted).frame(width: 36, height: 42).contentShape(Rectangle())
        }.accessibilityLabel("Resistance and more, set \(name)")
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.name).gmHeading()
            if let past {
                if past.isEmpty { Empty("Nothing in your synced history yet.") }
                ForEach(Array(past.suffix(6).reversed().enumerated()), id: \.offset) { _, p in
                    VStack(alignment: .leading, spacing: 2) { Text(p["date"].day).font(.callout.weight(.semibold)); Text(setText(p["sets"].list)).font(.caption).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true) }
                }
            } else { ProgressView().controlSize(.small) }
        }.padding(16).columnWidth(300)
    }

    private func binding(_ s: WorkoutSet) -> Binding<WorkoutSet> {
        Binding(get: { item.sets.first { $0.id == s.id } ?? s }, set: { new in if let i = item.sets.firstIndex(where: { $0.id == s.id }) { item.sets[i] = new } })
    }

    private func setPreset(_ p: Int) {
        guard p != item.preset else { return }
        item.preset = p
        let r = item.rules(hub.lbs)
        for i in item.sets.indices { item.sets[i].weight = r.start.weight; item.sets[i].reps = r.start.reps; item.sets[i].rest = r.start.rest }
    }

    private func add() { item.sets += item.sets.suffix(item.oneSide ? 2 : 1).map(\.copy) }

    private func drop(_ i: Int) {
        let from = item.oneSide ? i / 2 * 2 : i, to = min(from + (item.oneSide ? 2 : 1), item.sets.count)
        if from < to { item.sets.removeSubrange(from..<to) }
    }
}

/// Every Speediance exercise, plus your own, to add to the workout.
private struct ExerciseLibrary: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var hub: HubModel
    @Binding var draft: WorkoutDraft
    @State private var search = ""
    @State private var show = "all"
    @State private var muscle = ""
    @State private var limit = 60

    private static let path = "library?limit=2000&hidden=1"
    private var all: [J] { hub[Self.path]["exercises"].list }
    private var found: [J] {
        let base = show == "mine" ? hub["exercises/mine"]["exercises"].list : all.filter { show == "hidden" ? $0["hidden"].bool : !$0["hidden"].bool && (show != "favorites" || $0["favorite"].bool) }
        return base.filter { (muscle.isEmpty || $0["muscle"].text == muscle) && (search.isEmpty || $0["name"].text.localizedCaseInsensitiveContains(search) || $0["muscle"].text.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        let list = found
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search exercises", text: $search).gmField()
            HStack(spacing: 6) {
                Choice(label: "Which exercises", selection: $show, options: [("all", "All"), ("favorites", "Favorites"), ("mine", "My own"), ("hidden", "Hidden")])
                Choice(label: "Muscle", selection: $muscle, options: [("", "Every muscle")] + Set(all.map { $0["muscle"].text }).filter { !$0.isEmpty }.sorted().map { ($0, $0) })
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(list.prefix(limit), id: \.self.key) { row($0) }
                    if list.count > limit { Button("Show more") { limit += 100 }.buttonStyle(.gm).controlSize(.small).padding(.top, 4) }
                    if list.isEmpty { Empty(!hub.loaded(Self.path) ? "Loading exercises." : show == "favorites" ? "Tap a star to add a favorite." : show == "mine" ? "You can make your own exercises on the Notes page." : "No exercise matches.").padding(.top, 8) }
                }
            }
        }
        .padding(16).onChange(of: search + show + muscle) { limit = 60 }
        .task { await hub.attempt { try await hub.load("account", Self.path, "exercises/mine") } }
    }

    private func row(_ e: J) -> some View {
        let mine = show == "mine", id = mine ? e["base_id"].text : e["exercise_id"].text, name = e["name"].text, star = e["favorite"].bool
        return HStack(spacing: 8) {
            Button { add(e, id, mine) } label: {
                HStack(spacing: 8) {
                    if let u = URL(string: e["img"].text), u.scheme != nil {
                        AsyncImage(url: u) { $0.resizable().scaledToFill() } placeholder: { palette.cardSurfaceAlt }.frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(.callout.weight(.medium)).lineLimit(1)
                        Text(e["muscle"].text).font(.caption).foregroundStyle(MacTheme.muted)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(hub.working > 0).help("Add \(name)").accessibilityLabel("Add \(name)")
            if !mine {
                Button { pref(id, name, "favorite", ["is_favorite": !star], star ? "\(name) is no longer a favorite." : "\(name) is a favorite.") } label: {
                    Image(systemName: star ? "star.fill" : "star").font(.caption).foregroundStyle(star ? palette.accent : MacTheme.muted).frame(width: 20, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).help(star ? "Remove from favorites" : "Add to favorites").accessibilityLabel(star ? "Remove \(name) from favorites" : "Add \(name) to favorites")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6).background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 8))
        .contextMenu {
            if !mine {
                let hidden = e["hidden"].bool
                Button(hidden ? "Show again" : "Hide this exercise") { pref(id, name, "hidden", ["is_hidden": !hidden], hidden ? "\(name) is back in the list." : "\(name) is hidden. Find it again under Hidden.") }
            }
            #if os(macOS)
            Button("Video and details on the web") { hub.openWeb("/exercise/" + HubModel.escape(id)) }
            #endif
        }
    }

    private func pref(_ id: String, _ name: String, _ what: String, _ body: [String: Any], _ done: String) {
        hub.run { _ = try await hub.api("exercises/\(HubModel.escape(id))/\(what)", "POST", body.merging(["exercise_name": name]) { a, _ in a }); try await hub.load(Self.path); hub.say(done) }
    }

    private func add(_ e: J, _ id: String, _ mine: Bool) {
        guard draft.items.count < 50 else { hub.say("Speediance allows 50 exercises in one workout.", bad: true); return }
        let session = draft.editingSession
        hub.run {
            let f = try await hub.api("exercises/" + HubModel.escape(id))
            var x = WorkoutItem(facts: f)
            x.fillStart(hub.lbs, suggested: f["weight"].number)
            if mine {
                x.sets = try HubModel.restoredItem(J(["exercise_id": id, "sets": e["sets"].v ?? []]), facts: f, unit: e["unit"].text, lbs: hub.lbs).sets
            }
            guard hub.draft?.editingSession == session, draft.items.count < 50 else { return }
            draft.items.append(x)
        }
    }
}

private extension J { var key: String { self["exercise_id"].exists ? self["exercise_id"].text : "mine\(self["id"].int)" } }

/// Names with thin bars, longest first.
struct RankedBars: View {
    @Environment(\.gmPalette) private var palette
    let rows: [(String, Double)]
    let unit: String
    var body: some View {
        let most = max(rows.map(\.1).max() ?? 1, 1)
        VStack(spacing: 9) {
            ForEach(rows, id: \.0) { name, n in
                HStack(spacing: 10) {
                    Text(name).font(.callout).lineLimit(1).frame(width: 92, alignment: .leading)
                    GeometryReader { g in
                        UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4).fill(palette.accent).frame(width: max(3, g.size.width * n / most), height: 10).frame(maxHeight: .infinity)
                    }.frame(height: 14)
                    Text(Int(n).formatted()).font(.callout.monospacedDigit()).foregroundStyle(MacTheme.muted).frame(width: 40, alignment: .trailing)
                }.help("\(name): \(Int(n)) \(unit)").accessibilityElement(children: .ignore).accessibilityLabel("\(name), \(Int(n)) \(unit)")
            }
        }
    }
}
