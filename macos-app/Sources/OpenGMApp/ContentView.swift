import SwiftUI
import AppKit

// MARK: - Root Shell

struct ContentView: View {
    @ObservedObject var ctrl: AppController
    @AppStorage("opengm.backgroundPalette") private var paletteRaw: String = AppBackgroundPalette.original.rawValue
    @AppStorage("opengm.appearanceMode") private var appearanceRaw: String = AppAppearanceMode.system.rawValue
    @AppStorage("opengm.sidebarHidden") private var railHidden = false
    @State private var compactRail = false

    private var palette: AppBackgroundPalette { AppBackgroundPalette(rawValue: paletteRaw) ?? .original }
    private var appearance: AppAppearanceMode { AppAppearanceMode(rawValue: appearanceRaw) ?? .system }

    private static let pages: [(id: String, name: String, title: String, icon: String)] = [
        ("overview", "Overview", "Overview", "house.fill"),
        ("pairing", "Wi-Fi Pairing", "Set up your Gym Monster", "wifi"),
        ("voice", "Voice Remote", "Voice Remote", "mic.fill"),
        ("hub", "GM Hub", "GM Hub", "square.grid.2x2.fill"),
        ("logs", "Logs", "Logs", "doc.text.fill"),
        ("settings", "Settings", "Settings", "gearshape.fill")
    ]

