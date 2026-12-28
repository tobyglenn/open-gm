import Foundation
import SwiftUI
import XCTest
@testable import OpenGMApp

/// Run from the project or point OPENGM_TEST_RESOURCES at a staged app's Contents/Resources.
/// The Speediance fixture, both managers and all accounts belong to this test only.
final class ManagerIntegrationTests: XCTestCase {
    /// Optional offscreen QA. Never activate or launch the installed app.
    @MainActor private func render(_ name: String, section: String, tab: String = "hub",
                                   width: Int = 864, height: Int = 560, dark: Bool = true) async throws {
        guard let destination = ProcessInfo.processInfo.environment["OPENGM_TEST_SCREENSHOTS"] else { return }
        _ = NSApplication.shared
        let domain = "com.opengm.desktop-tests.\(UUID())"
        let storage = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { storage.removePersistentDomain(forName: domain) }
        storage.set(section, forKey: "opengm.hubSection")
        storage.set(dark ? "dark" : "light", forKey: "opengm.appearanceMode")
        let controller = AppController(startServices: false, wifiPreferences: storage)
        controller.selectedTab = tab
        controller.webServerRunning = true
        controller.webStatusText = "Running on \(HubModel.web)"
        let bounds = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: ContentView(ctrl: controller).defaultAppStorage(storage))
        host.frame = bounds
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.size, bounds.size)
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        let folder = URL(fileURLWithPath: destination)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
    }

    @MainActor private func renderSignIn(_ hub: HubModel) async throws {
        guard let destination = ProcessInfo.processInfo.environment["OPENGM_TEST_SCREENSHOTS"] else { return }
        let host = NSHostingView(rootView: SignInSheet(hub: hub).preferredColorScheme(.dark))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: destination + "/sign-in.png"))
    }

    @MainActor func testIsolatedDesktopLifecycle() async throws {
        let files = FileManager.default
        let root = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let resources = ProcessInfo.processInfo.environment["OPENGM_TEST_RESOURCES"].map { URL(fileURLWithPath: $0) }
        let override = ProcessInfo.processInfo.environment["OPENGM_TEST_PYTHON"].map { URL(fileURLWithPath: $0) }
        let python = resources?.appendingPathComponent("python/bin/python3") ?? override ?? root.appendingPathComponent(".venv/bin/python")
        let manager = resources?.appendingPathComponent("OpenManager") ?? root
        if resources == nil, !files.isExecutableFile(atPath: python.path) {
            throw XCTSkip("Install requirements.txt in .venv or set OPENGM_TEST_RESOURCES.")
        }
        let temp = files.temporaryDirectory.appendingPathComponent("OpenGM-tests-\(UUID())")
        try files.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temp) }
        var env = ["PATH": "/usr/bin:/bin", "HOME": temp.path, "TMPDIR": temp.path, "PYTHONNOUSERSITE": "1"]
        let fixture = Process(), input = Pipe(), ready = Pipe()
        fixture.executableURL = python
        fixture.currentDirectoryURL = root
        fixture.standardInput = input
        fixture.standardOutput = ready
        fixture.environment = env
        fixture.arguments = ["-B", "-u", "-c", """
            import sys
            sys.path.insert(0, 'tools')
            import mock_speediance
            server, world = mock_speediance.start()
            world.templates[5002]['actionLibraryList'][0]['groupId'] = 999999
            print(server.server_port, flush=True)
            sys.stdin.buffer.read(1)
            """]
        try fixture.run()
        defer {
            try? input.fileHandleForWriting.close()
            if fixture.isRunning { fixture.terminate() }
            fixture.waitUntilExit()
        }
        let raw = ready.fileHandleForReading.availableData
        let fakePort = try XCTUnwrap(UInt16(String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .newlines)))
        env["SPEEDIANCE_BASE_URL"] = "http://127.0.0.1:\(fakePort)"
        let first = ManagerProcess(), second = ManagerProcess()
        let previous = HubModel.web
        defer { first.stop(); second.stop(); HubModel.configure(previous) }
        func launch(_ instance: ManagerProcess, port: Int, name: String) async throws -> Int {
            var isolated = env
            isolated["OPENGM_DATA_DIR"] = temp.appendingPathComponent(name).path
            return try await instance.start(python: python.path, folder: manager.path, environment: isolated,
                                             port: port, nearby: false, log: { print($0) }, stopped: { _, _ in })
        }
        let port = try await launch(first, port: 0, name: "first")
        let alternate = try await launch(second, port: port, name: "second")
        XCTAssertNotEqual(port, alternate)
        XCTAssertTrue(first.running && second.running)
        HubModel.configure("http://127.0.0.1:\(port)")
        let hub = HubModel.shared
        func form(_ path: String, body: String = "") async throws {
            var request = URLRequest(url: try XCTUnwrap(URL(string: HubModel.web + path)))
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let (_, response) = try await HubModel.session.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 302)
        }
        let day = J.iso(Date().addingTimeInterval(86400 * 20))
        let month = "calendar?month=\(day.prefix(7))"
        let builderURL = try XCTUnwrap(URL(string: HubModel.web + "/gm-hub#voice-builder"))
        let (markup, page) = try await HubModel.session.data(from: builderURL)
        XCTAssertEqual((page as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: markup, as: UTF8.self).contains("id=\"tab-voice-builder\""))
        try await hub.load("account", month)
        XCTAssertFalse(hub.connected)
        XCTAssertTrue(hub[month]["days"].exists)
        try await render("overview", section: "today", tab: "overview", width: 1120, height: 740)
        try await render("signed-out", section: "today", dark: false)
        try await render("voice-offline", section: "today", tab: "voice")
        try await render("pairing", section: "today", tab: "pairing", width: 1120, height: 740)
        let guest = hub.revision
        do {
            try await hub.signIn(email: "desktop@example.test", password: "wrong", region: "Global")
            XCTFail("A wrong password was accepted")
        } catch { XCTAssertEqual(error.localizedDescription, "Wrong password") }
        XCTAssertFalse(hub.connected)
        XCTAssertEqual(hub.revision, guest)
        try await renderSignIn(hub)
        let before = hub.generation
        try await hub.signIn(email: "desktop@example.test", password: "demo", region: "Global")
        XCTAssertGreaterThan(hub.generation, before, "the open page must load again by itself")
        let (settings, _) = try await HubModel.session.data(from: try XCTUnwrap(URL(string: HubModel.web + "/settings")))
        XCTAssertTrue(String(decoding: settings, as: UTF8.self).contains("Connected to Speediance"), "the web version must be signed in too")
        try await hub.load("account", "workouts")
        XCTAssertTrue(hub.connected)
        XCTAssertFalse(hub.revision.isEmpty)
        XCTAssertNotEqual(hub.revision, guest)
        XCTAssertEqual(hub["workouts"]["workouts"].list.count, 3)
        try await render("workouts", section: "workouts", dark: false)
        try await render("coach", section: "coach", width: 1120, height: 740)
        try await hub.edit("T5002")
        let unavailable = try XCTUnwrap(hub.draft?.items.first)
        XCTAssertTrue(unavailable.unavailable)
        XCTAssertEqual(unavailable.exerciseID, "999999")
        XCTAssertEqual(unavailable.name, "Deadlift")
        XCTAssertEqual(unavailable.sets.count, 3)
        try await render("legacy-workout", section: "workouts")
        try await hub.edit("T5001")
        try await render("builder", section: "workouts", width: 1120, height: 740)
        var draft = try XCTUnwrap(hub.draft)
        XCTAssertEqual(draft.items.count, 4)
        draft.id = nil
        draft.name = "Desktop lifecycle"
        draft.items[0].sets[0].rest = 0
        let copy = J(HubModel.file(name: draft.name, unit: hub["account"]["unit"].text, items: draft.items))
        let restored = try await hub.items(from: copy["exercises"].list, unit: copy["unit"].text)
        XCTAssertEqual(restored.map(\.coach), draft.items.map(\.coach))
        XCTAssertEqual(restored.first?.sets.first?.rest, 0)
        let saved = try await hub.api("workouts", "POST", draft.body)
        XCTAssertTrue(saved["saved"].bool)
        let code = saved["code"].text, id = saved["id"].int
        guard !code.isEmpty, id > 0 else { return XCTFail("No saved workout receipt") }
        try await hub.edit(code)
        XCTAssertEqual(hub.draft?.items.first?.sets.first?.rest, 0)
        draft.name += " updated"
        let updated = try await hub.api("workouts/\(id)", "PUT", draft.body)
        XCTAssertEqual(updated["id"].int, id)
        XCTAssertEqual(updated["name"].text, draft.name)
        for scheduled in [true, false] {
            let result = try await hub.api("calendar", "POST", ["date": day, "code": code, "scheduled": scheduled])
            XCTAssertTrue(result["saved"].bool)
            try await hub.load(month)
            let planned = hub[month]["days"][day]["planned"].list
            XCTAssertEqual(planned.contains { $0["code"].text == code }, scheduled)
        }
        let next = J.iso(Date().addingTimeInterval(86400 * 55))
        let nextMonth = "calendar?month=\(next.prefix(7))"
        _ = try await hub.api("calendar", "POST", ["date": day, "code": code, "scheduled": true])
        _ = try await hub.api("calendar", "POST", ["date": next, "from_date": day, "code": code, "scheduled": true])
        try await hub.load(month, nextMonth)
        XCTAssertFalse(hub[month]["days"][day]["planned"].list.contains { $0["code"].text == code })
        XCTAssertTrue(hub[nextMonth]["days"][next]["planned"].list.contains { $0["code"].text == code })
        _ = try await hub.api("calendar", "POST", ["date": next, "code": code, "scheduled": false])
        let deleted = try await hub.api("workouts/\(id)", "DELETE")
        XCTAssertTrue(deleted["deleted"].bool)
        try await hub.syncHistory(again: false) { try await hub.load("history/sessions") }
        XCTAssertGreaterThan(hub["history/sessions"]["sessions"].list.count, 30)
        try await render("progress", section: "progress", dark: false)
        try await render("calendar", section: "calendar")
        try await render("today", section: "today", width: 1120, height: 740)
        try await hub.syncHistory(again: false) { XCTFail("Automatic sync repeated") }
        // A sign-in made on the web pages shows up here without a click.
        try await form("/logout")
        try await hub.refreshAccount()
        XCTAssertFalse(hub.connected)
        let watch = Task { await hub.watchForSignIn() }
        try await form("/login", body: "email=desktop%40example.test&password=demo&region=Global")
        for _ in 0..<80 where !hub.connected { try await Task.sleep(for: .milliseconds(100)) }
        watch.cancel()
        XCTAssertTrue(hub.connected)
        let signedIn = hub.revision
        try await form("/logout")
        do {
            _ = try await hub.api("workouts", "POST", draft.body)
            XCTFail("A stale workout write was accepted")
        } catch let error as HubError { XCTAssertEqual(error.status, 409) }
        XCTAssertFalse(hub.connected)
        XCTAssertNotEqual(hub.revision, signedIn)
        XCTAssertFalse(hub.loaded("workouts"))
        XCTAssertFalse(hub.loaded("history/sessions"))
        XCTAssertNil(hub.draft)
        first.stop()
        HubModel.configure("http://127.0.0.1:\(alternate)")
        try await hub.refreshAccount()
        XCTAssertFalse(hub.connected)
        // A choice made in GM Hub must be applied before the native app
        // prewarms the machine. Use a fake address and no machine service.
        let domain = "com.opengm.desktop-tests.\(UUID())"
        let storage = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { storage.removePersistentDomain(forName: domain) }
        let secret = UUID().uuidString
        storage.set("127.0.0.1", forKey: "helperHost")
        storage.set("18765", forKey: "helperPort")
        storage.set(secret, forKey: "helperToken")
        let controller = AppController(startServices: false, wifiPreferences: storage)
        controller.loadSavedSettings()
        controller.webServerRunning = true
        XCTAssertTrue(controller.activeToken.isEmpty)
        for (target, mode, expected) in [(18765, true, true), (18766, false, true), (18765, false, false)] {
            let helper = try XCTUnwrap(TrustedHelper(host: "127.0.0.1", port: String(target), token: secret, encrypted: mode))
            let response = try await hub.api("helper/config", "PUT", helper.managerFields)
            XCTAssertTrue(response["saved"].bool)
            XCTAssertEqual(response["encrypted"].bool, mode)
            await controller.restoreManagerWifiMode()
            XCTAssertEqual(controller.helperEncrypted, expected)
            XCTAssertEqual(controller.helperClient.encrypted, expected)
            XCTAssertEqual(storage.bool(forKey: "helperEncrypted"), expected)
            XCTAssertEqual(controller.activeToken, secret)
        }
        controller.helperClient.close()
        second.stop()
        for _ in 0..<100 where first.running || second.running { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(first.running || second.running)
    }
}
