import Foundation
import XCTest
@testable import OpenGMApp

final class DesktopTests: XCTestCase {
    @MainActor func testAnOpenPanelDoesNotStopQuitting() {
        let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
        XCTAssertTrue(window.preventsApplicationTerminationWhenModal)
        window.contentView?.addSubview(QuitsWhileOpen.Probe())
        XCTAssertFalse(window.preventsApplicationTerminationWhenModal)
    }

    func testWorkoutPreviewKeepsEveryOccurrence() throws {
        let exercises: [[String: Any]] = (0..<34).map { i in
            ["exercise_id": i % 17, "name": "Move \(i % 17)", "sets": Array(repeating: ["reps": 8], count: i % 4)]
        }
        let rows = try WorkoutPreviewRow.rows(J(["name": "Warrior 2", "exercises": exercises]))
        XCTAssertEqual(rows.map(\.name), (0..<34).map { "Move \($0 % 17)" })
        XCTAssertEqual(rows.map(\.sets), (0..<34).map { $0 % 4 })
        XCTAssertTrue(try WorkoutPreviewRow.rows(J(["exercises": []])).isEmpty)
        XCTAssertThrowsError(try WorkoutPreviewRow.rows(J(["exercises": 34])))
    }

    @MainActor func testInstallerReceiptsAndTargets() async {
        XCTAssertTrue(HelperInstaller.installed(0, "Performing Streamed Install\nSuccess\n"))
        XCTAssertFalse(HelperInstaller.installed(1, "Success"))
        XCTAssertFalse(HelperInstaller.installed(0, "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE]"))
        XCTAssertFalse(HelperInstaller.installed(0, ""))
        XCTAssertTrue(HelperInstaller.launched(0, "Starting: Intent { cmp=com.opengm.helper/.SetupActivity }"))
        XCTAssertFalse(HelperInstaller.launched(0, "Starting: Intent\nError type 3\nError: Activity class does not exist."))
        XCTAssertEqual(HelperInstaller.serial(host: "192.168.1.30", port: "37124"), "192.168.1.30:37124")
        XCTAssertNil(HelperInstaller.serial(host: "192.168.1.30", port: "0"))
        XCTAssertNil(HelperInstaller.serial(host: "example.org", port: "37124"))
        XCTAssertNotNil(TrustedHelper(host: "gym.local", port: "8765", token: "sample_123-456"))
        XCTAssertNil(TrustedHelper(host: "gym.local", port: "8765", token: "invalid token"))
        XCTAssertNil(TrustedHelper(host: "gym.local", port: "8765", token: "short"))
        XCTAssertNil(TrustedHelper(host: "public.example", port: "8765", token: "sample_123-456"))
        let controller = AppController(startServices: false)
        controller.helperHost = "gym.local"
        controller.helperToken = "sample_123-456"
        XCTAssertTrue(controller.activeToken.isEmpty)
    }

    func testBoundAddressOnly() throws {
        XCTAssertEqual(ManagerProcess.port(from: "OPENGM_READY 59103"), 59103)
        for bad in ["", "OPENGM_READY 0", "READY 105", "OPENGM_READY 65536", "OPENGM_READY 12?key"] {
            XCTAssertNil(ManagerProcess.port(from: bad))
        }
        XCTAssertEqual(try ManagerProcess.testingAddress("http://localhost:5001/"), "http://127.0.0.1:5001")
        for bad in ["file:///tmp", "http://localhost:5001/evil", "http://name@localhost:5001/", "https://example.org:5001/"] {
            XCTAssertThrowsError(try ManagerProcess.testingAddress(bad))
        }
    }

