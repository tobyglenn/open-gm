import XCTest
@testable import OpenGMVoiceCore

private final class ProbeTransport: Transport {
    var name = "Probe"
    var available = true
    var state: [String: Any] = ["controller_ready": true, "weight_on": false, "weight_value": 25.0, "unit": "lbs"]
    var result: [String: Any] = ["ok": true, "confirmed": true, "reason": "done"]
    var before: (() async throws -> Void)?
    private let lock = NSLock()
    private var log: [String] = []
    var actions: [String] { lock.withLock { log } }

    func request(_ method: String, _ path: String, body: [String: Any]?, timeout: TimeInterval) async throws -> [String: Any] {
        let key = body?["action"] as? String ?? path
        lock.withLock { log.append(key) }
        try await before?()
        return path == "/state" ? state : result
    }
}

private actor Gate {
    private var held: CheckedContinuation<Void, Never>?
    func block(_ began: XCTestExpectation) async {
        await withCheckedContinuation { held = $0; began.fulfill() }
    }
    func release() { held?.resume(); held = nil }
}

final class SafetyTests: XCTestCase {
    func testManagerURLAndHomeNetworkPolicy() throws {
        for host in ["127.0.0.1", "localhost", "studio.local", "gym", "10.0.8.9", "192.168.1.1", "172.31.255.255", "169.254.28.2", "::1", "[fd88::1]", "fe80::3"] {
            XCTAssertTrue(Endpoint.isLocal(host), host)
            XCTAssertEqual(try Endpoint.local(host, port: 5001).port, 5001)
        }
        for host in ["", "192.168.1.1.example.org", "8.8.8.8", "172.32.0.1", "100.64.0.1", "198.51.100.1",
                     "0123", "0x08080808", "http://example.org", "host@private", "a b", "host:8080", "2001:db8::1"] {
            XCTAssertFalse(Endpoint.isLocal(host), host)
            XCTAssertThrowsError(try Endpoint.local(host, port: 5001), host)
        }
        for invalid in ["http://example.org", "ftp://127.0.0.1", "https://u:p@example.org", "http://10.0.0.2?token=x",
                        "https://example.org/#fragment", "http://host:0/", "http://host:70000", "http://127.0.0.1\\@example.org", "https://"] {
            XCTAssertThrowsError(try Endpoint.manager(invalid), invalid)
        }
        let path = try Endpoint.manager(" https://example.org/open-gm/// \n").appendingPathComponent("api/v1/dashboard")
        XCTAssertEqual(path.absoluteString, "https://example.org/open-gm/api/v1/dashboard")
        XCTAssertThrowsError(try Endpoint.manager("http://studio.local:8080/"))
        XCTAssertThrowsError(try Endpoint.manager("http://127.0.0.1:5001/"))
        XCTAssertEqual(try Endpoint.manager("https://studio.local:8080/").port, 8080)
    }

    func testPairingSupportsManagerOnlyBluetoothOnlyAndDynamicPort() throws {
        let manager = try Pairing(manager_url: "https://training.example.org/gym/", manager_token: " test-token ").validated()
        XCTAssertTrue(manager.managerReady)
        XCTAssertFalse(manager.helperReady)
        XCTAssertEqual(manager.manager_token, "test-token")
        let helper = try Pairing(helper_token: "example").validated()
        XCTAssertTrue(helper.helperReady)
        XCTAssertFalse(helper.managerReady)
        XCTAssertThrowsError(try Pairing(host: "10.0.0.9", manager_port: 5093, manager_token: "sample").validated())
        let mac = try Pairing(host: "10.0.0.9", manager_port: 5093, manager_token: "sample",
                              manager_pin: String(repeating: "ab", count: 32)).validated()
        XCTAssertEqual(mac.managerAddress?.absoluteString, "https://10.0.0.9:5093")
        XCTAssertThrowsError(try Pairing().validated())
        XCTAssertThrowsError(try Pairing(helper_host: "gym.local").validated())
        XCTAssertThrowsError(try Pairing(helper_host: "gym.local", helper_port: -1, helper_token: "sample").validated())
        XCTAssertThrowsError(try Pairing(manager_url: "https://example.org", manager_token: "test\r\nother: x").validated())
        XCTAssertThrowsError(try Pairing(manager_token: "example").validated())
    }

