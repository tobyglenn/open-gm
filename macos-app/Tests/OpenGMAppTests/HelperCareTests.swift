import AVFoundation
import XCTest
@testable import OpenGMApp

/// A Gym Monster that restarts, keeps announcing its old port, and only answers this Mac on the new one.
@MainActor private final class FakeMachine {
    var state = HelperCare.Reading(version: "1.0.0", build: 33, accessibility: true, touch: false, canOpen: true, page: "home", weightOn: nil)
    var open = false, paired = true, installs = true, log: [String] = []
    var afterInstall: (inout HelperCare.Reading) -> Void = { $0.version = "1.0.0"; $0.build = 34; $0.touch = false }

    func care() -> HelperCare {
        .init(machine: .init(
            adb: { args, _ in
                self.log.append(args.filter { !$0.contains(".") }.joined(separator: " "))
                if args[0] == "connect" { return (0, args[1] == "10.0.0.2:2000" && self.open ? (self.paired ? "connected" : "failed to authenticate") : "Connection refused") }
                if args.contains("get-state") { return args[1] == "10.0.0.2:2000" && self.open && self.paired ? (0, "device") : (1, "error: device offline") }
                if args.contains("install") { if self.installs { self.afterInstall(&self.state) }; return self.installs ? (0, "Success") : (1, "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE]") }
                if args.last == "com.opengm.helper/.HelperLauncherActivity" { return (0, "Starting: Intent { cmp=com.opengm.helper/.HelperLauncherActivity }") }
                if args.last == "START" { self.state.touch = true }
                if args.last == "CONTROL" { self.state.accessibility = true }
                return (0, "")
            },
            open: { self.open = $0; self.log.append($0 ? "open" : "close"); return true },
            endpoints: { ["10.0.0.2:1000", "10.0.0.2:2000"] },
            read: { self.state }, pause: { _ in }), apk: "helper", packed: 34, startTouch: "START", turnOnScreenControl: "CONTROL")
    }
}

final class HelperCareTests: XCTestCase {
    @MainActor func testStickSetupRequiresCurrentIdleMachine() async throws {
        let m = FakeMachine()
        for (build, page, on) in [(0, "home", false), (33, "lift", false), (33, "home", true)] {
            m.state.build = build
            m.state.page = page
            m.state.weightOn = on
            do { try await m.care().run(.showStickSetup); XCTFail("Should not open setup") }
            catch { XCTAssertFalse(m.open) }
        }
        XCTAssertFalse(m.log.contains { $0.contains("am start") })
        m.state.weightOn = nil
        try await m.care().run(.showStickSetup)
        XCTAssertTrue(m.log.contains { $0.contains("am start") })
        XCTAssertFalse(m.open)
    }

    @MainActor func testWhatNeedsDoing() {
        let now = Date(), fresh = now.addingTimeInterval(-3600)
        var r = HelperCare.Reading(version: "1.0.0", build: 33, accessibility: true, touch: true, canOpen: true, page: "lift", weightOn: false)
        XCTAssertNil(HelperCare.job(r, packed: 33, lastConnection: fresh, now: now))
        XCTAssertNil(HelperCare.job(r, packed: 32, lastConnection: fresh, now: now), "never goes back a version")
        XCTAssertEqual(HelperCare.job(r, packed: 34, lastConnection: fresh, now: now), .update)
        XCTAssertEqual(HelperCare.job(r, packed: 33, lastConnection: now.addingTimeInterval(-4 * 86_400), now: now), .pairing)
        r.version = "1.4.19"; r.build = 0
        XCTAssertEqual(HelperCare.job(r, packed: 32, lastConnection: fresh, now: now), .update, "1.0.0 replaces the test versions numbered above it")
        r.build = 33
        r.weightOn = true
        XCTAssertNil(HelperCare.job(r, packed: 40, lastConnection: fresh, now: now), "never while the weight is on")
        r.weightOn = nil; r.page = nil
        XCTAssertNil(HelperCare.job(r, packed: 40, lastConnection: fresh, now: now), "not known is not off")
        r.page = "home"
        XCTAssertEqual(HelperCare.job(r, packed: 40, lastConnection: fresh, now: now), .update)
        r.touch = false; r.page = nil
        XCTAssertEqual(HelperCare.job(r, packed: 40, lastConnection: fresh, now: now), .touch)
        r.selfCare = true
        XCTAssertNil(HelperCare.job(r, packed: 40, lastConnection: fresh, now: now), "a helper that can do it itself is left to it")
        r.selfCare = false
        r.scanning = true
        XCTAssertNil(HelperCare.job(r, packed: 40, lastConnection: fresh, now: now))
        r.scanning = false; r.canOpen = false
        XCTAssertNil(HelperCare.job(r, packed: 40, lastConnection: fresh, now: now), "an older helper cannot be asked")
        XCTAssertEqual((0...6).map(HelperCare.delay(afterFailures:)), [20, 60, 180, 600, 1800, 1800, 1800])
    }

