import SwiftUI

@main
struct OpenGMMainApp: App {
    @StateObject private var controller = AppController()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("Open GM") {
            ContentView(ctrl: controller)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    controller.shutdownAll()
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1120, height: 740)
    }
}
