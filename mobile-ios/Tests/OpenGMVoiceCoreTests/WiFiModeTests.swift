import XCTest
@testable import OpenGMVoiceCore

final class WiFiModeTests: XCTestCase {
    func testOriginalDefaultAndPersistedModeNeverAffectManagerHTTPS() throws {
        let legacy = try Pairing.unpack(Data(#"{"helper_host":"gym.local","helper_token":"sample"}"#.utf8))
        XCTAssertFalse(legacy.helper_encrypted)
        XCTAssertFalse(HelperClient().encrypted)
        XCTAssertFalse(WifiTransport.Address(host: "gym.local", port: 8765, token: "sample").encrypted)
        var p = legacy
        p.helper_encrypted = true
        let saved = try JSONEncoder().encode(p)
        XCTAssertEqual(try Pairing.unpack(saved), p)
        XCTAssertTrue(try Pairing.unpack(Data(#"{"helper_encrypted":false}"#.utf8), preservingEncrypted: true).helper_encrypted)
        XCTAssertTrue(try Pairing.helperEncryption(["helper_encrypted": true]))
        XCTAssertFalse(try Pairing.helperEncryption([:]))
        for input: Any in [NSNull(), "true", 1, 0] {
            XCTAssertThrowsError(try Pairing.helperEncryption(["helper_encrypted": input]))
        }
        for mode in [true, false] {
            p.helper_encrypted = mode
            p.manager_url = "http://studio.local:5001"
            p.manager_token = "sample"
            XCTAssertThrowsError(try p.validated())
        }
    }

    #if os(macOS)
    /// This launches only the repository's in-memory fake with random ports bound to
    /// loopback. There is no option to enter a physical machine address or token.
    func testLoopbackOriginalEncryptedLegacyAndNoFallback() async throws {
        guard let interpreter = ProcessInfo.processInfo.environment["OPENGM_TEST_PYTHON"] else {
            throw XCTSkip("Set OPENGM_TEST_PYTHON to the Manager Python with cryptography for dual-mode integration.")
        }
        let base = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let code = #"""
import os, sys, ssl, threading
from bridge import gm_wifi_bridge as bridge
token = os.environ.pop('OPENGM_FIXTURE_SECRET')
make = bridge.make_mock_handler
def handler(mock):
    class Fixture(make(mock)):
        def do_GET(self):
            if self.path in ('/mirror.mjpeg', '/audio.pcm'):
                if not self._authorized():
                    return self._send_json(401, {'error':'Missing test credential'})
                return self._send_json(200, {'path':self.path, 'tls':isinstance(self.connection, ssl.SSLSocket)})
            return super().do_GET()
    return Fixture
bridge.make_mock_handler = handler
dual, _ = bridge.start_mock_server('127.0.0.1', 0, token)
strict, _ = bridge.start_mock_server('127.0.0.1', 0, token, encrypted_only=True)
old = bridge.ReusableThreadingTCPServer(('127.0.0.1', 0), handler(bridge.MockGymMonsterState(token)))
servers = (dual, strict, old)
try:
    for server in servers:
        threading.Thread(target=server.serve_forever, daemon=True).start()
    print(*(s.server_address[1] for s in servers), flush=True)
    sys.stdin.readline()
finally:
    for server in servers:
        server.shutdown()
        server.server_close()
"""#
        let secret = UUID().uuidString
        let proc = Process(), input = Pipe(), output = Pipe()
        proc.currentDirectoryURL = base
        proc.executableURL = URL(fileURLWithPath: interpreter)
        proc.arguments = ["-B", "-c", code]
        proc.environment = ["OPENGM_FIXTURE_SECRET": secret, "TMPDIR": FileManager.default.temporaryDirectory.path]
        proc.standardInput = input
        proc.standardOutput = output
        try proc.run()
        defer {
            try? input.fileHandleForWriting.close()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0)
        }
        let ports = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            .split(whereSeparator: { $0.isWhitespace }).compactMap { Int($0) }
        guard ports.count == 3 else { XCTFail("The loopback helper failed to start."); return }
        func client(_ port: Int, _ encrypted: Bool, token: String? = nil) -> HelperClient {
            HelperClient(host: "127.0.0.1", port: port, token: token ?? secret, encrypted: encrypted)
        }
        for (port, mode) in [(ports[0], false), (ports[0], true), (ports[1], true), (ports[2], false)] {
            let helper = client(port, mode)
            defer { helper.close() }
            let request = URLRequest(url: helper.baseURL.appendingPathComponent("state"))
            let (data, response) = try await helper.data(for: request)
            XCTAssertEqual(response.url?.scheme, mode ? "https" : "http")
            XCTAssertEqual(response.url?.port, mode ? port + 1 : port)
            XCTAssertEqual(try DirectRequests.json(data, response, name: "Fixture")["weight_on"] as? Bool, false)
            let off = try await helper.sendCommand("turn_off")
            XCTAssertEqual((try JSONSerialization.jsonObject(with: off) as? [String: Any])?["confirmed"] as? Bool, true)
            for path in ["mirror.mjpeg", "audio.pcm"] {
                let media = try await helper.stream(path)
                XCTAssertEqual(media.pin != nil, mode)
                XCTAssertEqual(media.request.url?.scheme, mode ? "https" : "http")
                let session = try PinnedHTTPS.session(pin: media.pin)
                defer { session.invalidateAndCancel() }
                let (payload, reply) = try await session.data(for: media.request)
                let json = try DirectRequests.json(payload, reply, name: "Fixture")
                XCTAssertEqual(json["path"] as? String, "/" + path)
                XCTAssertEqual(json["tls"] as? Bool, mode)
            }
            helper.close()
            do { _ = try await helper.data(for: request); XCTFail("Closed client was reused") }
            catch { XCTAssertTrue(error is CancellationError) }
        }
        for blocked in [client(ports[1], false), client(ports[2], true), client(ports[0], true, token: "wrong"),
                        client(ports[0], false, token: "wrong")] {
            defer { blocked.close() }
            do { _ = try await blocked.sendCommand("turn_off"); XCTFail("Unexpected fallback or invalid token accepted") }
            catch { XCTAssertTrue(error is LinkError) }
        }
        var address = WifiTransport.Address(host: "127.0.0.1", port: ports[0], token: secret)
        let wifi = WifiTransport { address }
        defer { wifi.close() }
        for mode in [false, true, false] {
            address.encrypted = mode
            let media = try await wifi.stream("audio.pcm")
            XCTAssertEqual(media.request.url?.scheme, mode ? "https" : "http")
            XCTAssertEqual(media.pin != nil, mode)
        }
        address.encrypted = true
        address.token = "wrong"
        do { _ = try await wifi.stream("audio.pcm"); XCTFail("A replaced token reused an earlier pin") }
        catch { XCTAssertTrue(error is LinkError) }
    }
    #endif
}
