import Foundation
import XCTest
import Network
import UIKit
import ImageIO

/// Run on a clean simulator. Test-only pairing is injected into Debug simulator builds.
/// The fixture binds to loopback, serves invented data and never forwards any requests.
final class AppUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Use a simulator. Never send test input to a paired device.")
        #else
        continueAfterFailure = false
        app.launchArguments = ["-OpenGMUITesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        #endif
    }

    override func tearDown() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        // SwiftUI lazy grids do not expose their children to accessibility until they are onscreen.
        if ["overlays", "debug", "mirrorButton"].contains(id) {
            for _ in 0..<4 where !button.exists || !button.isHittable { app.swipeUp() }
        }
        XCTAssertTrue(button.waitForExistence(timeout: 7), "Missing \(id)", file: file, line: line)
        for _ in 0..<4 where !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.isHittable, "\(id) is offscreen", file: file, line: line)
        button.tap()
    }

    private func wait(_ id: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = app.staticTexts[id].firstMatch
        let predicate = NSPredicate(format: "label == %@", value)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: field)], timeout: 8),
                       .completed, "Expected \(id) to show \(value).", file: file, line: line)
    }

    private func capture(_ name: String) {
        let screen = XCUIScreen.main.screenshot()
        let pixels = screen.image
        // XCT screenshots of a rotated iPad carry portrait pixels and a rotation tag.
        // Encode those same pixels in their displayed orientation for the store.
        let image: XCTAttachment
        if pixels.imageOrientation == .up {
            image = XCTAttachment(screenshot: screen)
        } else {
            let format = UIGraphicsImageRendererFormat()
            format.opaque = true
            format.scale = pixels.scale
            let renderer = UIGraphicsImageRenderer(size: pixels.size, format: format)
            let frame = renderer.image { _ in pixels.draw(at: .zero) }.cgImage!
            let rgb = CGContext(data: nil, width: frame.width, height: frame.height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: frame.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            rgb.draw(frame, in: CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
            let png = NSMutableData()
            let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, rgb.makeImage()!, nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            image = XCTAttachment(data: png as Data, uniformTypeIdentifier: "public.png")
        }
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    private var day: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: Date())
    }

    private func openSession(_ exercise: String, screenshots: Bool) {
        tap("calendar")
        let workout = "workout-\(day)-0"
        XCTAssertTrue(app.buttons[workout].waitForExistence(timeout: 6))
        if screenshots { capture("08-calendar") }
        tap(workout)
        XCTAssertTrue(app.staticTexts[exercise].waitForExistence(timeout: 6))
        if screenshots { capture("09-details") }
        tap("backToMonth")
        tap("nextMonth")
        tap("today")
        XCTAssertTrue(app.buttons[workout].waitForExistence(timeout: 6))
        tap("closeCalendar")
    }

    func testDemoTour() throws {
        app.launch()
        if XCUIScreen.main.screenshot().image.size.width > 760 { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertTrue(app.buttons["tryDemo"].waitForExistence(timeout: 10))
        capture("01-welcome")
        tap("tryDemo")
        wait("weight", "25")
        capture("02-remote")
        tap("increase")
        wait("weight", "30")
        tap("turnOn")
        XCTAssertTrue(app.buttons["turnOff"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["increase"].isEnabled)
        tap("turnOff")
        tap("commands")
        XCTAssertTrue(app.navigationBars["What can I say?"].waitForExistence(timeout: 4))
        capture("03-commands")
        tap("doneSheet")
        tap("type")
        let text = app.textFields["typedCommand"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("set weight to 35 pounds")
        tap("runTyped")
        wait("weight", "35")
        tap("mode-pilates")
        tap("band-pink")
        tap("band-blue")
        wait("weight", "2")
        capture("04-pilates")
        tap("mode-rowing")
        wait("weight", "3")
        tap("increase")
        wait("weight", "4")
        tap("mode-guided")
        tap("tab-dashboard")
        wait("todayVolume", "2,400")
        capture("05-dashboard")
        openSession("Cable row", screenshots: true)
        tap("tab-coach")
        tap("Make tomorrow lighter")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Try an easy day")).firstMatch.waitForExistence(timeout: 4))
        capture("06-coach")
        tap("tab-health")
        wait("readinessScore", "82")
        XCTAssertFalse(app.buttons["syncHealth"].exists)
        capture("07-health")
        tap("tab-remote")
        tap("connection")
        XCTAssertTrue(app.buttons["tryDemo"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["turnOn"].exists)
    }

    func testDemoIsolationAndReconnection() throws {
        let server = try Fixture()
        defer { server.stop() }
        app.launchEnvironment["OPENGM_UI_FIXTURE_PORT"] = String(server.port)
        app.launch()
        wait("weight", "42")
        let alert = app.alerts.firstMatch
        tap("tab-dashboard")
        wait("todayVolume", "1,875")
        openSession("Example exercise", screenshots: false)
        XCTAssertTrue(server.paths.contains("/api/v1/calendar?month=\(day.prefix(7))"))
        XCTAssertTrue(server.paths.contains("/api/v1/history/sessions/76"))
        tap("tab-coach")
        XCTAssertTrue(app.staticTexts["Existing conversation"].waitForExistence(timeout: 6))
        tap("tab-health")
        wait("readinessScore", "67")
        tap("syncHealth")
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(server.paths.contains("/api/v1/health/import"))
        tap("tab-remote")
        tap("tryDemo")
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        alert.buttons["Start demo"].tap()
        wait("weight", "25")
        let count = server.paths.count
        tap("increase")
        wait("weight", "30")
        tap("tab-dashboard")
        wait("todayVolume", "2,400")
        openSession("Cable row", screenshots: false)
        tap("tab-coach")
        XCTAssertFalse(app.staticTexts["Existing conversation"].exists)
        tap("Plan a short session")
        tap("tab-health")
        wait("readinessScore", "82")
        XCTAssertFalse(app.buttons["syncHealth"].exists)
        XCTAssertEqual(server.paths.count, count, "Demo must not poll the helper or contact Open Manager.")
        tap("connection")
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        alert.buttons["Leave demo"].tap()
        wait("readinessScore", "67")
        tap("tab-remote")
        wait("weight", "42")
        XCTAssertFalse(server.paths.contains("/command"))
    }

    func testManualPairingValidation() {
        app.launch()
        tap("connection")
        let address = app.textFields["helperHost"]
        XCTAssertTrue(address.waitForExistence(timeout: 6))
        address.tap()
        address.typeText("8.8.8.8")
        tap("saveConnection")
        XCTAssertTrue(app.staticTexts["setupProblem"].waitForExistence(timeout: 4))
        tap("doneSheet")
        XCTAssertTrue(app.buttons["tryDemo"].waitForExistence(timeout: 5))
    }

    func testMachineWiFiSelectionPersists() throws {
        let server = try Fixture()
        defer { server.stop() }
        app.launchEnvironment["OPENGM_UI_FIXTURE_PORT"] = String(server.port)
        app.launch()
        wait("weight", "42")
        XCTAssertFalse(server.paths.contains("/opengm-tls"))
        tap("connection")
        XCTAssertTrue(app.staticTexts["originalWiFiNotice"].waitForExistence(timeout: 5))
        capture("wifi-original")
        tap("Encrypted")
        XCTAssertTrue(app.staticTexts["encryptedWiFiNotice"].waitForExistence(timeout: 5))
        capture("wifi-encrypted")
        tap("saveConnection")
        XCTAssertTrue(app.buttons["doneSheet"].waitForNonExistence(timeout: 4))
        let initialReads = server.paths.filter { $0 == "/state" }.count
        app.terminate()
        app.launch()
        tap("connection")
        XCTAssertTrue(app.staticTexts["encryptedWiFiNotice"].waitForExistence(timeout: 5))
        XCTAssertTrue(server.paths.contains("/opengm-tls"))
        XCTAssertEqual(server.paths.filter { $0 == "/state" }.count, initialReads, "An old helper must never receive an HTTP fallback.")
        tap("Original")
        tap("saveConnection")
        wait("weight", "42")
        app.terminate()
        app.launch()
        wait("weight", "42")
        tap("connection")
        XCTAssertTrue(app.staticTexts["originalWiFiNotice"].waitForExistence(timeout: 5))
        XCTAssertFalse(server.paths.contains("/command"))
    }

    func testWorkoutBuilderConsentPreviewAndExplicitSave() throws {
        let server = try Fixture()
        defer { server.stop() }
        app.launchEnvironment["OPENGM_UI_FIXTURE_PORT"] = String(server.port)
        app.launch()
        wait("weight", "42")
        tap("tab-coach")
        let build = app.buttons["buildByVoice"].firstMatch
        XCTAssertTrue(app.staticTexts["builderUnavailable"].waitForExistence(timeout: 6))
        XCTAssertFalse(build.isEnabled)
        server.enableBuilder()
        if !app.buttons["checkBuilder"].isHittable { app.swipeDown() }
        tap("checkBuilder")
        let enabled = NSPredicate(format: "enabled == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: build)], timeout: 6), .completed)
        tap("buildByVoice")
        XCTAssertTrue(app.buttons["dictateWorkout"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["createWorkoutDraft"].isEnabled)
        tap("halfWeightExample")
        capture("builder-request")
        let draftPath = "/api/v1/workout-builder/draft"
        let savePath = "/api/v1/workout-builder/save"
        tap("createWorkoutDraft")
        let send = app.alerts["Send to ChatGPT?"]
        XCTAssertTrue(send.waitForExistence(timeout: 4))
        capture("builder-consent")
        send.buttons["Cancel"].tap()
        XCTAssertFalse(server.paths.contains(draftPath))
        tap("createWorkoutDraft")
        XCTAssertTrue(send.waitForExistence(timeout: 4))
        send.buttons["Send request"].tap()
        wait("draftName", "Half weight")
        wait("draftSet-0-0", "Set 1 · 12.5 lbs")
        wait("draftSet-0-1", "Set 2 · 15 lbs")
        XCTAssertTrue(app.staticTexts["8 reps · Rest 45 sec"].exists)
        XCTAssertTrue(app.staticTexts["30 sec · Rest 60 sec"].exists)
        XCTAssertTrue(app.staticTexts["Check your handles."].exists)
        capture("builder-preview")
        XCTAssertEqual(server.paths.filter { $0 == draftPath }.count, 1)
        XCTAssertFalse(server.paths.contains(savePath))
        tap("saveWorkout")
        let save = app.alerts["Save to Speediance?"]
        XCTAssertTrue(save.waitForExistence(timeout: 4))
        save.buttons["Cancel"].tap()
        XCTAssertFalse(server.paths.contains(savePath))
        tap("saveWorkout")
        XCTAssertTrue(save.waitForExistence(timeout: 4))
        save.buttons["Save workout"].tap()
        XCTAssertTrue(app.staticTexts["workoutSaved"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Workout code demo-141"].exists)
        capture("builder-saved")
        XCTAssertEqual(server.paths.filter { $0 == savePath }.count, 1)
        XCTAssertFalse(server.paths.contains("/command"))
        XCTAssertTrue(server.coachChoices.isEmpty)
        tap("closeBuilder")
    }

    func testCoachSharingRequiresConsentEveryTime() throws {
        let server = try Fixture()
        defer { server.stop() }
        app.launchEnvironment["OPENGM_UI_FIXTURE_PORT"] = String(server.port)
        app.launch()
        wait("weight", "42")
        tap("tab-coach")
        XCTAssertTrue(app.buttons["sendClaude"].waitForExistence(timeout: 6))
        func write() {
            let message = app.descendants(matching: .any).matching(identifier: "message").firstMatch
            XCTAssertTrue(message.waitForExistence(timeout: 5))
            if !message.isHittable { app.swipeUp() }
            message.tap()
            message.typeText("Shorter session")
            // On iPhone the software keyboard can cover the last button on a long thread.
            // Scroll the page from its margin to avoid swiping inside the text editor.
            let send = app.buttons["sendClaude"].firstMatch
            if !send.isHittable {
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.51))
                let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.16))
                from.press(forDuration: 0.1, thenDragTo: to)
            }
        }
        write()
        tap("sendClaude")
        let prompt = app.alerts.firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 4))
        prompt.buttons["Cancel"].tap()
        XCTAssertEqual(server.coachChoices, [])
        tap("sendCoach")
        XCTAssertTrue(app.staticTexts["Example response"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(server.coachChoices, [false])
        write()
        tap("sendClaude")
        XCTAssertTrue(prompt.waitForExistence(timeout: 4))
        prompt.buttons["Share once"].tap()
        wait(for: [server.receivedConsent], timeout: 6)
        XCTAssertEqual(server.coachChoices, [false, true])
    }

    func testLegacyManagerCannotSendCoachMessages() throws {
        let server = try Fixture(legacy: true)
        defer { server.stop() }
        app.launchEnvironment["OPENGM_UI_FIXTURE_PORT"] = String(server.port)
        app.launch()
        wait("weight", "42")
        tap("tab-coach")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Update Open Manager")).firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["sendClaude"].exists)
        XCTAssertFalse(app.buttons["sendCoach"].isEnabled)
        XCTAssertEqual(server.coachChoices, [])
    }

    func testReleaseWhileStartReplyIsMissing() throws {
        let server = try Fixture()
        defer { server.stop() }
        app.launchEnvironment["OPENGM_UI_FIXTURE_PORT"] = String(server.port)
        app.launch()
        wait("weight", "42")
        tap("turnOn")  // one tap, no second question
        wait(for: [server.receivedStart], timeout: 6)
        XCTAssertFalse(app.buttons["turnOn"].exists)
        tap("tab-dashboard")
        tap("release")
        wait(for: [server.receivedRelease], timeout: 6)
        XCTAssertTrue(app.buttons["release"].waitForNonExistence(timeout: 6))
        tap("tab-remote")
        XCTAssertTrue(app.buttons["turnOn"].waitForExistence(timeout: 4))
        XCTAssertEqual(server.paths.filter { $0 == "/command" }.count, 2)
    }

    func testDemoOverlaysAndDebugConsent() {
        app.launch()
        tap("tryDemo")
        tap("overlays")
        let stats = app.switches["Stats bar"].firstMatch
        XCTAssertTrue(stats.waitForExistence(timeout: 5))
        XCTAssertEqual(stats.value as? String, "1")
        let control = stats.descendants(matching: .switch).firstMatch
        if control.exists { control.tap() } else { stats.tap() }
        XCTAssertTrue(app.staticTexts["Updated in this demo."].waitForExistence(timeout: 5))
        tap("doneSheet")
        tap("overlays")
        XCTAssertTrue(stats.waitForExistence(timeout: 5))
        XCTAssertEqual(stats.value as? String, "0", "The change must survive closing and reopening the overlay sheet.")
        tap("doneSheet")
        tap("debug")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(app.buttons["Stop & share"].exists)
    }

    func testLandscapeAndLargeText() throws {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        tap("tryDemo")
        wait("weight", "25")
        capture("qa-large-text")
        XCUIDevice.shared.orientation = .landscapeLeft
        tap("tab-dashboard")
        wait("todayVolume", "2,400")
        capture("qa-landscape-large")
        tap("tab-remote")
        tap("connection")
        XCTAssertTrue(app.buttons["tryDemo"].waitForExistence(timeout: 4))
    }
}

private final class Fixture {
    private var builder = false
    func enableBuilder() { queue.sync { builder = true } }
    let receivedConsent = XCTestExpectation(description: "Received explicit consent only on the selected message")
    private var choices: [Bool] = []
    var coachChoices: [Bool] { queue.sync { choices } }
    private let legacy: Bool
    let receivedStart = XCTestExpectation(description: "Fixture received a simulated start.")
    let receivedRelease = XCTestExpectation(description: "Fixture received a simulated release.")
    private let queue = DispatchQueue(label: "opengm.localFixture")
    private let listener: NWListener
    private var requests: [String] = []
    var paths: [String] { queue.sync { requests } }
    var port: UInt16 { listener.port!.rawValue }

    init(legacy: Bool = false) throws {
        self.legacy = legacy
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(connection, Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, listener.port != nil else {
            listener.cancel()
            throw NSError(domain: "OpenGMFixture", code: 1)
        }
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] part, _, done, _ in
            guard let self, let part else { connection.cancel(); return }
            let data = buffer + part
            guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
                if !done && data.count < 65_536 { self.receive(connection, data) } else { connection.cancel() }
                return
            }
            let headers = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let length = headers.first(where: { $0.lowercased().hasPrefix("content-length:") }).flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            if data.count - end.upperBound < length && !done { self.receive(connection, data); return }
            guard let start = headers.first?.split(separator: " "), start.count == 3 else { connection.cancel(); return }
            let path = String(start[1]), method = String(start[0])
            self.requests.append(path)
            let header = path.hasPrefix("/api/") ? "authorization: bearer demo-manager" : "x-gm-token: demo-helper"
            let authorized = headers.map { $0.lowercased() }.contains(header)
            if authorized, path == "/api/v1/coach/chat", method == "POST",
               let post = try? JSONSerialization.jsonObject(with: data[end.upperBound...]) as? [String: Any],
               let enabled = post["use_claude"] as? Bool {
                self.choices.append(enabled)
                if enabled { self.receivedConsent.fulfill() }
            }
            if authorized, path == "/command",
               let command = try? JSONSerialization.jsonObject(with: data[end.upperBound...]) as? [String: Any] {
                if command["action"] as? String == "turn_on" {
                    self.receivedStart.fulfill()
                    self.queue.asyncAfter(deadline: .now() + 30) { connection.cancel() }
                    return
                }
                if command["action"] as? String == "turn_off" { self.receivedRelease.fulfill() }
            }
            let post = (try? JSONSerialization.jsonObject(with: data[end.upperBound...])) as? [String: Any]
            let object = authorized ? self.body(method: method, path: path, post: post ?? [:]) : ["error": "unauthorized"]
            let payload = try! JSONSerialization.data(withJSONObject: object)
            let response = "HTTP/1.1 \(authorized ? "200 OK" : "401 Unauthorized")\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(response.utf8) + payload, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func body(method: String, path: String, post: [String: Any]) -> [String: Any] {
        if path.hasPrefix("/api/v1/calendar?month=") {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            let day = formatter.string(from: Date())
            let month = String(path.suffix(7))
            let entry: [String: Any] = ["title": "Workout", "id": 76, "source": "speediance"]
            return ["month": month, "unit": "lbs", "days": [day: ["done": [entry]]]]
        }
        switch path {
        case "/api/v1/workout-builder/status":
            return ["enabled": builder, "provider": builder ? "ChatGPT" : "", "reason": "Connect a desktop subscription.", "unit": "lbs"]
        case "/api/v1/workout-builder/draft":
            guard builder, method == "POST", post.count == 3, post["provider"] as? String == "ChatGPT",
                  post["consent"] as? Bool == true, post["prompt"] as? String == "Use my last workout, custom weights at 50%" else {
                return ["error": "Invalid draft request."]
            }
            let rows: [[String: Any]] = [["reps": 8, "unit": "reps", "weight": 12.5, "rest": 45],
                                         ["reps": 30, "unit": "sec", "weight": 15, "rest": 60]]
            return ["draft_id": "test-draft", "name": "Half weight", "unit": "lbs", "summary": "Two custom sets",
                    "warnings": ["Check your handles."], "exercises": [["name": "Cable row", "preset_id": -1, "sets": rows]]]
        case "/api/v1/workout-builder/save":
            guard builder, method == "POST", post.count == 1, post["draft_id"] as? String == "test-draft" else {
                return ["error": "Invalid save request."]
            }
            return ["saved": true, "name": "Half weight", "code": "demo-141"]
        case "/command": return ["ok": true, "confirmed": true, "state": ["weight_on": false]]
        case "/api/v1/history/sessions/76": return ["exercises": [["name": "Example exercise", "sets": [["reps": 8]]]]]
        case "/state":
            return ["controller_ready": true, "weight_on": false, "weight_value": 42, "mode": "free_lift", "page": "lift", "unit": "lbs"]
        case "/api/v1/helper/payload": return ["exercises": [:], "notes": [:]]
        case "/api/v1/dashboard": return ["today": ["volume": 1875, "sessions": 1], "unit": "lbs", "stats": ["streak_days": 3]]
        case "/api/v1/health/summary": return ["readiness": ["score": 67, "label": "Train as planned"], "metrics": [:]]
        case "/api/v1/coach": return ["claude": ["requires_consent": !legacy, "available": true, "on": true]]
        case "/api/v1/coach/chat":
            return method == "GET" ? ["messages": [["role": "assistant", "content": "Existing conversation"]]] : ["reply": ["reply": "Example response"]]
        default: return ["ok": true]
        }
    }
}