    var body: some View {
        GeometryReader { size in
            let compact = size.size.width < 1080
            HStack(spacing: 0) {
                if !compact && !railHidden {
                    rail.frame(width: 216).transition(.move(edge: .leading))
                    palette.cardBorder.opacity(0.6).frame(width: 1)
                }
                VStack(spacing: 0) {
                    topBar(compact: compact)
                    palette.cardBorder.opacity(0.6).frame(height: 1)
                    page.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .overlay(alignment: .leading) {
                if compact && compactRail {
                    Color.black.opacity(0.32).onTapGesture { compactRail = false }
                    rail.frame(width: 216).shadow(radius: 8).transition(.move(edge: .leading))
                        .onExitCommand { compactRail = false }
                }
            }
            .onChange(of: compact) { _, _ in compactRail = false }
        }
        .background(palette.detailBackground)
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.gmPalette, palette)
        .preferredColorScheme(appearance.colorScheme)
        .tint(palette.accent)
        .frame(minWidth: 864, minHeight: 560)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await ctrl.restoreManagerWifiMode() }
        }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text("GM").font(.system(size: 13, weight: .heavy).width(.expanded)).foregroundStyle(MacTheme.ink)
                    .frame(width: 36, height: 36).background(palette.accent, in: RoundedRectangle(cornerRadius: 9))
                Text("Open GM").gmHeading(16)
            }
            .padding(.horizontal, 8).padding(.top, 46).padding(.bottom, 16)

            ForEach(Array(Self.pages.enumerated()), id: \.element.id) { i, p in
                RailItem(name: p.name, icon: p.icon, selected: ctrl.selectedTab == p.id) {
                    ctrl.selectedTab = p.id
                    compactRail = false
                }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 7) {
                miniStatus("Web Manager", ctrl.webServerRunning)
                miniStatus("Pretend Gym Monster", ctrl.mockServerRunning)
                miniStatus("Phone discovery", ctrl.advertising)
            }.padding(8)
        }
        .padding(.horizontal, 10).padding(.bottom, 10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(palette.sidebarBackground)
    }

    private func topBar(compact: Bool) -> some View {
        let live = ctrl.machineState.reachable
        let hidden = compact ? !compactRail : railHidden
        return HStack(spacing: 14) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    if compact { compactRail.toggle() } else { railHidden.toggle() }
                }
            } label: {
                Image(systemName: "sidebar.left").font(.system(size: 14)).foregroundStyle(MacTheme.muted).frame(width: 28, height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).help(hidden ? "Show sidebar" : "Hide sidebar").accessibilityLabel(hidden ? "Show sidebar" : "Hide sidebar")
            Text(Self.pages.first { $0.id == ctrl.selectedTab }?.title ?? "Overview").gmHeading(17)
            Spacer()
            if ctrl.isListeningMic, ctrl.selectedTab != "voice" {
                Button { ctrl.stopMicListening() } label: {
                    Label("Stop listening", systemImage: "mic.fill")
                }.buttonStyle(.gm(.danger))
            }
            if ctrl.selectedTab == "hub", ctrl.webServerRunning {
                Button("Open web version") { HubModel.shared.openWeb("/gm-hub") }.buttonStyle(.gm)
            }
            Button { ctrl.selectedTab = live ? "voice" : "pairing" } label: {
                HStack(spacing: 7) {
                    Circle().fill(live ? MacTheme.green : MacTheme.amber).frame(width: 8, height: 8)
                    Text(live ? (ctrl.useMockTarget ? "Pretend Gym Monster" : "Gym Monster live") : "Gym Monster offline").font(.callout.weight(.medium)).foregroundStyle(.primary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(live ? "Open Voice Remote" : "Open Wi-Fi Pairing")
        }
        .padding(.leading, compact || railHidden ? 84 : 14).padding(.trailing, 24)
        .frame(height: 52)
        .background { WindowDragArea().background(palette.barBackground) }
    }

    @ViewBuilder private var page: some View {
        switch ctrl.selectedTab {
        case "pairing": PairingView(ctrl: ctrl)
        case "voice": VoiceRemoteView(ctrl: ctrl)
        case "hub": HubView(ctrl: ctrl)
        case "logs": LogsView(ctrl: ctrl)
        case "settings":
            OpenGMSettingsView(palette: Binding(get: { palette }, set: { paletteRaw = $0.rawValue }),
                               appearance: Binding(get: { appearance }, set: { appearanceRaw = $0.rawValue }))
        default: OverviewView(ctrl: ctrl)
        }
    }

    private func miniStatus(_ title: String, _ on: Bool) -> some View {
        HStack(spacing: 8) {
            Circle().fill(on ? MacTheme.green : MacTheme.muted.opacity(0.45)).frame(width: 7, height: 7)
            Text(title).font(.caption).foregroundStyle(on ? Color.primary : MacTheme.muted)
        }.accessibilityElement(children: .ignore).accessibilityLabel("\(title), \(on ? "on" : "off")")
    }
}

private struct RailItem: View {
    @Environment(\.gmPalette) private var palette
    let name: String
    let icon: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 13)).foregroundStyle(selected ? palette.accent : MacTheme.muted).frame(width: 20)
                Text(name).font(.system(size: 13.5, weight: selected ? .semibold : .regular)).foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 8).frame(height: 34)
            .background(selected ? palette.cardSurfaceAlt : hovering ? palette.cardSurfaceAlt.opacity(0.45) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Lets the whole top bar move the window, as a normal title bar does.
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

// MARK: - Overview

struct OverviewView: View {
    @Environment(\.gmPalette) private var palette
    @ObservedObject var ctrl: AppController

    var body: some View {
        Page {
            PairRequests(ctrl: ctrl)

            MachineReadout(state: ctrl.machineState) {
                if ctrl.machineState.reachable {
                    Button("Open Voice Remote") { ctrl.selectedTab = "voice" }.buttonStyle(.gm(.primary))
                } else {
                    Button("Connect it") { ctrl.selectedTab = "pairing" }.buttonStyle(.gm(.primary))
                }
            }

            MacCard {
                VStack(spacing: 0) {
                    row("globe", "Web Manager and GM Hub", "Your workouts, calendar, history and coach. \(ctrl.webStatusText).", on: ctrl.webServerRunning) {
                        if ctrl.webServerRunning {
                            Button("Stop") { ctrl.stopWebManager() }.buttonStyle(.gm)
                            Button("Open web version") { HubModel.shared.openWeb("/gm-hub") }.buttonStyle(.gm)
                            Button("Open GM Hub") { ctrl.selectedTab = "hub" }.buttonStyle(.gm(.primary))
                        } else {
                            Button(ctrl.webStarting ? "Starting…" : "Start Web Manager") { ctrl.startWebManager() }.buttonStyle(.gm(.primary)).disabled(ctrl.webStarting)
                        }
                    }
                    line
                    row("wifi", "Setup and phones", "Pair your Gym Monster and put Open GM on your phone.") {
                        Button("Open setup") { ctrl.selectedTab = "pairing" }.buttonStyle(.gm)
                    }
                    line
                    row("dumbbell.fill", "Pretend Gym Monster", "Try the phones, voice commands and notes without moving any weight.", on: ctrl.mockServerRunning) {
                        if ctrl.mockServerRunning {
                            Button("Stop") { ctrl.stopMockServer() }.buttonStyle(.gm)
                            Button("Open remote") { ctrl.useMockTarget = true; ctrl.selectedTab = "voice" }.buttonStyle(.gm(.primary))
                        } else {
                            Button("Start") { ctrl.startMockServer() }.buttonStyle(.gm)
                            Button("Start with Web Manager") { ctrl.startMockServer(); ctrl.startWebManager() }.buttonStyle(.gm)
                        }
                    }
                    line
                    row("sparkles", "AI assistants", "A linked assistant can read and change workouts and send machine commands. Only connect an assistant you trust.") {
                        Button("Show files") { ctrl.openMainFolder() }.buttonStyle(.gm)
                        Button("Copy setup text") { ctrl.copyMCPConfig() }.buttonStyle(.gm)
                    }
                    line
                    row("shippingbox.fill", "Android app files", ctrl.hasProject ? "The files this Mac installs on your phone and Gym Monster. Rebuild them after changing the code." : "The files this Mac installs on your phone and Gym Monster.") {
                        if ctrl.hasProject { Button("Rebuild") { ctrl.rebuildAPKs() }.buttonStyle(.gm).disabled(ctrl.isBusyADB) }
                        Button("Open folder") { ctrl.openAPKFolder() }.buttonStyle(.gm)
                    }
                }.padding(.vertical, -6)
            }
        }
    }

    private var line: some View { palette.cardBorder.opacity(0.6).frame(height: 1).padding(.leading, 50) }

    private func row<A: View>(_ icon: String, _ title: String, _ detail: String, on: Bool? = nil, @ViewBuilder _ actions: () -> A) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(palette.accent)
                .frame(width: 36, height: 36).background(palette.cardSurfaceAlt, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
                    if let on { StatusPill(label: on ? "Running" : "Stopped", color: on ? MacTheme.green : MacTheme.muted) }
                }
                Text(detail).font(.callout).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            HStack(spacing: 8) { actions() }.fixedSize()
        }.padding(.vertical, 14)
    }
}

