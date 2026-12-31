import Foundation

public struct LinkError: LocalizedError {
    public let errorDescription: String?
    public init(_ text: String) { errorDescription = text }
}

/// One way of reaching the helper on the Gym Monster.
public protocol Transport: AnyObject {
    var name: String { get }
    var available: Bool { get }
    /// Throws LinkError when the helper cannot be reached. A refusal by the helper is a normal reply with ok = false.
    func request(_ method: String, _ path: String, body: [String: Any]?, timeout: TimeInterval) async throws -> [String: Any]
}

public final class WifiTransport: Transport {
    public struct Address: Equatable {
        public var host: String
        public var port: Int
        public var token: String
        public var encrypted: Bool
        public init(host: String, port: Int, token: String, encrypted: Bool = false) {
            self.host = host; self.port = port; self.token = token; self.encrypted = encrypted
        }
    }
    public let name = "Wi-Fi"
    private let address: () -> Address
    private let lock = NSLock()
    private var client: HelperClient?
    private var closed = false
    public init(address: @escaping () -> Address) {
        self.address = address
    }
    deinit { close() }
    func close() { lock.withLock { closed = true; client?.close(); client = nil } }
    private func current(_ a: Address) throws -> HelperClient {
        try lock.withLock {
            guard !closed else { throw CancellationError() }
            if let client, client.host == a.host, client.port == a.port, client.token == a.token,
               client.encrypted == a.encrypted { return client }
            client?.close()
            let new = HelperClient(host: a.host, port: a.port, token: a.token, encrypted: a.encrypted)
            client = new
            return new
        }
    }
    func stream(_ path: String) async throws -> PinnedRequest { try await current(address()).stream(path) }
    public var available: Bool { !address().host.isEmpty }

    public func request(_ method: String, _ path: String, body: [String: Any]?, timeout: TimeInterval) async throws -> [String: Any] {
        let a = address()
        let url = try Endpoint.local(a.host, port: a.port).appendingPathComponent(path)
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (data, response) = try await current(a).data(for: r)
            return try DirectRequests.json(data, response, name: "Open GM Helper")
        } catch is CancellationError { throw CancellationError() }
        catch let e as URLError where e.code == .cancelled && Task.isCancelled { throw CancellationError() }
        catch let error as LinkError { throw error }
        catch {
            throw LinkError(a.encrypted ? "Could not verify Encrypted Wi-Fi. Check the pairing code and update Open GM Helper." :
                "Could not reach Open GM Helper over Original Wi-Fi. Check the address, port and machine.")
        }
    }
}

/// Connection reads can try a backup. An unacknowledged action may already have
/// taken effect, so the app never retries that command over another connection.
public final class LinkRouter {
    /// "wifi", "bluetooth" or "hybrid". Bluetooth still falls back to Wi-Fi when that is set up.
    private let lock = NSLock()
    private var currentMode = "hybrid", inDemo = false, closed = false
    private var revision = 0
    private var connected: String?
    private let wifi: Transport, bluetooth: Transport, demo: Transport
    public var mode: String {
        get { lock.withLock { currentMode } }
        set { lock.withLock { if currentMode != newValue { currentMode = newValue; reset() } } }
    }
    public var demoMode: Bool {
        get { lock.withLock { inDemo } }
        set { lock.withLock { if inDemo != newValue { inDemo = newValue; reset() } } }
    }
    public var active: String? { lock.withLock { connected } }

    public init(wifi: Transport, bluetooth: Transport, demo: Transport) { self.wifi = wifi; self.bluetooth = bluetooth; self.demo = demo }

    private func reset() { connected = nil; revision += 1 }
    /// Called before replacing a pairing. Old requests may not fall through to the next transport.
    public func invalidate() {
        lock.withLock { closed = true; reset() }
        (wifi as? WifiTransport)?.close()
    }

    private func order() -> [Transport] {
        if closed { return [] }
        if inDemo { return [demo] }
        let base = (currentMode == "wifi" ? [wifi] : currentMode == "bluetooth" ? [bluetooth, wifi] : [wifi, bluetooth]).filter { $0.available }
        guard let p = base.first(where: { $0.name == connected }) else { return base }
        return [p] + base.filter { $0 !== p }
    }

