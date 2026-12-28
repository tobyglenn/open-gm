import SwiftUI

/// Keep the usual Coach chat and the connected subscription separate.
struct WorkoutBuilderEntry: View {
    @ObservedObject var remote: Remote
    @State private var status: WorkoutBuilder.Status?
    @State private var problem = ""
    @State private var checking = false
    @State private var refresh = UUID()
    @State private var presentation: Presentation?
    @State private var owner: UUID?

    private struct Presentation: Identifiable {
        let id = UUID()
        let status: WorkoutBuilder.Status
    }

    var body: some View {
        GMCard {
            HStack(alignment: .center) {
                Label("Workout builder", systemImage: "dumbbell.fill").font(.headline)
                Spacer()
                if checking { ProgressView() }
                else {
                    Button { refresh = UUID() } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                    }.accessibilityLabel("Check subscription").accessibilityIdentifier("checkBuilder")
                }
            }
            if let status, status.enabled {
                Text("\(status.provider) on your computer · \(status.unit)")
                    .font(.subheadline).foregroundStyle(GMTheme.textMuted)
                Text("Describe a workout, review each set, then decide whether to save it. Hands-free commands stop while you plan.")
                    .font(.footnote).foregroundStyle(GMTheme.textMuted)
            } else if !checking {
                Text(problem.isEmpty ? "Connect ChatGPT, Claude or Antigravity in Open Manager on your computer." : problem)
                    .font(.footnote).foregroundStyle(GMTheme.textMuted).accessibilityIdentifier("builderUnavailable")
            }
            if remote.mayBeLoaded || remote.changingConnectionUnsafe {
                Text("Finish your set and turn off the weight before planning.").font(.footnote).foregroundStyle(GMTheme.amber)
            }
            BigBtn("Build by voice", GMTheme.sky, icon: "waveform") {
                guard let status, status.enabled else { return }
                let next = Presentation(status: status)
                guard remote.beginPlanning(next.id) else { return }
                owner = next.id
                presentation = next
            }
            .disabled(checking || status?.enabled != true || remote.mayBeLoaded || remote.changingConnectionUnsafe || remote.enrolling)
            .accessibilityIdentifier("buildByVoice")
        }
        .task(id: refresh) {
            guard !remote.settings.demo, remote.managerReady else { return }
            checking = true
            status = nil
            problem = ""
            defer { if !Task.isCancelled { checking = false } }
            do {
                let info = try await remote.workoutBuilder().status()
                guard !Task.isCancelled else { return }
                status = info
                if !info.enabled { problem = info.reason }
            } catch {
                if !Task.isCancelled { problem = "Check Open Manager and its desktop subscription. \(error.localizedDescription)" }
            }
        }
        .sheet(item: $presentation, onDismiss: { release(); refresh = UUID() }) { selection in
            WorkoutBuilderPanel(remote: remote, id: selection.id, status: selection.status)
        }
    }

    private func release() {
        if let owner { remote.finishPlanning(owner) }
        owner = nil
    }
}

private struct WorkoutBuilderPanel: View {
    let remote: Remote
    let id: UUID
    let status: WorkoutBuilder.Status
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var speech = WorkoutDictation()
    @State private var prompt = ""
    @State private var beforeSpeech = ""
    @State private var reviewed = ""
    @State private var askProvider = false
    @State private var askSave = false
    @State private var draft: WorkoutBuilder.Draft?
    @State private var receipt: WorkoutBuilder.Receipt?
    @State private var operation: Task<Void, Never>?
    @State private var saveAttempted = false
    @State private var note = ""
    @FocusState private var editing: Bool

