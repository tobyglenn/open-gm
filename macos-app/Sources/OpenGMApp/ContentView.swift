import SwiftUI
import WebKit
import AppKit

// MARK: - Shared Design System (matches Android & iOS)

private enum MacTheme {
    static let green = Color(red: 34/255, green: 197/255, blue: 94/255)
    static let greenDark = Color(red: 19/255, green: 78/255, blue: 43/255)
    static let blue = Color(red: 59/255, green: 130/255, blue: 246/255)
    static let amber = Color(red: 217/255, green: 119/255, blue: 6/255)
    static let red = Color(red: 220/255, green: 38/255, blue: 38/255)
    static let muted = Color.secondary
}

private struct MacCard<Content: View>: View {
    @Environment(\.gmPalette) private var palette
    var title: String? = nil
    var subtitle: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(MacTheme.muted)
                    }
                }
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.cardSurface)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(palette.cardBorder, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// A setup section that folds down to its title and state.
private struct FoldCard<Content: View>: View {
    @Environment(\.gmPalette) private var palette
    let number: Int?
    let title: String
    let state: String
    let done: Bool
    let current: Bool
    let open: Bool
    let toggle: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        MacCard {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    if let number {
                        Group { if done { Image(systemName: "checkmark") } else { Text("\(number)") } }
                            .font(.callout.bold()).foregroundStyle(done || current ? Color.white : MacTheme.muted)
                            .frame(width: 28, height: 28)
                            .background(done ? MacTheme.green : current ? MacTheme.amber : palette.cardBorder).clipShape(Circle())
                    }
                    Text(title).font(.headline).foregroundStyle(done && !open ? MacTheme.muted : Color.primary)
                    Spacer()
                    Text(state).font(.callout).foregroundStyle(done ? MacTheme.green : current ? MacTheme.amber : MacTheme.muted)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(MacTheme.muted).rotationEffect(.degrees(open ? 90 : 0))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("\(title), \(state)").accessibilityHint(open ? "Folds this section" : "Opens this section")
            if open { content }
        }
    }
}

private struct StatusPill: View {
    let label: String
    let color: Color
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.14))
        .overlay(Capsule().stroke(color.opacity(0.55), lineWidth: 1))
        .clipShape(Capsule())
    }
}

private struct FieldBlock<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(MacTheme.muted)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EmbeddedWebView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView {
        let wv = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        wv.load(URLRequest(url: url))
        return wv
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {
        if nsView.url?.absoluteString != url.absoluteString {
            nsView.load(URLRequest(url: url))
        }
    }
}

// MARK: - Root Shell

struct ContentView: View {
    @ObservedObject var ctrl: AppController
    @AppStorage("opengm.backgroundPalette") private var paletteRaw: String = AppBackgroundPalette.forest.rawValue
    @AppStorage("opengm.appearanceMode") private var appearanceRaw: String = AppAppearanceMode.system.rawValue

    private var palette: AppBackgroundPalette {
        AppBackgroundPalette(rawValue: paletteRaw) ?? .forest
    }

    private var appearance: AppAppearanceMode {
        AppAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        NavigationSplitView {
            ZStack {
                palette.sidebarBackground.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 9)
                            .fill(palette.accent.opacity(0.22))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(palette.accent, lineWidth: 1))
                            .frame(width: 34, height: 34)
                            .overlay(Text("GM").font(.system(size: 13, weight: .heavy)).foregroundStyle(palette.accent))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Open GM").font(.headline).foregroundStyle(.primary)
                            Text("Direct Wi-Fi Suite").font(.caption2).foregroundStyle(MacTheme.muted)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 12)

