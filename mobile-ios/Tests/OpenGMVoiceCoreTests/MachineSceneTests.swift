import XCTest
@testable import OpenGMVoiceCore

final class MachineSceneTests: XCTestCase {
    func testEveryMachineScreenHasItsLayout() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: repo.appendingPathComponent("contracts/machine-scenes.json"))
        let cases = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["cases"] as? [[String: Any]])
        for c in cases { XCTAssertEqual(MachineScene(c["state"] as? [String: Any]).rawValue, c["scene"] as? String, "\(c)") }
        XCTAssertEqual(Set(cases.compactMap { $0["scene"] as? String }), Set(MachineScene.allCases.map(\.rawValue)))
    }

    func testProgressShowsOnlyWhatTheMachineShows() {
        let p = WorkoutProgress(["workout": ["exercise": "Seated Row", "set": 1, "sets": 2, "reps": 7, "reps_target": 13, "volume": 5016.5, "calories": 157, "seconds": 1060]])
        XCTAssertEqual([p.set, p.sets, p.reps, p.target], [1, 2, 7, 13])
        XCTAssertEqual(p.clock, "17:40")
        XCTAssertNil(p.next)
        XCTAssertEqual(WorkoutProgress(["exercise_name": "Biceps curl", "workout": NSNull()]).exercise, "Biceps curl")
        XCTAssertEqual(WorkoutProgress(nil), WorkoutProgress([:]))
        XCTAssertEqual(WorkoutProgress(["workout": ["seconds": 3725]]).clock, "1:02:05")
    }

    func testDemoCanShowEveryScreen() async throws {
        let demo = DemoTransport()
        func scene() async throws -> MachineScene { MachineScene(try await demo.request("GET", "/state", body: nil, timeout: 1)) }
        for (screen, want) in [("free_lift", MachineScene.lift), ("home", .home), ("rest", .rest), ("pilates", .pilates), ("rowing", .rowing), ("guided", .workout)] {
            demo.show(screen)
            let got = try await scene()
            XCTAssertEqual(got, want)
        }
        demo.show("free_lift")
        demo.show("rest")
        _ = try await demo.request("POST", "/command", body: ["action": "end_rest"], timeout: 1)
        var now = try await scene()
        XCTAssertEqual(now, .lift)
        _ = try await demo.request("POST", "/command", body: ["action": "turn_on"], timeout: 1)
        now = try await scene()
        XCTAssertEqual(now, .set)
    }
}