    private var text: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var saving: Bool { operation != nil && saveAttempted }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let receipt {
                        GMCard {
                            Label("Saved to Speediance", systemImage: "checkmark.circle.fill")
                                .font(.title3.bold()).foregroundStyle(GMTheme.green).accessibilityIdentifier("workoutSaved")
                            Text(receipt.name).font(.headline)
                            Text("Workout code \(receipt.code)").font(.subheadline.monospaced()).textSelection(.enabled)
                            Text("Open your workouts in Speediance to find it. The machine has not started.")
                                .font(.footnote).foregroundStyle(GMTheme.textMuted)
                        }
                    } else if let draft { preview(draft) }
                    else { request }
                    if !note.isEmpty {
                        Text(note).font(.subheadline).foregroundStyle(GMTheme.amber).accessibilityIdentifier("builderMessage")
                    }
                }
                .padding(16).frame(maxWidth: 720)
            }
            .frame(maxWidth: .infinity).background(GMTheme.bg)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(draft == nil ? "Build by voice" : receipt == nil ? "Review workout" : "Workout saved")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(saving).accessibilityIdentifier("closeBuilder")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Hide keyboard") { editing = false }
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .preferredColorScheme(.dark)
        .privacySensitive()
        .onChange(of: phase) { if phase == .background { speech.cancel() } }
        .onChange(of: speech.transcript) {
            guard !speech.transcript.isEmpty else { return }
            prompt = [beforeSpeech, speech.transcript].filter { !$0.isEmpty }.joined(separator: " ")
        }
        .onReceive(remote.$mayBeLoaded) { if $0 { speech.cancel(); dismiss() } }
        .onDisappear { speech.cancel(); operation?.cancel(); remote.finishPlanning(id) }
        .alert("Send to \(status.provider)?", isPresented: $askProvider) {
            Button("Cancel", role: .cancel) { reviewed = "" }
            Button("Send request") {
                guard text == reviewed, !reviewed.isEmpty, operation == nil, !speech.active else { return }
                create(reviewed)
            }
        } message: {
            Text("Open Manager will send your edited text and instructions to \(status.provider) to interpret this workout request. Anything personal in your text is included. Your desktop subscription usage applies. Audio stays on this device. Your workout history and Health records are not attached.")
        }
        .alert("Save to Speediance?", isPresented: $askSave) {
            Button("Cancel", role: .cancel) {}
            Button("Save workout") { if let draft { save(draft) } }
        } message: {
            Text("Add “\(draft?.name ?? "this workout")” to the Speediance account connected to Open Manager? Check every weight and rest period first. Saving will not start the machine.")
        }
    }

    private var request: some View {
        GMCard {
            Label(status.provider, systemImage: "desktopcomputer").font(.headline)
            Text("Speak or type a request. Review the text before sharing. Voice control is off and stays off after you leave.")
                .font(.subheadline).foregroundStyle(GMTheme.textMuted)
            BigBtn(speech.recording ? "Stop dictation" : speech.preparing ? "Cancel dictation" : "Dictate request",
                   speech.active ? GMTheme.amber : GMTheme.surfaceAlt, icon: speech.active ? "stop.fill" : "mic.fill") {
                editing = false
                if speech.active { speech.stop() }
                else {
                    note = ""
                    beforeSpeech = text
                    speech.start()
                }
            }
            .disabled(operation != nil).accessibilityIdentifier("dictateWorkout")
            if !speech.note.isEmpty { Text(speech.note).font(.footnote).foregroundStyle(GMTheme.amber) }
            TextField("Describe the workout…", text: $prompt, axis: .vertical)
                .focused($editing).lineLimit(3...10).padding(12)
                .background(GMTheme.bg, in: RoundedRectangle(cornerRadius: 12))
                .disabled(speech.active || operation != nil).accessibilityIdentifier("workoutPrompt")
            if text.isEmpty {
                Button("Use my last workout, custom weights at 50%") {
                    prompt = "Use my last workout, custom weights at 50%"
                }
                .font(.subheadline.bold()).foregroundStyle(GMTheme.sky).multilineTextAlignment(.leading)
                .frame(minHeight: 44).disabled(speech.active || operation != nil).accessibilityIdentifier("halfWeightExample")
            }
            if text.count > 2000 { Text("Keep the request under 2,000 characters.").foregroundStyle(GMTheme.amber) }
            BigBtn(operation == nil ? "Create draft" : "Creating draft…", GMTheme.green, icon: "list.bullet.rectangle") {
                editing = false
                reviewed = text
                askProvider = true
            }
            .disabled(text.isEmpty || text.count > 2000 || speech.active || operation != nil)
            .accessibilityIdentifier("createWorkoutDraft")
            Text("Your computer calculates weights from the available records. Nothing is saved until you approve the preview.")
                .font(.footnote).foregroundStyle(GMTheme.textMuted)
        }
    }

    @ViewBuilder private func preview(_ draft: WorkoutBuilder.Draft) -> some View {
        GMCard {
            Text(draft.name).font(.title2.bold()).accessibilityIdentifier("draftName")
            if !draft.summary.isEmpty { Text(draft.summary).font(.subheadline) }
            ForEach(Array(draft.warnings.enumerated()), id: \.offset) { _, warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(GMTheme.amber)
            }
        }
        ForEach(Array(draft.exercises.enumerated()), id: \.offset) { index, exercise in
            GMCard {
                Text(exercise.name).font(.headline)
                ForEach(Array(exercise.sets.enumerated()), id: \.offset) { number, entry in
                    if number > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Set \(number + 1) · \(entry.weight.formatted(.number.precision(.fractionLength(0...6)))) \(draft.unit)")
                            .font(.body.weight(.semibold)).accessibilityIdentifier("draftSet-\(index)-\(number)")
                        Text("\(entry.reps) \(entry.unit) · Rest \(entry.rest) sec").font(.subheadline).foregroundStyle(GMTheme.textMuted)
                    }
                }
            }
        }
        Text("Check each set and choose a load you can handle safely.").font(.footnote).foregroundStyle(GMTheme.textMuted)
        BigBtn(saving ? "Saving…" : "Save to Speediance", GMTheme.green, icon: "square.and.arrow.down") { askSave = true }
            .disabled(saveAttempted || operation != nil).accessibilityIdentifier("saveWorkout")
        Button("Edit request") { draftBack() }
            .frame(minHeight: 44).disabled(operation != nil).accessibilityIdentifier("editWorkout")
    }

    private func draftBack() {
        draft = nil
        saveAttempted = false
        note = ""
    }

    private func create(_ approved: String) {
        note = ""
        reviewed = ""
        operation = Task {
            defer { operation = nil }
            do {
                let parsed = try await remote.workoutBuilder(id).draft(prompt: approved, approved: status)
                guard !Task.isCancelled else { return }
                draft = parsed
            } catch { if !Task.isCancelled { note = error.localizedDescription } }
        }
    }

    private func save(_ value: WorkoutBuilder.Draft) {
        guard !saveAttempted, operation == nil else { return }
        note = ""
        saveAttempted = true
        operation = Task {
            defer { operation = nil }
            do {
                let saved = try await remote.workoutBuilder(id).save(value)
                guard !Task.isCancelled else { return }
                receipt = saved
            } catch {
                if !Task.isCancelled { note = "\(error.localizedDescription) Check Speediance before creating another draft. This save will not be repeated." }
            }
        }
    }
}
