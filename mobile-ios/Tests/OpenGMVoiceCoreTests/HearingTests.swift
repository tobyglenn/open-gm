import XCTest
@testable import OpenGMVoiceCore

final class HearingTests: XCTestCase {
    private func decide(_ ears: [[String]]) throws -> Hearing.Outcome {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("contracts/voice-commands.json")
        let parser = try CommandParser(contractData: Data(contentsOf: url))
        return Hearing.decide(ears) { parser.parse($0, mode: "free_lift").does }
    }

    func testOneRecogniserIsEnough() throws {
        XCTAssertEqual(try decide([["Turn the weights on."], ["turn the lights on"]]), .use("Turn the weights on."))
        XCTAssertEqual(try decide([[], ["add 5 pounds"]]), .use("add 5 pounds"))
        XCTAssertEqual(try decide([["ad 5 pounds", "add 5 pounds"], []]), .use("add 5 pounds"))
        XCTAssertEqual(try decide([["Set the weights to 20 pounds."], ["change the weight to 20 pounds"]]), .use("Set the weights to 20 pounds."))
    }

    func testDifferentAmountsChangeNothing() throws {
        XCTAssertEqual(try decide([["turn the weights to 10 pounds"], ["turn the weights to 15 pounds"]]), .unsure("turn the weights to 10 pounds", "turn the weights to 15 pounds"))
        XCTAssertEqual(try decide([["turn on the weights"], ["heavier"]]), .unsure("turn on the weights", "heavier"))
    }

    func testFifteenOrFiftyChangesNothing() throws {
        XCTAssertEqual(try decide([["Add 50 pounds.", "Add 15 pounds."], []]), .unsure("Add 50 pounds.", "Add 15 pounds."))
        XCTAssertEqual(try decide([["Add 50 pounds.", "And 15 pounds."], ["add 50 pounds"]]), .use("Add 50 pounds."))
        XCTAssertEqual(try decide([["turn it to 40 pounds", "turn it to 45 pounds"], []]), .use("turn it to 40 pounds"))
    }

    func testExtraWordsAtTheEnd() throws {
        XCTAssertEqual(try decide([["Turn on the weights. Let's see this one."], ["turn on the weights let's see this one"]]), .use("Turn on the weights"))
        XCTAssertEqual(try decide([["Turn the weights to 12.5 pounds. Big day today."], []]), .use("Turn the weights to 12.5 pounds"))
        XCTAssertEqual(try decide([["Turn on the weights. Stop."], []]), .use("Stop"))
        for text in ["Turn on the weights. No, wait.", "Turn on the weights. Don\u{2019}t.", "Turn on the weights. When I say so.", "Turn the weights to 15 pounds. 20.", "Turn on the weights. Heavier.",
                     "Turn on the weights? Let's see.", "turn on the weights is what I said", "I like this. Turn on the weights."] {
            XCTAssertEqual(try decide([[text], []]), .nothing(text), text)
        }
    }

    /// Talk or music in the background must not keep a phrase open.
    func testAPhraseEndsWhileSomeoneElseKeepsTalking() {
        let seg = UtteranceSegmenter(), rate = 16000
        func hum(_ seconds: Double, _ size: Float) -> [Float] {
            (0..<Int(seconds * Double(rate))).map { i in size * sin(Float(i) * 0.12) * (0.65 + 0.35 * sin(Float(i) * 0.0021)) + .random(in: -0.001...0.001) }
        }
        var ends: [Int] = [], out: [[Float]] = []
        let sound = hum(10, 0.012) + hum(1.5, 0.12) + hum(3, 0.012) + hum(1.5, 0.12) + hum(3, 0.012)
        for start in stride(from: 0, to: sound.count, by: 320) {
            let done = seg.push(Array(sound[start..<min(sound.count, start + 320)]))
            if !done.isEmpty { ends.append(start / rate); out += done }
        }
        let spoken = out.filter { $0.contains { abs($0) > 0.05 } }
        XCTAssertEqual(spoken.count, 2, "ended at \(ends)")
        XCTAssertTrue(spoken.allSatisfy { $0.count < 3 * rate }, "\(spoken.map(\.count))")
    }

    func testOffWinsWhenItCouldBeEither() throws {
        XCTAssertEqual(try decide([["turn on", "turn off"]]), .use("turn off"))
        XCTAssertEqual(try decide([["turn on"], ["turn off"]]), .use("turn off"))
        XCTAssertEqual(try decide([["heavier"], ["stop"]]), .use("stop"))
        XCTAssertEqual(try decide([["turnip", "turn on"]]), .use("turn on"))
    }

    func testLightsNeverTurnTheWeightOn() throws {
        XCTAssertEqual(try decide([["Turn the lights on."], ["turn on the lights"]]), .nothing("Turn the lights on."))
        XCTAssertNotNil(Hearing.tip("Turn the lights on."))
        XCTAssertNil(Hearing.tip("hello"))
        XCTAssertEqual(try decide([[], []]), .nothing(nil))
    }

    func testPoundSigns() {
        XCTAssertEqual(Hearing.plain("Turn the weights to £12.50 and stop"), "Turn the weights to 12.50 pounds and stop")
    }
}