// MARK: - Wi-Fi Pairing

/// Phones asking to connect. Shown wherever the user may be waiting for it.
private struct PairRequests: View {
    @ObservedObject var ctrl: AppController
    var body: some View {
        ForEach(ctrl.pendingPairRequests) { request in
            PhoneApproval(ctrl: ctrl, request: request)
        }
    }
}

/// Input belongs to a single pending request, even when two phones have the same name.
private struct PhoneApproval: View {
    @ObservedObject var ctrl: AppController
    let request: PendingPairRequest
    @State private var code = ""

    var body: some View {
        MacCard {
            VStack(alignment: .leading, spacing: 8) {
                Label("Pair \(request.name)", systemImage: "iphone.radiowaves.left.and.right")
                    .font(.headline).foregroundStyle(.primary)
                Text("\(request.address) · \(ctrl.phoneAccess). Enter the eight characters shown on this phone.")
                    .font(.callout).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    TextField("Code from phone", text: $code)
                        .gmField().disableAutocorrection(true)
                        .accessibilityLabel("Code shown on \(request.name)")
                    Button("Deny") { ctrl.decidePairing(request, allow: false) }.buttonStyle(.gm)
                    Button("Allow") {
                        ctrl.decidePairing(request, allow: true, code: code)
                        code = ""
                    }.buttonStyle(.gm(.primary)).disabled(PendingPairRequest.code(code) == nil)
                }.disabled(ctrl.approvingPhones.contains(request.id))
                if let error = ctrl.approvalErrors[request.id] {
                    Text(error).font(.callout).foregroundStyle(MacTheme.amber).fixedSize(horizontal: false, vertical: true)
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
        if ctrl.useMockTarget { return "Simulation is selected. Turn off the pretend machine under Advanced to reconnect to your Gym Monster." }
        switch currentStep {
        case 1: return "Open the settings on your Gym Monster."
        case 2: return "Pair this Mac with your Gym Monster."
        case 3:
            if !ctrl.helperInstalled { return "Install the helper on your Gym Monster." }
            if ctrl.helperIsOld { return "Update the helper once more. After this, OpenGM updates it by itself." }
            if ctrl.helperParts.isEmpty { return ctrl.machineState.reachable ? "Checking your Gym Monster." : "Waiting for your Gym Monster. Check that it is on and on your Wi-Fi." }
            if controlOn, ctrl.helperParts["touch"] != true { return ctrl.careFailed ? ctrl.careStatus : "Starting touch control. Nothing to do here." }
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
                        Button("Stop") { ctrl.stopScan() }.buttonStyle(.gm)
                    }
                } else {
                    HStack(spacing: 10) {
                        Button("Scan every language") { ctrl.startScan(onlyCurrent: false) }.buttonStyle(.gm(.primary))
                        if !s.problems.isEmpty { Button("Scan the missing ones") { ctrl.startScan(onlyCurrent: false, onlyMissing: true) }.buttonStyle(.gm) }
                        Button("Scan my language only") { ctrl.startScan(onlyCurrent: true) }.buttonStyle(.gm)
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
        Page {
            VStack(alignment: .leading, spacing: 6) {
                Text(nextAction).gmHeading(20).fixedSize(horizontal: false, vertical: true)
                Text((currentStep.map { "You are on step \($0) of 5. " } ?? "") + "\(ctrl.machineState.reachable ? "Voice Remote and GM Hub both use this connection." : "Your Gym Monster and this Mac need to be on the same Wi-Fi.")")
                    .foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
                if ctrl.phoneReady { phoneLine }
                HStack(spacing: 5) {
                    ForEach(1...5, id: \.self) { n in
                        RoundedRectangle(cornerRadius: 3).fill(isDone(n) ? MacTheme.green : n == currentStep ? palette.accent.opacity(0.5) : palette.cardSurfaceAlt).frame(height: 8)
                    }
                }.padding(.top, 8).accessibilityHidden(true)
            }

            PairRequests(ctrl: ctrl)

            MacCard(title: "Gym Monster Wi-Fi") {
                Toggle("Use encrypted Wi-Fi", isOn: Binding(
                    get: { ctrl.helperEncrypted }, set: { ctrl.setHelperEncrypted($0) }
                )).toggleStyle(.switch).disabled(ctrl.isBusyADB)
                Text(ctrl.helperEncrypted
                     ? "Encrypted Wi-Fi verifies the helper before sending commands. Use the address and port shown by the helper. If verification fails, the connection stops."
                     : "Original Wi-Fi works with Helper 1.3.9. Your pairing code, commands and workout data travel unencrypted. Use only private Wi-Fi you trust.")
                    .font(.callout).foregroundStyle(ctrl.helperEncrypted ? MacTheme.muted : MacTheme.amber)
                    .fixedSize(horizontal: false, vertical: true)
                if ctrl.setupFailed { statusLine }
            }

            HStack(alignment: .top, spacing: 20) {
                FieldBlock(label: "Which one do you have?") {
                    GMSegment(selection: $ctrl.gymModel, options: [("gm1", "Gym Monster 1"), ("gm2", "Gym Monster 2 / 2S")])
                }
                .frame(maxWidth: 400)

                if ctrl.gymModel == "gm1" {
                    FieldBlock(label: "Speediance version") {
                        GMSegment(selection: $ctrl.firmwareTrack, options: [("3.16", "3.16 (31600)"), ("3.17", "3.17 or newer")])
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
                if !isDone(1) { Button("Done, next step") { settingsOpened = true }.buttonStyle(.gm(.primary)) }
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
                        .gmField().font(.title2.monospacedDigit()).frame(width: 170)
                        .onSubmit { ctrl.pairAndConnect() }
                    Button("Pair") { ctrl.pairAndConnect() }
                        .buttonStyle(.gm(.primary)).controlSize(.large).disabled(ctrl.isBusyADB)
                    if ctrl.connectedDevice.isEmpty && ctrl.pairingScreens.isEmpty && !ctrl.debuggableDevices.isEmpty {
                        Button("Already paired? Connect") { ctrl.connectAgain() }.buttonStyle(.gm).controlSize(.large).disabled(ctrl.isBusyADB)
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
                            FieldBlock(label: "Gym Monster address") { TextField("192.168.1.50", text: $ctrl.helperHost).gmField() }
                            FieldBlock(label: "Pairing port (in the code box)") { TextField("37123", text: $ctrl.pairPort).gmField() }
                            FieldBlock(label: "Connection port (on the page behind it)") { TextField("41234", text: $ctrl.connectPort).gmField() }
                        }
                        FieldBlock(label: "Helper pairing code (made for you)") {
                            HStack(spacing: 8) {
                                SecureField("made automatically", text: $ctrl.helperToken).gmField()
                                Button("Use code") { ctrl.useHelperCode() }.buttonStyle(.gm).disabled(ctrl.isBusyADB)
                                Button("Make a new one") {
                                    ctrl.helperToken = ctrl.generateToken()
                                }.buttonStyle(.gm)
                            }
                        }
                        HStack(spacing: 10) {
                            Button("Search again") { ctrl.startLooking() }.buttonStyle(.gm)
                            Button("Connect") { ctrl.connectAgain() }.buttonStyle(.gm).disabled(ctrl.isBusyADB)
                            Button("Open the Gym Monster's quick panel") { ctrl.openQuickPanel() }.buttonStyle(.gm)
                            Button("Show what the helper sees") { ctrl.dumpUiTree() }.buttonStyle(.gm)
                            Spacer()
                        }
                        Toggle("Use the pretend Gym Monster (for trying the app without a machine)", isOn: Binding(
                            get: { ctrl.useMockTarget },
                            set: { if $0 { ctrl.startMockServer() } else { ctrl.stopMockServer(); ctrl.useMockTarget = false } })).toggleStyle(.switch)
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
                                .buttonStyle(.gm(.primary)).controlSize(.large).disabled(ctrl.isBusyADB || ctrl.connectedDevice.isEmpty)
                            if ctrl.isBusyADB { ProgressView().controlSize(.small) }
                            if ctrl.adbStatus != "Ready" { statusLine }
                        }.padding(.leading, 30)
                    }
                } else if ctrl.helperInstalled {
                    let on = ctrl.helperParts
                    VStack(alignment: .leading, spacing: 8) {
                        stepRow("1", "In Open GM Helper on the Gym Monster, tap **1. Turn on screen control**.", done: controlOn)
                        stepRow("2", "Tap **2. Allow Bluetooth and audio**.", done: on["bluetooth"] == true)
                        stepRow("3", on["touch"] == true ? "Touch control is on." : ctrl.careFailed ? ctrl.careStatus : "Starting touch control. Nothing to do here.", done: on["touch"] == true)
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
                            .buttonStyle(.gm(.primary)).controlSize(.large)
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
                if !ctrl.backInSpeediance { Button("I'm back in Speediance") { ctrl.backInSpeediance = true }.buttonStyle(.gm(.primary)) }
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
                    stepRow("3", "Find your phone at the top of this page. Type the eight characters it shows and press **Allow**.")
                }
            }

            if !ctrl.uiTreeDump.isEmpty {
                MacCard(title: "What the helper sees") {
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

            Text("If you need them").gmHeading().padding(.top, 10)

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
        .onAppear { ctrl.startLooking(); openSection = currentStep }
        .onChange(of: currentStep) { withAnimation(.easeInOut(duration: 0.25)) { openSection = currentStep } }
        .onDisappear { ctrl.stopLooking() }
    }

    private func phoneRow(_ name: String, store: String, storeName: String, note: String, show: Bool, install: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(name).font(.callout.weight(.semibold)).foregroundStyle(.primary).frame(width: 110, alignment: .leading)
            if let url = URL(string: store), !store.isEmpty {
                Button("Get it on the \(storeName)") { NSWorkspace.shared.open(url) }.buttonStyle(.gm(.primary))
            }
            if show { Button("Install from this Mac", action: install).buttonStyle(.gm).disabled(ctrl.isBusyADB).help(note) }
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
                .buttonStyle(.gm)
                .controlSize(.small)
                if let primaryURL {
                    Button("Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(primaryURL, forType: .string)
                    }
                    .buttonStyle(.gm)
                    .controlSize(.small)
                }
                if let primaryLabel, let primaryURL {
                    Button(primaryLabel) { ctrl.openInBrowser(primaryURL) }
                        .buttonStyle(.gm(.primary))
                        .controlSize(.small)
                }
                if let altLabel, let altURL {
                    Button(altLabel) { ctrl.openInBrowser(altURL) }
                        .buttonStyle(.gm)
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
                .foregroundStyle(done || highlight != .primary ? MacTheme.ink : Color.primary)
                .frame(width: 20, height: 20)
                .background(done ? MacTheme.green : highlight == .primary ? palette.cardSurfaceAlt : highlight, in: RoundedRectangle(cornerRadius: 5))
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

    private func send(_ action: String, _ params: [String: Any] = [:]) { ctrl.sendCommand(action, params: params) }

    private func choice(_ label: String, _ on: Bool, _ action: String, _ params: [String: Any] = [:]) -> some View {
        Button(label) { send(action, params) }.buttonStyle(.gm(on && ctrl.machineState.reachable ? .primary : .plain)).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func controlRow<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.callout).foregroundStyle(MacTheme.muted).frame(width: 100, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    var body: some View {
        let s = ctrl.machineState
        Page {
            if ctrl.debugRecording {
                MacCard {
                    HStack(spacing: 10) {
                        Label("Recording", systemImage: "record.circle").font(.callout.weight(.semibold)).foregroundStyle(MacTheme.red)
                        TextField("What did you say?", text: $ctrl.debugMarkerNote).gmField()
                        Button("Mark a missed command") { ctrl.dropDebugMarker() }.buttonStyle(.gm(.danger))
                        Button("Stop and export") { ctrl.toggleFieldDebug() }.buttonStyle(.gm)
                    }
                }
            }

            MachineReadout(state: s) {
                Button("−5") { send("remove_weight", ["delta": 5, "unit": s.unit]) }.buttonStyle(.gm).accessibilityLabel("Remove 5")
                if s.reachable && s.weightKnown && !s.weightOn {
                    Button("Turn on") { send("turn_on") }.buttonStyle(.gm(.on)).disabled(!s.isMock && !s.controllerReady)
                }
                Button("Turn off") { send("turn_off") }.buttonStyle(.gm(.danger))
                Button("+5") { send("add_weight", ["delta": 5, "unit": s.unit]) }.buttonStyle(.gm).accessibilityLabel("Add 5")
                Button { Task { await ctrl.refreshMachineState() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.gm).help("Read the Gym Monster again").accessibilityLabel("Read the Gym Monster again")
            }

            if s.reachable, s.controllerReady, !s.touchReady, !s.isMock {
                MacCard(title: "Touch control is off") {
                    Text((ctrl.careFailed ? ctrl.careStatus : "It stops when the Gym Monster restarts. OpenGM is starting it again.") + " Until then, only turning the weight on or off can work.")
                        .font(.callout.weight(.medium)).foregroundStyle(MacTheme.amber).fixedSize(horizontal: false, vertical: true)
                    Button("Open Wi-Fi Pairing") { ctrl.selectedTab = "pairing" }.buttonStyle(.gm)
                }
            }

            MacCard(title: "Say or type a command") {
                Text(ctrl.useMockTarget ? "Practice mode. Commands go only to the pretend Gym Monster." : "Commands can change real resistance. Keep the machine’s own off control within reach.")
                    .font(.callout.weight(.medium)).foregroundStyle(ctrl.useMockTarget ? MacTheme.muted : MacTheme.amber)
                Button {
                    ctrl.selectedTab = "pairing"
                } label: {
                    Label(ctrl.helperEncrypted ? "Encrypted Wi-Fi" : "Original Wi-Fi · unencrypted",
                          systemImage: ctrl.helperEncrypted ? "lock.shield" : "lock.open")
                }.buttonStyle(.plain).font(.caption).foregroundStyle(ctrl.helperEncrypted ? MacTheme.muted : MacTheme.amber)
                    .help("Change how Open GM connects to the Gym Monster.")
                HStack(spacing: 10) {
                    TextField("Fred, change 5 to 10 pounds and then turn on", text: $ctrl.commandInput)
                        .gmField().onSubmit { ctrl.parseAndSendUtterance(ctrl.commandInput) }
                    Button("Run") { ctrl.parseAndSendUtterance(ctrl.commandInput) }.buttonStyle(.gm(.primary))
                    Button { ctrl.toggleMicListening() } label: { Label(ctrl.isListeningMic ? "Stop listening" : "Listen", systemImage: ctrl.isListeningMic ? "stop.fill" : "mic.fill") }
                        .buttonStyle(.gm(ctrl.isListeningMic ? .danger : .plain))
                }
                if ctrl.isListeningMic {
                    LoadStack(fraction: Double(ctrl.micLevel), color: palette.accent, plates: 60, height: 14).accessibilityLabel("Microphone level")
                }
                if !ctrl.lastVoiceResult.isEmpty { Text(ctrl.lastVoiceResult).font(.callout).foregroundStyle(ctrl.commandWarning ? MacTheme.amber : MacTheme.green).textSelection(.enabled) }

                HStack(alignment: .bottom, spacing: 14) {
                    FieldBlock(label: "Workout") {
                        GMSegment(selection: $ctrl.voiceMode, options: [("free_lift", "Free Lift"), ("guided", "Guided"), ("pilates", "Pilates"), ("rowing", "Rowing")])
                    }.frame(maxWidth: 360)
                    FieldBlock(label: "Microphone") {
                        HStack(spacing: 8) {
                            Menu {
                                Picker("Microphone", selection: $ctrl.selectedInputDeviceID) {
                                    Text("Mac's choice").tag(UInt32(0))
                                    ForEach(ctrl.availableInputDevices) { dev in Text(dev.name).tag(dev.id) }
                                }.pickerStyle(.inline).labelsHidden()
                            } label: {
                                Text("\(ctrl.availableInputDevices.first { $0.id == ctrl.selectedInputDeviceID }?.name ?? "Mac's choice")  \(Image(systemName: "chevron.up.chevron.down"))")
                            }.menuStyle(.button).buttonStyle(.gm).menuIndicator(.hidden).fixedSize()
                            Button { ctrl.refreshInputDevices() } label: { Image(systemName: "arrow.clockwise") }
                                .buttonStyle(.gm).help("Look for microphones again").accessibilityLabel("Look for microphones again")
                        }
                    }
                }
                HStack(alignment: .bottom, spacing: 14) {
                    FieldBlock(label: "Wake word") { TextField("fred", text: $ctrl.wakeWord).gmField() }.frame(maxWidth: 173)
                    FieldBlock(label: "Word for a band") { TextField("band", text: $ctrl.bandKeyword).gmField() }.frame(maxWidth: 173)
                    SwitchRow("Only listen after the wake word", isOn: $ctrl.wakeWordEnabled).frame(maxWidth: 280).padding(.bottom, 6)
                }
            }

            MacCard(title: "Controls") {
                controlRow("Accessory") {
                    choice("Barbell", s.implement == "barbell", "set_barbell")
                    choice("Dumbbell", s.implement == "dumbbell", "set_dumbbell")
                }
                controlRow("Resistance") {
                    ForEach(["standard", "chain", "eccentric"], id: \.self) { m in choice(m.capitalized, s.resistanceMode == m, "set_mode", ["mode": m]) }
                }
                controlRow("Rowing level") {
                    Button("−1") { send("remove_levels", ["delta": 1]) }.buttonStyle(.gm).accessibilityLabel("Rowing level down")
                    Button("+1") { send("add_levels", ["delta": 1]) }.buttonStyle(.gm).accessibilityLabel("Rowing level up")
                }
                controlRow("Add a band") {
                    ForEach(bands, id: \.0) { name, color in
                        Button { send("add_band", ["bands": [name]]) } label: {
                            HStack(spacing: 6) { Circle().fill(color).frame(width: 9, height: 9); Text(name.capitalized) }
                        }.buttonStyle(.gm)
                    }
                    Button("Remove all") { send("remove_all_bands") }.buttonStyle(.gm)
                }
            }

            HStack(alignment: .top, spacing: 16) {
                MacCard(title: "On the Gym Monster's screen") {
                    VStack(spacing: 10) {
                        SwitchRow("Stats bar", isOn: $ctrl.overlayStatsBar)
                        SwitchRow("Exercise card", isOn: $ctrl.overlayExerciseCard)
                        SwitchRow("Progress panel", isOn: $ctrl.overlayProgressPanel)
                        SwitchRow("Your exercise notes", isOn: $ctrl.overlayCustomNote)
                    }
                    Button("Send to Gym Monster") { Task { await ctrl.pushOverlays() } }.buttonStyle(.gm(.primary))
                }
                MacCard(title: "Extra weight for chain and eccentric") {
                    SwitchRow("Set it automatically", isOn: $ctrl.aewEnabled)
                    HStack(spacing: 12) {
                        Text("\(Int(ctrl.aewTargetPct))% of the weight").font(.callout.monospacedDigit()).frame(width: 130, alignment: .leading)
                        Slider(value: $ctrl.aewTargetPct, in: 0...100, step: 5).labelsHidden()
                    }
                    HStack(spacing: 10) {
                        FieldBlock(label: "Barbell min") { TextField("", value: $ctrl.aewBarbellMin, format: .number).gmField() }
                        FieldBlock(label: "Barbell max") { TextField("", value: $ctrl.aewBarbellMax, format: .number).gmField() }
                        FieldBlock(label: "Other min") { TextField("", value: $ctrl.aewNonBarbellMin, format: .number).gmField() }
                        FieldBlock(label: "Other max") { TextField("", value: $ctrl.aewNonBarbellMax, format: .number).gmField() }
                    }
                    Button("Send to Gym Monster") { Task { await ctrl.pushAutoExtraWeight() } }.buttonStyle(.gm(.primary))
                }
            }

            MacCard(title: "Testing") {
                HStack(spacing: 12) {
                    Text("Field Debug saves command transcripts and your notes to a local zip when you export. Review it before sharing.")
                        .font(.callout).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Spacer()
                    if !ctrl.debugRecording { Button("Start Field Debug") { ctrl.toggleFieldDebug() }.buttonStyle(.gm) }
                }
                if !ctrl.debugExportMessage.isEmpty { Text(ctrl.debugExportMessage).font(.callout).foregroundStyle(MacTheme.amber).textSelection(.enabled) }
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
            HStack(spacing: 8) {
                GMSegment(selection: $logTab, options: [("app", "App"), ("adb", "Installs"), ("web", "Web Manager"), ("mock", "Pretend machine")]).frame(maxWidth: 520)
                Spacer()
                Button(ctrl.hasProject ? "Open project folder" : "Open data folder") { ctrl.openMainFolder() }.buttonStyle(.gm)
                Button("Copy log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(activeLog, forType: .string)
                }.buttonStyle(.gm(.primary)).disabled(activeLog.isEmpty)
            }
            ScrollView {
                Text(activeLog.isEmpty ? "Nothing here yet." : activeLog)
                    .font(.system(.callout, design: .monospaced)).lineSpacing(3)
                    .foregroundStyle(palette.consoleText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(16)
            }
            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.cardBorder.opacity(0.7), lineWidth: 1))
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
