import Foundation
import HealthKit

/// Reads the last 30 days from Apple Health and shapes them for Open Manager's /health/import. Read-only.
enum HealthSync {
    private static let store = HKHealthStore()
    private static let quantities: [(HKQuantityTypeIdentifier, String, HKUnit, String, Double)] = [
        (.restingHeartRate, "resting_hr", HKUnit.count().unitDivided(by: .minute()), "bpm", 1),
        (.heartRateVariabilitySDNN, "hrv", .secondUnit(with: .milli), "ms", 1),
        (.bodyMass, "body_weight", .gramUnit(with: .kilo), "kg", 1),
        (.bodyFatPercentage, "body_fat", .percent(), "%", 100),
        (.vo2Max, "vo2max", HKUnit.literUnit(with: .milli).unitDivided(by: .gramUnit(with: .kilo)).unitDivided(by: .minute()), "ml/kg/min", 1),
    ]
    static var available: Bool { HKHealthStore.isHealthDataAvailable() }

    static func ask() async throws {
        var types: Set<HKObjectType> = Set(quantities.map { HKQuantityType($0.0) })
        types.formUnion([HKQuantityType(.stepCount), HKCategoryType(.sleepAnalysis), HKObjectType.workoutType(),
                         HKQuantityType(.activeEnergyBurned), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceCycling)])
        try await store.requestAuthorization(toShare: [], read: types)
    }

    static func collect(days: Int = 30) async throws -> [String: Any] {
        let now = Date()
        let from = Calendar.current.date(byAdding: .day, value: 1 - max(1, days), to: Calendar.current.startOfDay(for: now))!
        let range = HKQuery.predicateForSamples(withStart: from, end: now, options: [.strictStartDate, .strictEndDate])
        let iso = ISO8601DateFormatter()
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
        var metrics: [[String: Any]] = []
        func metric(_ key: String, _ value: Double, _ unit: String, _ at: Date) {
            metrics.append(["metric_key": key, "value": (value * 100).rounded() / 100, "unit": unit, "recorded_at": iso.string(from: at)])
        }
        for (id, key, unit, label, scale) in quantities {
            let q = HKSampleQueryDescriptor(predicates: [.quantitySample(type: HKQuantityType(id), predicate: range)], sortDescriptors: [SortDescriptor(\.endDate)])
            for s in try await q.result(for: store) { metric(key, s.quantity.doubleValue(for: unit) * scale, label, s.endDate) }
        }
        // Apple merges phone and watch steps itself when asked for daily totals.
        let steps = HKStatisticsCollectionQueryDescriptor(predicate: .quantitySample(type: HKQuantityType(.stepCount), predicate: range), options: .cumulativeSum,
                                                          anchorDate: from, intervalComponents: DateComponents(day: 1))
        let all = try await steps.result(for: store)
        all.enumerateStatistics(from: from, to: now) { s, _ in
            if let n = s.sumQuantity()?.doubleValue(for: .count()) { metric("steps", n, "steps", s.startDate.addingTimeInterval(12 * 3600)) }
        }
        let sleep = HKSampleQueryDescriptor(predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: range)], sortDescriptors: [SortDescriptor(\.startDate)])
        let asleep = Set(HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue))
        let nights = Dictionary(grouping: (try await sleep.result(for: store)).filter { asleep.contains($0.value) }) {
            // Evening sleep stages and the following morning belong to a single night.
            day.string(from: Calendar.current.date(byAdding: .hour, value: 6, to: $0.endDate) ?? $0.endDate)
        }
        for (_, parts) in nights {
            // Phone and watch may both report the same hours, so overlapping stretches count once.
            var total = 0.0, end = Date.distantPast
            for p in parts.sorted(by: { $0.startDate < $1.startDate }) where p.endDate > end { total += p.endDate.timeIntervalSince(max(end, p.startDate)); end = p.endDate }
            metric("sleep_hours", total / 3600, "h", end)
        }
        let workouts = HKSampleQueryDescriptor(predicates: [.workout(range)], sortDescriptors: [SortDescriptor(\.startDate)])
        var activities: [[String: Any]] = []
        for w in try await workouts.result(for: store) {
            let kind = kinds[w.workoutActivityType] ?? "workout"
            let meters = [HKQuantityTypeIdentifier.distanceWalkingRunning, .distanceCycling].compactMap { w.statistics(for: HKQuantityType($0))?.sumQuantity()?.doubleValue(for: .meter()) }.reduce(0, +)
            let kcal = w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie()) ?? 0
            activities.append(["external_id": "hk-\(w.uuid.uuidString)", "activity_type": kind, "title": kind.capitalized, "activity_date": day.string(from: w.startDate),
                               "started_at": iso.string(from: w.startDate), "duration_min": Int(w.duration / 60), "distance_m": meters.rounded(), "calories": kcal.rounded()])
        }
        return ["source": "apple_health", "metrics": metrics, "activities": activities]
    }

    private static let kinds: [HKWorkoutActivityType: String] = [.running: "run", .cycling: "ride", .walking: "walk", .hiking: "hike", .rowing: "row", .swimming: "swim",
                                                                 .traditionalStrengthTraining: "strength", .functionalStrengthTraining: "strength"]
}
