import Foundation
import XCTest
@testable import OpenGMApp

final class StickS3Tests: XCTestCase {
    func testInstallRequiresOneCandidateAndValidIdentity() throws {
        let token = String(repeating: "b", count: 64)
        let candidate = StickS3Event(state: .candidate, message: "", token: token)
        XCTAssertEqual(candidate.installToken, token)
        XCTAssertFalse(candidate.confirmed)
        XCTAssertNil(StickS3Event(state: .candidate, message: "", token: "bad").installToken)
        for state in [StickS3Event.State.detected, .factory, .verified, .checking, .missing, .failed, .heard] {
            XCTAssertNil(StickS3Event(state: state, message: "", token: token).installToken)
        }
    }

    func testPracticeReadsMeterButNeverOffersInstallation() throws {
        let payload = #"{"state":"testing","message":"Listening","peak":8192,"registered":167,"total":167,"cycles":9}"#
        let event = try JSONDecoder().decode(StickS3Event.self, from: Data(payload.utf8))
        XCTAssertEqual(event.micFraction, 0.25)
        XCTAssertEqual(event.registered, 167)
        XCTAssertEqual(event.total, 167)
        XCTAssertEqual(event.cycles, 9)
        XCTAssertNil(event.installToken)
        XCTAssertFalse(event.confirmed)
        XCTAssertNil(StickS3Event(state: .testing, message: "", peak: -1).micFraction)
        XCTAssertNil(StickS3Event(state: .testing, message: "", peak: 32769).micFraction)
        let legacy = try JSONDecoder().decode(StickS3Event.self, from: Data(#"{"state":"heard","message":"Practice only"}"#.utf8))
        XCTAssertTrue(legacy.confirmed)
        XCTAssertNil(legacy.micFraction)
    }

    func testEveryBundledPhraseIsSearchable() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let rows = try StickPhrase.load(from: root.appendingPathComponent("firmware/sticks3/phrases.json"))
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertTrue(rows.allSatisfy { $0.matches($0.phrase) && $0.matches("") })
        XCTAssertTrue(rows.contains { $0.matches("WEIGHTS OFF") && $0.verb == "turn_off" })
        XCTAssertTrue(rows.contains { $0.matches("150 pounds") && $0.verb == "set_150" })
        XCTAssertTrue(rows.contains { $0.matches("blue band") && $0.verb == "add_blue" })
        XCTAssertTrue(rows.allSatisfy { $0.verb != nil })
        for (phrase, verb) in ["harder": "level_up", "easier": "level_down", "stop": "turn_off",
                               "too heavy": "turn_off", "turn on": "turn_on", "weights off": "turn_off",
                               "heavier": "add_5", "lighter": "remove_5", "pause": "pause", "resume": "resume"] {
            XCTAssertTrue(rows.contains { $0.phrase == phrase && $0.verb == verb })
        }
        XCTAssertTrue(rows.contains { $0.phrase == "turn the weights on" && $0.verb == "turn_on" })
        XCTAssertTrue(rows.contains { $0.phrase == "turn the weights off" && $0.verb == "turn_off" })
        XCTAssertFalse(rows.contains { $0.matches("xyzzy") })
    }

    @MainActor func testBundledPassiveScan() async throws {
        guard let resources = ProcessInfo.processInfo.environment["OPENGM_TEST_RESOURCES"] else {
            throw XCTSkip("Requires a packed Mac app")
        }
        let model = StickS3Setup(resources: URL(fileURLWithPath: resources))
        XCTAssertFalse(model.phrases.isEmpty, "The standalone package must include StickS3/phrases.json")
        model.install(confirmedToken: String(repeating: "0", count: 64))
        XCTAssertFalse(model.busy)
        model.scan()
        for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(model.busy)
        let event = try XCTUnwrap(model.event)
        XCTAssertTrue([.factory, .candidate, .detected, .missing].contains(event.state), event.message)
    }
}

extension StickS3Tests {
    func testLiveReadingsExpireAndRejectInvalidLevels() {
        XCTAssertNil(StickReading(nil))
        XCTAssertNil(StickReading(["connected": false, "peak": 500]))
        var payload: [String: Any] = ["connected": true, "peak": 456, "registered": 195, "total": 195,
                                      "cycles": 12, "heard": "turn the weights on", "age_ms": 430]
        let reading = StickReading(payload)
        XCTAssertEqual(reading?.heard, "turn the weights on")
        XCTAssertEqual(reading?.loaded, 195)
        XCTAssertEqual(reading?.cycles, 12)
        XCTAssertEqual(reading?.peak, 456)
        payload["age_ms"] = 12000
        payload["peak"] = -1
        XCTAssertNil(StickReading(payload)?.heard)
        XCTAssertNil(StickReading(payload)?.peak)
    }
}

extension StickS3Tests {
    func testStandbyOverridesOldAudioUntilWake() throws {
        var state: [String: Any] = ["connected": true, "mic": true, "standby": true,
                                    "peak": 332, "heard": "turn on", "age_ms": 5]
        let sleeping = try XCTUnwrap(StickReading(state))
        XCTAssertTrue(sleeping.standby)
        XCTAssertFalse(sleeping.mic)
        XCTAssertNil(sleeping.heard)
        XCTAssertNil(sleeping.peak)
        state["standby"] = false
        XCTAssertTrue(try XCTUnwrap(StickReading(state)).mic)
        state.removeValue(forKey: "standby")
        XCTAssertFalse(try XCTUnwrap(StickReading(state)).standby)
    }