    @MainActor func testMalformedSuccessAndErrors() async throws {
        XCTAssertThrowsError(try HubModel.decode(Data("<html>Sign in</html>".utf8), status: 200))
        XCTAssertThrowsError(try HubModel.decode(Data(#"{"error":"Session changed"}"#.utf8), status: 409)) {
            XCTAssertEqual(($0 as? HubError)?.status, 409)
            XCTAssertEqual($0.localizedDescription, "Session changed")
        }
        XCTAssertTrue(try HubModel.decode(Data(#"{"saved":true}"#.utf8), status: 201)["saved"].bool)
    }

    @MainActor func testWorkoutRoundTripAndOldExercises() async throws {
        let variant = 435_555_555_444_333
        let exercise = J(["exercise_id": "422222222222299", "name": "Curl", "one_side_at_a_time": true,
                          "preferred_variant_id": variant, "coaches": [["id": 1], ["id": variant]], "presets": [0, 1]])
        XCTAssertEqual(WorkoutItem(facts: exercise).coach, variant)
        let source = J(["preset": 0, "variant_id": variant, "sets": [["reps": 10, "weight": 13, "rest": 0, "mode": 2]]])
        let x = try HubModel.restoredItem(source, facts: exercise, unit: "kg", lbs: true)
        XCTAssertEqual(x.sets.count, 2)
        XCTAssertEqual(x.sets[0].weight, 13)
        XCTAssertEqual(x.sets[0].rest, 0)
        XCTAssertEqual(x.sets[0].mode, 2)
        let file = HubModel.file(name: "Training", unit: "lbs", items: [x])
        let row = J(try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: file)))["exercises"][0]
        XCTAssertEqual(row["id"].text, "422222222222299")
        XCTAssertEqual(row["variant_id"].int, variant)
        let restored = try HubModel.restoredItem(row, facts: exercise, unit: "lbs", lbs: false)
        XCTAssertEqual(restored.preset, 0)
        XCTAssertEqual(restored.sets.count, 2)
        XCTAssertEqual(restored.coach, variant)
        let old = try HubModel.restoredItem(row, facts: J(["unavailable": true]), unit: "lbs", lbs: false)
        XCTAssertTrue(old.unavailable)
        XCTAssertEqual(old.name, "Curl")
        XCTAssertEqual(old.sets.count, 2)
        XCTAssertEqual(old.sets.first?.weight, 13)
        XCTAssertEqual(old.coach, variant)
        XCTAssertEqual(HubModel.convert(45, from: "lbs", lbs: false), 20.5)
        var hold = WorkoutItem(facts: J(["goal": "sec"]))
        hold.fillStart(false, suggested: 0)
        XCTAssertEqual(hold.sets.first?.unit, "sec")
        XCTAssertEqual(hold.sets.first?.reps, 30)
    }

    func testAutoSkipRestStatus() {
        XCTAssertNil(SkipRest(nil), "an older helper has no Auto Skip Rest")
        XCTAssertNil(SkipRest(["skipped": 3]))
        let off = SkipRest(["enabled": false, "skipped": 2, "stuck": true, "unknown_buttons": ["x"]] as [String: Any])
        XCTAssertEqual(off?.enabled, false)
        XCTAssertNil(off?.warning, "nothing to warn about while it is off")
        let on = SkipRest(["enabled": true, "skipped": 1, "stuck": false, "unknown_buttons": [String]()] as [String: Any])
        XCTAssertNil(on?.warning)
        XCTAssertTrue(on?.status.contains("1 rest skipped") == true)
        XCTAssertTrue(SkipRest(enabled: true, unknown: ["fertig"]).warning?.contains("fertig") == true)
        XCTAssertTrue(SkipRest(enabled: true, stuck: true).warning?.contains("twice") == true)
    }

    func testMalformedImportedSetsAndDates() {
        for bad in ["NaN", "inf", "9e500", "-10", "2.4", "invalid"] {
            XCTAssertThrowsError(try WorkoutSet(J(["reps": bad])))
        }
        XCTAssertThrowsError(try WorkoutSet(J(["reps": "1", "weight": "NaN"])))
        XCTAssertNotNil(J.date("2024-02-29T02:00"))
        XCTAssertNil(J.date("2025-02-29"))
        XCTAssertNil(J.date("2026-00-05"))
    }

    @MainActor func testCommandFailuresStopEngagementButPreserveRelease() async {
        let runner = MachineCommands()
        var seen: [String] = []
        let failed: [[String: Any]] = [
            ["ok": false], ["ok": true, "confirmed": NSNull()],
            ["ok": true, "confirmed": true, "reason": "nearest"],
            ["ok": true, "confirmed": true, "detail": "extra weight unchanged"]
        ]
        for reply in failed {
            seen = []
            await runner.run([.init("add_weight"), .init("turn_on")], send: { command, _ in
                seen.append(command.action)
                return reply
            }, message: { _, warning in XCTAssertTrue(warning) })
            XCTAssertEqual(seen, ["add_weight"])
        }
        seen = []
        await runner.run([.init("set_mode"), .init("turn_off")], send: { command, _ in
            seen.append(command.action)
            throw URLError(.timedOut)
        }, message: { _, _ in })
        XCTAssertEqual(seen, ["set_mode", "turn_off"])
        seen = []
        await runner.run([.init("turn_on"), .init("turn_off")], send: { command, _ in
            seen.append(command.action)
            return ["ok": true, "confirmed": true]
        }, message: { _, _ in })
        XCTAssertEqual(seen, ["turn_off"])
    }

    @MainActor func testReleaseInterruptsTurnOnPreflight() async {
        let runner = MachineCommands()
        var seen: [String] = []
        await runner.run([.init("turn_on")], send: { command, current in
            await runner.run([.init("turn_off")], send: { release, _ in
                seen.append(release.action)
                return ["ok": true, "confirmed": true]
            }, message: { _, _ in })
            if current() { seen.append(command.action) }
            return ["ok": true, "confirmed": true]
        }, message: { _, _ in })
        XCTAssertEqual(seen, ["turn_off"])
    }
}
