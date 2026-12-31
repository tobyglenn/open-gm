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

    /// Moves the pretend machine to another screen. The app has to follow by itself, and the weight can always be turned off.
    private func practice(_ id: String, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<4 where !app.buttons["demoScreen"].isHittable { app.swipeDown() }
        tap("demoScreen", file: file, line: line)
        tap("demo-" + id, file: file, line: line)
        wait("scene", title, file: file, line: line)
        XCTAssertTrue(app.buttons["turnOff"].exists || app.buttons["turnOn"].exists, "\(title) has no power button", file: file, line: line)
        capture("layout-" + id)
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
        wait("scene", "Your set")
        wait("reps", "7")
        XCTAssertFalse(app.buttons["increase"].exists)
        capture("layout-set")
        tap("turnOff")
        wait("scene", "Free Lift")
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
        practice("home", "Home page")
        tap("open-free_lift")
        wait("scene", "Free Lift")
        practice("rest", "Rest")
        XCTAssertTrue(app.buttons["turnOff"].exists)
        tap("endRest")
        wait("scene", "Free Lift")
        practice("free_lift", "Free Lift")
        practice("pilates", "Pilates")
        tap("band-pink")
        tap("band-blue")
        wait("weight", "2")
        capture("04-pilates")
        practice("rowing", "Rowing")
        wait("weight", "3")
        tap("increase")
        wait("weight", "4")
        practice("guided", "Guided workout")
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
        tap("myWorkouts")
        tap("saved-0")
        XCTAssertTrue(app.staticTexts["34 exercises"].waitForExistence(timeout: 6))
        let last = app.descendants(matching: .any)["exercise-33"].firstMatch
        for _ in 0..<6 where !last.exists || !last.isHittable { app.swipeUp() }
        XCTAssertTrue(last.label.contains("Move 17"))
        XCTAssertTrue(server.paths.contains("/api/v1/workouts/warrior-2"))
        tap("backToMonth")
        tap("closeWorkouts")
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

    /// Finds something in a long form, whichever way it has to scroll.
    private func reach(_ e: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        if e.waitForExistence(timeout: 2), e.isHittable { return }
        for n in 0..<12 where !e.exists || !e.isHittable { if n < 5 { app.swipeUp(velocity: .slow) } else { app.swipeDown(velocity: .slow) } }
        XCTAssertTrue(e.exists && e.isHittable, "Cannot reach \(e)", file: file, line: line)
    }
    private func press(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        reach(button, file: file, line: line)
        button.tap()
    }
    private func fill(_ id: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = app.textFields[id].firstMatch
        reach(field, file: file, line: line)
        field.tap()
        if let old = field.value as? String, !old.isEmpty, old != field.placeholderValue { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
        field.typeText(text)
        app.buttons["hideKeyboard"].firstMatch.tap()
    }
    private func shows(_ text: String, _ seconds: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let found = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        let end = Date().addingTimeInterval(seconds)
        var up = false
        while !found.waitForExistence(timeout: 1.5) {   // long forms only hold what is on screen
            if Date() > end { return XCTFail("Missing “\(text)”", file: file, line: line) }
            if up { app.swipeUp() } else { app.swipeDown() }
            up.toggle()
        }
    }

    /// The setup steps without a machine: nothing may be sent before the entries make sense.
    func testMachineSetupSteps() throws {
        app.launch()
        try XCTSkipUnless(app.buttons["setUpMachine"].waitForExistence(timeout: 6), "This build came without the helper.")
        tap("setUpMachine")
        shows("Keep the weight off")
        shows("Log out of Speediance")
        capture("setup-1")
        app.swipeUp()
        XCTAssertFalse(app.buttons["setupStep3"].isEnabled)
        press("Done, next step")
        shows("Pair device with pairing code")
        XCTAssertFalse(app.buttons["setupPair"].isEnabled)
        press("Enter the address by hand")
        fill("setupHost", "8.8.8.8")
        fill("setupPairPort", "99999")
        fill("setupCode", "123456")
        press("setupPair")
        shows("Check the port numbers.")
        fill("setupPairPort", "40000")
        press("setupPair")
        shows("own Wi-Fi address")
        XCTAssertFalse(app.buttons["setupStep3"].isEnabled)
    }

    /// The whole setup against a pretend machine. A script on the Mac plays the person at the machine; the two talk through files.
    func testMachineSetupLive() throws {
        guard let folder = ProcessInfo.processInfo.environment["OPENGM_LIVE_DIR"] else { throw XCTSkip("Needs a pretend machine.") }
        func ask(_ what: String, _ seconds: Double = 40) throws -> String {
            let answer = URL(fileURLWithPath: folder).appendingPathComponent(what + ".done")
            try Data().write(to: URL(fileURLWithPath: folder).appendingPathComponent(what))
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if let s = try? String(contentsOf: answer, encoding: .utf8) { return s }; usleep(200_000) }
            throw NSError(domain: "No answer to \(what)", code: 1)
        }
        app.launch()
        tap("setUpMachine")
        press("Done, next step")
        press("Enter the address by hand")
        let code = try ask("code1")
        fill("setupHost", "127.0.0.1"); fill("setupPairPort", "15301"); fill("setupConnectPort", "15302")
        fill("setupCode", String(format: "%06d", (Int(code)! + 1) % 1_000_000))
        press("setupPair")
        shows("The code did not match", 25)
        let second = try ask("code2")
        press("Find it for me")
        // The pretend machine can also be seen at its own address, and then the app asks which one it is.
        let which = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Which one is the Gym Monster'")).firstMatch
        if which.waitForExistence(timeout: 12) {
            reach(which)
            which.tap()
            app.buttons["127.0.0.1"].firstMatch.tap()
        } else { shows("Found 127.0.0.1") }
        fill("setupCode", second)
        press("setupPair")
        XCTAssertTrue(app.buttons["setupInstall"].waitForExistence(timeout: 30))
        capture("setup-3")
        press("setupInstall")
        shows("Screen control is on", 60)
        shows("Touch control is on", 30)
        shows("It can bring touch control back", 60)
        capture("setup-4")
        press("I'm back in Speediance")
        shows("comes back by itself after a restart", 20)
        // An older helper, with the weight on: the update has to wait.
        _ = try ask("older")
        shows("is ready to install", 30)
        shows("Turn the weight off", 20)
        XCTAssertFalse(app.buttons["setupUpdate"].isEnabled)
        capture("setup-5-weight-on")
        _ = try ask("weightoff")
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: app.buttons["setupUpdate"])
        waitForExpectations(timeout: 15)
        press("setupUpdate")
        shows("The helper is up to date.", 90)
        shows("comes back by itself after a restart", 60)
        capture("setup-5-updated")
        // Touch control lost on a helper that cannot bring it back by itself.
        _ = try ask("oldertouchoff")
        let start = app.buttons["setupStartTouch"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 30))
        press("setupStartTouch")
        XCTAssertTrue(app.staticTexts["setupTouch"].waitForExistence(timeout: 60))
        capture("setup-5-touch")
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

    /// Signs in and uses every Hub page against a real Open Manager with sample data. See hub_fixture.py.
    func testHubPages() throws {
        guard let port = ProcessInfo.processInfo.environment["OPENGM_HUB_PORT"] else { throw XCTSkip("Start hub_fixture.py and pass its port.") }
        continueAfterFailure = true
        app.launchEnvironment["OPENGM_UI_FIXTURE_PORT"] = port
        app.launch()
        signInToSpeediance()
        visitHubPages()
    }

    /// With no computer, the Hub inside the app does it all. Then a computer that isn't signed in gets the sign-in from the phone.
    func testPhoneIsItsOwnHub() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["OPENGM_HUB_PORT"], let provider = env["OPENGM_PROVIDER_PORT"] else { throw XCTSkip("Start hub_fixture.py and pass its ports.") }
        continueAfterFailure = true
        app.launchEnvironment["OPENGM_UI_PHONE_HUB"] = "new"
        app.launchEnvironment["SPEEDIANCE_BASE_URL"] = "http://127.0.0.1:\(provider)"
        app.launch()
        signInToSpeediance()
        visitHubPages()
        capture("phone-hub-signed-in")

        func computerSignedIn() throws -> Bool {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/account")!)
            request.setValue("Bearer demo-manager", forHTTPHeaderField: "Authorization")
            let done = expectation(description: "account"); var body = Data()
            URLSession.shared.dataTask(with: request) { data, _, _ in body = data ?? Data(); done.fulfill() }.resume()
            wait(for: [done], timeout: 5)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])["connected"] as? Bool == true
        }
        XCTAssertFalse(try computerSignedIn())
        app.terminate()
        app.launchEnvironment["OPENGM_UI_PHONE_HUB"] = "keep"
        app.launchEnvironment["OPENGM_UI_FIXTURE_PORT"] = port
        app.launch()
        tap("tab-dashboard")
        XCTAssertTrue(app.buttons["hub-today"].waitForExistence(timeout: 10))
        sleep(4)
        XCTAssertTrue(try computerSignedIn(), "The phone should have signed the computer in.")
        XCTAssertFalse(app.buttons["speedianceSignIn"].exists)
        capture("phone-hub-shared")
    }

    private func signInToSpeediance() {
        tap("tab-dashboard")
        tap("speedianceSignIn")
        let email = app.textFields["Email"].firstMatch, password = app.secureTextFields["Password"].firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        capture("hub-sign-in")
        if app.buttons["Continue"].waitForExistence(timeout: 2) { app.buttons["Continue"].tap() }  // the keyboard introduces itself on a new simulator
        email.tap(); email.typeText("desktop@example.test")
        password.tap(); password.typeText("demo")
        app.buttons["Sign in"].firstMatch.tap()
        XCTAssertTrue(app.buttons["speedianceSignIn"].waitForNonExistence(timeout: 15), "The sign-in card should go away.")
        capture("hub-dashboard")
    }

    private func visitHubPages() {
        for page in ["today", "calendar", "progress", "coach", "community", "exercises", "archive", "food", "exports", "workouts"] {
            tap("hub-" + page)
            XCTAssertTrue(app.buttons["closeHub"].waitForExistence(timeout: 6), page)
            sleep(3)
            XCTAssertFalse(app.descendants(matching: .any)["hubNotice"].exists, "\(page) shows a problem")
            capture("hub-" + page)
            for n in 2...4 { app.swipeUp(); if n < 4 || page == "progress" { capture("hub-\(page)-\(n)") } }
            if page == "food" {
                for _ in 0..<4 { app.swipeDown() }
                let field = app.textFields["2 eggs and toast with coffee"].firstMatch
                field.tap(); field.typeText("2 eggs")
                app.buttons["Add"].firstMatch.tap()
                XCTAssertTrue(app.staticTexts["2 eggs"].waitForExistence(timeout: 6), "Food was not saved.")
                capture("hub-food-added")
            }
            if page == "workouts" {
                for _ in 0..<4 { app.swipeDown() }
                app.buttons["New workout"].firstMatch.tap()
                app.buttons["Add exercises"].firstMatch.tap()
                let add = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Add ' AND NOT label CONTAINS 'exercises' AND NOT label CONTAINS 'favorites'"))
                XCTAssertTrue(add.firstMatch.waitForExistence(timeout: 8))
                capture("hub-workouts-library")
                add.element(boundBy: 0).tap(); sleep(2)
                add.element(boundBy: 1).tap(); sleep(2)
                app.buttons["Done"].firstMatch.tap()
                sleep(1); capture("hub-workouts-editor")
                let name = app.textFields["Workout name"].firstMatch
                name.tap(); name.typeText(" from my phone")
                app.buttons["Save to Speediance"].firstMatch.tap()
                XCTAssertTrue(app.buttons["New workout"].waitForExistence(timeout: 12), "The workout was not saved.")
                capture("hub-workouts-saved")
            }
            app.buttons["closeHub"].firstMatch.tap()
        }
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
        case "/api/v1/workouts":
            return ["workouts": [["name": "Warrior 2", "code": "warrior-2"]]]
        case "/api/v1/workouts/warrior-2":
            let exercises = (0..<34).map { ["name": "Move \($0 / 2 + 1)"] }
            return ["name": "Warrior 2", "exercises": exercises]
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