    func testOneStepAtATime() {
        var flow = StickFlow()
        let token = String(repeating: "1", count: 64)
        let now = Date()
        func scan(_ state: StickS3Event.State, after seconds: Double = 0) {
            flow.update(.init(state: state, message: "", token: token),
                        scanning: true, now: now.addingTimeInterval(seconds))
        }
        scan(.missing)
        XCTAssertEqual(flow.step, .connect)
        scan(.factory)
        XCTAssertEqual(flow.step, .power)
        scan(.candidate)
        XCTAssertEqual(flow.step, .install)
        for state in [StickS3Event.State.checking, .saving, .writing, .verifying] {
            flow.update(.init(state: state, message: ""), scanning: false)
            XCTAssertEqual(flow.step, .installing)
        }
        flow.update(.init(state: .verified, message: ""), scanning: false, now: now)
        scan(.candidate, after: 1)
        scan(.missing, after: 2)
        XCTAssertEqual(flow.step, .restarting)
        scan(.candidate, after: 11)
        XCTAssertEqual(flow.step, .reset)
        scan(.detected, after: 12)
        XCTAssertEqual(flow.step, .practice)
        flow.update(.init(state: .testing, message: "", target: "turn the weights on", step: 2), scanning: false)
        XCTAssertEqual(flow.step, .speaking)
        flow.update(.init(state: .detected, message: "", heard: "harder"), scanning: false)
        XCTAssertEqual(flow.step, .retry)
        flow.update(.init(state: .heard, message: "", heard: "turn the weights on", step: 2), scanning: false)
        XCTAssertEqual(flow.step, .move)
        scan(.missing)
        XCTAssertEqual(flow.display(linked: false), .move)
        XCTAssertEqual(flow.display(linked: true), .linked)
        scan(.factory)
        XCTAssertEqual(flow.display(linked: true), .power)
    }

