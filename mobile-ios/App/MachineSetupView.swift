import SwiftUI

/// The steps for setting up a Gym Monster from this phone, the same as in the Android and Mac apps.
struct MachineSetupSheet: View {
    @ObservedObject var remote: Remote
    @StateObject private var setup: MachineSetup
    @State private var askScan: Bool?
    @FocusState private var typing: Bool
    private let titles = ["Open the machine's settings", "Pair with its code", "Install the helper", "Finish on the machine", "Look after it"]

    init(remote: Remote) {
        self.remote = remote
        _setup = StateObject(wrappedValue: MachineSetup(remote: remote))
    }
    private var finder: MachineFinder { setup.finder }

    var body: some View {
        Form {
            Section {
                Text("Do this once, standing at the machine. Keep the weight off and the handles free.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(1...5, id: \.self) { n in
                Section {
                    header(n)
                    if n == setup.step {
                        Group {
                            switch n {
                            case 1: settings
                            case 2: code
                            case 3: install
                            case 4: finish
                            default: care
                            }
                        }.disabled(setup.busy)
                        if !setup.note.isEmpty {
                            HStack(alignment: .firstTextBaseline) {
                                if setup.busy { ProgressView() }
                                Text(setup.note).foregroundStyle(setup.good ? Color.primary : GMTheme.amber).accessibilityIdentifier("setupNote")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Set up a Gym Monster").navigationBarTitleDisplayMode(.inline)
        .textInputAutocapitalization(.never).autocorrectionDisabled().scrollDismissesKeyboard(.interactively)
        .interactiveDismissDisabled(setup.busy || (2...4).contains(setup.step))   // a swipe should not end it halfway
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Hide keyboard") { typing = false }.accessibilityIdentifier("hideKeyboard") } }
        .onChange(of: setup.busy) { if setup.busy { typing = false } }
        .onAppear { setup.appear() }
        .onDisappear { setup.disappear() }
        .alert("Scan Speediance's screens?", isPresented: Binding(get: { askScan != nil }, set: { if !$0 { askScan = nil } }), presenting: askScan) { all in
            Button("Cancel", role: .cancel) {}
            Button("Scan") { setup.startScan(all: all) }
        } message: { _ in
            Text("The Gym Monster opens its own pages for a few minutes and never turns the weight on. Keep your hands off the handles and stay near it. Check its language afterwards.")
        }
    }

    private func header(_ n: Int) -> some View {
        let done = n < setup.step, open = n == setup.step
        let can = n <= 2 || n == 3 && setup.machine != nil || n >= 4 && setup.paired
        return Button { setup.go(n) } label: {
            Label { Text(titles[n - 1]).font(.headline) } icon: { Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle") }
                .foregroundStyle(done ? GMTheme.green : open ? Color.primary : Color.secondary)
        }.disabled(open || !can || setup.busy).accessibilityIdentifier("setupStep\(n)").accessibilityAddTraits(.isHeader)
    }
    private func lines(_ all: [String]) -> some View {
        ForEach(Array(all.enumerated()), id: \.offset) { i, t in
            HStack(alignment: .firstTextBaseline) { Text("\(i + 1).").foregroundStyle(.secondary); Text(t) }.font(.subheadline)
        }
    }

    @ViewBuilder private var settings: some View {
        Toggle("Gym Monster 1 with Speediance older than 3.17", isOn: $setup.logo)
        lines(setup.logo
              ? ["Log out of Speediance, so the login screen shows. Have your password ready.", "Tap the Speediance logo 5 times.", "Tap APP Version 6 times.",
                 "Tap Setting. Do not tap Factory Reset.", "Open About phone (or About tablet) and tap Build number 7 times."]
              : ["Log out of Speediance, so the login screen shows. Have your password ready.", "Plug any USB keyboard into the Gym Monster. Press Windows + N, or Command + N on an Apple keyboard.",
                 "Swipe down and tap the gear.", "Open About phone (or About tablet) and tap Build number 7 times."])
        Button("Done, next step") { setup.go(2) }.bold()
    }

    @ViewBuilder private var code: some View {
        lines(["In Settings, open System, then Developer options.", "Turn on USB debugging, if it is there.",
               "Turn on Wireless debugging. If it asks about your Wi-Fi, tick Always allow, then Allow.",
               "Tap the words “Wireless debugging”, then “Pair device with pairing code”. Leave that box open."])
        if setup.byHand {
            TextField("Address, such as 192.168.1.20", text: $setup.host).keyboardType(.numbersAndPunctuation).focused($typing).accessibilityIdentifier("setupHost")
            TextField("Port in the code box", text: $setup.pairPort).keyboardType(.numberPad).focused($typing).accessibilityIdentifier("setupPairPort")
            TextField("Port on the page behind it", text: $setup.connectPort).keyboardType(.numberPad).focused($typing).accessibilityIdentifier("setupConnectPort")
        } else if finder.codes.isEmpty {
            HStack { ProgressView(); Text("Looking for a Gym Monster that shows a code. This device has to be on the same Wi-Fi, with Local Network access allowed.") }
                .font(.footnote).foregroundStyle(GMTheme.amber)
        } else if finder.codes.count == 1 {
            Text("Found \(finder.codes[0]). Check that this is the address in the box.").foregroundStyle(GMTheme.green).accessibilityIdentifier("setupFound")
        } else {
            Picker("Which one is the Gym Monster?", selection: Binding(get: { setup.target }, set: { setup.pick = $0 })) { ForEach(finder.codes, id: \.self) { Text($0) } }
        }
        TextField("6-digit code", text: $setup.code).keyboardType(.numberPad).font(.title2.monospacedDigit()).focused($typing).accessibilityIdentifier("setupCode")
        Button("Pair") { setup.pair() }.bold().disabled(setup.code.filter(\.isNumber).count != 6).accessibilityIdentifier("setupPair")
        Button(setup.byHand ? "Find it for me" : "Enter the address by hand") { setup.byHand.toggle() }
        if setup.paired { Button("Already paired? Connect") { setup.connectAgain() } }
    }

    @ViewBuilder private var install: some View {
        if let m = setup.machine {
            LabeledContent(m.name, value: m.host)
            Text((m.helper ? "Open GM Helper is already there and will be updated. Its data stays. " : "This puts Open GM Helper \(PackedHelper.version ?? "") on the Gym Monster and turns on screen control. ")
                 + "It also lets the helper open Wireless debugging for a moment by itself, to bring touch control back after a restart.").font(.footnote).foregroundStyle(.secondary)
            if m.helper && remote.pairing.helper_host != m.host {
                Text("This gives it a new pairing code. Phones and computers paired earlier need the new one.").font(.footnote).foregroundStyle(GMTheme.amber)
            }
            Button(m.helper ? "Update the helper" : "Install the helper") { setup.install() }.bold().accessibilityIdentifier("setupInstall")
        }
    }

    private func tick(_ on: Bool?, _ yes: String, _ no: String) -> some View {
        Label(on == true ? yes : no, systemImage: on == true ? "checkmark.circle.fill" : "circle").foregroundStyle(on == true ? GMTheme.green : Color.primary)
    }
    @ViewBuilder private var finish: some View {
        let r = setup.reading
        tick(r != nil, "The helper answers", "Waiting for the helper")
        tick(r?.screen, "Screen control is on", "In Open GM Helper on the machine, tap 1. Turn on screen control")
        tick(r?.bluetooth, "Bluetooth is on", "Tap 2. Allow Bluetooth and audio")
        tick(r?.touch, "Touch control is on", "Touch control is starting")
        tick(r?.selfCare, "It can bring touch control back after a restart", "Preparing it for restarts. This takes up to a minute")
        Text("Then tap 4. Back to Speediance and sign in. The machine may go dark or restart, and can show the Speediance logo for several minutes. Leave it on.").font(.footnote).foregroundStyle(.secondary)
        Button("I'm back in Speediance") { setup.go(5) }.bold()
    }

    @ViewBuilder private var care: some View {
        if let r = setup.reading {
            let old = r.older(than: PackedHelper.version)
            Text("Helper \(r.version)" + (old ? ". Version \(PackedHelper.version ?? "") is ready to install." : "")).accessibilityIdentifier("setupVersion")
            if old && r.canOpen {
                if !r.safeToUpdate { Text("Turn the weight off or go to Speediance's home page first.").font(.footnote).foregroundStyle(GMTheme.amber) }
                Button("Update the helper") { setup.update() }.bold().disabled(!r.safeToUpdate).accessibilityIdentifier("setupUpdate")
            } else if old { Text("This helper is too old to be updated from here. Start again at step 2.").font(.footnote).foregroundStyle(GMTheme.amber) }
            if !r.screen { Text("Turn on screen control in Open GM Helper on the machine.").foregroundStyle(GMTheme.amber) }
            else if r.touch { Text(r.selfCare ? "Touch control is on, and comes back by itself after a restart." : "Touch control is on.").foregroundStyle(GMTheme.green).accessibilityIdentifier("setupTouch") }
            else {
                Text("Touch control is off. " + (r.selfCare ? "The helper brings it back by itself within a few minutes." : "It stops when the machine restarts.")).foregroundStyle(GMTheme.amber)
                Button("Start touch control now") { setup.startTouch() }.bold().disabled(!r.canOpen && !r.selfCare).accessibilityIdentifier("setupStartTouch")
            }
            if let s = setup.scan {
                if s["state"] as? String == "running" {
                    Text("Scanning: \(s["step"] as? String ?? "") (\(s["done"] as? Int ?? 0) of \(s["total"] as? Int ?? 0))")
                    Button("Stop the scan", role: .destructive) { setup.stopScan() }
                } else {
                    Text(s["needs_scan"] as? Bool == true ? "Speediance has changed. Scan its screens, so the controls are found." : "If a control is not found after a Speediance update, scan its screens.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Scan my language") { askScan = false }.disabled(!r.touch)
                    Button("Scan every language") { askScan = true }.disabled(!r.touch)
                }
            }
        } else {
            Text("The helper does not answer. Check that the Gym Monster is on and on this Wi-Fi.").foregroundStyle(GMTheme.amber)
        }
    }
}
