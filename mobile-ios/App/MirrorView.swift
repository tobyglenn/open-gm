import SwiftUI
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

/// Receives the Gym Monster screen and reconnects when it drops.
final class MirrorStream: NSObject, ObservableObject, URLSessionDataDelegate {
    @Published var image: UIImage?
    @Published var note = "Connecting…"
    private var parser = MJPEGParser()
    private var session: URLSession?
    private var url: URL?

    func start(_ url: URL?) {
        guard let url else { note = "Mirroring needs Wi-Fi to the Gym Monster."; return }
        self.url = url
        connect()
    }
    func stop() { url = nil; session?.invalidateAndCancel(); session = nil }

    private func connect() {
        guard let url else { return }
        parser = MJPEGParser()
        let q = OperationQueue(); q.maxConcurrentOperationCount = 1
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10
        session?.invalidateAndCancel()
        session = URLSession(configuration: c, delegate: self, delegateQueue: q)
        var r = URLRequest(url: url)
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        session?.dataTask(with: r).resume()
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse) async -> URLSession.ResponseDisposition {
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        let text = status == 200 ? "" : status == 503 ? "Start Mirror & Audio in Open GM Helper on the Gym Monster." : "Mirror refused (\(status))."
        DispatchQueue.main.async { self.note = text }
        // URLSession splits multipart streams itself: each part arrives as a new response followed by its picture.
        flush()
        multipart = r.mimeType?.hasPrefix("image/") == true
        return status == 200 ? .allow : .cancel
    }
    private var multipart = false
    private var part = Data()
    private func flush() { if multipart, !part.isEmpty { show(part) }; part = Data() }
    private func show(_ d: Data) { if let i = UIImage(data: d) { DispatchQueue.main.async { self.image = i } } }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if multipart {
            part.append(data)
            // The end marker shows the picture at once instead of when the next one starts.
            if part.suffix(2) == Data([0xFF, 0xD9]) { flush() }
        } else { parser.push(data).last.map(show) }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard s === session else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.connect() }
        if let e = error as? URLError, e.code != .cancelled { DispatchQueue.main.async { self.note = "The Gym Monster did not answer." } }
    }
}

/// Shows the Gym Monster screen; a tap here is a tap there. Teach mode uses a tap to learn where a control is.
struct MirrorView: View {
    @ObservedObject var remote: Remote
    @StateObject private var stream = MirrorStream()
    @Environment(\.dismiss) private var dismiss
    @State private var teach: (key: String, reader: Bool)?
    @State private var message = ""

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { g in
                let size = remote.settings.demo ? CGSize(width: 960, height: 540) : stream.image?.size ?? CGSize(width: 16, height: 9)
                let scale = min(g.size.width / size.width, g.size.height / size.height)
                let w = size.width * scale, h = size.height * scale
                Group {
                    if remote.settings.demo { DemoScreen(state: remote.state) } else if let i = stream.image { Image(uiImage: i).resizable() }
                }
                .frame(width: w, height: h).contentShape(Rectangle())
                .onTapGesture { p in touched(p.x / w, p.y / h) }
                .accessibilityElement(children: .ignore).accessibilityLabel("Gym Monster screen").accessibilityIdentifier("mirror")
                .position(x: g.size.width / 2, y: g.size.height / 2)
            }
            VStack {
                HStack {
                    Button("Done") { dismiss() }.buttonStyle(.borderedProminent).tint(GMTheme.surfaceAlt)
                    let text = !message.isEmpty ? message : remote.settings.demo ? "Demo: tap −, + or the button" : stream.note
                    if !text.isEmpty { Text(text).font(.footnote).foregroundStyle(.white).padding(8).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8)) }
                    Spacer()
                    Menu("Teach") {
                        Menu("Where it shows…") { ForEach(Self.readers, id: \.self) { k in Button(label(k)) { choose(k, true) } } }
                        Menu("A button…") { ForEach(Self.actions, id: \.self) { k in Button(label(k)) { choose(k, false) } } }
                    }.buttonStyle(.borderedProminent).tint(GMTheme.greenDark)
                }
                Spacer()
            }.padding()
        }
        .onAppear { if !remote.settings.demo { stream.start(remote.streamURL("/mirror.mjpeg")) }; UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { stream.stop(); UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func label(_ k: String) -> String { k.prefix(1).uppercased() + k.dropFirst().replacingOccurrences(of: "_", with: " ") }
    private func choose(_ k: String, _ reader: Bool) { teach = (k, reader); message = "Now tap \"\(label(k))\" on the picture. This will not press it." }

    private func touched(_ x: Double, _ y: Double) {
        let t = teach
        teach = nil
        Task {
            var r: [String: Any]
            do {
                r = t == nil ? try await remote.link.tap(x, y)
                    : try await remote.link.request("POST", "/selectors/teach", body: [t!.reader ? "reader" : "action": t!.key, "nx": x, "ny": y])
            } catch { r = ["ok": false, "detail": error.localizedDescription] }
            if r["ok"] as? Bool != true { let d = r["detail"] as? String ?? ""; message = d.isEmpty ? "That tap did not go through." : d }
            else { message = t.map { "Learned \"\(label($0.key))\"." } ?? "" }
            remote.poll()
        }
    }

    private static let readers = ["weight", "extra_weight", "rowing_level", "exercise_name", "volume", "power_watts", "calories"]
    private static let actions = ["turn_on", "turn_off", "cancel_turn_off", "weight_plus", "weight_minus", "extra_weight_plus", "extra_weight_minus", "flip_screen", "skip_step", "pause", "resume",
        "next_screen", "previous_screen", "more_time_15s", "continue_training", "turn_left", "turn_right", "set_barbell", "set_dumbbell", "mode_standard", "mode_chain", "mode_eccentric",
        "mode_constant_speed", "assistance_zero", "assistance_low", "assistance_high", "level_plus", "level_minus", "remove_all_bands"]
        + ["yellow", "pink", "blue", "orange", "green", "purple"].flatMap { ["band_add_\($0)", "band_remove_\($0)"] }
}

private struct DemoScreen: View {
    let state: [String: Any]?
    var body: some View {
        GeometryReader { g in
            let u = g.size.height / 540, on = state?["weight_on"] as? Bool == true
            ZStack {
                Color(red: 0.13, green: 0.16, blue: 0.19)
                Text("Demo Gym Monster").font(.system(size: 32 * u)).position(x: g.size.width / 2, y: 60 * u)
                Text("−").font(.system(size: 110 * u)).position(x: g.size.width / 6, y: 260 * u)
                Text("+").font(.system(size: 110 * u)).position(x: g.size.width * 5 / 6, y: 260 * u)
                Text((state?["weight_value"] as? Double).map { "\(Int($0)) lbs" } ?? "Level \(state?["rowing_level"] as? Int ?? 0)").font(.system(size: 90 * u, weight: .bold)).position(x: g.size.width / 2, y: 260 * u)
                Text(on ? "Turn Off" : "Turn On").font(.system(size: 40 * u, weight: .bold)).frame(width: 360 * u, height: 100 * u)
                    .background(on ? GMTheme.red : GMTheme.greenDark, in: RoundedRectangle(cornerRadius: 20 * u)).position(x: g.size.width / 2, y: 450 * u)
            }.foregroundStyle(.white)
        }
    }
}