    func testSummaryKnowsWhereTheStickIsAndOffersOnlyNewerSoftware() throws {
        var flow = StickFlow()
        func summary(_ reading: [String: Any]? = nil, paused: Bool = false, latest: String? = "1.2") -> StickSummary {
            StickSummary(flow: flow, reading: StickReading(reading), paused: paused, latest: latest)
        }
        XCTAssertEqual(summary().place, .none)
        XCTAssertNil(summary().update)
        var machine: [String: Any] = ["connected": true, "mic": true, "peak": 5, "software": "1.2",
                                      "battery": ["percent": 62, "charging": true]]
        XCTAssertEqual(summary(machine).place, .machine)
        XCTAssertEqual(summary(machine).state, "Listening for commands")
        XCTAssertEqual(summary(machine).barText, "Stick on Gym Monster · 62%")
        XCTAssertNil(summary(machine).update)
        XCTAssertEqual(summary(machine, paused: true).state, "Microphone paused")
        XCTAssertNotNil(summary(machine, latest: "1.10").update, "1.10 is newer than 1.2")
        XCTAssertNil(summary(machine, latest: "1.1").update, "Never offer older software")
        XCTAssertNil(summary(machine, latest: nil).update)
        machine["software"] = nil
        machine["link"] = ["reconnects": 2]
        XCTAssertNil(summary(machine).running, "An older Helper can't say, so don't guess")
        XCTAssertNil(summary(machine).update)
        machine["software"] = NSNull()
        XCTAssertEqual(StickReading(machine)?.reconnects, 2)
        XCTAssertEqual(summary(machine).update, .init(from: "1.1", to: "1.2"))
        machine["link"] = nil
        XCTAssertEqual(summary(machine).update?.from, "1.0 or earlier")
        machine["peak"] = nil
        XCTAssertNil(summary(machine).update, "Not before the Stick has reported anything")
        machine["standby"] = true
        XCTAssertEqual(summary(machine).state, "Asleep with the Gym Monster")

        let found = #"{"state":"detected","message":"","version":"1.1","latest":"1.2","battery":12,"charging":false}"#
        flow.update(try JSONDecoder().decode(StickS3Event.self, from: Data(found.utf8)), scanning: true)
        XCTAssertEqual(summary(machine).place, .mac, "This Mac's own USB is the better witness")
        XCTAssertEqual(summary().battery?.level, .empty)
        XCTAssertEqual(summary().barText, "Stick update available")
        flow.update(.init(state: .writing, message: ""), scanning: false)
        XCTAssertEqual(summary().place, .mac)
        XCTAssertNil(summary().update)
        flow.update(.init(state: .missing, message: ""), scanning: true)
        XCTAssertEqual(summary().place, .none)
        XCTAssertNil(summary().battery)
    }

    func testAStickThatIsSetUpIsNeverAskedToSetUpAgain() {
        var flow = StickFlow()
        func summary(_ remembered: String?, _ reading: [String: Any]? = nil) -> StickSummary {
            StickSummary(flow: flow, reading: StickReading(reading), paused: false, latest: "1.2", remembered: remembered)
        }
        XCTAssertFalse(summary(nil).isSetUp)
        XCTAssertTrue(summary("").isSetUp, "Set up before the Stick could name its software")
        XCTAssertNil(summary("").running)
        XCTAssertEqual(summary("1.2").headline, "Your Stick is already set up")
        XCTAssertNil(summary("1.2").update)
        XCTAssertEqual(summary("1.1").update?.from, "1.1")
        XCTAssertTrue(summary(nil, ["connected": true]).isSetUp)
        XCTAssertEqual(summary("1.2", ["connected": true]).running, "1.2")
        flow.update(.init(state: .factory, message: ""), scanning: true)
        XCTAssertFalse(summary("1.2").isSetUp, "This one still needs Open GM")
        flow.update(.init(state: .detected, message: ""), scanning: true)
        XCTAssertTrue(summary(nil).isSetUp)
    }

    func testMicrophonesSwitchWhenConnectedAndKeepAPickedOne() throws {
        func mic(_ uid: String, _ id: UInt32, external: Bool = true) -> AudioInputDevice {
            .init(id: id, name: uid.capitalized, uid: uid, external: external)
        }
        let webcam = mic("webcam", 1), clip = mic("clip", 2), pods = mic("pods", 3), phone = mic("phone", 4, external: false)
        var choice = MicChoice()
        choice.noticed([webcam], before: [])
        XCTAssertNil(choice.active([webcam]), "Leave macOS's choice alone on the first run")
        choice.noticed([], before: [webcam])
        choice.noticed([webcam], before: [])
        XCTAssertNil(choice.active([webcam]), "A webcam returning after sleep isn't new")
        choice.noticed([webcam, phone], before: [webcam])
        XCTAssertNil(choice.active([webcam, phone]))
        choice.noticed([webcam, clip], before: [webcam])
        XCTAssertEqual(choice.active([webcam, clip]), clip)
        choice.noticed([webcam, clip, pods], before: [webcam, clip])
        XCTAssertEqual(choice.active([webcam, clip, pods]), pods, "The newest wins")
        XCTAssertEqual(choice.active([webcam, clip]), clip)
        XCTAssertNil(choice.active([webcam]))
        choice.choose(webcam)
        choice.noticed([webcam, clip], before: [webcam])
        XCTAssertEqual(choice.active([webcam, clip]), webcam)
        choice.choose(clip)
        XCTAssertEqual(choice.missingChoice([webcam]), "Clip")
        XCTAssertEqual(choice.active([webcam, mic("clip", 9)])?.id, 9, "Its number changes on every connection")
        XCTAssertEqual(try JSONDecoder().decode(MicChoice.self, from: JSONEncoder().encode(choice)), choice)
        choice.choose(nil)
        XCTAssertNil(choice.missingChoice([]))
    }

