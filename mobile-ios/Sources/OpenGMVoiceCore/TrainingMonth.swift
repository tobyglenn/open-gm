import Foundation

struct TrainingMonth {
    struct Item: Identifiable {
        let id: String
        let title: String
        let date: String
        let status: String
        let sessionID: String?
        let workoutCode: String?
        var detailPath: String? {
            if let sessionID { return "api/v1/history/sessions/\(sessionID)" }
            if let workoutCode { return "api/v1/workouts/\(workoutCode)" }
            return nil
        }
        let minutes: Double?
        let volume: Double?
        let calories: Double?

        init(id: String, date: String, data: [String: Any], completed: Bool) {
            self.id = id
            self.date = date
            title = data["title"] as? String ?? data["name"] as? String ?? "Workout"
            status = completed ? "done" : data["status"] as? String ?? "planned"
            func key(_ field: String, maxLength: Int) -> String? {
                let raw = data[field] as? String ?? (data[field] as? NSNumber)?.stringValue ?? ""
                guard (1...maxLength).contains(raw.count),
                      raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
                return raw
            }
            sessionID = completed && data["source"] as? String == "speediance" ? key("id", maxLength: 100) : nil
            workoutCode = completed ? nil : key("code", maxLength: 128)
            minutes = (data["duration_min"] as? NSNumber)?.doubleValue
            volume = (data["volume"] as? NSNumber)?.doubleValue
            calories = (data["calories"] as? NSNumber)?.doubleValue
        }
    }

    static func savedWorkouts(_ data: [String: Any]) throws -> [Item] {
        guard let rows = data["workouts"] as? [[String: Any]] else { throw LinkError("Open Manager did not send workouts.") }
        return rows.enumerated().map { Item(id: "saved-\($0.offset)", date: "", data: $0.element, completed: false) }
    }

    var days: [String: [Item]]
    let unit: String

    init(_ data: [String: Any], expected: String) throws {
        guard data["month"] as? String == expected, let raw = data["days"] as? [String: [String: Any]] else {
            throw LinkError("Open Manager returned an unexpected month.")
        }
        unit = data["unit"] as? String ?? ""
        days = [:]
        for (date, rows) in raw where date.hasPrefix(expected + "-") && date.count == 10 {
            let done = rows["done"] as? [[String: Any]] ?? []
            let planned = (rows["planned"] as? [[String: Any]] ?? []).filter { $0["status"] as? String != "done" }
            let items = (done + planned).enumerated().map { index, entry in
                Item(id: "\(date)-\(index)", date: date, data: entry, completed: index < done.count)
            }
            if !items.isEmpty { days[date] = items }
        }
    }

    static var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.locale = .current
        result.timeZone = .current
        return result
    }

    static func key(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    static func day(_ date: Date) -> String {
        key(date) + String(format: "-%02d", calendar.component(.day, from: date))
    }

    static func start(_ date: Date) -> Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }

    /// Includes leading blanks using this device’s first weekday.
    static func cells(_ month: Date) -> [Date?] {
        let cal = calendar, first = start(month)
        let offset = (cal.component(.weekday, from: first) + 7 - cal.firstWeekday) % 7
        let count = cal.range(of: .day, in: .month, for: first)?.count ?? 0
        return Array(repeating: nil, count: offset) + (0..<count).map { cal.date(byAdding: .day, value: $0, to: first) }
    }
}

extension SampleTraining {
    static let workouts = ["workouts": [["name": "Upper body", "code": "upper"], ["name": "Lower body", "code": "lower"]]]

    static func month(_ date: Date, today: Date = Date()) -> [String: Any] {
        let key = TrainingMonth.key(date)
        var days: [String: [String: Any]] = [:]
        let log: [(Int, String, Int, Int, Int)] = [
            (-5, "Rowing", 22, 0, 132), (-3, "Full body", 38, 3050, 218),
            (-2, "Lower body", 39, 3200, 223), (-1, "Walking", 30, 0, 131),
            (0, "Upper body", 36, 2400, 184), (1, "Pilates", 0, 0, 0), (3, "Lower body", 0, 0, 0)
        ]
        for (offset, title, duration, volume, calories) in log {
            guard let d = TrainingMonth.calendar.date(byAdding: .day, value: offset, to: today),
                  TrainingMonth.key(d) == key else { continue }
            let day = TrainingMonth.day(d)
            var row: [String: Any] = [
                "title": title, "status": offset > 0 ? "planned" : "done", "duration_min": duration,
                "volume": volume, "calories": calories, "id": "sample-\(offset)",
                "source": volume > 0 ? "speediance" : "manual"
            ]
            if offset == 3 { row["code"] = "lower" }
            days[day] = offset > 0 ? ["planned": [row]] : ["done": [row]]
        }
        return ["month": key, "unit": "lbs", "days": days]
    }

    static func session(_ item: TrainingMonth.Item) -> [String: Any] {
        let exercises: [(String, Int, Int, Int)]
        switch item.title {
        case "Lower body": exercises = [("Squat", 4, 10, 50), ("Romanian deadlift", 3, 10, 40)]
        case "Full body": exercises = [("Squat", 4, 10, 50), ("Standing chest press", 3, 10, 35)]
        default: exercises = [("Barbell bench press", 3, 8, 55), ("Cable row", 3, 8, 45)]
        }
        return [
            "title": item.title, "date": item.date, "minutes": item.minutes ?? 0, "volume": item.volume ?? 0,
            "calories": item.calories ?? 0, "unit": "lbs",
            "exercises": exercises.map { name, sets, reps, weight in
                ["name": name, "sets": Array(repeating: ["reps": reps, "weight": weight], count: sets)] as [String: Any]
            }
        ]
    }
}
