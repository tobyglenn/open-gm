import AppIntents
import Foundation

// Siri and the Shortcuts app. Each action answers with what the machine actually did.

private extension AppIntent {
    @MainActor func gym(_ action: String, _ params: [String: Any] = [:]) async throws -> IntentDialog {
        if let amount = (params["weight"] ?? params["delta"]) as? Double, !amount.isFinite || amount <= 0 {
            return "Choose a positive amount."
        }
        return try await runActions([(action, params)])
    }

    @MainActor func runActions(_ actions: [WorkoutCommands.Action]) async throws -> IntentDialog {
        let remote = Remote.shared, stamp = remote.sessionID
        if remote.isSetUp && !remote.settings.demo && actions.contains(where: { $0.0 != "turn_on" && !VoiceGuard.alwaysAllowed.contains($0.0) }) {
            let names = actions.map { action, p in
                let name = action.replacingOccurrences(of: "_", with: " ")
                if let amount = p["weight"] ?? p["delta"] ?? p["to_weight"] {
                    return "\(name) \(amount) \(p["unit"] as? String ?? "")"
                }
                return name
            }.joined(separator: ", then ")
            if #available(iOS 18, *) {
                try await requestConfirmation(dialog: "Run “\(names)” on your Gym Monster? This can change real resistance.")
            } else {
                try await requestConfirmation()
            }
        }
        guard stamp == remote.sessionID, !Task.isCancelled else { return "Connection changed. Nothing was sent." }
        let out = await remote.run(actions)
        return IntentDialog(stringLiteral: (remote.settings.demo ? "Demo. " : "") + out.text)
    }
}

enum WeightUnit: String, AppEnum {
    case lbs, kg
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Unit"
    static var caseDisplayRepresentations: [WeightUnit: DisplayRepresentation] = [.lbs: "pounds", .kg: "kilograms"]
}

struct TurnOnIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn weight on"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await gym("turn_on")) }
}
struct TurnOffIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn weight off"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await gym("turn_off")) }
}
struct AddWeightIntent: AppIntent {
    static var title: LocalizedStringResource = "Add weight"
    @Parameter(title: "Amount", requestValueDialog: "How much?") var amount: Double
    @Parameter(title: "Unit", default: .lbs) var unit: WeightUnit
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await gym("add_weight", ["delta": amount, "unit": unit.rawValue])) }
}
struct RemoveWeightIntent: AppIntent {
    static var title: LocalizedStringResource = "Remove weight"
    @Parameter(title: "Amount", requestValueDialog: "How much?") var amount: Double
    @Parameter(title: "Unit", default: .lbs) var unit: WeightUnit
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await gym("remove_weight", ["delta": amount, "unit": unit.rawValue])) }
}
struct SetWeightIntent: AppIntent {
    static var title: LocalizedStringResource = "Set weight"
    @Parameter(title: "Weight", requestValueDialog: "What weight?") var amount: Double
    @Parameter(title: "Unit", default: .lbs) var unit: WeightUnit
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await gym("set_weight", ["weight": amount, "unit": unit.rawValue])) }
}
struct PauseIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause workout"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await gym("pause")) }
}
struct ResumeIntent: AppIntent {
    static var title: LocalizedStringResource = "Resume workout"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await gym("resume")) }
}
struct SkipIntent: AppIntent {
    static var title: LocalizedStringResource = "Skip step"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await gym("skip_step")) }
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
        let out = try await runActions(r.actions.map { ($0.action, $0.request) })
        return .result(dialog: out)
    }
}
struct StartListeningIntent: AppIntent {
    static var title: LocalizedStringResource = "Start hands-free listening"
    static var openAppWhenRun = true  // iOS only lets the microphone start while the app is open
    @MainActor func perform() async throws -> some IntentResult {
        let remote = Remote.shared, stamp = remote.sessionID
        if !remote.listening {
            if #available(iOS 18, *) { try await requestConfirmation(dialog: "Start listening for voice commands?") }
            else { try await requestConfirmation() }
            if stamp == remote.sessionID, !Task.isCancelled { await remote.startListening() }
        }
        return .result()
    }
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