    @MainActor func testAppKnowsTheVersionItCarries() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let image = try Data(contentsOf: root.appendingPathComponent("firmware/sticks3/opengm-sticks3.bin"))
        XCTAssertNotNil(StickS3Setup.version(in: image))
        XCTAssertNil(StickS3Setup.version(in: Data()))
        XCTAssertNil(StickS3Setup.version(in: Data("\nVERSION abc\n".utf8)))
    }

    func testBatteryLevelsAndColours() {
        XCTAssertNil(StickReading(["connected": true])?.battery)
        XCTAssertNil(StickReading(["connected": true, "battery": ["percent": 101, "charging": false]])?.battery)
        for (percent, level) in [(100, StickBattery.Level.good), (41, .good), (40, .low), (16, .low), (15, .empty), (0, .empty)] {
            let battery = StickReading(["connected": true, "battery": ["percent": percent, "charging": false]])?.battery
            XCTAssertEqual(battery?.level, level)
            XCTAssertEqual(battery?.advice == nil, level != .empty)
            XCTAssertTrue(battery?.text.contains("\(percent)%") == true)
        }
        let charging = StickBattery(percent: 3, charging: true)
        XCTAssertNil(charging?.advice)
        XCTAssertEqual(charging?.symbol, "battery.100percent.bolt")
        XCTAssertTrue(charging?.text.contains("charging") == true)
    }

    func testUpdateShowsOldNewAndRunningVersions() throws {
        var flow = StickFlow()
        func read(_ json: String, scanning: Bool) throws {
            flow.update(try JSONDecoder().decode(StickS3Event.self, from: Data(json.utf8)), scanning: scanning)
        }
        try read(#"{"state":"detected","message":"","version":"1.1","latest":"1.2"}"#, scanning: true)
        XCTAssertEqual(flow.versions.rows.map(\.1), ["1.1", "1.2"])
        XCTAssertTrue(flow.versions.note?.contains("install 1.2") == true)
        try read(#"{"state":"writing","message":""}"#, scanning: false)
        XCTAssertTrue(flow.versions.rows.isEmpty)
        try read(#"{"state":"verified","message":"","previous":"1.1","installed":"1.2"}"#, scanning: false)
        XCTAssertEqual(flow.versions.rows.map(\.1), ["1.1", "1.2", "Waiting for the Stick…"])
        XCTAssertNil(flow.versions.note, "Not complete until the Stick itself reports the new version")
        try read(#"{"state":"detected","message":"","version":"1.2","latest":"1.2"}"#, scanning: true)
        XCTAssertEqual(flow.versions.rows.map(\.1), ["1.1", "1.2", "1.2"])
        XCTAssertEqual(flow.versions.note, "Update complete.")
        try read(#"{"state":"detected","message":"","version":"1.1","latest":"1.2"}"#, scanning: true)
        XCTAssertTrue(flow.versions.note?.contains("still running 1.1") == true)
        try read(#"{"state":"verified","message":"","previous":"1.2","installed":"1.2"}"#, scanning: false)
        XCTAssertTrue(flow.versions.note?.contains("already up to date") == true)
        try read(#"{"state":"detected","message":""}"#, scanning: true)
        XCTAssertEqual(flow.versions.running, nil)
    }

    func testUnexpectedUSBDeviceNeverStartsInstall() {
        var flow = StickFlow()
        flow.update(.init(state: .candidate, message: "", token: "bad"), scanning: true)
        XCTAssertEqual(flow.step, .problem)
        flow.update(.init(state: .missing, message: "", issue: true), scanning: true)
        XCTAssertEqual(flow.step, .problem)
        flow.update(.init(state: .failed, message: ""), scanning: false)
        XCTAssertEqual(flow.step, .problem)
        flow.update(.init(state: .detected, message: ""), scanning: true)
        XCTAssertEqual(flow.step, .practice)
    }
}
