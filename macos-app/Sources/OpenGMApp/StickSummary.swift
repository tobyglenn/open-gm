import SwiftUI

/// Where the Stick is plugged in and how it is doing, for the top bar and the Overview.
struct StickSummary: Equatable {
    enum Place { case none, mac, machine }
    struct Update: Equatable { let from: String, to: String }

    let place: Place
    let isSetUp: Bool
    let state: String
    let battery: StickBattery?
    let running: String?
    let latest: String?

    init(flow: StickFlow, reading: StickReading?, paused: Bool, latest: String?, remembered: String? = nil) {
        self.latest = latest
        let last = remembered.flatMap { $0.isEmpty ? nil : $0 }
        if flow.onMac {
            place = .mac
            isSetUp = ![.power, .install, .installing].contains(flow.step)
            battery = flow.battery
            running = flow.versions.running
            state = switch flow.step {
            case .installing: "Updating. Keep it plugged in."
            case .restarting, .reset: "Restarting after an update"
            case .speaking: "Practicing voice commands"
            case .power, .install: "Needs the Open GM software"
            default: "Ready to test. Nothing you say here moves the Gym Monster."
            }
        } else if let reading {
            place = .machine
            isSetUp = true
            battery = reading.battery
            running = reading.software ?? last
            state = reading.standby ? "Asleep with the Gym Monster" : paused ? "Microphone paused" :
                reading.mic ? "Listening for commands" : "Starting its microphone"
        } else {
            place = .none
            battery = nil
            isSetUp = remembered != nil
            running = last
            state = isSetUp ? "Plug it into the Gym Monster to train, or into this Mac to test or charge it. If its screen stays dark, press Power once." :
                "A small microphone that plugs into the Gym Monster for hands-free commands. Connect it to this Mac to set it up."
        }
    }

    @MainActor init(setup: StickS3Setup, ctrl: AppController) {
        self.init(flow: setup.flow, reading: ctrl.machineState.reachable ? ctrl.machineState.stick : nil,
                  paused: ctrl.stickPaused, latest: setup.latest, remembered: setup.remembered)
    }

    static func number(_ text: String) -> (Int, Int)? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let major = Int(parts[0]), let minor = Int(parts[1]), major >= 0, minor >= 0 else { return nil }
        return (major, minor)
    }

    /// Only offered when the Stick has said what it runs and this app has something newer.
    var update: Update? {
        guard let running, let latest, let new = Self.number(latest) else { return nil }
        if let old = Self.number(running), old >= new { return nil }
        return Update(from: running, to: latest)
    }

    var headline: String {
        !isSetUp ? (place == .none ? "Optional hands-free control" : "Setup isn’t finished") :
            place == .none ? "Your Stick is already set up" : "Your Stick is set up and connected"
    }

    var placeText: String {
        switch place {
        case .none: "Not connected"
        case .mac: "Plugged into this Mac"
        case .machine: "Plugged into the Gym Monster"
        }
    }

    var barText: String {
        if update != nil { return "Stick update available" }
        return (place == .mac ? "Stick on this Mac" : "Stick on Gym Monster") + (battery.map { " · \($0.percent)%" } ?? "")
    }

    /// Rewrite with every Stick release.
    static let whatsNew = "The battery lasts longer: the Stick runs slower, dims its screen on battery and switches off after two hours without power while the Gym Monster sleeps."
}

struct StickCard: View {
    @ObservedObject var ctrl: AppController
    @ObservedObject var setup = StickS3Setup.shared

    var body: some View {
        StickCardContent(summary: StickSummary(setup: setup, ctrl: ctrl),
                         reading: ctrl.machineState.reachable ? ctrl.machineState.stick : nil,
                         paused: ctrl.stickPaused, busy: setup.busy,
                         open: { ctrl.openStick($0) }, pause: { ctrl.pauseStick(!ctrl.stickPaused) })
    }
}

struct StickCardContent: View {
    let summary: StickSummary
    let reading: StickReading?
    let paused: Bool
    let busy: Bool
    let open: (StickS3Setup.Request?) -> Void
    let pause: () -> Void

    var body: some View {
        MacCard(outlined: summary.update != nil) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text("M5 Stick").gmHeading()
                        if summary.isSetUp { StatusPill(label: "Set up", color: MacTheme.green) }
                        StatusPill(label: summary.placeText, color: summary.place == .none ? MacTheme.muted : MacTheme.green)
                    }
                    Text(summary.headline).font(.system(size: 14, weight: .semibold))
                    Text(summary.state)
                }
                Spacer(minLength: 16)
                buttons
            }
            if summary.isSetUp { details }
            if let new = summary.update { offer(new) }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if summary.isSetUp {
                if summary.place == .none { Button("Not connecting?") { open(nil) }.buttonStyle(.gm) }
                Button("Voice commands") { open(.commands) }.buttonStyle(.gm)
                if summary.place == .mac {
                    Button("Test your voice") { open(.practice) }.buttonStyle(.gm(summary.update == nil ? .primary : .plain)).disabled(busy)
                } else if reading?.mic == true {
                    Button(paused ? "Use Stick microphone" : "Pause microphone", action: pause).buttonStyle(.gm)
                }
            } else {
                Button(summary.place == .none ? "Set up Stick" : "Continue setup") { open(nil) }.buttonStyle(.gm(.primary))
            }
        }.fixedSize()
    }

    @ViewBuilder private var details: some View {
        if let battery = summary.battery { StickBatteryLabel(battery: battery) }
        if let running = summary.running {
            Text("Stick software \(running)" + (summary.place == .none ? " when last connected" :
                summary.update == nil && summary.latest != nil ? ", up to date" : "")).monospacedDigit()
        }
        if summary.place == .machine, let reading {
            if let heard = reading.heard { Text("Last heard: “\(heard)”") }
            if let peak = reading.peak {
                ProgressView(value: Double(peak) / 32768) { Text("Microphone level") }.frame(maxWidth: 360)
            }
            if reading.powered == false {
                Text("The Gym Monster’s port isn’t giving the Stick any power, so it runs on its battery. Charge it from this Mac or a USB-C charger.")
            }
            if reading.reconnects > 0 {
                Text("Reconnected by itself \(reading.reconnects) time\(reading.reconnects == 1 ? "" : "s").").monospacedDigit()
            }
            Text("Commands you say now go to the Gym Monster. To test without moving weight, plug the Stick into this Mac.")
                .foregroundStyle(MacTheme.muted)
        }
    }

    @ViewBuilder private func offer(_ new: StickSummary.Update) -> some View {
        Divider()
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Stick software \(new.to) is available").font(.system(size: 14, weight: .semibold))
                Text("Your Stick has \(new.from). \(StickSummary.whatsNew)")
                if summary.place == .machine {
                    Text("To update, unplug it from the Gym Monster and plug it into this Mac.")
                } else if summary.place == .none {
                    Text("To update, plug it into this Mac.")
                }
            }
            Spacer(minLength: 16)
            if summary.place == .mac {
                Button("Update to \(new.to)") { open(.update) }.buttonStyle(.gm(.primary)).disabled(busy)
            }
        }
    }
}
