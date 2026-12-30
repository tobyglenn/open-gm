import SwiftUI

/// What the helper says about Auto Skip Rest. Nil when the helper is too old to have it.
struct SkipRest: Equatable {
    var enabled = false
    var skipped = 0
    var stuck = false
    /// Buttons on a rest screen whose "End rest" the helper does not know.
    var unknown: [String] = []

    init(enabled: Bool = false, skipped: Int = 0, stuck: Bool = false, unknown: [String] = []) {
        self.enabled = enabled; self.skipped = skipped; self.stuck = stuck; self.unknown = unknown
    }

    init?(_ json: Any?) {
        guard let o = json as? [String: Any], let on = o["enabled"] as? Bool else { return nil }
        self.init(enabled: on, skipped: o["skipped"] as? Int ?? 0, stuck: o["stuck"] as? Bool ?? false, unknown: o["unknown_buttons"] as? [String] ?? [])
    }

    var warning: String? {
        guard enabled else { return nil }
        if !unknown.isEmpty {
            return "OpenGM saw a rest screen but not its End rest button. It saw: \(unknown.joined(separator: ", ")). During a rest, open Mirror in the phone app, choose **Teach a control**, then **End rest**, and tap the button."
        }
        return stuck ? "OpenGM pressed End rest twice, but the rest didn’t end. Press it on the Gym Monster." : nil
    }

    var status: String {
        !enabled ? "When the rest screen comes up, OpenGM presses End rest and your workout moves on." :
            skipped == 0 ? "On. The next rest ends about a second after it starts, so be ready for your next set." :
            "On. \(skipped) \(skipped == 1 ? "rest" : "rests") skipped. Be ready: your next set comes right away."
    }
}

struct SkipRestCard: View {
    @ObservedObject var ctrl: AppController

    var body: some View {
        if ctrl.machineState.reachable {
            SkipRestContent(rest: ctrl.machineState.skipRest) { on in Task { await ctrl.setSkipRest(on) } }
        }
    }
}

struct SkipRestContent: View {
    let rest: SkipRest?
    let set: (Bool) -> Void

    var body: some View {
        MacCard {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Auto Skip Rest").gmHeading()
                    Text(rest?.status ?? "Available once the helper on your Gym Monster updates. That happens by itself while the weight is off.")
                        .font(.callout).foregroundStyle(MacTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                Toggle("Auto Skip Rest", isOn: Binding(get: { rest?.enabled ?? false }, set: set))
                    .toggleStyle(.switch).labelsHidden().disabled(rest == nil)
            }
            if let warning = rest?.warning {
                Text(.init(warning)).font(.callout.weight(.medium)).foregroundStyle(MacTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
