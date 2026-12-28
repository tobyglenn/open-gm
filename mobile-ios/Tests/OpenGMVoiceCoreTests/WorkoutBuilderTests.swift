import XCTest
@testable import OpenGMVoiceCore

final class WorkoutBuilderTests: XCTestCase {
    private func status(_ provider: String = "Claude", enabled: Bool = true) -> [String: Any] {
        ["enabled": enabled, "provider": provider, "reason": enabled ? "" : "Connect a subscription.", "unit": "lbs"]
    }

    private func preview(preset: Int = -1, quantity: Int = 8, weight: Double = 12.5, rest: Int = 45, dimension: String = "reps") -> [String: Any] {
        let row: [String: Any] = ["reps": quantity, "unit": dimension, "weight": weight, "rest": rest]
        return ["draft_id": "d1", "name": "Half weight", "unit": "lbs", "summary": "A workout",
                "warnings": ["Check the weight."], "exercises": [["name": "Cable row", "preset_id": preset, "sets": [row]]]]
    }

    func testBuilderOnlyOffersKnownConnectedSubscriptions() throws {
        for name in ["ChatGPT", "Claude", "Google Antigravity"] {
            let state = try WorkoutBuilder.Status(status(name))
            XCTAssertTrue(state.enabled)
            XCTAssertEqual(state.provider, name)
        }
        let disconnected = try WorkoutBuilder.Status(["enabled": false, "reason": "No subscription"])
        XCTAssertFalse(disconnected.enabled)
        XCTAssertThrowsError(try WorkoutBuilder.Status(status("Other")))
        XCTAssertThrowsError(try WorkoutBuilder.Status(["enabled": 1, "provider": "Claude", "unit": "lbs"]))
        XCTAssertThrowsError(try WorkoutBuilder.Status(["enabled": true, "provider": "Claude"]))
    }

    func testBuilderRejectsMissingSetsInvalidUnitsOrNonCustomPresets() throws {
        for value in [[:], preview(preset: 0), preview(quantity: -1), preview(weight: -1), preview(rest: -1),
                      preview(dimension: "time"), preview(weight: Double.infinity), preview().merging(["exercises": []]) { _, v in v }] as [[String: Any]] {
            XCTAssertThrowsError(try WorkoutBuilder.Draft.read(value))
        }
        let value = try WorkoutBuilder.Draft.read(preview(dimension: "sec"))
        XCTAssertEqual(value.exercises.first?.sets.first?.rest, 45)
        XCTAssertEqual(value.exercises.first?.sets.first?.weight, 12.5)
        XCTAssertEqual(value.exercises.first?.sets.first?.unit, "sec")
        XCTAssertEqual(value.warnings, ["Check the weight."])
    }

    @MainActor func testProviderChangeOrExpiryNeverSubmitsThePrompt() async throws {
        let enabled = try WorkoutBuilder.Status(status())
        for state in [status("ChatGPT"), status(enabled: false), status().merging(["unit": "kg"]) { _, v in v }] {
            var requests: [String] = []
            let builder = WorkoutBuilder { method, path, body in
                requests.append(method + " " + path)
                XCTAssertNil(body)
                return state
            }
            do { _ = try await builder.draft(prompt: "Use my last workout", approved: enabled); XCTFail("Changed subscription accepted") }
            catch { XCTAssertTrue(error is LinkError) }
            XCTAssertEqual(requests, ["GET api/v1/workout-builder/status"])
        }
        let blocked = WorkoutBuilder { _, _, _ in XCTFail("Unexpected request"); return [:] }
        for prompt in ["", "   ", String(repeating: "a", count: 2001)] {
            do { _ = try await blocked.draft(prompt: prompt, approved: enabled); XCTFail("Invalid prompt accepted") }
            catch { XCTAssertTrue(error is LinkError) }
        }
    }

    @MainActor func testDraftAndSaveAreSeparateNoRetriesOrMachineCommands() async throws {
        var calls: [String] = []
        let builder = WorkoutBuilder { method, path, body in
            calls.append(path)
            switch path {
            case "api/v1/workout-builder/status":
                XCTAssertEqual(method, "GET")
                XCTAssertNil(body)
                return self.status()
            case "api/v1/workout-builder/draft":
                XCTAssertEqual(method, "POST")
                XCTAssertEqual(body?.count, 3)
                XCTAssertEqual(body?["consent"] as? Bool, true)
                XCTAssertEqual(body?["prompt"] as? String, "50% of my last workout")
                XCTAssertEqual(body?["provider"] as? String, "Claude")
                return self.preview()
            case "api/v1/workout-builder/save":
                XCTAssertEqual(method, "POST")
                XCTAssertEqual(body?.count, 1)
                XCTAssertEqual(body?["draft_id"] as? String, "d1")
                throw URLError(.timedOut)
            default: XCTFail("Unexpected route"); return [:]
            }
        }
        let plan = try await builder.draft(prompt: " 50% of my last workout ", approved: WorkoutBuilder.Status(status()))
        XCTAssertEqual(calls, ["api/v1/workout-builder/status", "api/v1/workout-builder/draft"])
        do { _ = try await builder.save(plan); XCTFail("No save receipt received") }
        catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
        XCTAssertEqual(calls.filter { $0.hasSuffix("/save") }.count, 1)
        let invalid = WorkoutBuilder { _, _, _ in ["saved": true] }
        do { _ = try await invalid.save(plan); XCTFail("Incomplete save receipt accepted") }
        catch { XCTAssertTrue(error is LinkError) }
        let confirmed = WorkoutBuilder { _, _, _ in ["saved": true, "name": "Half weight", "code": "demo-confirmed"] }
        let result = try await confirmed.save(plan)
        XCTAssertEqual(result.code, "demo-confirmed")
    }
}
