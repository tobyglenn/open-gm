import Foundation

/// Fictional examples for practicing offline. No manager, machine or Health data is used.
enum SampleTraining {
    static var dashboard: [String: Any] {
        [
            "unit": "lbs", "window_days": 7,
            "today": ["sessions": 1, "duration_min": 36, "volume": 2400, "calories": 184],
            "stats": [
                "streak_days": 4, "sessions_this_week": 5, "duration_min_this_week": 165,
                "calories_this_week": 888, "volume_this_week": 8650,
                "prs": ["Cable row": 45, "Barbell bench press": 55],
                "sets_per_muscle": ["chest": 11, "back": 10, "legs": 8, "shoulders": 6, "arms": 4]
            ]
        ]
    }

    static var health: [String: Any] {
        let metrics: [(String, String, [Double])] = [
            ("sleep_hours", "h", [6.7, 7.1, 7.8, 7, 6.4, 8.1, 7.6]),
            ("resting_hr", "bpm", [61, 60, 59, 61, 60, 57, 58]),
            ("hrv", "ms", [53, 58, 54, 57, 50, 64, 62]),
            ("steps", "steps", [7091, 6244, 8109, 5442, 9103, 8088, 6420])
        ]
        var latest: [String: [String: Any]] = [:]
        var series: [String: [[Any]]] = [:]
        for (key, unit, values) in metrics {
            latest[key] = ["unit": unit, "value": values.last ?? 0]
            series[key] = values.enumerated().map { ["Day \($0.offset + 1)", $0.element] }
        }
        return [
            "readiness": [
                "score": 82, "label": "Good",
                "reasons": ["Sleep was close to your weekly average.", "Your resting heart rate is below your usual level."]
            ],
            "metrics": latest, "series": series
        ]
    }

    static let prompts = ["Make tomorrow lighter", "Plan a short session", "Move a missed workout"]

    static func answer(_ message: String) -> String {
        let q = message.lowercased()
        if ["pain", "hurt", "injur", "sore"].contains(where: q.contains) {
            return "If a movement hurts, stop. Ask a qualified professional before resuming. This example cannot assess an injury."
        }
        if ["light", "tired", "sleep", "recover", "rest"].contains(where: q.contains) {
            return "Try an easy day tomorrow. Start with a short warm-up, then do two comfortable sets of rows and presses. Leave a few reps in reserve and rest between sets."
        }
        if ["miss", "skip", "move"].contains(where: q.contains) {
            return "In this sample week, move the missed session to Friday and keep Thursday for recovery. There’s no need to double up."
        }
        if ["short", "plan", "workout", "session", "week"].contains(where: q.contains) {
            return "Here’s a 20-minute example. Warm up for five minutes, alternate gentle rows and presses for ten minutes, then cool down for five. Choose a comfortable resistance."
        }
        return "I can show a sample plan, make tomorrow lighter or move a missed workout. Connect to your own Open Manager to use your history and save changes."
    }
}
