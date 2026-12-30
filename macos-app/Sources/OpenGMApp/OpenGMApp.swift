import AVFoundation
import Speech
import SwiftUI

@MainActor
private final class OpenGMDelegate: NSObject, NSApplicationDelegate {
    weak var controller: AppController?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if StickS3Setup.shared.installing {
            let alert = NSAlert()
            alert.messageText = "StickS3 setup is running"
            alert.informativeText = "Keep the Stick connected. Quit when installation finishes."
            alert.runModal()
            return .terminateCancel
        }
        return HubModel.shared.confirmClosingEditor("Quit Open GM") ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { controller?.shutdownAll() }
}

/// macOS refuses to quit while a panel is open, without saying why. This lets the app quit anyway;
/// a running Stick update or an unsaved workout is still protected by applicationShouldTerminate.
struct QuitsWhileOpen: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.preventsApplicationTerminationWhenModal = false
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

#if DEBUG
/// Test builds only: OPENGM_PROBE="/dir/a.wav;/dir/b.wav" plays files into the listener in place of the microphone, writes what
/// each would do to OPENGM_PROBE_OUT, and ends. No helper, no commands and no window.
@MainActor
enum ListeningProbe {
    static func run(_ list: String, to out: String) async {
        let status = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        var text = "authorized=\(status == .authorized)\n"
        defer { try? text.write(toFile: out, atomically: true, encoding: .utf8) }
        guard status == .authorized, let r = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), r.supportsOnDeviceRecognition else { return text += "no on-device speech\n" }
        let c = AppController(startServices: false)
        for path in list.split(separator: ";").map(String.init) {
            guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
                  let sound = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)), (try? file.read(into: sound)) != nil else { text += "cannot read \(path)\n"; continue }
            let listener = PhraseListener(recognise: PhraseListener.onDevice(r, hints: AppController.speechHints))
            var results: [String] = []
            listener.onPhrase = { words in results.append("\(words.map { $0.first ?? "(nothing)" }.joined(separator: " // ")) => \(c.wouldDo(words))") }
            listener.onProblem = { results.append("problem: \($0)") }
            let rate = file.processingFormat.sampleRate, quiet = { (n: Double) in
                let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate * n))!
                b.frameLength = b.frameCapacity
                for i in 0..<Int(b.frameLength) { b.floatChannelData![0][i] = .random(in: -0.002...0.002) }
                return b
            }
            listener.hear(quiet(1)); listener.hear(sound); listener.hear(quiet(1.5))
            for _ in 0..<40 where results.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
            try? await Task.sleep(nanoseconds: 700_000_000)
            text += "\((path as NSString).lastPathComponent): \(results.isEmpty ? "NO PHRASE" : results.joined(separator: " | "))\n"
        }
    }
}
#endif

@main
struct OpenGMMainApp: App {
    @NSApplicationDelegateAdaptor(OpenGMDelegate.self) private var delegate
    @StateObject private var controller: AppController

    init() {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if let folder = env["OPENGM_STICK_PROBE"], let out = env["OPENGM_PROBE_OUT"] {
            _controller = StateObject(wrappedValue: AppController(startServices: false))
            Task { await StickProbe.run(folder, to: out); exit(0) }
            return
        }
        if let list = env["OPENGM_PROBE"], let out = env["OPENGM_PROBE_OUT"] {
            _controller = StateObject(wrappedValue: AppController(startServices: false))
            Task { await ListeningProbe.run(list, to: out); exit(0) }
            return
        }
        #endif
        let model = AppController()
        if CommandLine.arguments.contains("--setup-sticks3") {
            model.selectedTab = "pairing"
            model.showStickSetup = true
        }
        _controller = StateObject(wrappedValue: model)
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("Open GM") {
            ContentView(ctrl: controller)
                .onAppear { delegate.controller = controller }
                .onDisappear { controller.stopMicListening() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 740)
    }
}