    @MainActor func testTouchComesBackAfterARestart() async throws {
        let m = FakeMachine()
        try await m.care().run(.touch)
        XCTAssertTrue(m.state.touch)
        XCTAssertFalse(m.open, "the door is closed again")
        XCTAssertFalse(m.log.contains { $0.contains("install") })
    }

    @MainActor func testUpdateRestoresWhatWasOn() async throws {
        let m = FakeMachine()
        m.state.touch = true
        m.afterInstall = { $0.version = "1.0.0"; $0.build = 34; $0.touch = false; $0.accessibility = false }
        try await m.care().run(.update)
        XCTAssertEqual(m.state.build, 34)
        XCTAssertTrue(m.state.touch && m.state.accessibility)
        XCTAssertFalse(m.open)
    }

    @MainActor func testFailuresCloseTheDoor() async {
        for setUp in [{ $0.paired = false }, { $0.installs = false }, { $0.state.weightOn = true }] as [(FakeMachine) -> Void] {
            let m = FakeMachine()
            setUp(m)
            do { try await m.care().run(.update); XCTFail("should have failed") } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
            XCTAssertFalse(m.open)
            XCTAssertEqual(m.state.build, 33)
        }
    }

    /// The old listener waited for the recogniser to end a phrase, which it never does while the microphone is open.
    @MainActor func testEachPhraseIsFinishedWhileTheMicrophoneStaysOpen() async {
        var heard: [[[String]]] = [], problems = 0, calls = 0
        let l = PhraseListener { phrase, done in
            calls += 1
            XCTAssertGreaterThan(phrase.count, 8000)
            if calls == 2 { return done(.failure(LinkErrorForTest())) }
            done(.success([["phrase \(calls)"]]))
        }
        l.onPhrase = { heard.append($0) }
        l.onProblem = { _ in problems += 1 }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        func play(_ seconds: Double, loud: Bool) {
            for _ in 0..<Int(seconds * 48000 / 1024) {
                let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
                b.frameLength = 1024
                for i in 0..<1024 { b.floatChannelData![0][i] = (loud ? 0.2 : 0.001) * sin(Float(i) * 0.06) }
                l.hear(b)
            }
        }
        play(1, loud: false)
        for _ in 0..<3 { play(0.8, loud: true); play(1.2, loud: false) }
        try? await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(heard, [[["phrase 1"]], [["phrase 3"]]])
        XCTAssertEqual(problems, 1, "one failure does not stop listening")
        l.stop()
        play(0.8, loud: true); play(1.2, loud: false)
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(calls, 3)
    }

    /// Only with OPENGM_LIVE_CARE=<address>|<code>: repairs or updates a real helper. It never presses anything on the machine.
    @MainActor func testLiveCare() async throws {
        guard let live = ProcessInfo.processInfo.environment["OPENGM_LIVE_CARE"]?.split(separator: "|").map(String.init), live.count == 2 else { throw XCTSkip("no machine given") }
        let c = AppController(startServices: false)
        try await c.careForLiveTest(repo: URL(fileURLWithPath: #filePath).pathComponents.dropLast(4).joined(separator: "/").replacingOccurrences(of: "//", with: "/"), host: live[0], token: live[1])
        XCTAssertEqual(c.careStatus, "")
        XCTAssertFalse(c.careFailed)
        XCTAssertEqual(c.helperParts["touch"], true)
    }
}

private struct LinkErrorForTest: Error {}