                    List(selection: $ctrl.selectedTab) {
                        Label("Overview", systemImage: "house.fill").tag("overview")
                        Label("Wi-Fi Pairing", systemImage: "wifi").tag("pairing")
                        Label("Voice Remote", systemImage: "mic.fill").tag("voice")
                        Label("GM Hub", systemImage: "square.grid.2x2.fill").tag("hub")
                        Label("Logs", systemImage: "doc.text.fill").tag("logs")
                        Label("Settings", systemImage: "gearshape.fill").tag("settings")
                    }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)

                    Divider().overlay(palette.cardBorder)

                    VStack(alignment: .leading, spacing: 6) {
                        miniStatus("Web Manager", ctrl.webServerRunning)
                        miniStatus("Mock Monster", ctrl.mockServerRunning)
                        miniStatus("Bonjour Discovery", true)
                    }
                    .padding(14)
                }
            }
            .navigationSplitViewColumnWidth(min: 205, ideal: 220, max: 245)
        } detail: {
            ZStack {
                palette.detailGradient.ignoresSafeArea()
                switch ctrl.selectedTab {
                case "overview": OverviewView(ctrl: ctrl)
                case "pairing": PairingView(ctrl: ctrl)
                case "voice": VoiceRemoteView(ctrl: ctrl)
                case "hub": HubWebView(ctrl: ctrl)
                case "logs": LogsView(ctrl: ctrl)
                case "settings":
                    OpenGMSettingsView(
                        palette: Binding(get: { palette }, set: { paletteRaw = $0.rawValue }),
                        appearance: Binding(get: { appearance }, set: { appearanceRaw = $0.rawValue })
                    )
                default: OverviewView(ctrl: ctrl)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(\.gmPalette, palette)
        .preferredColorScheme(appearance.colorScheme)
        .tint(palette.accent)
        .frame(minWidth: 1020, minHeight: 680)
    }

    private func miniStatus(_ title: String, _ on: Bool) -> some View {
        HStack(spacing: 8) {
            Circle().fill(on ? MacTheme.green : MacTheme.muted.opacity(0.45)).frame(width: 7, height: 7)
            Text(title).font(.caption2).foregroundStyle(on ? Color.primary : MacTheme.muted)
            Spacer()
        }
    }
}

// MARK: - Overview

struct OverviewView: View {
    @ObservedObject var ctrl: AppController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Overview").font(.largeTitle.bold()).foregroundStyle(.primary)
                        Text("Manage your Speediance Gym Monster, phones, workout archive, AI coach & MCP from one place.")
                            .foregroundStyle(MacTheme.muted)
                    }
                    Spacer()
                    StatusPill(
                        label: ctrl.machineState.reachable ? (ctrl.useMockTarget ? "Mock Connected" : "Gym Monster Live") : "Offline",
                        color: ctrl.machineState.reachable ? MacTheme.green : MacTheme.amber
                    )
                }

                PairRequests(ctrl: ctrl)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
                    MacCard {
                        HStack {
                            Label("Web Manager & GM Hub", systemImage: "globe").font(.headline).foregroundStyle(.primary)
                            Spacer()
                            StatusPill(label: ctrl.webServerRunning ? "Running" : "Stopped", color: ctrl.webServerRunning ? MacTheme.green : MacTheme.muted)
                        }
                        Text(ctrl.webStatusText).font(.caption).foregroundStyle(MacTheme.muted)
                        Spacer(minLength: 4)
                        HStack(spacing: 8) {
                            if ctrl.webServerRunning {
                                Button("Open GM Hub") { ctrl.selectedTab = "hub" }.buttonStyle(.borderedProminent).tint(MacTheme.green)
                                Button("Browser") { ctrl.openInBrowser("http://127.0.0.1:5001/gm-hub") }.buttonStyle(.bordered)
                                Button("Stop") { ctrl.stopWebManager() }.buttonStyle(.bordered)
                            } else {
                                Button("Start Web Manager") { ctrl.startWebManager() }.buttonStyle(.borderedProminent).tint(MacTheme.green)
                            }
                        }
                    }

                    MacCard {
                        HStack {
                            Label("Mock Gym Monster", systemImage: "desktopcomputer").font(.headline).foregroundStyle(.primary)
                            Spacer()
                            StatusPill(label: ctrl.mockServerRunning ? "Running" : "Stopped", color: ctrl.mockServerRunning ? MacTheme.green : MacTheme.muted)
                        }
                        Text("Safe local simulator on port 18765 — test phones, voice commands, and notes before pairing real hardware.")
                            .font(.caption).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        HStack(spacing: 8) {
                            if ctrl.mockServerRunning {
                                Button("Open Remote") { ctrl.useMockTarget = true; ctrl.selectedTab = "voice" }.buttonStyle(.borderedProminent).tint(MacTheme.blue)
                                Button("Stop") { ctrl.stopMockServer() }.buttonStyle(.bordered)
                            } else {
                                Button("Start Mock Server") { ctrl.startMockServer() }.buttonStyle(.borderedProminent).tint(MacTheme.blue)
                            }
                        }
                    }

                    MacCard {
                        Label("Direct Wi-Fi Pairing", systemImage: "wifi").font(.headline).foregroundStyle(.primary)
                        Text("Pair GM1 (v3.16 / 31600 or v3.17+) and Gym Monster 2 / 2S over home Wi-Fi and install the Helper APK. No dongle required.")
                            .font(.caption).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("Open Pairing Wizard") { ctrl.selectedTab = "pairing" }.buttonStyle(.borderedProminent).tint(MacTheme.green)
                    }

                    MacCard {
                        Label("MCP Server & Files", systemImage: "sparkles").font(.headline).foregroundStyle(.primary)
                        Text("Copy ready-to-paste JSON for Claude Desktop, Cursor, or Antigravity, or inspect project artifacts.")
                            .font(.caption).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        HStack(spacing: 8) {
                            Button("Copy MCP Config") { ctrl.copyMCPConfig() }.buttonStyle(.borderedProminent).tint(MacTheme.blue)
                            Button("Show in Finder") { ctrl.openMainFolder() }.buttonStyle(.bordered)
                        }
                    }
                }

                MacCard(title: "Quick Actions", subtitle: "Bonjour is advertising _opengm._tcp. so your Android & iPhone apps auto-discover this Mac.") {
                    HStack(spacing: 10) {
                        Button("Start Local Demo") {
                            ctrl.startMockServer()
                            ctrl.startWebManager()
                        }.buttonStyle(.borderedProminent).tint(MacTheme.green)
                        if ctrl.hasProject { Button("Rebuild Both APKs") { ctrl.rebuildAPKs() }.buttonStyle(.bordered).disabled(ctrl.isBusyADB) }
                        Button("Open APKs Folder") { ctrl.openAPKFolder() }.buttonStyle(.bordered)
                        Spacer()
                    }
                }
            }
            .padding(26)
            .frame(maxWidth: 1100, alignment: .leading)
        }
    }
}

// MARK: - Wi-Fi Pairing (clean stacked pickers, full-width cards!)

/// Phones asking to connect. Shown wherever the user may be waiting for it.
private struct PairRequests: View {
    @ObservedObject var ctrl: AppController
    var body: some View {
        if !ctrl.pendingPairRequests.isEmpty {
            ForEach(ctrl.pendingPairRequests) { req in
                MacCard {
                    HStack(spacing: 14) {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .font(.title2).foregroundStyle(MacTheme.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Pairing Request: \(req.name)").font(.headline).foregroundStyle(.primary)
                            Text("From \(req.address) — allow this device to pair automatically over Wi-Fi?")
                                .font(.caption).foregroundStyle(MacTheme.muted)
                        }
                        Spacer()
                        Button("Deny") { ctrl.decidePairing(req, allow: false) }
                            .buttonStyle(.bordered).tint(MacTheme.red)
                        Button("Allow") { ctrl.decidePairing(req, allow: true) }
                            .buttonStyle(.borderedProminent).tint(MacTheme.green)
                    }
                }
            }
        }
    }
}

