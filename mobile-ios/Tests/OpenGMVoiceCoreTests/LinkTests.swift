import XCTest
@testable import OpenGMVoiceCore

private final class FakeLink: Transport {
    let name: String
    var up = true, loseReply = false, available = true
    var ran: [String] = []
    init(_ name: String) { self.name = name }
    func request(_ method: String, _ path: String, body: [String: Any]?, timeout: TimeInterval) async throws -> [String: Any] {
        guard up else { throw LinkError("\(name) down") }
        ran.append(body?["command_id"] as? String ?? "")
        if loseReply { throw LinkError("\(name) reply lost") }
        return ["ok": true, "via": name]
    }
}

final class LinkTests: XCTestCase {
    func testSignatureMatchesTheKotlinTwin() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("contracts/link-fixture.txt")
        let want = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(LinkProtocol.sign(token: "t", nonce: "n", id: 1, method: "GET", path: "/state", body: ""), want)
    }

    func testPacketsRoundTrip() {
        let msg = Data((0..<3000).map { UInt8($0 % 251) })
        for size in [20, 182, 600] {
            let packets = LinkProtocol.split(msg, packetSize: size)
            XCTAssertTrue(packets.allSatisfy { $0.count <= min(size, 512) })
            var a = LinkProtocol.Assembler()
            XCTAssertNil(a.add(packets[1]), "a message cannot start in the middle")
            XCTAssertEqual(packets.compactMap { a.add($0) }, [msg])
        }
    }

    func testRouterFallsBackAndNeverRepeatsACommand() async throws {
        let wifi = FakeLink("Wi-Fi"), ble = FakeLink("Bluetooth")
        let r = LinkRouter(wifi: wifi, bluetooth: ble, demo: DemoTransport())
        func via() async -> String { (try? await r.command("turn_on"))?["via"] as? String ?? "none" }
        var got = await via(); XCTAssertEqual(got, "Wi-Fi")
        wifi.up = false; got = await via(); XCTAssertEqual(got, "none")
        XCTAssertTrue(ble.ran.isEmpty, "Do not replay the command on a second connection")
        let read = try await r.state()
        XCTAssertEqual(read["via"] as? String, "Bluetooth")
        wifi.up = true; got = await via(); XCTAssertEqual(got, "Bluetooth", "stays on the working link")
        r.mode = "bluetooth"; ble.loseReply = true
        got = await via(); XCTAssertEqual(got, "none")
        XCTAssertEqual(wifi.ran.count, 1, "A lost reply may have already changed the machine")
        XCTAssertNotEqual(ble.ran.last, wifi.ran.last)
        let renewed = try await r.state()
        XCTAssertEqual(renewed["via"] as? String, "Wi-Fi")
        got = await via(); XCTAssertEqual(got, "Wi-Fi")
        r.mode = "wifi"; wifi.up = false; ble.loseReply = false
        got = await via(); XCTAssertEqual(got, "none", "Wi-Fi only never uses Bluetooth"); XCTAssertNil(r.active)
    }

    func testDemo() async throws {
        let r = LinkRouter(wifi: FakeLink("a"), bluetooth: FakeLink("b"), demo: DemoTransport())
        r.demoMode = true
        _ = try await r.command("set_weight", params: ["weight": "40", "unit": "lbs"])
        let reply = try await r.command("add_weight", params: ["delta": "10"])
        XCTAssertEqual((reply["state"] as? [String: Any])?["weight_value"] as? Double, 50)
        let extra = try await r.command("set_extra_weight", params: ["weight": "5"])
        XCTAssertEqual(describeReply("turn_on", ["ok": false, "reason": "opened", "detail": "Free Lift is open."]), "Free Lift is open.")
        XCTAssertEqual(describeReply("set_extra_weight", extra), "Set extra weight failed: Switch to Chain or Eccentric first.")
    }

    func testMirrorParserHandlesSplitFrames() {
        func part(_ d: Data) -> Data { Data("--frame\r\nContent-Type: image/jpeg\r\nContent-Length: \(d.count)\r\n\r\n".utf8) + d + Data("\r\n".utf8) }
        let a = Data("first\r\n\r\npicture".utf8), b = Data(repeating: 7, count: 5000)
        let stream = part(a) + part(b)
        var p = MJPEGParser(), out: [Data] = []
        for i in stride(from: 0, to: stream.count, by: 37) { out += p.push(stream[i..<min(i + 37, stream.count)]) }
        XCTAssertEqual(out, [a, b])
    }

    func testFieldDebugZipOpensElsewhere() throws {
        let s = FieldDebugSession()
        s.start(); s.log("parse_result", ["transcript": "say \"hi\""]); XCTAssertEqual(s.addClip([0, 0.5, -0.5]), "audio/0001.wav"); s.addMarker()
        let zip = try XCTUnwrap(try s.stopAndExportZip(to: FileManager.default.temporaryDirectory, deviceInfo: ["locale": "en_US"]))
        defer { try? FileManager.default.removeItem(at: zip) }
        XCTAssertFalse(s.isRecording)
        #if os(macOS)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: zip.path)[.posixPermissions] as? Int, 0o600)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); p.arguments = ["-t", zip.path]
        let out = Pipe(); p.standardOutput = out; try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        XCTAssertTrue(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("audio/0001.wav"))
        #endif
    }
}
