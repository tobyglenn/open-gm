import AppIntents

// Siri and the Shortcuts app. Each action answers with what the machine actually did.

@MainActor private func gym(_ action: String, _ params: [String: Any] = [:]) async -> IntentDialog {
    IntentDialog(stringLiteral: await Remote.shared.run([(action, params)]).text)
}

enum WeightUnit: String, AppEnum {
    case lbs, kg
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Unit"
    static var caseDisplayRepresentations: [WeightUnit: DisplayRepresentation] = [.lbs: "pounds", .kg: "kilograms"]
}

struct TurnOnIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn weight on"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await gym("turn_on")) }
}
struct TurnOffIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn weight off"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await gym("turn_off")) }
}
struct AddWeightIntent: AppIntent {
    static var title: LocalizedStringResource = "Add weight"
    @Parameter(title: "Amount", requestValueDialog: "How much?") var amount: Double
    @Parameter(title: "Unit", default: .lbs) var unit: WeightUnit
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await gym("add_weight", ["delta": amount, "unit": unit.rawValue])) }
}
struct RemoveWeightIntent: AppIntent {
    static var title: LocalizedStringResource = "Remove weight"
    @Parameter(title: "Amount", requestValueDialog: "How much?") var amount: Double
    @Parameter(title: "Unit", default: .lbs) var unit: WeightUnit
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await gym("remove_weight", ["delta": amount, "unit": unit.rawValue])) }
}
struct SetWeightIntent: AppIntent {
    static var title: LocalizedStringResource = "Set weight"
    @Parameter(title: "Weight", requestValueDialog: "What weight?") var amount: Double
    @Parameter(title: "Unit", default: .lbs) var unit: WeightUnit
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await gym("set_weight", ["weight": amount, "unit": unit.rawValue])) }
}
struct PauseIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause workout"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await gym("pause")) }
}
struct ResumeIntent: AppIntent {
    static var title: LocalizedStringResource = "Resume workout"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await gym("resume")) }
}
struct SkipIntent: AppIntent {
    static var title: LocalizedStringResource = "Skip step"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: await gym("skip_step")) }
}
/// Any command, in the words you would say to the app, including two at once.
struct SayCommandIntent: AppIntent {
    static var title: LocalizedStringResource = "Run a Gym Monster command"
    @Parameter(title: "Command", requestValueDialog: "What should I tell the Gym Monster?") var command: String
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let remote = Remote.shared
        remote.poll()
        var r = remote.parse(command)
        if !r.matched { r = remote.parse(remote.settings.wakeWord + " " + command) }
        guard r.matched else { return .result(dialog: "\"\(command)\" is not a command here.") }
        let out = await remote.run(r.actions.map { a in
            var p: [String: Any] = a.params
            if !a.bands.isEmpty { p["bands"] = a.bands }
            return (a.action, p)
        })
        return .result(dialog: IntentDialog(stringLiteral: out.text))
    }
}
struct StartListeningIntent: AppIntent {
    static var title: LocalizedStringResource = "Start hands-free listening"
    static var openAppWhenRun = true  // iOS only lets the microphone start while the app is open
    @MainActor func perform() async throws -> some IntentResult { await Remote.shared.startListening(); return .result() }
}

struct GymShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SayCommandIntent(), phrases: ["Tell \(.applicationName)", "Command \(.applicationName)"], shortTitle: "Run a command", systemImageName: "text.bubble")
        AppShortcut(intent: TurnOnIntent(), phrases: ["Turn on \(.applicationName)", "\(.applicationName) weight on"], shortTitle: "Weight on", systemImageName: "power")
        AppShortcut(intent: TurnOffIntent(), phrases: ["Turn off \(.applicationName)", "\(.applicationName) weight off"], shortTitle: "Weight off", systemImageName: "poweroff")
        AppShortcut(intent: AddWeightIntent(), phrases: ["Add weight on \(.applicationName)"], shortTitle: "Add weight", systemImageName: "plus")
        AppShortcut(intent: RemoveWeightIntent(), phrases: ["Remove weight on \(.applicationName)"], shortTitle: "Remove weight", systemImageName: "minus")
        AppShortcut(intent: SetWeightIntent(), phrases: ["Set weight on \(.applicationName)"], shortTitle: "Set weight", systemImageName: "scalemass")
        AppShortcut(intent: PauseIntent(), phrases: ["Pause \(.applicationName)"], shortTitle: "Pause", systemImageName: "pause")
        AppShortcut(intent: ResumeIntent(), phrases: ["Resume \(.applicationName)"], shortTitle: "Resume", systemImageName: "play")
        AppShortcut(intent: SkipIntent(), phrases: ["Skip on \(.applicationName)"], shortTitle: "Skip", systemImageName: "forward.end")
        AppShortcut(intent: StartListeningIntent(), phrases: ["Start listening with \(.applicationName)"], shortTitle: "Listen", systemImageName: "mic")
    }
}