    public func request(_ method: String, _ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 6) async throws -> [String: Any] {
        var last: Error = LinkError("Not connected to a Gym Monster.")
        let (stamp, links) = lock.withLock { (revision, order()) }
        for t in links {
            try Task.checkCancellation()
            guard lock.withLock({ revision == stamp }) else { throw CancellationError() }
            do {
                let r = try await t.request(method, path, body: body, timeout: timeout)
                try Task.checkCancellation()
                try lock.withLock {
                    guard revision == stamp else { throw CancellationError() }
                    connected = t.name
                }
                return r
            } catch is CancellationError { throw CancellationError() }
            catch {
                last = error
                if method != "GET" { break }
            }
        }
        lock.withLock { if revision == stamp { connected = nil } }
        throw method == "GET" && links.count > 1 ? LinkError("Could not connect. Update Open GM Helper and check Wi-Fi or Bluetooth pairing.") : last
    }

    public func command(_ action: String, params: [String: Any] = [:]) async throws -> [String: Any] {
        try await request("POST", "/command", body: ["action": action, "params": params, "command_id": UUID().uuidString], timeout: 45)
    }
    public func tap(_ nx: Double, _ ny: Double) async throws -> [String: Any] {
        guard (0...1).contains(nx), (0...1).contains(ny) else { throw LinkError("Tap inside the picture.") }
        return try await request("POST", "/command", body: ["type": "tap", "nx": nx, "ny": ny, "command_id": UUID().uuidString])
    }
    public func state() async throws -> [String: Any] { try await request("GET", "/state", timeout: 3) }
}

/// A pretend Gym Monster inside the app, for trying everything without hardware.
public final class DemoTransport: Transport {
    public let name = "Demo"
    public let available = true
    private var currentMode = "free_lift", paused = false, step = 0, seconds = 45, skipRest = false
    private var overlays: [String: Any] = [
        "stats_bar": true, "exercise_card": true, "progress_panel": false, "custom_note_banner": true,
        "exercise_corner": "top_left", "progress_corner": "top_right"
    ]
    private let exercises = ["Barbell bench press", "Seated row", "Standing chest press", "Biceps curl"]
    public var mode: String {
        get { lock.withLock { currentMode } }
        set {
            lock.withLock {
                guard currentMode != newValue else { return }
                currentMode = newValue
                on = false
                paused = false
                step = 0
                seconds = 45
            }
        }
    }
    /// "home" or "rest" while the pretend machine shows one of those instead of a mode.
    private var screen: String?
    public func show(_ name: String) {
        if name == "home" || name == "rest" { lock.withLock { screen = name; on = false } }
        else { lock.withLock { screen = nil }; mode = name }
    }
    private var on = false, weight = 25.0, extra = 5.0, level = 3
    private var resistance = "standard", implement = "barbell", assistance = "zero"
    private var bands: [String] = []
    private let lock = NSLock()
    public init() {}

    public func request(_ method: String, _ path: String, body: [String: Any]?, timeout: TimeInterval) async throws -> [String: Any] {
        lock.withLock { handle(method + " " + path, body ?? [:]) }
    }

