import Foundation
import XCTest
@testable import OpenGMVoiceCore

final class OpenGMVoiceCoreTests: XCTestCase {
    private func loadParser() throws -> CommandParser {
        let here = URL(fileURLWithPath: #filePath)
        let contractURL = here
            .deletingLastPathComponent() // OpenGMVoiceCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // mobile-ios
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("contracts/voice-commands.json")
        let data = try Data(contentsOf: contractURL)
        return try CommandParser(contractData: data)
    }

    func testSharedGrammarVectors() throws {
        let parser = try loadParser()
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("contracts/voice-test-vectors.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let vectors = try XCTUnwrap(root["vectors"] as? [[String: Any]])
        XCTAssertGreaterThan(vectors.count, 70)
        for vec in vectors {
            let text = vec["utterance"] as! String, mode = vec["mode"] as! String
            let o = vec["options"] as! [String: Any]
            let got = parser.parse(text, mode: mode, wakeWordEnabled: o["wake_word_enabled"] as? Bool ?? false,
                                   bandKeyword: o["band_keyword"] as? String ?? "band",
                                   customPhrases: o["custom_phrases"] as? [String: String] ?? [:],
                                   ringMode: o["ring_mode"] as? Bool ?? false,
                                   predefinedGuided: o["predefined_guided"] as? Bool ?? true,
                                   guidedPilates: o["guided_pilates"] as? Bool ?? true).actions
            let expect = vec["expect"] as! [[String: Any]]
            XCTAssertEqual(got.map(\.action), expect.map { $0["action"] as! String }, "\(mode): \(text)")
            guard got.count == expect.count else { continue }
            for (a, e) in zip(got, expect) {
                for (k, v) in e["params"] as! [String: Any] {
                    if let bands = v as? [String] {
                        XCTAssertEqual(a.bands, bands, text)
                        XCTAssertEqual(a.request["bands"] as? [String], bands, text)
                    }
                    else if let num = v as? NSNumber { XCTAssertEqual(a.request[k] as? Double, num.doubleValue, "sent as a number: \(text)") }
                    else { XCTAssertEqual(a.params[k], v as? String, text) }
                }
            }
        }
    }

    func testWakeWordAndChainedCommand() throws {
        let parser = try loadParser()
        let res = parser.parse("Fred, change 5 to 10 pounds and then turn on", mode: "free_lift", wakeWordEnabled: true)
        XCTAssertTrue(res.matched)
        XCTAssertTrue(res.wakeWordMatched)
        XCTAssertEqual(res.actions.map(\.action), ["change_weight", "turn_on"])
        XCTAssertEqual(res.actions[0].params["to_weight"], "10.0")
    }

    func testPilatesBandsWithDuplicatesAndCustomKeyword() throws {
        let parser = try loadParser()
        let res = parser.parse("Add Yellow Yellow Blue Orange Koala", mode: "pilates", bandKeyword: "koala")
        XCTAssertTrue(res.matched)
        XCTAssertEqual(res.actions.first?.action, "add_band")
        XCTAssertEqual(res.actions.first?.bands, ["yellow", "yellow", "blue", "orange"])
        XCTAssertEqual(res.actions.first?.params["max_kg"], "30.0")
    }

    func testRowingLevels() throws {
        let parser = try loadParser()
        let res = parser.parse("add 2 levels", mode: "rowing")
        XCTAssertTrue(res.matched)
        XCTAssertEqual(res.actions.first?.action, "add_levels")
        XCTAssertEqual(res.actions.first?.params["delta"], "2")
    }

    private var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    private func voiceprintModel() throws -> VoiceprintModel {
        let data = try Data(contentsOf: repo.appendingPathComponent("contracts/voiceprint-model.json"))
        return try XCTUnwrap(VoiceprintModel.load(data))
    }

    /// Renders speech with a macOS system voice as 16 kHz mono.
    private func speak(_ text: String, voice: String) throws -> [Float] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", voice, "-o", url.path, "--data-format=LEI16@16000", text]
        try p.run()
        p.waitUntilExit()
        let data = try Data(contentsOf: url)
        guard p.terminationStatus == 0, let tag = data.range(of: Data("data".utf8)) else { throw XCTSkip("voice \(voice) is not installed") }
        let pcm = Data(data[(tag.upperBound + 4)...])
        return (0..<(pcm.count / 2)).map { Float(Int16(bitPattern: UInt16(pcm[$0 * 2]) | UInt16(pcm[$0 * 2 + 1]) << 8)) / 32768 }
    }

    func testVoiceprintMatchesReferenceImplementation() throws {
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: repo.appendingPathComponent("contracts/voiceprint-model.json"))) as! [String: Any]
        let x = (0..<16000).map { i -> Float in
            let t = Double(i) / 16000
            return Float(0.3 * sin(2 * .pi * 140 * t) + 0.1 * sin(2 * .pi * 1200 * t) * sin(2 * .pi * 3 * t))
        }
        let embedding = try XCTUnwrap(voiceprintModel().embed(x))
        for (a, b) in zip(embedding, raw["fixture_embedding"] as! [Double]) { XCTAssertEqual(a, b, accuracy: 0.002) }
    }

    func testVoiceGuardAcceptsOwnerAndRejectsOthers() throws {
        let vg = VoiceGuard(model: try voiceprintModel())
        vg.enabled = true
        let mine = try VoiceGuard.phrases.map { try speak($0, voice: "Samantha") }
        XCTAssertFalse(vg.enroll(micId: "phone", recordings: [mine[0]], noiseFloor: 0.003), "one recording is not enough")
        XCTAssertTrue(vg.enroll(micId: "phone", recordings: mine, noiseFloor: 0.003))
        let own = vg.verify(action: "add_weight", micId: "phone", samples: try speak("Add five pounds", voice: "Samantha"))
        XCTAssertTrue(own.allowed, "\(own)")
        for other in ["Daniel", "Moira", "Rishi"] {
            let r = vg.verify(action: "add_weight", micId: "phone", samples: try speak("Add five pounds", voice: other))
            XCTAssertFalse(r.allowed, "\(other): \(r)")
            XCTAssertEqual(r.reason, "speaker_mismatch")
        }
        let whisper = [Float](repeating: 0.001, count: 16000)
        XCTAssertEqual(vg.verify(action: "turn_on", micId: "phone", samples: whisper).reason, "too_noisy")
        XCTAssertEqual(vg.verify(action: "turn_on", micId: "earbuds", samples: mine[0]).reason, "no_voiceprint_for_mic")
        XCTAssertEqual(vg.verify(action: "turn_on", micId: "phone", samples: nil).reason, "audio_unavailable")
        XCTAssertTrue(vg.verify(action: "turn_off", micId: "phone", samples: nil).allowed, "stopping must never be blocked")

        let copy = VoiceGuard(model: try voiceprintModel())
        copy.importProfiles(try XCTUnwrap(vg.exportProfiles()))
        XCTAssertEqual(copy.profiles, vg.profiles)
    }

    func testSegmenterSplitsContinuousAudio() throws {
        let seg = UtteranceSegmenter()
        var rng = SystemRandomNumberGenerator()
        func room(_ n: Int) -> [Float] { (0..<n).map { _ in Float.random(in: -0.002...0.002, using: &rng) } }
        let first = try speak("turn on", voice: "Samantha"), second = try speak("add five pounds", voice: "Samantha")
        let stream = room(16000) + first + room(24000) + second + room(24000)
        var out: [[Float]] = []
        for start in stride(from: 0, to: stream.count, by: 1024) { out += seg.push(Array(stream[start..<min(stream.count, start + 1024)])) }
        XCTAssertEqual(out.count, 2)
        XCTAssertFalse(seg.speaking)
    }

    func testFieldDebugBundle() throws {
        let sess = FieldDebugSession()
        _ = sess.start()
        sess.addMarker(label: "ignored", note: "missed turn on")
        let files = try sess.buildBundleFiles(deviceInfo: ["model": "gm1", "fw": "31600"])
        XCTAssertNotNil(files["manifest.json"])
        XCTAssertNotNil(files["device.json"])
        XCTAssertNotNil(files["pipeline.log"])
        XCTAssertNotNil(files["markers.json"])
    }
}
