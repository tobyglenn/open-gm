import Foundation

public struct HelperClient: Sendable {
    public var host: String
    public var port: Int
    public var token: String

    public init(host: String = "127.0.0.1", port: Int = 8765, token: String = "") {
        self.host = host
        self.port = port
        self.token = token
    }

    public var baseURL: URL { URL(string: "http://\(host):\(port)")! }
    public var mirrorURL: URL { URL(string: "http://\(host):\(port)/mirror.mjpeg?token=\(token)")! }
    public var audioURL: URL { URL(string: "http://\(host):\(port)/audio.pcm?token=\(token)")! }

    public func sendCommand(_ action: String, params: [String: Any] = [:]) async throws -> Data {
        var req = URLRequest(url: baseURL.appendingPathComponent("command"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty { req.setValue(token, forHTTPHeaderField: "X-GM-Token") }
        let payload: [String: Any] = ["type": "command", "action": action, "params": params]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, _) = try await URLSession.shared.data(for: req)
        return data
    }

    public func sendTap(nx: Double, ny: Double) async throws -> Data {
        var req = URLRequest(url: baseURL.appendingPathComponent("command"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty { req.setValue(token, forHTTPHeaderField: "X-GM-Token") }
        let payload: [String: Any] = ["type": "tap", "nx": nx, "ny": ny]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, _) = try await URLSession.shared.data(for: req)
        return data
    }
}
