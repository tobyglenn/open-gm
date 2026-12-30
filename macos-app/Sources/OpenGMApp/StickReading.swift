import SwiftUI

/// The Stick's own estimate. Green, yellow or red never stands alone: the number is always shown.
struct StickBattery: Equatable {
    enum Level { case good, low, empty }
    let percent: Int
    let charging: Bool

    init?(percent: Int?, charging: Bool?) {
        guard let percent, (0...100).contains(percent) else { return nil }
        self.percent = percent
        self.charging = charging == true
    }

    // Same limits as the Stick's display.
    var level: Level { percent > 40 ? .good : percent > 15 ? .low : .empty }
    var text: String { "Stick battery about \(percent)%" + (charging ? ", charging" : "") }
    var symbol: String {
        if charging { return "battery.100percent.bolt" }
        return percent > 87 ? "battery.100percent" : percent > 62 ? "battery.75percent" :
            percent > 40 ? "battery.50percent" : percent > 15 ? "battery.25percent" : "battery.0percent"
    }
    var advice: String? {
        level == .empty && !charging ? "Charge the Stick with a USB-C cable before your next workout." : nil
    }
}

struct StickBatteryLabel: View {
    let battery: StickBattery

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(battery.text).monospacedDigit()
            } icon: {
                Image(systemName: battery.symbol)
                    .foregroundStyle(battery.level == .good ? MacTheme.green :
                                     battery.level == .low ? MacTheme.amber : MacTheme.red)
            }
            if let advice = battery.advice { Text(advice) }
        }.accessibilityElement(children: .combine)
    }
}

/// Short-lived observations from the paired Helper. Never feed these back
/// into the Mac voice parser, even when the Stick recognizes a command.
struct StickReading: Equatable {
    let standby: Bool
    let mic: Bool
    let peak: Int?
    let loaded: Int?
    let total: Int?
    let cycles: Int?
    let heard: String?
    let battery: StickBattery?
    let software: String?
    let reconnects: Int
    /// False when the port the Stick is on carries data but gives no power. Nil when an older Stick or Helper doesn't say.
    let powered: Bool?

    init?(_ value: Any?) {
        guard let data = value as? [String: Any], data["connected"] as? Bool == true else { return nil }
        func number(_ key: String, _ range: ClosedRange<Int>) -> Int? {
            guard let n = data[key] as? Int, range.contains(n) else { return nil }
            return n
        }
        let cell = data["battery"] as? [String: Any]
        battery = StickBattery(percent: cell?["percent"] as? Int, charging: cell?["charging"] as? Bool)
        // Before 1.2 the Stick sent no number. 1.1 was the first to report its USB history.
        // An older Helper has no "software" at all, so it says nothing about the Stick.
        let link = data["link"] as? [String: Any]
        software = data["software"] as? String ?? (data["software"] == nil ? nil :
            link != nil ? "1.1" : data["peak"] is Int ? "1.0 or earlier" : nil)
        reconnects = max(0, link?["reconnects"] as? Int ?? 0)
        powered = number("supply_mv", 0...30000).map { $0 > 4000 }
        standby = data["standby"] as? Bool == true
        mic = !standby && data["mic"] as? Bool == true
        peak = standby ? nil : number("peak", 0...32768)
        total = number("total", 1...400)
        loaded = number("registered", 0...(total ?? 0))
        cycles = number("cycles", 0...Int.max)
        if !standby, let phrase = data["heard"] as? String, (1...48).contains(phrase.count),
           number("age_ms", 0...11999) != nil {
            heard = phrase
        } else { heard = nil }
    }
}

struct StickStatus: View {
    let reading: StickReading
    @ObservedObject var ctrl: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("StickS3 connected over USB", systemImage: "cable.connector")
                .font(.headline)
            if let battery = reading.battery { StickBatteryLabel(battery: battery) }
            if reading.standby {
                Label("Gym Monster in standby", systemImage: "moon.fill")
                Text(ctrl.stickPaused ? "You paused the microphone. It will stay paused when the machine wakes." :
                     "Voice control is paused. Wake the Gym Monster to reconnect automatically.")
            } else if reading.mic {
                Text(ctrl.stickStatus.isEmpty ? "Connecting to the Mac…" : ctrl.stickStatus)
                if !ctrl.machineState.weightKnown {
                    Text("USB is connected. Open a Speediance workout to see resistance status.").foregroundStyle(.secondary)
                }
                if let peak = reading.peak {
                    ProgressView(value: Double(peak) / 32768).accessibilityLabel("Stick microphone level")
                }
                Text("The Stick sends audio over USB to the Helper and encrypted Wi-Fi to this Mac. Keep Open GM running. Nearby voices can change resistance.")
                    .foregroundStyle(.secondary)
                Button(ctrl.stickPaused ? "Use Stick microphone" : "Pause Stick microphone") {
                    ctrl.pauseStick(!ctrl.stickPaused)
                }.buttonStyle(.gm)
            } else if let peak = reading.peak, let loaded = reading.loaded, let total = reading.total {
                ProgressView(value: Double(peak) / 32768) {
                    Text("Stick microphone · \(loaded) of \(total) phrases loaded")
                }.accessibilityValue(Text("\(peak * 100 / 32768) percent full scale"))
                if peak >= 32750 {
                    Text("Microphone may be clipping. Move a little farther away.").foregroundStyle(MacTheme.amber)
                }
            } else {
                Text("Waiting for microphone readings. Check the Stick display if this continues.")
            }
            if let heard = reading.heard {
                Text("Stick heard “\(heard)”. This is a recognition result. Check resistance on the machine before lifting.")
                    .fontWeight(.medium)
            }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}
