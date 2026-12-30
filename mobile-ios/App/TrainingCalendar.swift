import SwiftUI

/// Only opened on request, since a live month may make Open Manager refresh the Speediance calendar.
struct TrainingCalendar: View {
    @ObservedObject var remote: Remote
    @State private var presented = false
    @State private var workouts = false

    var body: some View {
        Button { presented = true } label: {
            GMCard {
                HStack(spacing: 12) {
                    Image(systemName: "calendar.badge.clock").font(.title2.bold()).foregroundStyle(GMTheme.green)
                        .frame(width: 44, height: 44).background(GMTheme.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Training calendar").font(.headline.bold())
                        Text("Planned workouts, completed sessions and set details")
                            .font(.footnote).foregroundStyle(GMTheme.textMuted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(GMTheme.textMuted).accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain).accessibilityIdentifier("calendar")
        .sheet(isPresented: $presented) { MonthView(remote: remote).preferredColorScheme(.dark) }
        Button { workouts = true } label: {
            GMCard {
                HStack {
                    SectionTitle("My workouts", "dumbbell.fill")
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(GMTheme.textMuted).accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain).accessibilityIdentifier("myWorkouts")
        .sheet(isPresented: $workouts) { SavedWorkouts(remote: remote).preferredColorScheme(.dark) }
    }
}

private struct SavedWorkouts: View {
    @ObservedObject var remote: Remote
    @Environment(\.dismiss) private var dismiss
    @State private var items: [TrainingMonth.Item]?
    @State private var failure = ""
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if remote.settings.demo { Text("Demo Mode · Sample workouts").foregroundStyle(GMTheme.amber) }
                    if let items {
                        if items.isEmpty { Text("No saved workouts yet.").foregroundStyle(GMTheme.textMuted) }
                        ForEach(items) { item in
                            NavigationLink { WorkoutDetail(remote: remote, item: item) } label: {
                                GMCard {
                                    HStack {
                                        Text(item.title).font(.headline)
                                        Spacer()
                                        if item.detailPath != nil {
                                            Image(systemName: "chevron.right").foregroundStyle(GMTheme.green).accessibilityHidden(true)
                                        } else { Text("Unavailable").foregroundStyle(GMTheme.textMuted) }
                                    }
                                }
                            }
                            .buttonStyle(.plain).disabled(item.detailPath == nil).accessibilityIdentifier(item.id)
                        }
                    } else if !failure.isEmpty {
                        Text(failure).foregroundStyle(GMTheme.amber)
                        SmallBtn("Retry", GMTheme.surfaceAlt) { retry += 1 }
                    } else { ProgressView("Loading workouts…") }
                }.padding(16).frame(maxWidth: 620)
            }
            .background(GMTheme.bg).navigationTitle("My workouts").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("closeWorkouts") } }
            .task(id: retry) {
                guard items == nil else { return }
                failure = ""
                do { items = try await remote.savedWorkouts() }
                catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
        }
    }
}

private struct MonthView: View {
    @ObservedObject var remote: Remote
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Date()
    @State private var month: TrainingMonth?
    @State private var error = ""
    @State private var retry = 0
    private var calendar: Calendar { TrainingMonth.calendar }
    private var dayKey: String { TrainingMonth.day(selected) }
    private var monthKey: String { TrainingMonth.key(selected) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if remote.settings.demo {
                        Label("Demo Mode · Sample calendar", systemImage: "play.circle.fill")
                            .font(.footnote.bold()).foregroundStyle(GMTheme.amber)
                    }
                    GMCard {
                        HStack {
                            Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                                .accessibilityLabel("Previous month").accessibilityIdentifier("previousMonth")
                            Spacer()
                            Text(selected.formatted(.dateTime.month(.wide).year())).font(.headline.bold())
                                .accessibilityIdentifier("selectedMonth")
                            Spacer()
                            Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                                .accessibilityLabel("Next month").accessibilityIdentifier("nextMonth")
                        }.foregroundStyle(.white)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 7), spacing: 3) {
                            ForEach(0..<7, id: \.self) { index in
                                Text(calendar.veryShortStandaloneWeekdaySymbols[(index + calendar.firstWeekday - 1) % 7])
                                    .font(.caption.bold()).foregroundStyle(GMTheme.textMuted).accessibilityHidden(true)
                            }
                            ForEach(Array(TrainingMonth.cells(selected).enumerated()), id: \.offset) { _, date in
                                if let date { day(date) } else { Color.clear.frame(height: 42) }
                            }
                        }
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        HStack {
                            Label("Completed", systemImage: "checkmark.circle.fill").foregroundStyle(GMTheme.green)
                            Label("Planned", systemImage: "circle.fill").foregroundStyle(GMTheme.sky)
                            Spacer()
                            Button("Today") { selected = Date() }.foregroundStyle(.white).frame(minHeight: 44)
                                .accessibilityIdentifier("today")
                        }.font(.footnote.weight(.medium))
                    }
                    Text(selected.formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    if !error.isEmpty {
                        GMCard {
                            Text(error).font(.subheadline).foregroundStyle(GMTheme.amber)
                            SmallBtn("Retry", GMTheme.surfaceAlt) { retry += 1 }
                        }
                    } else if let month {
                        if let items = month.days[dayKey], !items.isEmpty {
                            ForEach(items) { item in
                                if item.detailPath != nil {
                                    NavigationLink { WorkoutDetail(remote: remote, item: item) } label: { row(item, month.unit) }
                                        .buttonStyle(.plain).accessibilityIdentifier("workout-" + item.id)
                                } else { row(item, month.unit) }
                            }
                        } else {
                            Text("No workouts recorded or planned for this date.").foregroundStyle(GMTheme.textMuted)
                        }
                    } else { ProgressView("Loading training calendar…") }
                }
                .frame(maxWidth: 610).padding(.horizontal, 12).padding(.bottom, 28)
            }
            .background(GMTheme.bg).navigationTitle("Training calendar").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("closeCalendar") } }
            .task(id: monthKey + "-\(retry)") {
                let date = selected
                month = nil; error = ""
                do { month = try await remote.calendarMonth(date) }
                catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }
    }

    private func move(_ distance: Int) {
        guard let date = calendar.date(byAdding: .month, value: distance, to: TrainingMonth.start(selected)),
              (1...9999).contains(calendar.component(.year, from: date)) else { return }
        selected = date
    }

    private func day(_ date: Date) -> some View {
        let key = TrainingMonth.day(date), active = key == dayKey, today = calendar.isDateInToday(date)
        let rows = month?.days[key] ?? []
        let completed = rows.contains { $0.status == "done" }
        let planned = rows.contains { $0.status != "done" }
        return Button { selected = date } label: {
            VStack(spacing: 4) {
                Text("\(calendar.component(.day, from: date))").font(.subheadline.weight(active || today ? .bold : .medium))
                    .foregroundStyle(active ? GMTheme.bg : today ? GMTheme.green : .white)
                HStack(spacing: 4) {
                    if completed { Circle().fill(active ? GMTheme.bg : GMTheme.green).frame(width: 6, height: 6) }
                    if planned { Circle().fill(active ? GMTheme.bg : GMTheme.sky).frame(width: 6, height: 6) }
                }.frame(height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(active ? GMTheme.green : .clear, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(today && !active ? GMTheme.green : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityValue(rows.map { "\($0.title) \($0.status)" }.joined(separator: ", "))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("day-" + key)
    }

    private func row(_ item: TrainingMonth.Item, _ unit: String) -> some View {
        let status = ["done": "Completed", "missed": "Missed", "different": "Different workout completed"][item.status] ?? "Planned"
        return GMCard {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(status).font(.caption.bold()).foregroundStyle(item.status == "done" ? GMTheme.green : GMTheme.sky)
                    Text(item.title).font(.headline)
                    if item.status == "done" {
                        let details = [item.minutes.flatMap { $0 > 0 ? "\($0.formatted()) min" : nil },
                                       item.volume.flatMap { $0 > 0 ? "\($0.formatted()) \(unit)" : nil },
                                       item.calories.flatMap { $0 > 0 ? "\($0.formatted()) kcal" : nil }].compactMap { $0 }
                        if !details.isEmpty { Text(details.joined(separator: " · ")).font(.footnote).foregroundStyle(GMTheme.textMuted) }
                    }
                }
                Spacer()
                if item.detailPath != nil {
                    Label(item.workoutCode == nil ? "Sets" : "Exercises", systemImage: "chevron.right").font(.footnote.bold()).foregroundStyle(GMTheme.green)
                }
            }
        }
    }
}

private struct WorkoutDetail: View {
    @ObservedObject var remote: Remote
    let item: TrainingMonth.Item
    @State private var data: [String: Any]?
    @State private var failure = ""
    @State private var retry = 0
    @Environment(\.dismiss) private var dismiss
    private var unit: String { data?["unit"] as? String ?? "" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if remote.settings.demo { Text("Demo Mode · Sample workout").font(.footnote.bold()).foregroundStyle(GMTheme.amber) }
                Text(item.title).font(.largeTitle.bold())
                if !item.date.isEmpty { Text(item.date).font(.subheadline).foregroundStyle(GMTheme.textMuted) }
                if let data {
                    let exercises = data["exercises"] as? [[String: Any]] ?? []
                    if item.workoutCode != nil {
                        savedExercises(exercises)
                    } else {
                        GMCard {
                            HStack {
                                Text("\(number(data["minutes"]) ?? "—") min")
                                Spacer()
                                Text("\(number(data["volume"]) ?? "—") \(unit)")
                                Spacer()
                                Text("\(number(data["calories"]) ?? "—") kcal")
                            }.font(.subheadline.bold()).foregroundStyle(GMTheme.green)
                        }
                        if exercises.isEmpty { Text("No set details were recorded for this workout.").foregroundStyle(GMTheme.textMuted) }
                        ForEach(Array(exercises.enumerated()), id: \.offset) { _, exercise in
                            let sets = exercise["sets"] as? [[String: Any]] ?? []
                            GMCard {
                                SectionTitle(exercise["name"] as? String ?? "Exercise", "dumbbell.fill")
                                ForEach(Array(sets.enumerated()), id: \.offset) { index, entry in
                                    HStack {
                                        Text("Set \(index + 1)").foregroundStyle(GMTheme.textMuted)
                                        if let side = entry["side"] as? String, !side.isEmpty { Text(side).foregroundStyle(GMTheme.sky) }
                                        Spacer()
                                        if let weight = number(entry["weight"]), weight != "0" { Text("\(weight) \(unit)") }
                                        if let reps = number(entry["reps"]), reps != "0" { Text("\(reps) reps") }
                                        if let seconds = number(entry["seconds"]), seconds != "0" { Text("\(seconds) sec") }
                                    }.font(.subheadline.monospacedDigit()).accessibilityElement(children: .combine)
                                    if index < sets.count - 1 { Divider() }
                                }
                            }
                        }
                    }
                } else if !failure.isEmpty {
                    Text(failure).foregroundStyle(GMTheme.amber)
                    SmallBtn("Retry", GMTheme.surfaceAlt) { retry += 1 }
                } else { ProgressView("Loading exercises…") }
            }.padding(16).frame(maxWidth: 620)
        }
        .background(GMTheme.bg)
        .navigationTitle("Workout details").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }.accessibilityIdentifier("backToMonth")
            }
        }
        .task(id: retry) {
            failure = ""
            do { data = try await remote.workoutDetail(item) }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }

    @ViewBuilder private func savedExercises(_ exercises: [[String: Any]]) -> some View {
        if exercises.isEmpty { Text("No exercises in this workout.").foregroundStyle(GMTheme.textMuted) }
        else {
            Text("\(exercises.count) \(exercises.count == 1 ? "exercise" : "exercises")").font(.subheadline.bold()).foregroundStyle(GMTheme.green)
            GMCard {
                ForEach(Array(exercises.enumerated()), id: \.offset) { index, exercise in
                    if index > 0 { Divider() }
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(index + 1).").monospacedDigit().foregroundStyle(GMTheme.green)
                        Text(exercise["name"] as? String ?? "Exercise").font(.headline)
                        Spacer()
                        if let sets = exercise["sets"] as? [[String: Any]], !sets.isEmpty {
                            Text("\(sets.count) \(sets.count == 1 ? "set" : "sets")").font(.footnote).foregroundStyle(GMTheme.textMuted)
                        }
                    }.accessibilityElement(children: .combine).accessibilityIdentifier("exercise-\(index)")
                }
            }
        }
    }
}