    private func handle(_ call: String, _ body: [String: Any]) -> [String: Any] {
        switch call {
        case "GET /state": return state()
        case "GET /overlays": return overlays
        case "PUT /overlays":
            overlays.merge(body) { _, new in new }
            return ["ok": true, "overlays": overlays]
        case "PUT /auto-skip-rest":
            guard let on = body["enabled"] as? Bool else { return ["ok": false, "detail": "Send enabled as true or false."] }
            skipRest = on
            return ["ok": true]
        case "POST /command": break
        default: return ["ok": false, "detail": "This feature needs a connected Gym Monster."]
        }
        let p = body["params"] as? [String: Any] ?? [:]
        func number(_ k: String) -> Double? { (p[k] as? NSNumber)?.doubleValue ?? (p[k] as? String).flatMap(Double.init) }
        func lbs(_ v: Double) -> Double { p["unit"] as? String == "kg" ? (v * 2.2046).rounded() : v }
        let list = p["bands"] as? [String] ?? []
        let action = body["type"] as? String == "tap" ? "tap" : body["action"] as? String ?? ""
        if on && ["set_mode", "set_barbell", "set_dumbbell", "set_weight", "change_weight", "set_extra_weight", "add_weight", "remove_weight"].contains(action) {
            return reply(action, false, "Turn off the weight before changing this setting.")
        }
        switch action {
        case "tap":
            let x = body["nx"] as? Double ?? 0.5
            let y = body["ny"] as? Double ?? 0.5
            if (0.30...0.70).contains(x), (0.72...0.94).contains(y) { on.toggle() }
            else if (0.28...0.67).contains(y), (x < 0.33 || x > 0.67), !on {
                let up = x > 0.67
                if currentMode == "rowing" { level = max(1, min(20, level + (up ? 1 : -1))) }
                else if currentMode == "pilates" {
                    if up { bands.append("yellow") } else if !bands.isEmpty { bands.removeLast() }
                } else { weight = max(5, min(220, weight + (up ? 5 : -5))) }
            }
        case "turn_on": on = true; screen = nil
        case "turn_off": on = false
        case "end_rest": screen = nil
        case "add_weight": weight = min(220, weight + lbs(number("delta") ?? 5))
        case "remove_weight": weight = max(5, weight - lbs(number("delta") ?? 5))
        case "set_weight", "change_weight": weight = min(220, max(5, lbs(number("to_weight") ?? number("weight") ?? weight)))
        case "set_extra_weight":
            guard resistance == "chain" || resistance == "eccentric" else { return reply(action, false, "Switch to Chain or Eccentric first.") }
            extra = lbs(number("weight") ?? extra)
        case "set_mode": resistance = p["mode"] as? String ?? resistance
        case "set_assistance": assistance = p["level"] as? String ?? assistance
        case "set_barbell": implement = "barbell"
        case "set_dumbbell": implement = "dumbbell"
        case "add_band": bands += list
        case "remove_band": for b in list { if let i = bands.firstIndex(of: b) { bands.remove(at: i) } }
        case "set_bands": bands = list
        case "remove_all_bands": bands = []
        case "add_levels", "remove_levels":
            guard let amount = Int(exactly: number("delta") ?? 1), (1...20).contains(amount) else { return reply(action, false, "Use whole levels between 1 and 20.") }
            level = max(1, min(20, level + (action == "add_levels" ? amount : -amount)))
        case "pause": paused = true; on = false
        case "resume", "continue_training": paused = false
        case "more_time_15s": seconds += 15
        case "next_screen", "skip_step", "previous_screen":
            step = (step + (action == "previous_screen" ? exercises.count - 1 : 1)) % exercises.count
            seconds = 45; on = false
        case "cancel_command": break
        case "flip_screen", "turn_left", "turn_right", "ring_long_press", "ring_double_press", "cancel_turn_off":
            return reply(action, true, "Practice command recognized.")
        default: return reply(action, false, "This command needs a connected Gym Monster.")
        }
        return reply(action, true, "")
    }

    private func reply(_ action: String, _ ok: Bool, _ detail: String) -> [String: Any] {
        ["ok": ok, "action": action, "reason": ok ? "done" : "not_available", "detail": detail, "confirmed": ok, "state": state()]
    }

