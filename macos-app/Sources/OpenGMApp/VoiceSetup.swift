import SwiftUI

/// Ways to talk to the Gym Monster. The Mac and the phone apps need nothing extra.
struct VoiceWays: View {
    @ObservedObject var ctrl: AppController
    @ObservedObject var stick = StickS3Setup.shared
    let setUpPhone: () -> Void

    var body: some View {
        VoiceWaysContent(live: ctrl.machineState.reachable, mic: ctrl.micName, phone: ctrl.phoneReady,
                         stick: StickSummary(setup: stick, ctrl: ctrl).isSetUp,
                         openRemote: { ctrl.selectedTab = "voice" }, setUpPhone: setUpPhone, setUpStick: { ctrl.openStick() })
    }
}

struct VoiceWaysContent: View {
    let live: Bool
    let mic: String
    let phone: Bool
    let stick: Bool
    let openRemote: () -> Void
    let setUpPhone: () -> Void
    let setUpStick: () -> Void

    var body: some View {
        Text(live ? "Connected to your Gym Monster over Wi-Fi." : "These work as soon as your Gym Monster is connected over Wi-Fi.")
            .font(.callout).foregroundStyle(live ? MacTheme.green : MacTheme.muted)
        row("desktopcomputer", "This Mac", "Built in", "Listens with \(mic). Press Listen in Voice Remote to start.") {
            Button("Open Voice Remote", action: openRemote).buttonStyle(.gm)
        }
        row("iphone", "iPhone and Android apps", phone ? "Ready" : "Built in",
            phone ? "Your phone is paired. It uses its own microphone, or one you connect to it." :
                "Pair your phone once. It then uses its own microphone, or one you connect to it.") {
            if !phone { Button("Set up your phone", action: setUpPhone).buttonStyle(.gm) }
        }
        if !stick {
            row("waveform", "M5 Stick", "Optional", "A small microphone that plugs into the Gym Monster.") {
                Button("Set up Stick", action: setUpStick).buttonStyle(.gm)
            }
        }
    }

    private func row<A: View>(_ icon: String, _ title: String, _ badge: String, _ detail: String, @ViewBuilder _ action: () -> A) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).frame(width: 24).foregroundStyle(MacTheme.muted)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    StatusPill(label: badge, color: badge == "Optional" ? MacTheme.blue : MacTheme.green)
                }
                Text(detail).font(.callout).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            action().fixedSize()
        }
    }
}

struct MicOptions: View {
    @ObservedObject var ctrl: AppController

    var body: some View {
        Picker("Microphone", selection: Binding(get: { ctrl.micChoice.chosen }, set: { uid in
            ctrl.chooseMic(ctrl.availableInputDevices.first { $0.uid == uid })
        })) {
            Text("Automatic").tag(String?.none)
            ForEach(ctrl.availableInputDevices) { Text($0.name).tag(Optional($0.uid)) }
            if let name = ctrl.micChoice.missingChoice(ctrl.availableInputDevices) {
                Text("\(name) (not connected)").tag(ctrl.micChoice.chosen)
            }
        }
    }
}

struct MicPicker: View {
    @ObservedObject var ctrl: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("This Mac is using \(ctrl.micName)").font(.system(size: 14, weight: .semibold))
            Text("Automatic switches to a new microphone when you connect it, and back when you unplug it. Or pick the one you always want.")
                .font(.callout).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
            MicOptions(ctrl: ctrl).pickerStyle(.radioGroup).labelsHidden()
        }
    }
}

struct KeyboardHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Any USB keyboard works. Use its cable or USB receiver, because the login screen can’t pair a Bluetooth keyboard. You only need it to open Android’s settings on the login screen.")
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow { Text("Windows keyboard"); Text("Windows + N").fontWeight(.semibold) }
                GridRow { Text("Apple keyboard"); Text("Command + N").fontWeight(.semibold) }
            }
        }.font(.callout)
    }
}
