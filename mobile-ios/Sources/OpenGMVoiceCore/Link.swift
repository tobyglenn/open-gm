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
    public struct Address { public var host: String; public var port: Int; public var token: String
        public init(host: String, port: Int, token: String) { self.host = host; self.port = port; self.token = token } }
    public let name = "Wi-Fi"
    private let address: () -> Address
    private let session: URLSession
    public init(address: @escaping () -> Address) {
        self.address = address
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = false
        session = URLSession(configuration: c)
    }
    public var available: Bool { !address().host.isEmpty }

    public func request(_ method: String, _ path: String, body: [String: Any]?, timeout: TimeInterval) async throws -> [String: Any] {
        let a = address()
        guard let url = URL(string: "http://\(a.host):\(a.port)\(path)") else { throw LinkError("\"\(a.host)\" is not a valid address.") }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        if !a.token.isEmpty { r.setValue(a.token, forHTTPHeaderField: "X-GM-Token") }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (data, response) = try await session.data(for: r)
            var o = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status >= 400 { o["ok"] = false; o["http_status"] = status }
            return o
        } catch { throw LinkError("The Gym Monster did not answer over Wi-Fi.") }
    }
}

/// Picks the link for each request and switches to the backup when one fails. A retried command carries
/// the same command_id, so the helper runs it once even if only the reply was lost.
public final class LinkRouter {
    /// "wifi", "bluetooth" or "hybrid". Bluetooth still falls back to Wi-Fi when that is set up.
    public var mode = "hybrid"
    public var demoMode = false
    public private(set) var active: String?
    private var preferred: String?
    private let wifi: Transport, bluetooth: Transport, demo: Transport

    public init(wifi: Transport, bluetooth: Transport, demo: Transport) { self.wifi = wifi; self.bluetooth = bluetooth; self.demo = demo }

    private func order() -> [Transport] {
        if demoMode { return [demo] }
        let base = (mode == "wifi" ? [wifi] : mode == "bluetooth" ? [bluetooth, wifi] : [wifi, bluetooth]).filter { $0.available }
        // Hybrid stays on whichever link worked last, so one dead link does not slow down every command.
        guard mode == "hybrid", let p = base.first(where: { $0.name == preferred }) else { return base }
        return [p] + base.filter { $0 !== p }
    }

    public func request(_ method: String, _ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 6) async throws -> [String: Any] {
        var last: Error = LinkError("Not connected to a Gym Monster.")
        let links = order()
        for t in links {
            do {
                let r = try await t.request(method, path, body: body, timeout: timeout)
                active = t.name
                preferred = t.name
                return r
            } catch { last = error }
        }
        active = nil
        throw links.count > 1 ? LinkError("The Gym Monster did not answer over \(links.map(\.name).joined(separator: " or ")).") : last
    }

    public func command(_ action: String, params: [String: Any] = [:]) async throws -> [String: Any] {
        try await request("POST", "/command", body: ["action": action, "params": params, "command_id": UUID().uuidString], timeout: 45)
    }
    public func tap(_ nx: Double, _ ny: Double) async throws -> [String: Any] {
        try await request("POST", "/command", body: ["type": "tap", "nx": nx, "ny": ny, "command_id": UUID().uuidString])
    }
    public func state() async throws -> [String: Any] { try await request("GET", "/state", timeout: 3) }
}

/// A pretend Gym Monster inside the app, for trying everything without hardware.
public final class DemoTransport: Transport {
    public let name = "Demo"
    public let available = true
    public var mode = "free_lift"
    private var on = false, weight = 25.0, extra = 5.0, level = 3
    private var resistance = "standard", implement = "barbell", assistance = "zero"
    private var bands: [String] = []
    private let lock = NSLock()
    public init() {}

    public func request(_ method: String, _ path: String, body: [String: Any]?, timeout: TimeInterval) async throws -> [String: Any] {
        lock.withLock { handle(method + " " + path, body ?? [:]) }
    }

    private func handle(_ call: String, _ body: [String: Any]) -> [String: Any] {
        guard call == "POST /command" else { return call.hasSuffix(" /state") ? state() : ["ok": true, "demo": true] }
        let p = body["params"] as? [String: Any] ?? [:]
        func number(_ k: String) -> Double? { (p[k] as? NSNumber)?.doubleValue ?? (p[k] as? String).flatMap(Double.init) }
        func lbs(_ v: Double) -> Double { p["unit"] as? String == "kg" ? (v * 2.2046).rounded() : v }
        let list = p["bands"] as? [String] ?? []
        let action = body["type"] as? String == "tap" ? "tap" : body["action"] as? String ?? ""
        switch action {
        case "tap":
            let x = body["nx"] as? Double ?? 0.5
            if body["ny"] as? Double ?? 0 > 0.7 { on.toggle() } else if x < 0.33 { weight = max(5, weight - 5) } else if x > 0.67 { weight = min(220, weight + 5) }
        case "turn_on": on = true
        case "turn_off": on = false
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
        case "add_levels": level = min(20, level + Int(number("delta") ?? 1))
        case "remove_levels": level = max(1, level - Int(number("delta") ?? 1))
        default: break
        }
        return reply(action, true, "")
    }

    private func reply(_ action: String, _ ok: Bool, _ detail: String) -> [String: Any] {
        ["ok": ok, "action": action, "reason": ok ? "done" : "extra_weight_not_readable", "detail": detail, "confirmed": ok, "state": state()]
    }

    private func state() -> [String: Any] {
        let lifting = mode == "free_lift" || mode == "guided"
        return ["mode": mode, "weight_on": on, "weight_value": lifting ? weight : NSNull(),
                "extra_weight_value": lifting && (resistance == "chain" || resistance == "eccentric") ? extra : NSNull(), "unit": "lbs",
                "implement": implement, "resistance_mode": resistance, "assistance": assistance, "rowing_level": mode == "rowing" ? level : NSNull(),
                "pilates_bands": bands, "exercise_name": lifting ? "Barbell Bench Press" : NSNull(),
                "active_note": lifting ? "Demo note: elbows in, slow on the way down" : "", "controller_ready": true]
    }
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
    default: return r["confirmed"] as? Bool == nil && detail.isEmpty ? "\(name) sent" : name + (detail.isEmpty ? " done" : ": \(detail)")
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
