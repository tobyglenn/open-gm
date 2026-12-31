import Foundation
import Darwin
import XCTest
import OpenGMVoiceCore
@testable import OpenGMApp

final class SecureDesktopTests: XCTestCase {
    private static func fixtureLine(_ handle: FileHandle) throws -> String {
        var watcher = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&watcher, 1, 8_000) == 1, watcher.revents & Int16(POLLIN) != 0 else {
            throw URLError(.timedOut)
        }
        return String(decoding: handle.availableData, as: UTF8.self)
    }

    func testPairingRequiresPhoneCodeAndNeverAdvertisesTheLocalListener() throws {
        let pin = String(repeating: "a1", count: 32)
        func transport(_ port: Int, _ p: String) -> ManagerTransport? {
            ManagerTransport.read(Data("{\"port\":\(port),\"pin\":\"\(p)\"}".utf8), excluding: 5001)
        }
        XCTAssertNil(transport(5001, pin))
        XCTAssertNil(transport(0, pin))
        XCTAssertNil(transport(5002, pin.uppercased()))
        let tls = try XCTUnwrap(transport(5002, pin))
        let record = tls.record(name: "Mac", address: "192.168.1.2")
        XCTAssertEqual(record["manager_pin"], Data(pin.utf8))
        XCTAssertEqual(record["manager_port"], Data("5002".utf8))
        XCTAssertEqual(record["pairing"], Data("2".utf8))
        XCTAssertNil(record["mock_port"])
        let values = try XCTUnwrap(tls.credentials(address: "192.168.1.2", name: "Mac", token: "demo", helper: nil))
        XCTAssertEqual(values["manager_url"] as? String, "https://192.168.1.2:5002")
        XCTAssertEqual(values["manager_pin"] as? String, pin)
        XCTAssertNil(values["helper_token"])
        XCTAssertNil(values["helper_encrypted"])
        let request = PendingPairRequest(id: "1", name: "Phone", address: "192.168.1.3", requiresCode: true)
        for invalid in ["", "1234567", "123456789", "A0Q1 0000", "1234\n6789"] {
            XCTAssertNil(request.decision(allow: true, code: invalid))
        }
        let decision = try XCTUnwrap(request.decision(allow: true, code: "aabb c0de"))
        XCTAssertEqual(decision["verification_code"] as? String, "AABBC0DE")
        XCTAssertEqual(decision["manager_only"] as? Bool, true)
        XCTAssertNil(decision["helper_token"])
        XCTAssertNil(decision["helper_encrypted"])
        let helper = try XCTUnwrap(TrustedHelper(host: "127.0.0.1", port: "18765", token: "test-code"))
        let deny = try XCTUnwrap(request.decision(allow: false, helper: helper))
        XCTAssertEqual(deny.count, 2)
        let local = PendingPairRequest(id: "2", name: "Phone", address: "127.0.0.1", requiresCode: false)
        let direct = try XCTUnwrap(local.decision(allow: true, helper: helper))
        XCTAssertNil(direct["verification_code"])
        XCTAssertEqual(direct["helper_host"] as? String, "")
        XCTAssertEqual(direct["helper_token"] as? String, "test-code")
        XCTAssertEqual(direct["helper_encrypted"] as? Bool, false)
        XCTAssertEqual(helper.managerFields["encrypted"] as? Bool, false)
        XCTAssertNil(TrustedHelper(host: helper.host, port: "65535", token: helper.token))
        for encrypted in [false, true] {
            let paired = try XCTUnwrap(TrustedHelper(host: helper.host, port: helper.port, token: helper.token, encrypted: encrypted))
            XCTAssertEqual(paired.managerFields["encrypted"] as? Bool, encrypted)
            let adb = try XCTUnwrap(tls.credentials(address: "192.168.1.2", name: "Mac", token: "demo", helper: paired))
            XCTAssertEqual(adb["helper_encrypted"] as? Bool, encrypted)
            XCTAssertEqual(adb["manager_url"] as? String, "https://192.168.1.2:5002")
            XCTAssertEqual(adb["helper_port"] as? Int, 18765)
            let accepted = try XCTUnwrap(request.decision(allow: true, code: "aabb c0de", helper: paired))
            XCTAssertEqual(accepted["helper_encrypted"] as? Bool, encrypted)
        }
    }

    @MainActor func testWifiChoicePersistsAndInvalidatesOldTarget() throws {
        let domain = "com.opengm.desktop-tests.\(UUID())"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { prefs.removePersistentDomain(forName: domain) }
        let controller = AppController(startServices: false, wifiPreferences: prefs)
        XCTAssertFalse(controller.helperEncrypted)
        XCTAssertFalse(controller.helperClient.encrypted)
        controller.lastVoiceResult = "stale"
        controller.setHelperEncrypted(true)
        XCTAssertTrue(controller.helperClient.encrypted)
        XCTAssertEqual(controller.lastVoiceResult, "")
        let restarted = AppController(startServices: false, wifiPreferences: prefs)
        XCTAssertTrue(restarted.helperEncrypted)
        restarted.setHelperEncrypted(false)
        XCTAssertFalse(AppController(startServices: false, wifiPreferences: prefs).helperEncrypted)
    }

    func testManagerCanLocateSignedInToolsWithoutInheritingApiKeys() {
        let env = ManagerProcess.childEnvironment([
            "HOME": "/test", "PATH": ".:/bin", "ANTHROPIC_AUTH_TOKEN": "x", "GOOGLE_API_KEY": "x",
            "openai_api_key": "x", "CLAUDE_CODE_OAUTH_TOKEN": "x", "GEMINI_API_TOKEN": "x"
        ])
        XCTAssertEqual(env.count, 2)
        XCTAssertEqual(env["HOME"], "/test")
        XCTAssertEqual(env["PATH"], "/bin:/test/.local/bin:/opt/homebrew/bin:/usr/local/bin:/test/.npm-global/bin")
    }

    func testManagerRequiresExplicitBooleanMode() throws {
        let decoder = JSONDecoder()
        for bad in ["{}", "{\"encrypted\":1}", "{\"encrypted\":\"false\"}"] {
            XCTAssertThrowsError(try decoder.decode(ManagerWifiSettings.self, from: Data(bad.utf8)))
        }
        let fresh = try decoder.decode(ManagerWifiSettings.self, from: Data("{\"encrypted\":false}".utf8))
        XCTAssertFalse(fresh.matches("gym.local", port: 8765))
    }

    @MainActor func testOriginalHelperAndIndependentRelease() async throws {
        try await verifyHelper(encrypted: false)
    }

    @MainActor func testVerifiedHelperAndIndependentRelease() async throws {
        try await verifyHelper(encrypted: true)
    }

    /// Loopback ports and an ephemeral token. A slow simulated adjustment
    /// must never hold up a release in either Wi-Fi mode.
    @MainActor private func verifyHelper(encrypted: Bool) async throws {
        let env = ProcessInfo.processInfo.environment
        let root = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        let resources = env["OPENGM_TEST_RESOURCES"].map { URL(fileURLWithPath: $0) }
        let override = env["OPENGM_TEST_PYTHON"].map { URL(fileURLWithPath: $0) }
        let python = resources?.appendingPathComponent("python/bin/python3") ?? override ?? root.appendingPathComponent(".venv/bin/python")
        let manager = resources?.appendingPathComponent("OpenManager") ?? root
        if resources == nil, !FileManager.default.isExecutableFile(atPath: python.path) { throw XCTSkip("Python test environment missing.") }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("OpenGM-test-\(UUID())")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let fixture = Process(), input = Pipe(), ready = Pipe()
        fixture.executableURL = python
        fixture.currentDirectoryURL = manager
        fixture.standardInput = input
        fixture.standardOutput = ready
        fixture.environment = ["PATH": "/usr/bin:/bin", "HOME": temp.path, "TMPDIR": temp.path, "OPENGM_DATA_DIR": temp.path]
        fixture.arguments = ["-I", "-B", "-u", "-c", """
            import os,sys,time,threading
            sys.path.insert(0,os.getcwd())
            from bridge.gm_wifi_bridge import start_mock_server
            server,mock=start_mock_server('127.0.0.1',0,sys.stdin.readline().strip())
            original=mock.apply_command
            def delayed(body):
                action=body.get('action')
                if action=='add_weight':
                    print('busy')
                    time.sleep(0.65)
                return original(body)
            mock.apply_command=delayed
            threading.Thread(target=server.serve_forever,daemon=True).start()
            print(server.server_address[1])
            sys.stdin.read()
            server.shutdown()
            server.server_close()
            """]
        try fixture.run()
        defer {
            try? input.fileHandleForWriting.close()
            if fixture.isRunning { fixture.terminate() }
            fixture.waitUntilExit()
        }
        let secret = UUID().uuidString
        try input.fileHandleForWriting.write(contentsOf: Data((secret + "\n").utf8))
        let line = try Self.fixtureLine(ready.fileHandleForReading)
        let port = try XCTUnwrap(Int(line.trimmingCharacters(in: .newlines)))
        func makeClient() -> HelperClient { HelperClient(host: "127.0.0.1", port: port, token: secret, encrypted: encrypted) }
        let client = makeClient()
        defer { client.close() }
        let state = URLRequest(url: client.baseURL.appendingPathComponent("state"), timeoutInterval: 4)
        let bad = HelperClient(host: "127.0.0.1", port: port, token: "wrong-token", encrypted: encrypted)
        if encrypted {
            do { _ = try await bad.data(for: state); XCTFail("A mismatched pairing token was accepted") } catch {}
        } else {
            let (_, rejected) = try await bad.data(for: state)
            XCTAssertEqual((rejected as? HTTPURLResponse)?.statusCode, 401)
        }
        bad.close()
        let (_, response) = try await client.data(for: state)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(response.url?.scheme, encrypted ? "https" : "http")
        XCTAssertEqual(response.url?.port, encrypted ? port + 1 : port)
        func milliseconds(_ start: ContinuousClock.Instant) -> Double {
            let elapsed = start.duration(to: .now).components
            return Double(elapsed.seconds) * 1e3 + Double(elapsed.attoseconds) / 1e15
        }
        func sample(_ who: HelperClient, action: String) async throws -> Double {
            let start = ContinuousClock.now
            let data = try await who.sendCommand(action, params: action == "set_weight" ? ["weight": 20] : [:])
            let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(reply["confirmed"] as? Bool, true)
            return milliseconds(start)
        }
        let measure = env["OPENGM_TEST_LATENCY"] == "1"
        var cold = [Double](), warm = [Double](), release = [Double]()
        for _ in 0..<(measure ? 25 : 1) {
            let isolated = makeClient()
            defer { isolated.close() }
            cold.append(try await sample(isolated, action: "turn_off"))
        }
        for _ in 0..<(measure ? 75 : 2) {
            warm.append(try await sample(client, action: "set_weight"))
            release.append(try await sample(client, action: "turn_off"))
        }
        let runner = MachineCommands()
        var sent = [String]()
        func send(_ step: MachineCommands.Step, _ current: () -> Bool) async throws -> [String: Any] {
            sent.append(step.action)
            let data = try await client.sendCommand(step.action)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let task = Task { @MainActor in
            await runner.run([.init("add_weight"), .init("turn_on")], send: send, message: { _, _ in })
        }
        let began = ContinuousClock.now
        while sent.isEmpty && began.duration(to: .now) < .seconds(1) { await Task.yield() }
        // /command logs a single signal over a private pipe when adjustment starts.
        let handle = ready.fileHandleForReading
        let busy = try await Task.detached { try Self.fixtureLine(handle) }.value
        XCTAssertTrue(busy.contains("busy"))
        let start = ContinuousClock.now
        await runner.run([.init("turn_off")], send: send, message: { _, failed in XCTAssertFalse(failed) })
        let ms = milliseconds(start)
        await task.value
        XCTAssertLessThan(ms, 550)
        XCTAssertEqual(sent, ["add_weight", "turn_off"])
        if measure {
            let mode = encrypted ? "pinned HTTPS" : "original HTTP"
            for (label, times) in [("cold-release", cold), ("warm-adjustment", warm), ("warm-release", release)] {
                let values = times.sorted()
                print("LATENCY loopback \(mode) \(label) count=\(values.count) median_ms=\(values[values.count / 2]) p95_ms=\(values[Int(ceil(Double(values.count) * 0.95)) - 1])")
            }
            print("LATENCY loopback \(mode) release_during_650ms_adjustment_ms=\(ms)")
        }
    }

    /// A project's Python without `cryptography` ran the Hub, but no phone could reach it.
    func testIncompletePythonIsNotUsed() throws {
        let venv = FileManager.default.temporaryDirectory.appendingPathComponent("opengm-venv-\(UUID())")
        defer { try? FileManager.default.removeItem(at: venv) }
        let files = FileManager.default
        func add(_ path: String) throws {
            let file = venv.appendingPathComponent(path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            XCTAssertTrue(files.createFile(atPath: file.path, contents: Data(), attributes: [.posixPermissions: 0o755]))
        }
        XCTAssertFalse(AppController.complete(venv.path))
        try add("bin/python")
        for package in ["flask", "requests"] { try add("lib/python3.14/site-packages/\(package)/__init__.py") }
        XCTAssertFalse(AppController.complete(venv.path))
        try add("lib/python3.14/site-packages/cryptography/__init__.py")
        XCTAssertTrue(AppController.complete(venv.path))
    }
}
