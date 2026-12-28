import Foundation

/// Copies share sessions only within this immutable pairing and Wi-Fi mode.
/// Neither mode retries a request using the other.
public struct HelperClient: Sendable {
    public let host: String
    public let port: Int
    public let token: String
    public let encrypted: Bool
    private let channel = HelperChannel()

    public init(host: String = "127.0.0.1", port: Int = 8765, token: String = "", encrypted: Bool = false) {
        self.host = host
        self.port = port
        self.token = token
        self.encrypted = encrypted
    }

    public func close() { channel.close() }

    /// Original sends to this origin. Encrypted sends only an anonymous certificate
    /// check here, then uses the verified HTTPS endpoint for all paired requests.
    public var baseURL: URL { (try? Endpoint.local(host, port: port)) ?? URL(string: "about:blank")! }

    private func prepared(_ original: URLRequest) async throws -> (PinnedRequest, HelperSessions) {
        try Task.checkCancellation()
        let base = try Endpoint.local(host, port: port)
        guard let url = original.url, url.host == base.host, url.port == base.port, url.scheme == base.scheme,
              url.user == nil, url.password == nil, url.fragment == nil, url.query == nil,
              url.path != "/opengm-tls", (1...65534).contains(port),
              !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }),
              var destination = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw LinkError("Check the local address, port and pairing code on the Gym Monster.")
        }
        let connection = try await channel.sessions(base: base, port: port, token: token, encrypted: encrypted,
                                                    timeout: min(3, original.timeoutInterval))
        try Task.checkCancellation()
        if encrypted {
            destination.scheme = "https"
            destination.port = port + 1
        }
        guard let endpoint = destination.url, encrypted == (connection.pin != nil) else {
            throw LinkError("Invalid helper connection. Connect again.")
        }
        var request = URLRequest(url: endpoint, timeoutInterval: original.timeoutInterval)
        request.httpMethod = original.httpMethod
        request.httpBody = original.httpBody
        for field in ["Content-Type", "Accept", "Accept-Encoding"] {
            request.setValue(original.value(forHTTPHeaderField: field), forHTTPHeaderField: field)
        }
        request.setValue(token, forHTTPHeaderField: "X-GM-Token")
        return (PinnedRequest(request: request, pin: connection.pin), connection)
    }

    func stream(_ path: String) async throws -> PinnedRequest {
        guard ["mirror.mjpeg", "audio.pcm"].contains(path) else { throw LinkError("Unknown media stream.") }
        return try await prepared(URLRequest(url: baseURL.appendingPathComponent(path))).0
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let began = ContinuousClock.now
        let (pairing, connection) = try await prepared(request)
        var outbound = pairing.request
        let command = outbound.url?.path == "/command" && outbound.httpMethod == "POST"
        let action = command ? (outbound.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["action"] as? String) : nil
        let release = action == "turn_off"
        if command {
            guard release || action == "cancel_command" || began.duration(to: .now) < .seconds(5) else {
                throw LinkError("Command expired while connecting. Check the machine first.")
            }
            outbound.networkServiceType = .responsiveData
        }
        try Task.checkCancellation()
        do {
            let result = try await (release ? connection.release : connection.normal).data(for: outbound)
            guard let response = result.1 as? HTTPURLResponse, !(300...399).contains(response.statusCode) else {
                throw LinkError("Open GM Helper redirected the request. Check the machine’s address.")
            }
            if outbound.url?.path == "/state", response.statusCode == 200 {
                connection.prepareRelease(using: outbound)
            }
            return result
        } catch {
            // Never replay an action. A later read performs fresh authentication
            // if the helper has restarted with a different certificate.
            if !Task.isCancelled, let e = error as? URLError,
               [.cancelled, .secureConnectionFailed, .serverCertificateUntrusted,
                .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                .cannotConnectToHost, .serverCertificateNotYetValid].contains(e.code) {
                channel.expire(connection)
            }
            throw error
        }
    }

    public func sendCommand(_ action: String, params: [String: Any] = [:]) async throws -> Data {
        try await send(["type": "command", "action": action, "params": params])
    }

    public func sendTap(nx: Double, ny: Double) async throws -> Data {
        guard (0...1).contains(nx), (0...1).contains(ny) else { throw LinkError("Tap inside the picture.") }
        return try await send(["type": "tap", "nx": nx, "ny": ny])
    }

    private func send(_ payload: [String: Any]) async throws -> Data {
        let base = try Endpoint.local(host, port: port)
        var req = URLRequest(url: base.appendingPathComponent("command"), timeoutInterval: 45)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = payload
        body["command_id"] = UUID().uuidString
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await self.data(for: req)
        let reply = try DirectRequests.json(data, response, name: "Open GM Helper")
        guard reply["http_status"] == nil else {
            throw LinkError(reply["detail"] as? String ?? reply["error"] as? String ?? "The helper refused the command.")
        }
        return data
    }
}

private final class HelperSessions: @unchecked Sendable {
    let pin: String?
    let normal: URLSession
    let release: URLSession
    private let lock = NSLock()
    private var warmed = false

    init(pin: String?) throws {
        self.pin = pin
        normal = try PinnedHTTPS.session(pin: pin)
        release = try PinnedHTTPS.session(pin: pin)
    }

    deinit { close() }
    func close() { normal.invalidateAndCancel(); release.invalidateAndCancel() }

    /// Keep a second connection available so a slow lift or network response
    /// cannot put the release action behind an ordinary command.
    func prepareRelease(using state: URLRequest) {
        let needed = lock.withLock {
            guard !warmed else { return false }
            warmed = true
            return true
        }
        guard needed, let base = state.url?.deletingLastPathComponent() else { return }
        var warm = state
        warm.url = base.appendingPathComponent("health")
        warm.timeoutInterval = 2
        warm.networkServiceType = .responsiveData
        release.dataTask(with: warm) { _, _, _ in }.resume()
    }
}

private final class HelperChannel: @unchecked Sendable {
    private let discovery = DirectRequests.session()
    private let lock = NSLock()
    private var current: HelperSessions?
    private var closed = false

    deinit { close() }
    func close() {
        let old = lock.withLock { () -> HelperSessions? in
            closed = true
            defer { current = nil }
            return current
        }
        discovery.invalidateAndCancel()
        old?.close()
    }

    func expire(_ sessions: HelperSessions) {
        lock.withLock { if current === sessions { current = nil } }
    }

    func sessions(base: URL, port: Int, token: String, encrypted: Bool, timeout: TimeInterval) async throws -> HelperSessions {
        if let sessions = try lock.withLock({ () throws -> HelperSessions? in
            guard !closed else { throw CancellationError() }
            if !encrypted, current == nil { current = try HelperSessions(pin: nil) }
            return current
        }) { return sessions }
        guard encrypted else { throw CancellationError() }
        let check = URLRequest(url: base.appendingPathComponent("opengm-tls"),
                               cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        let (data, response) = try await discovery.data(for: check)
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == check.url else {
            throw LinkError("Update Open GM Helper on the Gym Monster to use secure Wi-Fi, then reconnect.")
        }
        let pin = try PinnedHTTPS.helperPin(data, token: token, port: port)
        return try lock.withLock {
            guard !closed else { throw CancellationError() }
            if let current { return current }
            let result = try HelperSessions(pin: pin)
            current = result
            return result
        }
    }
}