    func testManagerFailsClosedOnRedirectOrMalformedResponse() throws {
        let u = URL(string: "https://example.org")!
        func decode(_ code: Int, _ body: String) throws -> [String: Any] {
            let response = HTTPURLResponse(url: u, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
            return try DirectRequests.json(Data(body.utf8), response, name: "Server")
        }
        XCTAssertThrowsError(try decode(200, "<html>Login</html>"))
        XCTAssertThrowsError(try decode(307, "{}"))
        XCTAssertThrowsError(try decode(302, "{\"ok\":true}"))
        XCTAssertEqual(try decode(401, "{\"ok\":true,\"error\":\"unauthorized\"}")["ok"] as? Bool, false)
        XCTAssertEqual(try decode(403, "{}")["http_status"] as? Int, 403)
        XCTAssertEqual(try decode(200, "{\"ok\":true}")["ok"] as? Bool, true)
    }

    @MainActor func testOnlyConfirmedExactChangesCanStartAFollowup() async {
        for refused: [String: Any] in [
            ["ok": true, "confirmed": false],
            ["ok": true, "confirmed": NSNull()],
            ["ok": true, "confirmed": true, "reason": "nearest"],
            ["ok": false, "confirmed": true],
            ["ok": true, "confirmed": true, "detail": "30 lbs; extra weight unchanged: no button"]
        ] {
            let wifi = ProbeTransport()
            wifi.result = refused
            let queue = WorkoutCommands(link: LinkRouter(wifi: wifi, bluetooth: ProbeTransport(), demo: DemoTransport()))
            let result = await queue.submit([("add_weight", ["delta": 5]), ("turn_on", [:])]).value
            XCTAssertFalse(result.ok)
            XCTAssertEqual(wifi.actions, ["add_weight"])
        }
        let wifi = ProbeTransport()
        let queue = WorkoutCommands(link: LinkRouter(wifi: wifi, bluetooth: ProbeTransport(), demo: DemoTransport()))
        let ok = await queue.submit([("add_weight", ["delta": 5]), ("turn_on", [:])]).value
        XCTAssertTrue(ok.ok)
        XCTAssertEqual(wifi.actions, ["add_weight", "/state", "turn_on"])
    }

    @MainActor func testRejectsUnknownWeightAndMismatchedStartingLoad() async {
        for state: [String: Any] in [[:], ["controller_ready": false, "weight_on": false], ["controller_ready": true, "weight_on": NSNull()]] {
            let wifi = ProbeTransport(); wifi.state = state
            let queue = WorkoutCommands(link: LinkRouter(wifi: wifi, bluetooth: ProbeTransport(), demo: DemoTransport()))
            let on = await queue.submit([("turn_on", [:])]).value
            XCTAssertFalse(on.ok)
            let off = await queue.submit([("turn_off", [:])]).value
            XCTAssertTrue(off.ok)
            XCTAssertEqual(wifi.actions, ["/state", "turn_off"])
        }
        let wifi = ProbeTransport()
        let queue = WorkoutCommands(link: LinkRouter(wifi: wifi, bluetooth: ProbeTransport(), demo: DemoTransport()))
        let change = await queue.submit([("change_weight", ["from_weight": "100", "to_weight": "110", "unit": "lbs"])]).value
        XCTAssertFalse(change.ok)
        XCTAssertEqual(wifi.actions, ["/state"])
    }

    @MainActor func testClosingRouteDropsInflightFallbackAndPendingCommands() async {
        let wifi = ProbeTransport(), ble = ProbeTransport(), gate = Gate()
        let began = expectation(description: "first command in flight")
        wifi.before = { await gate.block(began); throw LinkError("reply lost") }
        let link = LinkRouter(wifi: wifi, bluetooth: ble, demo: DemoTransport())
        let queue = WorkoutCommands(link: link)
        let inflight = queue.submit([("add_weight", ["delta": 5])])
        let pending = queue.submit([("turn_on", [:])])
        await fulfillment(of: [began], timeout: 3)
        queue.close()
        await gate.release()
        let a = await inflight.value, b = await pending.value
        XCTAssertFalse(a.ok)
        XCTAssertFalse(b.ok)
        XCTAssertEqual(wifi.actions, ["add_weight"])
        XCTAssertTrue(ble.actions.isEmpty)
        XCTAssertNil(link.active)
    }

    @MainActor func testOffDropsQueuedStartsAndDoesNotWaitForOldReply() async {
        let wifi = ProbeTransport(), gate = Gate()
        let began = expectation(description: "command started")
        wifi.before = { if wifi.actions.count == 1 { await gate.block(began) } }
        let queue = WorkoutCommands(link: LinkRouter(wifi: wifi, bluetooth: ProbeTransport(), demo: DemoTransport()))
        let first = queue.submit([("set_mode", ["mode": "chain"])])
        let second = queue.submit([("turn_on", [:])])
        await fulfillment(of: [began], timeout: 3)
        let released = expectation(description: "release delivered")
        let off = queue.submit([("turn_off", [:])], finished: { _ in released.fulfill() })
        await fulfillment(of: [released], timeout: 3)
        await gate.release()
        let a = await first.value, b = await second.value, c = await off.value
        XCTAssertFalse(a.ok)
        XCTAssertFalse(b.ok)
        XCTAssertTrue(c.ok)
        XCTAssertEqual(wifi.actions, ["set_mode", "turn_off"])
        wifi.before = nil
    }

    @MainActor func testQueueExpiresDelayedStarts() async {
        let wifi = ProbeTransport()
        var clock = 0.0
        let queue = WorkoutCommands(link: LinkRouter(wifi: wifi, bluetooth: ProbeTransport(), demo: DemoTransport()), now: { clock })
        let task = queue.submit([("turn_on", [:])])
        clock = 6
        let result = await task.value
        XCTAssertFalse(result.ok)
        XCTAssertTrue(wifi.actions.isEmpty)
    }

    func testPracticeSessionNeverUsesLiveTransports() async throws {
        let wifi = ProbeTransport(), ble = ProbeTransport(), demo = DemoTransport()
        let route = LinkRouter(wifi: wifi, bluetooth: ble, demo: demo)
        route.demoMode = true
        _ = try await route.command("turn_on")
        let locked = try await route.command("add_weight", params: ["delta": 5])
        XCTAssertEqual(locked["ok"] as? Bool, false)
        demo.mode = "rowing"
        _ = try await route.tap(0.86, 0.5)
        var state = try await route.state()
        XCTAssertEqual(state["rowing_level"] as? Int, 4)
        XCTAssertEqual(state["weight_on"] as? Bool, false)
        demo.mode = "pilates"
        _ = try await route.command("add_band", params: ["bands": ["pink", "blue"]])
        state = try await route.state()
        XCTAssertEqual(state["pilates_bands"] as? [String], ["pink", "blue"])
        _ = try await route.request("PUT", "/overlays", body: ["exercise_card": false])
        let overlays = try await route.request("GET", "/overlays")
        XCTAssertEqual(overlays["exercise_card"] as? Bool, false)
        XCTAssertTrue(wifi.actions.isEmpty)
        XCTAssertTrue(ble.actions.isEmpty)
    }

    func testCustomWakeAndPhrasesCannotSilentlyReplaceStop() throws {
        let contract = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/voice-commands.json")
        let parser = try CommandParser(contractData: Data(contentsOf: contract))
        XCTAssertEqual(parser.parse("stop", customPhrases: ["stop": "turn on"]).actions.first?.action, "turn_off")
        XCTAssertFalse(parser.parse("fred turn on", wakeWordEnabled: true, wakeWord: "trainer").matched)
        XCTAssertTrue(parser.parse("Hey trainer turn off", wakeWordEnabled: true, wakeWord: "trainer").matched)
        XCTAssertFalse(parser.parse("change 15 kg to 40 lbs").matched)
        XCTAssertFalse(parser.parse("add 1.5 levels", mode: "rowing").matched)
        XCTAssertFalse(parser.parse("add " + String(repeating: "9", count: 600) + " levels", mode: "rowing").matched)
    }

    func testMonthHandlesLeapDayAndCalendarBoundaries() throws {
        let calendar = TrainingMonth.calendar
        let leap = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 29)))
        let days = TrainingMonth.cells(leap).compactMap { $0 }
        XCTAssertEqual(days.count, 29)
        XCTAssertEqual(TrainingMonth.day(try XCTUnwrap(days.last)), "2024-02-29")
        let next = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: leap))
        let month = try TrainingMonth(SampleTraining.month(leap, today: leap), expected: "2024-02")
        XCTAssertNil(month.days["2024-03-01"])
        let march = try TrainingMonth(SampleTraining.month(next, today: leap), expected: "2024-03")
        XCTAssertEqual(march.days["2024-03-01"]?.first?.status, "planned")
        let upper = try XCTUnwrap(month.days["2024-02-29"]?.first)
        let detail = SampleTraining.session(upper)
        let exercises = try XCTUnwrap(detail["exercises"] as? [[String: Any]])
        let sets = exercises.flatMap { $0["sets"] as? [[String: Int]] ?? [] }
        XCTAssertEqual(sets.reduce(0) { $0 + ($1["weight"] ?? 0) * ($1["reps"] ?? 0) }, 2400)
        XCTAssertThrowsError(try TrainingMonth(SampleTraining.month(next), expected: "2024-02"))
    }

    func testCalendarAvoidsDuplicateRowsAndForeignIdentifiers() throws {
        let data: [String: Any] = [
            "month": "2026-12", "unit": "kg",
            "days": ["2026-12-18": [
                "done": [["title": "Bench", "id": 17, "source": "speediance"],
                         ["title": "Walk", "id": 18, "source": "apple_health"],
                         ["title": "Squats", "id": "../tokens", "source": "speediance"]],
                "planned": [["title": "Bench", "status": "done"], ["title": "Other", "status": "different"]]
            ]]
        ]
        let month = try TrainingMonth(data, expected: "2026-12")
        let rows = try XCTUnwrap(month.days["2026-12-18"])
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows.compactMap(\.sessionID), ["17"])
        XCTAssertEqual(rows.last?.status, "different")
    }

    func testSavedAndPlannedWorkoutLinks() throws {
        let rows = try TrainingMonth.savedWorkouts(["workouts": [
            ["name": "Warrior 2", "code": "id_20-a"], ["name": "Warrior 2", "code": "id_30"],
            ["name": "Bad", "code": "../tokens"], ["name": "Empty", "code": ""]
        ]])
        XCTAssertEqual(rows.map(\.title), ["Warrior 2", "Warrior 2", "Bad", "Empty"])
        XCTAssertEqual(rows.compactMap(\.detailPath), ["api/v1/workouts/id_20-a", "api/v1/workouts/id_30"])
        XCTAssertThrowsError(try TrainingMonth.savedWorkouts([:]))
        let row: [String: Any] = ["title": "Warrior 2", "code": "id_20-a", "source": "speediance", "id": 123]
        let planned = TrainingMonth.Item(id: "a", date: "2026-12-29", data: row, completed: false)
        let completed = TrainingMonth.Item(id: "b", date: "2026-12-29", data: row, completed: true)
        XCTAssertEqual(planned.detailPath, rows.first?.detailPath)
        XCTAssertEqual(completed.detailPath, "api/v1/history/sessions/123")
    }
}