struct PairingView: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var ctrl: AppController
    @State private var advanced = false
    @State private var settingsOpened = false   // Step 1 cannot be seen from here, so the user says when it is done
    @State private var openSection: Int? = nil

    private var controlOn: Bool { ctrl.helperParts["accessibility"] == true }
    private func isDone(_ step: Int) -> Bool {
        let paired = ctrl.helperInstalled || !ctrl.connectedDevice.isEmpty
        switch step {
        case 1: return paired || settingsOpened || !ctrl.pairingScreens.isEmpty || !ctrl.debuggableDevices.isEmpty
        case 2: return paired
        case 3: return ctrl.helperInstalled && !ctrl.helperIsOld && controlOn && ctrl.helperParts["bluetooth"] == true && ctrl.helperParts["touch"] == true
        case 4: return ctrl.backInSpeediance
        default: return ctrl.phoneReady
        }
    }
    private var currentStep: Int? { (1...5).first { !isDone($0) } }

    private var nextAction: String {
        if ctrl.useMockTarget { return "The pretend Gym Monster is on. Stop it on the Overview page to go back to your real one." }
        switch currentStep {
        case 1: return "Open the settings on your Gym Monster."
        case 2: return "Pair this Mac with your Gym Monster."
        case 3:
            if !ctrl.helperInstalled { return "Install the helper on your Gym Monster." }
            if ctrl.helperIsOld { return "Update the helper. The new one can scan Speediance's screens by itself." }
            if ctrl.helperParts.isEmpty { return "Waiting for your Gym Monster. Check that it is on and on your Wi-Fi." }
            if controlOn, ctrl.helperParts["touch"] != true { return ctrl.connectedDevice.isEmpty ? "Touch control stopped when your Gym Monster restarted. Turn Wireless debugging back on." : "Starting touch control…" }
            return controlOn ? "Allow Bluetooth and audio in Open GM Helper." : "Everything is installed, but screen control is switched off on your Gym Monster. Turn it back on."
        case 4: return "Go back to Speediance and sign in."
        case 5: return "Your Gym Monster is ready. Set up your phone."
        default: return "Everything is set up."
        }
    }

    private func section<C: View>(_ n: Int, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        let done = isDone(n), current = currentStep == n
        return FoldCard(number: n, title: title, state: done ? "Done" : current ? "You are here" : "Later", done: done, current: current,
                        open: openSection == n, toggle: { withAnimation(.easeInOut(duration: 0.2)) { openSection = openSection == n ? nil : n } }, content: content)
    }

    private func extra<C: View>(_ id: Int, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        FoldCard(number: nil, title: title, state: "Optional", done: false, current: false, open: openSection == id,
                 toggle: { withAnimation(.easeInOut(duration: 0.2)) { openSection = openSection == id ? nil : id } }, content: content)
    }

    private var lookingText: String {
        if !ctrl.connectedDevice.isEmpty { return "Paired with \(ctrl.connectedDevice)." }
        if ctrl.pairingScreens.isEmpty && !ctrl.helperParts.isEmpty { return "The helper on your Gym Monster is connected over Wi-Fi. You do not need to pair again unless you want to reinstall it." }
        if !ctrl.networkProblem.isEmpty { return ctrl.networkProblem }
        if !ctrl.pairingScreens.isEmpty { return "Found it. Type the 6-digit code from the Gym Monster." }
        if !ctrl.debuggableDevices.isEmpty { return "Wireless debugging is on. Now do 4 and 5 to show the code." }
        return "Looking for your Gym Monster. It appears here once Wireless debugging is on (3)."
    }

    static func versionName(_ v: Int) -> String { v == 0 ? "" : "\(v / 10000).\(v / 100 % 100).\(String(format: "%02d", v % 100))" }

    @ViewBuilder private var scanCard: some View {
        let s = ctrl.scan
        let ready = ctrl.helperParts["accessibility"] == true && ctrl.helperParts["touch"] == true && !ctrl.helperIsOld
        extra(10, "Scan Speediance's screens") {
            VStack(alignment: .leading, spacing: 10) {
                Text("OpenGM opens Speediance's pages by itself, learns where every button is in every language, and puts everything back. Use it when a Speediance update moves things around.")
                    .font(.callout).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                if s.needed, !s.running {
                    Label("Speediance is now version \(Self.versionName(s.version)). OpenGM last learned \(Self.versionName(s.mapVersion)), so scan again.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(MacTheme.amber).fixedSize(horizontal: false, vertical: true)
                }
                Text("The weight stays off the whole time. Finish your workout first, and keep hands off the handles and the screen until it is done. The screen will change language many times.")
                    .font(.callout).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
                if s.running {
                    HStack(spacing: 12) {
                        ProgressView(value: Double(s.done), total: Double(max(s.total, 1))).frame(width: 220)
                        Text(s.total > 1 ? "\(s.step) (\(min(s.done + 1, s.total)) of \(s.total))" : s.step).font(.callout).foregroundStyle(.primary)
                        Button("Stop") { ctrl.stopScan() }.buttonStyle(.bordered)
                    }
                } else {
                    HStack(spacing: 10) {
                        Button("Scan every language") { ctrl.startScan(onlyCurrent: false) }.buttonStyle(.borderedProminent).tint(MacTheme.green)
                        if !s.problems.isEmpty { Button("Scan the missing ones") { ctrl.startScan(onlyCurrent: false, onlyMissing: true) }.buttonStyle(.bordered) }
                        Button("Scan my language only") { ctrl.startScan(onlyCurrent: true) }.buttonStyle(.bordered)
                    }.disabled(!ready)
                    if !ready { Text("Finish step 3 first.").font(.caption).foregroundStyle(MacTheme.muted) }
                }
                if s.state == "done" {
                    Text("Finished. OpenGM knows \(s.known) language\(s.known == 1 ? "" : "s") for Speediance \(Self.versionName(s.mapVersion)).").font(.callout).foregroundStyle(MacTheme.green)
                } else if s.state == "stopped" {
                    Text(s.message.isEmpty ? "The scan stopped." : s.message).font(.callout).foregroundStyle(MacTheme.amber).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(s.running ? [] : s.problems, id: \.self) { Text($0).font(.caption).foregroundStyle(MacTheme.muted).textSelection(.enabled) }
            }
        }
    }

    @ViewBuilder private var phoneLine: some View {
        if !ctrl.phoneStatus.isEmpty {
            Text(ctrl.phoneStatus).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(ctrl.phoneFailed ? MacTheme.amber : MacTheme.green)
        }
    }

    private var statusLine: some View {
        Text(ctrl.adbStatus).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(ctrl.setupFailed ? MacTheme.amber : MacTheme.green)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Set Up Your Gym Monster").font(.largeTitle.bold()).foregroundStyle(.primary)
                    Text("Your Gym Monster and this Mac need to be on the same Wi-Fi.")
                        .foregroundStyle(MacTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 12) {
                    Image(systemName: currentStep == nil ? "checkmark.circle.fill" : "arrow.right.circle.fill").font(.title2)
                        .foregroundStyle(currentStep == nil ? MacTheme.green : MacTheme.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        if let n = currentStep { Text("You are on step \(n) of 5").font(.caption).foregroundStyle(MacTheme.muted) }
                        Text(nextAction).font(.title3.weight(.semibold)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                        if ctrl.phoneReady { phoneLine }
                    }
                    Spacer()
                }

                PairRequests(ctrl: ctrl)

                // Fixed stacked segmented pickers with hidden inline labels — zero vertical wrapping!
                HStack(alignment: .top, spacing: 20) {
                    FieldBlock(label: "Gym Monster Model") {
                        Picker("", selection: $ctrl.gymModel) {
                            Text("Gym Monster 1").tag("gm1")
                            Text("Gym Monster 2 / 2S").tag("gm2")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    .frame(maxWidth: 400)

                    if ctrl.gymModel == "gm1" {
                        FieldBlock(label: "Software Version") {
                            Picker("", selection: $ctrl.firmwareTrack) {
                                Text("v3.16 (31600)").tag("3.16")
                                Text("v3.17+").tag("3.17")
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }
                        .frame(maxWidth: 260)
                    }

                    Spacer()
                }
                .onChange(of: ctrl.gymModel) { ctrl.saveSettings() }
                .onChange(of: ctrl.firmwareTrack) { ctrl.saveSettings() }

                section(1, "Open the Gym Monster's settings") {
                    VStack(alignment: .leading, spacing: 8) {
                        stepRow("1", "Log out of Speediance, so the login screen shows. Have your password ready for signing back in.")
                        if ctrl.usesKeyboardRoute {
                            stepRow("2", "Plug a USB keyboard into the Gym Monster. A wireless one works if it has its own USB dongle.")
                            stepRow("3", "On the login screen, press **WIN + N**.")
                            stepRow("4", "Swipe down and tap the **gear icon**.")
                        } else {
                            stepRow("2", "Tap the **Speediance logo 5 times**.")
                            stepRow("3", "Tap **APP Version 6 times**.")
                            stepRow("4", "Tap **Setting**. Do not tap Factory Reset.")
                        }
                        stepRow("5", "Open **About phone** (or About tablet) and tap **Build number 7 times**, until it says you are a developer.")
                    }
                    if !isDone(1) { Button("Done, next step") { settingsOpened = true }.buttonStyle(.borderedProminent).tint(MacTheme.green) }
                }

                section(2, "Pair with the Gym Monster") {
                    VStack(alignment: .leading, spacing: 8) {
                        stepRow("1", "Go back to the main Settings list and open **System → Developer options**. On some versions, Developer options is in the main list instead.")
                        stepRow("2", "Scroll down to **Debugging** and turn on **USB debugging**, if it is there.")
                        stepRow("3", "Just below it, find **Wireless debugging**. Turn it on, and tap **Allow** if it asks about your Wi-Fi network.")
                        stepRow("4", "Tap the **words** \"Wireless debugging\", not the switch. That opens another page.", highlight: MacTheme.amber)
                        stepRow("5", "On that page, tap **Pair device with pairing code**. A box appears with a 6-digit code. Leave it open.")
                    }

                    Divider().overlay(palette.cardBorder)

                    HStack(spacing: 8) {
                        if ctrl.connectedDevice.isEmpty && ctrl.pairingScreens.isEmpty && ctrl.helperParts.isEmpty { ProgressView().controlSize(.small) }
                        else { Image(systemName: "checkmark.circle.fill").foregroundStyle(MacTheme.green) }
                        Text(lookingText).font(.callout).foregroundStyle(ctrl.networkProblem.isEmpty ? Color.primary : MacTheme.amber).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }

                    if ctrl.connectedDevice.isEmpty && Set(ctrl.pairingScreens.map(\.host)).count > 1 {
                        Picker("Which one is the Gym Monster?", selection: Binding(get: { ctrl.helperHost }, set: { h in if let d = ctrl.pairingScreens.first(where: { $0.host == h }) { ctrl.choose(d) } })) {
                            ForEach(ctrl.pairingScreens) { Text($0.host).tag($0.host) }
                        }.frame(maxWidth: 400)
                    }

                    HStack(spacing: 10) {
                        TextField("6-digit code", text: $ctrl.pairCode)
                            .textFieldStyle(.roundedBorder).font(.title2.monospacedDigit()).frame(width: 170)
                            .onSubmit { ctrl.pairAndConnect() }
                        Button("Pair") { ctrl.pairAndConnect() }
                            .buttonStyle(.borderedProminent).tint(MacTheme.green).controlSize(.large).disabled(ctrl.isBusyADB)
                        if ctrl.connectedDevice.isEmpty && ctrl.pairingScreens.isEmpty && !ctrl.debuggableDevices.isEmpty {
                            Button("Already paired? Connect") { ctrl.connectAgain() }.buttonStyle(.bordered).controlSize(.large).disabled(ctrl.isBusyADB)
                        }
                        if ctrl.isBusyADB { ProgressView().controlSize(.small) }
                        Spacer()
                    }

                    if ctrl.adbStatus != "Ready" { statusLine }

                    DisclosureGroup(isExpanded: $advanced) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("OpenGM fills these in by itself. Change them only if it cannot find your Gym Monster; the numbers are on the Wireless debugging page.")
                                .font(.caption).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 14) {
                                FieldBlock(label: "Gym Monster address") { TextField("192.168.1.50", text: $ctrl.helperHost).textFieldStyle(.roundedBorder) }
                                FieldBlock(label: "Pairing port (in the code box)") { TextField("37123", text: $ctrl.pairPort).textFieldStyle(.roundedBorder) }
                                FieldBlock(label: "Connection port (on the page behind it)") { TextField("41234", text: $ctrl.connectPort).textFieldStyle(.roundedBorder) }
                            }
                            FieldBlock(label: "Helper pairing code (made for you)") {
                                HStack(spacing: 8) {
                                    TextField("made automatically", text: $ctrl.helperToken).textFieldStyle(.roundedBorder)
                                    Button("Make a new one") {
                                        ctrl.helperToken = ctrl.generateToken()
                                        ctrl.pairingToken = ctrl.helperToken
                                    }.buttonStyle(.bordered)
                                }
                            }
                            HStack(spacing: 10) {
                                Button("Search again") { ctrl.startLooking() }.buttonStyle(.bordered)
                                Button("Connect") { ctrl.connectAgain() }.buttonStyle(.bordered).disabled(ctrl.isBusyADB)
                                Button("Open the Gym Monster's quick panel") { ctrl.openQuickPanel() }.buttonStyle(.bordered)
                                Button("Show what the helper sees") { ctrl.dumpUiTree() }.buttonStyle(.bordered)
                                Spacer()
                            }
                            Toggle("Use the pretend Gym Monster (for trying the app without a machine)", isOn: Binding(
                                get: { ctrl.useMockTarget },
                                set: { if $0 { ctrl.startMockServer() } else { ctrl.stopMockServer() }; ctrl.useMockTarget = $0 })).toggleStyle(.switch)
                        }.padding(.top, 10)
                    } label: {
                        Text("Advanced").font(.callout.weight(.semibold)).foregroundStyle(MacTheme.muted)
                            .contentShape(Rectangle()).onTapGesture { advanced.toggle() }
                    }
                }

                section(3, "Install the helper and turn it on") {
                    if ctrl.helperIsOld {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("The new helper can set your weight, mode and accessories, and it can scan Speediance's screens by itself.")
                                .font(.callout).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                            stepRow("1", "On the Gym Monster, open **Settings → System → Developer options** and turn on **Wireless debugging**. You should not need a code this time.", done: !ctrl.connectedDevice.isEmpty)
                            stepRow("2", "Press this button when it lights up:")
                            HStack(spacing: 10) {
                                Button("Update the helper") { ctrl.installHelperAPK() }
                                    .buttonStyle(.borderedProminent).tint(MacTheme.green).controlSize(.large).disabled(ctrl.isBusyADB || ctrl.connectedDevice.isEmpty)
                                if ctrl.isBusyADB { ProgressView().controlSize(.small) }
                                if ctrl.adbStatus != "Ready" { statusLine }
                            }.padding(.leading, 30)
                        }
                    } else if ctrl.helperInstalled {
                        let on = ctrl.helperParts
                        VStack(alignment: .leading, spacing: 8) {
                            stepRow("1", "In Open GM Helper on the Gym Monster, tap **1. Turn on screen control**.", done: controlOn)
                            stepRow("2", "Tap **2. Allow Bluetooth and audio**.", done: on["bluetooth"] == true)
                            stepRow("3", on["touch"] == true ? "Touch control is on." : ctrl.connectedDevice.isEmpty
                                ? "Touch control stops when the Gym Monster restarts. Turn on **Wireless debugging** there again (**Settings → System → Developer options**) and OpenGM starts it by itself."
                                : "Starting touch control. Nothing to do here.", done: on["touch"] == true)
                            HStack(alignment: .top, spacing: 10) {
                                StatusPill(label: "Optional", color: MacTheme.blue)
                                Text(on["mirror"] == true ? "Mirror and audio are on." : "**3. Start mirror & audio** shows the Gym Monster's screen and plays its sound on your phone. Do it again after each restart.")
                                    .font(.callout).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                                Spacer()
                            }
                            HStack(alignment: .top, spacing: 10) {
                                StatusPill(label: "Optional", color: MacTheme.blue)
                                Text("**Allow overlays without screen control** keeps the on-screen stats and notes showing if screen control is ever switched off.")
                                    .font(.callout).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                                Spacer()
                            }
                            Text("Leave the other two buttons alone: **Make a new pairing code** disconnects this Mac and your phone, and **Stop helper** turns the helper off.")
                                .font(.caption).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack {
                            Spacer()
                            Button("Install again") { ctrl.installHelperAPK() }
                                .buttonStyle(.plain).font(.caption).foregroundStyle(MacTheme.muted).underline()
                                .disabled(ctrl.isBusyADB || ctrl.connectedDevice.isEmpty)
                                .help("Only needed if the helper stops working or there is a new version.")
                        }
                    } else {
                        HStack(spacing: 10) {
                            Button("Install helper on the Gym Monster") { ctrl.installHelperAPK() }
                                .buttonStyle(.borderedProminent).tint(MacTheme.green).controlSize(.large)
                                .disabled(ctrl.isBusyADB || ctrl.connectedDevice.isEmpty)
                            Text(ctrl.connectedDevice.isEmpty ? "Available once Step 2 is done." : "Goes onto: \(ctrl.connectedDevice)").font(.callout).foregroundStyle(MacTheme.muted)
                            Spacer()
                        }
                    }
                }

                section(4, "Go back to Speediance") {
                    VStack(alignment: .leading, spacing: 8) {
                        stepRow("1", "In Open GM Helper on the Gym Monster, tap **4. Back to Speediance**. The helper keeps working in the background.")
                        Label("The screen may go dark. If it does, turn it back on. The Gym Monster may also ask to restart, and then sit on the Speediance logo for several minutes. Leave it on and wait.", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(MacTheme.amber).fixedSize(horizontal: false, vertical: true).padding(.leading, 30)
                        stepRow("2", "Sign in to Speediance, if it asks.")
                    }
                    if !ctrl.backInSpeediance { Button("I'm back in Speediance") { ctrl.backInSpeediance = true }.buttonStyle(.borderedProminent).tint(MacTheme.green) }
                }

                section(5, "Set up your phone") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("**Install from this Mac.** It installs Open GM and pairs your phone for you.")
                            .font(.callout).foregroundStyle(.primary)
                        phoneRow("iPhone", store: AppController.appStoreURL, storeName: "App Store",
                                 note: "Plug your iPhone into this Mac and unlock it first.", show: ctrl.canInstallOnIPhone) { ctrl.installIPhoneApp() }
                        phoneRow("Android phone", store: AppController.playStoreURL, storeName: "Google Play",
                                 note: "Plug it into this Mac and allow USB debugging first.", show: true) { ctrl.installVoiceAPK() }
                        HStack(spacing: 8) {
                            if ctrl.isBusyADB { ProgressView().controlSize(.small) }
                            phoneLine
                        }.padding(.leading, 30)
                        Divider().padding(.vertical, 4)
                        Text("**Downloaded Open GM instead?** Pair it like this:").font(.callout).foregroundStyle(.primary)
                        stepRow("1", "Put the phone on the same Wi-Fi as this Mac and open **Open GM** on it.")
                        stepRow("2", "On the phone, tap this Mac's name under **Pair this phone**.")
                        stepRow("3", "Press **Allow** here when your phone's name shows up at the top of this page.")
                    }
                }

                if !ctrl.uiTreeDump.isEmpty {
                    MacCard(title: "UI Tree Dump (selectors.json calibration)") {
                        ScrollView {
                            Text(ctrl.uiTreeDump)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 200)
                        .padding(10)
                        .background(palette.detailBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }

                scanCard

                extra(11, "Other ways to connect") {
                    hardwareOptionRow(
                        badge: "Active Now",
                        badgeColor: MacTheme.green,
                        name: "Direct Wi-Fi (No Dongle)",
                        detail: "Uses home Wi-Fi + Wireless Debugging + Helper APK. Unlocks Smart Overlays, custom exercise notes, Screen Mirror, Audio Passthrough, and Auto Extra Weight with zero extra hardware.",
                        copyText: "Direct Wi-Fi (No Dongle)",
                        primaryLabel: nil,
                        primaryURL: nil,
                        altLabel: nil,
                        altURL: nil
                    )
                    hardwareOptionRow(
                        badge: "Optional",
                        badgeColor: MacTheme.blue,
                        name: "M5Stack AtomS3U",
                        detail: "Compact USB-A dongle with RGB LED (turns blue when ready). Adds offline BLE-to-USB HID control without shared Wi-Fi, lower latency, and ring actions (Skip/Long Press, Double Press). No screen or speaker.",
                        copyText: "M5Stack AtomS3U",
                        primaryLabel: "M5Stack Store",
                        primaryURL: "https://shop.m5stack.com/products/atoms3u",
                        altLabel: nil,
                        altURL: nil
                    )
                    hardwareOptionRow(
                        badge: "Recommended Dongle",
                        badgeColor: MacTheme.amber,
                        name: "M5Stack StickS3",
                        detail: "Same BLE-to-USB bridge benefits as AtomS3U, plus a built-in LCD display and speaker for glanceable status and audio cues. Also helpful on v3.17+ to open the Android quick panel without a keyboard.",
                        copyText: "M5Stack StickS3",
                        primaryLabel: "M5Stack Store",
                        primaryURL: "https://shop.m5stack.com/products/m5sticks3-esp32s3-mini-iot-dev-kit",
                        altLabel: nil,
                        altURL: nil
                    )
                }

                extra(12, "Microphones") {
                    hardwareOptionRow(
                        badge: "Free",
                        badgeColor: MacTheme.green,
                        name: "Built-in Phone Microphone",
                        detail: "Zero extra gear. Works best when your phone sits on a stand within a few feet of you in a quiet room.",
                        copyText: "Built-in Phone Microphone",
                        primaryLabel: nil,
                        primaryURL: nil,
                        altLabel: nil,
                        altURL: nil
                    )
                    hardwareOptionRow(
                        badge: "Hands-Free",
                        badgeColor: MacTheme.blue,
                        name: "Wireless Earbuds / Headphones (e.g. AirPods)",
                        detail: "Keeps the microphone close to your mouth while letting you listen to music or Gym Monster audio passthrough.",
                        copyText: "Apple AirPods",
                        primaryLabel: "Apple Product Page",
                        primaryURL: "https://www.apple.com/airpods-5/",
                        altLabel: nil,
                        altURL: nil
                    )
                    hardwareOptionRow(
                        badge: "Best Open-Ear",
                        badgeColor: MacTheme.amber,
                        name: "Hollyland Lark M2 / Lark M2S (USB-C Wireless Mic)",
                        detail: "Ultra-light button/clip wireless lav mic (USB-C RX plugs right into Motorola Razr Ultra, iPhone 17 Pro Max, or Mac). Auto-detected by OpenGM on all 3 platforms with live input routing & level check.",
                        copyText: "Hollyland Lark M2S USB-C wireless microphone",
                        primaryLabel: "Hollyland Lark M2S",
                        primaryURL: "https://store.hollyland.com/products/lark-m2s",
                        altLabel: "Hollyland Lark M2",
                        altURL: "https://store.hollyland.com/products/lark-m2"
                    )
                    hardwareOptionRow(
                        badge: "Open-Ear Pro",
                        badgeColor: MacTheme.blue,
                        name: "DJI Mic Mini / DJI Mic 2 (USB-C RX or Bluetooth)",
                        detail: "Compact magnetic clip-on wireless mics. Works via USB-C receiver or direct Bluetooth connection to your phone/Mac (OpenGM routes BT/BLE mic audio automatically).",
                        copyText: "DJI Mic Mini wireless microphone",
                        primaryLabel: "DJI Mic Mini",
                        primaryURL: "https://www.dji.com/mic-mini",
                        altLabel: "DJI Mic 2",
                        altURL: "https://www.dji.com/mic-2"
                    )
                    hardwareOptionRow(
                        badge: "Compact Alt",
                        badgeColor: MacTheme.amber,
                        name: "BOYA mini / BOYA mini 2 (USB-C Wireless Lav Mic)",
                        detail: "Thumb-sized clip-on wireless mic that plugs into your phone's USB-C port (works on both Motorola Razr Ultra and iPhone 17 Pro Max). Ideal if you don't want earbuds in a loud gym.",
                        copyText: "BOYA mini 2 USB-C wireless microphone",
                        primaryLabel: "BOYA mini 2 Store",
                        primaryURL: "https://store.boyamic.com/products/boya-mini",
                        altLabel: "BOYA mini 1",
                        altURL: "https://www.boyamic.com/product/boya-mini"
                    )
                    hardwareOptionRow(
                        badge: "v3.17+ Setup",
                        badgeColor: MacTheme.muted,
                        name: "Logitech K120 Wired USB Keyboard",
                        detail: "Only needed once if you update to Speediance v3.17+ without a dongle — press WIN + N on the login screen to open Android Settings and turn on Wireless Debugging.",
                        copyText: "Logitech K120 Wired USB Keyboard",
                        primaryLabel: "Logitech Store",
                        primaryURL: "https://www.logitech.com/en-us/shop/p/k120-usb-standard-computer",
                        altLabel: nil,
                        altURL: nil
                    )
                }
            }
            .padding(26)
            .frame(maxWidth: 1100, alignment: .leading)
        }
        .onAppear { ctrl.startLooking(); openSection = currentStep }
        .onChange(of: currentStep) { withAnimation(.easeInOut(duration: 0.25)) { openSection = currentStep } }
        .onDisappear { ctrl.stopLooking() }
    }

    private func phoneRow(_ name: String, store: String, storeName: String, note: String, show: Bool, install: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(name).font(.callout.weight(.semibold)).foregroundStyle(.primary).frame(width: 110, alignment: .leading)
            if let url = URL(string: store), !store.isEmpty {
                Button("Get it on the \(storeName)") { NSWorkspace.shared.open(url) }.buttonStyle(.borderedProminent).tint(MacTheme.green)
            }
            if show { Button("Install from this Mac", action: install).buttonStyle(.bordered).disabled(ctrl.isBusyADB).help(note) }
            Text(show ? note : "Coming to the \(storeName).").font(.caption).foregroundStyle(MacTheme.muted)
            Spacer()
        }.padding(.leading, 30)
    }

    private func hardwareOptionRow(
        badge: String,
        badgeColor: Color,
        name: String,
        detail: String,
        copyText: String,
        primaryLabel: String?,
        primaryURL: String?,
        altLabel: String?,
        altURL: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(name)
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                StatusPill(label: badge, color: badgeColor)
                Spacer(minLength: 0)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(MacTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let primaryURL {
                Text(primaryURL)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(MacTheme.blue.opacity(0.9))
                    .textSelection(.enabled)
            }
            if let altURL {
                Text(altURL)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(MacTheme.muted)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button("Copy Name") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copyText, forType: .string)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                if let primaryURL {
                    Button("Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(primaryURL, forType: .string)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if let primaryLabel, let primaryURL {
                    Button(primaryLabel) { ctrl.openInBrowser(primaryURL) }
                        .buttonStyle(.borderedProminent)
                        .tint(MacTheme.blue)
                        .controlSize(.small)
                }
                if let altLabel, let altURL {
                    Button(altLabel) { ctrl.openInBrowser(altURL) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.cardSurfaceAlt)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func stepRow(_ num: String, _ text: String, highlight: Color = .primary, done: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group { if done { Image(systemName: "checkmark").accessibilityLabel("Done") } else { Text(num) } }
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(highlight == .primary ? MacTheme.green : highlight)
                .clipShape(Circle())
            Text(.init(text)).font(.callout).foregroundStyle(done ? MacTheme.muted : highlight).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }
}

// MARK: - Voice Remote

struct VoiceRemoteView: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var ctrl: AppController
    let bands: [(String, Color)] = [
        ("yellow", .yellow), ("pink", .pink), ("blue", .blue),
        ("orange", .orange), ("green", .green), ("purple", .purple)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Voice Remote").font(.largeTitle.bold()).foregroundStyle(.primary)
                        Text("Connected target: \(ctrl.activeHost):\(ctrl.activePort)")
                            .font(.caption).foregroundStyle(MacTheme.muted)
                    }
                    Spacer()
                    Toggle("Mock Target", isOn: $ctrl.useMockTarget).toggleStyle(.switch)
                    Button(ctrl.debugRecording ? "Stop & Export Debug" : "Field Debug (REC)") {
                        ctrl.toggleFieldDebug()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ctrl.debugRecording ? MacTheme.red : palette.accent)
                }

                if ctrl.debugRecording {
                    MacCard {
                        HStack {
                            TextField("Note for missed command", text: $ctrl.debugMarkerNote).textFieldStyle(.roundedBorder)
                            Button("REC · tap = ignored") { ctrl.dropDebugMarker() }
                                .buttonStyle(.borderedProminent).tint(MacTheme.red)
                        }
                    }
                }
                if !ctrl.debugExportMessage.isEmpty {
                    Text(ctrl.debugExportMessage).font(.caption).foregroundStyle(MacTheme.amber)
                }

                // Hero Weight Card
                MacCard {
                    let s = ctrl.machineState
                    HStack(alignment: .center, spacing: 24) {
                        VStack(alignment: .leading, spacing: 6) {
                            StatusPill(
                                label: s.reachable ? (s.weightOn ? "WEIGHT ON" : "WEIGHT OFF") : "OFFLINE",
                                color: s.reachable ? (s.weightOn ? MacTheme.green : MacTheme.amber) : MacTheme.muted
                            )
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(s.reachable ? String(format: "%.1f", s.weightValue) : "--")
                                    .font(.system(size: 52, weight: .bold, design: .rounded)).foregroundStyle(.primary)
                                Text(s.unit).font(.title3).foregroundStyle(MacTheme.muted)
                                if s.extraWeightValue > 0 {
                                    Text("+\(String(format: "%.1f", s.extraWeightValue)) extra")
                                        .font(.subheadline.bold()).foregroundStyle(MacTheme.blue)
                                }
                            }
                            Text("\(s.implement.capitalized) · \(s.resistanceMode.replacingOccurrences(of: "_", with: " ").capitalized) · Assist: \(s.assistance.capitalized) · Row Lvl \(s.rowingLevel)")
                                .font(.caption).foregroundStyle(MacTheme.muted)
                            if !s.pilatesBands.isEmpty {
                                Text("Bands: \(s.pilatesBands.map(\.capitalized).joined(separator: " · "))")
                                    .font(.caption.bold()).foregroundStyle(MacTheme.amber)
                            }
                            if !s.activeNote.isEmpty {
                                Text("Note: \(s.activeNote)").font(.caption).foregroundStyle(MacTheme.amber)
                            }
                        }
                        Spacer()
                        HStack(spacing: 10) {
                            Button("−5") { Task { await ctrl.sendCommand("remove_weight", params: ["delta": 5, "unit": s.unit]) } }
                                .buttonStyle(.bordered).controlSize(.large)
                            Button(s.weightOn ? "TURN OFF" : "TURN ON") {
                                Task { await ctrl.sendCommand(s.weightOn ? "turn_off" : "turn_on") }
                            }
                            .buttonStyle(.borderedProminent).tint(s.weightOn ? MacTheme.red : MacTheme.green).controlSize(.large)
                            Button("+5") { Task { await ctrl.sendCommand("add_weight", params: ["delta": 5, "unit": s.unit]) } }
                                .buttonStyle(.bordered).controlSize(.large)
                            Button("Refresh") { Task { await ctrl.refreshMachineState() } }.buttonStyle(.bordered)
                        }
                    }
                }

                // Voice Console
                MacCard(title: "Voice Command Console") {
                    HStack(alignment: .bottom, spacing: 14) {
                        FieldBlock(label: "Workout Mode") {
                            Picker("", selection: $ctrl.voiceMode) {
                                Text("Free Lift").tag("free_lift")
                                Text("Guided").tag("guided")
                                Text("Pilates").tag("pilates")
                                Text("Rowing").tag("rowing")
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }.frame(maxWidth: 340)

                        FieldBlock(label: "Wake Word") {
                            TextField("fred", text: $ctrl.wakeWord).textFieldStyle(.roundedBorder)
                        }.frame(maxWidth: 130)

                        FieldBlock(label: "Band Keyword") {
                            TextField("band", text: $ctrl.bandKeyword).textFieldStyle(.roundedBorder)
                        }.frame(maxWidth: 130)

                        Toggle("Require Wake Word", isOn: $ctrl.wakeWordEnabled).padding(.bottom, 4)
                    }

                    HStack(spacing: 10) {
                        FieldBlock(label: "Microphone Input (Hollyland / DJI / BOYA / AirPods / Built-in)") {
                            Picker("", selection: $ctrl.selectedInputDeviceID) {
                                Text("System Default").tag(UInt32(0))
                                ForEach(ctrl.availableInputDevices) { dev in
                                    Text(dev.name).tag(dev.id)
                                }
                            }
                            .labelsHidden()
                        }
                        .frame(maxWidth: 420)
                        Button("Refresh Mics") { ctrl.refreshInputDevices() }
                            .buttonStyle(.bordered)
                            .padding(.top, 18)
                        Spacer()
                    }
                    if ctrl.isListeningMic {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(palette.cardSurfaceAlt)
                                Capsule().fill(MacTheme.green)
                                    .frame(width: max(4, geo.size.width * CGFloat(ctrl.micLevel)))
                            }
                        }
                        .frame(height: 6)
                    }
                    HStack(spacing: 10) {
                        TextField("Speak or type a command (e.g. Fred, change 5 to 10 pounds and then turn on)", text: $ctrl.commandInput)
                            .textFieldStyle(.roundedBorder)
                        Button("Run Command") { ctrl.parseAndSendUtterance(ctrl.commandInput) }
                            .buttonStyle(.borderedProminent).tint(MacTheme.green)
                        Button(ctrl.isListeningMic ? "Stop Mic" : "Mac Mic") { ctrl.toggleMicListening() }
                            .buttonStyle(.borderedProminent).tint(ctrl.isListeningMic ? MacTheme.red : MacTheme.blue)
                    }
                    if !ctrl.lastVoiceResult.isEmpty {
                        Text(ctrl.lastVoiceResult).font(.caption).foregroundStyle(MacTheme.green)
                    }
                }

                // Direct Controls Grid (no overflow!)
                MacCard(title: "Direct Controls") {
                    HStack(spacing: 8) {
                        Button("Barbell") { Task { await ctrl.sendCommand("set_barbell") } }.buttonStyle(.bordered)
                        Button("Dumbbell") { Task { await ctrl.sendCommand("set_dumbbell") } }.buttonStyle(.bordered)
                        Divider().frame(height: 18)
                        Button("Standard") { Task { await ctrl.sendCommand("set_mode", params: ["mode": "standard"]) } }.buttonStyle(.bordered)
                        Button("Chain") { Task { await ctrl.sendCommand("set_mode", params: ["mode": "chain"]) } }.buttonStyle(.bordered)
                        Button("Eccentric") { Task { await ctrl.sendCommand("set_mode", params: ["mode": "eccentric"]) } }.buttonStyle(.bordered)
                        Divider().frame(height: 18)
                        Button("Row −1") { Task { await ctrl.sendCommand("remove_levels", params: ["delta": 1]) } }.buttonStyle(.bordered)
                        Button("Row +1") { Task { await ctrl.sendCommand("add_levels", params: ["delta": 1]) } }.buttonStyle(.bordered)
                        Spacer()
                    }
                    HStack(spacing: 8) {
                        Text("Pilates Bands:").font(.caption.weight(.medium)).foregroundStyle(MacTheme.muted)
                        ForEach(bands, id: \.0) { name, color in
                            Button(name.capitalized) { Task { await ctrl.sendCommand("add_band", params: ["bands": [name]]) } }
                                .buttonStyle(.borderedProminent).tint(color.opacity(0.75))
                        }
                        Button("Clear") { Task { await ctrl.sendCommand("remove_all_bands") } }.buttonStyle(.bordered)
                        Spacer()
                    }
                }

                // Overlays & Auto Extra Weight
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
                    MacCard(title: "Smart Overlays") {
                        Toggle("Stats Bar", isOn: $ctrl.overlayStatsBar)
                        Toggle("Exercise Card", isOn: $ctrl.overlayExerciseCard)
                        Toggle("Progress Panel", isOn: $ctrl.overlayProgressPanel)
                        Toggle("Custom Exercise Notes Banner", isOn: $ctrl.overlayCustomNote)
                        Button("Push Overlays to Machine") { Task { await ctrl.pushOverlays() } }
                            .buttonStyle(.borderedProminent).tint(MacTheme.blue)
                    }

                    MacCard(title: "Auto Extra Weight (Chain / Eccentric)") {
                        Toggle("Enabled", isOn: $ctrl.aewEnabled)
                        HStack {
                            Text("Target: \(Int(ctrl.aewTargetPct))%").font(.caption).frame(width: 80, alignment: .leading)
                            Slider(value: $ctrl.aewTargetPct, in: 0...100, step: 5)
                        }
                        HStack(spacing: 12) {
                            FieldBlock(label: "Barbell Min") { TextField("", value: $ctrl.aewBarbellMin, format: .number).textFieldStyle(.roundedBorder) }
                            FieldBlock(label: "Barbell Max") { TextField("", value: $ctrl.aewBarbellMax, format: .number).textFieldStyle(.roundedBorder) }
                            FieldBlock(label: "Other Min") { TextField("", value: $ctrl.aewNonBarbellMin, format: .number).textFieldStyle(.roundedBorder) }
                            FieldBlock(label: "Other Max") { TextField("", value: $ctrl.aewNonBarbellMax, format: .number).textFieldStyle(.roundedBorder) }
                        }
                        Button("Push Auto Extra Weight") { Task { await ctrl.pushAutoExtraWeight() } }
                            .buttonStyle(.borderedProminent).tint(MacTheme.blue)
                    }
                }
            }
            .padding(26)
            .frame(maxWidth: 1100, alignment: .leading)
        }
    }
}

