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
    private var request: PinnedRequest?
    private var latestFrame: Date?
    var fresh: Bool { latestFrame.map { Date().timeIntervalSince($0) < 2 } == true }

    func start(_ request: PinnedRequest) {
        self.request = request
        connect()
    }
    func stop() { request = nil; session?.invalidateAndCancel(); session = nil; latestFrame = nil; image = nil }

    private func connect() {
        guard var r = request?.request else { return }
        parser = MJPEGParser()
        let c = DirectRequests.configuration()
        c.timeoutIntervalForRequest = 10
        session?.invalidateAndCancel()
        part = Data(); multipart = false
        session = URLSession(configuration: c, delegate: self, delegateQueue: .main)
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        session?.dataTask(with: r).resume()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard self.session === session, let pin = request?.pin else { return completionHandler(.cancelAuthenticationChallenge, nil) }
        PinnedHTTPS.respond(to: challenge, pin: pin, completion: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard s === session else { return completionHandler(.cancel) }
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        let text = status == 200 ? "" : status == 503 ? "Start Mirror & Audio in Open GM Helper on the Gym Monster." : "Mirror refused (\(status))."
        note = text
        // URLSession splits multipart streams itself: each part arrives as a new response followed by its picture.
        flush()
        multipart = r.mimeType?.hasPrefix("image/") == true
        completionHandler(status == 200 ? .allow : .cancel)
    }
    private var multipart = false
    private var part = Data()
    private func flush() { if multipart, !part.isEmpty { show(part) }; part = Data() }
    private func show(_ d: Data) { if let i = UIImage(data: d) { image = i; latestFrame = Date() } }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard s === session else { return }
        if multipart {
            guard part.count + data.count <= 8_000_000 else { dataTask.cancel(); return }
            part.append(data)
            // The end marker shows the picture at once instead of when the next one starts.
            if part.suffix(2) == Data([0xFF, 0xD9]) { flush() }
        } else { parser.push(data).last.map(show) }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard s === session else { return }
        latestFrame = nil; image = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in if self?.session === s { self?.connect() } }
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
                    if !remote.settings.demo { Menu("Teach") {
                        Menu("Where it shows…") { ForEach(Self.readers, id: \.self) { k in Button(label(k)) { choose(k, true) } } }
                        Menu("A button…") { ForEach(Self.actions, id: \.self) { k in Button(label(k)) { choose(k, false) } } }
                    }.buttonStyle(.borderedProminent).tint(GMTheme.greenDark) }
                }
                Spacer()
            }.padding()
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .task {
            guard !remote.settings.demo else { return }
            do { stream.start(try await remote.streamRequest("mirror.mjpeg")) }
            catch { if !Task.isCancelled { stream.note = error.localizedDescription } }
        }
        .onChange(of: remote.sessionID) { dismiss() }
        .onDisappear { stream.stop(); UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func label(_ k: String) -> String { k.prefix(1).uppercased() + k.dropFirst().replacingOccurrences(of: "_", with: " ") }
    private func choose(_ k: String, _ reader: Bool) { teach = (k, reader); message = "Now tap \"\(label(k))\" on the picture. This will not press it." }

    private func touched(_ x: Double, _ y: Double) {
        guard remote.settings.demo || stream.fresh else { message = "Waiting for a live picture. Nothing was pressed."; return }
        let route = remote.link!
        let t = teach
        teach = nil
        Task {
            var r: [String: Any]
            do {
                r = t == nil ? try await route.tap(x, y)
                    : try await route.request("POST", "/selectors/teach", body: [t!.reader ? "reader" : "action": t!.key, "nx": x, "ny": y])
            } catch { r = ["ok": false, "detail": error.localizedDescription] }
            if r["ok"] as? Bool != true { let d = r["detail"] as? String ?? ""; message = d.isEmpty ? "That tap did not go through." : d }
            else { message = t.map { "Learned \"\(label($0.key))\"." } ?? "" }
            remote.poll()
        }
    }

    private static let readers = ["weight", "extra_weight", "rowing_level", "exercise_name", "volume", "power_watts", "calories"]
    private static let actions = ["turn_on", "turn_off", "cancel_turn_off", "weight_plus", "weight_minus", "extra_weight_plus", "extra_weight_minus", "flip_screen", "end_rest", "skip_step", "pause", "resume",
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
                let value = (state?["weight_value"] as? Double).map { "\($0.formatted()) lb" }
                    ?? (state?["rowing_level"] as? Int).map { "Level \($0)" } ?? "\((state?["pilates_bands"] as? [String] ?? []).count) bands"
                Text(value).font(.system(size: 90 * u, weight: .bold)).position(x: g.size.width / 2, y: 260 * u)
                Text(on ? "Turn Off" : "Turn On").font(.system(size: 40 * u, weight: .bold)).frame(width: 360 * u, height: 100 * u)
                    .background(on ? GMTheme.red : GMTheme.greenDark, in: RoundedRectangle(cornerRadius: 20 * u)).position(x: g.size.width / 2, y: 450 * u)
            }.foregroundStyle(.white)
        }
    }
}
