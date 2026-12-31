import Foundation

/// What the Gym Monster is showing, and so which layout the app shows. Android has the same rules; both are tested with contracts/machine-scenes.json.
public enum MachineScene: String, CaseIterable {
    case offline, home, lift, set, rest, pilates, rowing, workout, other

    public init(_ state: [String: Any]?) {
        guard let state, state["controller_ready"] as? Bool != false else { self = .offline; return }
        let page = state["page"] as? String, mode = state["mode"] as? String
        switch (page, mode) {
        case ("home", _): self = .home
        case ("rest", _): self = .rest
        case (_, "pilates"): self = .pilates
        case (_, "rowing"): self = .rowing
        case (_, "guided"), ("workout", _): self = .workout
        // Between "on" and "off" the machine is still in the set, and nothing can be adjusted.
        case ("lift", _): self = state["weight_on"] as? Bool == false ? .lift : .set
        default: self = .other
        }
    }
}

/// The numbers of the workout in progress. A value the machine doesn't show is nil.
public struct WorkoutProgress: Equatable {
    public let exercise: String?, next: String?
    public let set: Int?, sets: Int?, reps: Int?, target: Int?
    public let volume: Double?, calories: Double?, seconds: Int?

    public init(_ state: [String: Any]?) {
        let w = state?["workout"] as? [String: Any] ?? [:]
        func text(_ k: String) -> String? { (w[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func number(_ k: String) -> Double? { (w[k] as? NSNumber)?.doubleValue }
        func whole(_ k: String) -> Int? { number(k).flatMap { Int(exactly: $0) } }
        exercise = text("exercise") ?? (state?["exercise_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        next = text("next_exercise")
        set = whole("set"); sets = whole("sets"); reps = whole("reps"); target = whole("reps_target")
        volume = number("volume"); calories = number("calories"); seconds = whole("seconds")
    }

    public var clock: String? {
        seconds.map { $0 >= 3600 ? String(format: "%d:%02d:%02d", $0 / 3600, $0 / 60 % 60, $0 % 60) : String(format: "%d:%02d", $0 / 60, $0 % 60) }
    }
}