// MARK: - GM Hub Embedded WebView

struct HubWebView: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var ctrl: AppController
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("GM Hub — Built-in Workout Manager", systemImage: "square.grid.2x2.fill").font(.headline).foregroundStyle(.primary)
                Spacer()
                if !ctrl.webServerRunning {
                    Button("Start Web Manager") { ctrl.startWebManager() }.buttonStyle(.borderedProminent).tint(MacTheme.green)
                } else {
                    Button("Reload") {
                        ctrl.managerURL = URL(string: "http://127.0.0.1:5001/gm-hub?t=\(Int(Date().timeIntervalSince1970))")!
                    }.buttonStyle(.bordered)
                    Button("Open in Browser") { ctrl.openInBrowser("http://127.0.0.1:5001/gm-hub") }.buttonStyle(.bordered)
                }
            }
            .padding(14)
            .background(palette.cardSurface)
            Divider().overlay(palette.cardBorder)

            if ctrl.webServerRunning {
                EmbeddedWebView(url: ctrl.managerURL)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "square.grid.2x2").font(.system(size: 40)).foregroundStyle(MacTheme.muted)
                    Text("Web Manager is stopped.").font(.title3).foregroundStyle(.primary)
                    Button("Start Web Manager Now") { ctrl.startWebManager() }.buttonStyle(.borderedProminent).tint(MacTheme.green)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - Logs

struct LogsView: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var ctrl: AppController
    @State private var logTab = "app"

    private var activeLog: String {
        switch logTab {
        case "adb": return ctrl.adbLogs
        case "web": return ctrl.webLogs
        case "mock": return ctrl.mockLogs
        default: return ctrl.appLogs
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Logs & Diagnostics").font(.largeTitle.bold()).foregroundStyle(.primary)
                Spacer()
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(activeLog, forType: .string)
                }.buttonStyle(.bordered)
                Button(ctrl.hasProject ? "Open Project Folder" : "Open Data Folder") { ctrl.openMainFolder() }.buttonStyle(.bordered)
            }

            Picker("", selection: $logTab) {
                Text("App Events").tag("app")
                Text("ADB & Builds").tag("adb")
                Text("Web Manager").tag("web")
                Text("Mock Monster").tag("mock")
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 460)

            ScrollView {
                Text(activeLog.isEmpty ? "No output yet." : activeLog)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(palette.consoleText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(14)
            }
            .background(palette.cardSurface)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.cardBorder, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
