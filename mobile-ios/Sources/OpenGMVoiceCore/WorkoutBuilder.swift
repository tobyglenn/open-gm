import Foundation

/// Planning only talks to Open Manager. It has no transport for machine control.
struct WorkoutBuilder {
    struct Status: Equatable {
        let enabled: Bool
        let provider: String
        let reason: String
        let unit: String

        init(_ row: [String: Any]) throws {
            guard let value = row["enabled"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                throw LinkError("Update Open Manager to check workout builder access.")
            }
            enabled = value.boolValue
            provider = (row["provider"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            reason = (row["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            unit = row["unit"] as? String ?? ""
            if enabled && (!["ChatGPT", "Claude", "Google Antigravity"].contains(provider) ||
                           !["lbs", "kg"].contains(unit)) {
                throw LinkError("Check the connected subscription and weight unit in Open Manager.")
            }
        }
    }

    struct Draft: Decodable, Identifiable {
        let draft_id: String
        let name: String
        let unit: String
        let exercises: [Exercise]
        let summary: String
        let warnings: [String]
        var id: String { draft_id }

        struct Exercise: Decodable {
            let name: String
            let sets: [Entry]
            let preset_id: Int
        }

        struct Entry: Decodable {
            let reps: Int
            let weight: Double
            let unit: String
            let rest: Int
        }

        static func read(_ row: [String: Any]) throws -> Draft {
            let invalid = LinkError("The draft is missing workout details. Check Open Manager and create a new draft.")
            guard JSONSerialization.isValidJSONObject(row),
                  let value = try? JSONDecoder().decode(Draft.self, from: JSONSerialization.data(withJSONObject: row)),
                  !value.draft_id.isEmpty, !value.name.isEmpty, ["lbs", "kg"].contains(value.unit),
                  !value.exercises.isEmpty, value.exercises.allSatisfy({ exercise in
                      exercise.preset_id == -1 && !exercise.name.isEmpty && !exercise.sets.isEmpty && exercise.sets.allSatisfy {
                          $0.weight.isFinite && $0.weight >= 0 && $0.reps > 0 &&
                          ["reps", "sec"].contains($0.unit) && $0.rest >= 0
                      }
                  }) else { throw invalid }
            return value
        }
    }

    struct Receipt {
        let name: String
        let code: String
    }

    private let request: @MainActor (String, String, [String: Any]?) async throws -> [String: Any]

    init(request: @escaping @MainActor (String, String, [String: Any]?) async throws -> [String: Any]) {
        self.request = request
    }

    func status() async throws -> Status {
        try await Status(request("GET", "api/v1/workout-builder/status", nil))
    }

    func draft(prompt: String, approved: Status) async throws -> Draft {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 2000 else { throw LinkError("Enter a request of up to 2,000 characters.") }
        guard approved.enabled else { throw LinkError("Connect a subscription in Open Manager first.") }
        // Check again after consent, before releasing the text to the selected provider.
        let fresh = try await status()
        guard fresh.enabled, fresh.provider == approved.provider, fresh.unit == approved.unit else {
            throw LinkError("The connection or weight unit changed. Check Open Manager and review the request again.")
        }
        try Task.checkCancellation()
        let result = try await request("POST", "api/v1/workout-builder/draft",
                                       ["prompt": text, "provider": approved.provider, "consent": true])
        return try Draft.read(result)
    }

    func save(_ draft: Draft) async throws -> Receipt {
        try Task.checkCancellation()
        let result = try await request("POST", "api/v1/workout-builder/save", ["draft_id": draft.id])
        guard let saved = result["saved"] as? NSNumber, CFGetTypeID(saved) == CFBooleanGetTypeID(), saved.boolValue,
              let name = result["name"] as? String, !name.isEmpty,
              let code = result["code"] as? String, !code.isEmpty else {
            throw LinkError("No save confirmation arrived. Check your Speediance workouts before trying again.")
        }
        return Receipt(name: name, code: code)
    }
}