    private func state() -> [String: Any] {
        let lifting = currentMode == "free_lift" || currentMode == "guided"
        let guided = currentMode == "guided" || currentMode == "pilates"
        let workout: [String: Any] = lifting ? ["exercise": exercises[step], "set": 1, "sets": 3, "reps": on ? 7 : 0, "reps_target": 12, "volume": 2400,
                                                 "calories": 86, "seconds": 754, "next_exercise": screen == "rest" ? exercises[(step + 1) % exercises.count] : NSNull()] : [:]
        if let screen { return ["mode": NSNull(), "page": screen, "weight_on": NSNull(), "controller_ready": true, "workout": screen == "rest" ? workout : [:],
                                "auto_skip_rest": ["enabled": skipRest, "skipped": 0, "stuck": false, "unknown_buttons": [String]()] as [String: Any]] }
        return ["mode": currentMode, "page": guided ? "workout" : "lift", "workout": workout, "weight_on": on, "weight_value": lifting ? weight : NSNull(),
                "extra_weight_value": lifting && (resistance == "chain" || resistance == "eccentric") ? extra : NSNull(), "unit": "lbs",
                  "implement": implement, "resistance_mode": resistance, "assistance": assistance, "rowing_level": currentMode == "rowing" ? level : NSNull(),
                  "pilates_bands": currentMode == "pilates" ? bands : [], "exercise_name": lifting ? exercises[step] : NSNull(),
                  "active_note": lifting && step == 0 ? "Keep your elbows in and lower slowly." : "", "controller_ready": true,
                  "demo_step": step + 1, "demo_seconds": seconds, "demo_paused": paused,
                  "auto_skip_rest": ["enabled": skipRest, "skipped": 0, "stuck": false, "unknown_buttons": [String]()] as [String: Any]]
    }
}

/// A successful press alone is insufficient before starting another action.
public func commandConfirmed(_ reply: [String: Any]) -> Bool {
    guard reply["ok"] as? Bool == true, reply["confirmed"] as? Bool == true,
          reply["reason"] as? String != "nearest" else { return false }
    return !(reply["detail"] as? String ?? "").localizedCaseInsensitiveContains("extra weight unchanged")
}

/// One line for the user about what a command did, in the helper's own words where it gave any.
public func describeReply(_ action: String, _ r: [String: Any]) -> String {
    let name = action.prefix(1).uppercased() + action.dropFirst().replacingOccurrences(of: "_", with: " ")
    let detail = r["detail"] as? String ?? ""
    let reason = r["reason"] as? String ?? ""
    if reason == "opened", !detail.isEmpty { return detail }
    guard r["ok"] as? Bool == true else {
        if !detail.isEmpty { return "\(name) failed: \(detail)" }
        if r["error"] as? String == "unauthorized" { return "\(name) failed: wrong pairing code." }
        return "\(name) failed: \(reason.isEmpty ? r["error"] as? String ?? "no answer" : reason)"
    }
    switch reason {
    case "nearest": return "\(name): closest is \(detail)"
    case "already": return "\(name): already set" + (detail.isEmpty ? "" : " (\(detail))")
    case "counting_down": return "\(name): releasing…"
    default:
        if r["confirmed"] as? Bool != true {
            return "\(name) sent. Check the machine." + (detail.isEmpty ? "" : " \(detail)")
        }
        if !detail.isEmpty { return "\(name): \(detail)" }
        switch action {
        case "turn_on": return "Weight on."
        case "turn_off": return "Weight off."
        case "add_band", "remove_band", "set_bands", "remove_all_bands": return "Bands updated."
        case "add_weight", "remove_weight", "set_weight", "change_weight": return "Weight updated."
        case "set_extra_weight": return "Extra weight updated."
        case "add_levels", "remove_levels": return "Rowing level updated."
        case "pause": return "Workout paused."
        case "resume", "continue_training": return "Workout resumed."
        default: return "\(name) complete."
        }
    }
}

/// Cuts a multipart JPEG stream into pictures.
public struct MJPEGParser {
    private var buffer = Data()
    public init() {}
    public mutating func push(_ data: Data) -> [Data] {
        buffer.append(data)
        var out: [Data] = []
        while let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
            let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self).lowercased()
            guard let line = head.components(separatedBy: "\r\n").first(where: { $0.hasPrefix("content-length:") }),
                  let length = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)), (1...8_000_000).contains(length) else {
                buffer.removeSubrange(buffer.startIndex..<end.upperBound); continue
            }
            guard buffer.endIndex - end.upperBound >= length else { break }
            out.append(Data(buffer[end.upperBound..<(end.upperBound + length)]))
            buffer = Data(buffer[(end.upperBound + length)...])
        }
        if buffer.count > 16_000_000 { buffer = Data() }
        return out
    }
}
