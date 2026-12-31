import Foundation

#if DEBUG && targetEnvironment(simulator)
enum UITestEndpoint {
    static func accepts(_ url: URL) -> Bool {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("-OpenGMUITesting"),
              let port = process.environment["OPENGM_UI_FIXTURE_PORT"].flatMap(Int.init),
              (1...65535).contains(port), url.scheme == "http", url.host == "127.0.0.1",
              url.port == port, url.user == nil, url.password == nil, url.fragment == nil else { return false }
        return true
    }
}
#endif

/// A helper is local. Open Manager may instead be a hosted site, with a path prefix.
enum Endpoint {
    static func manager(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        #if DEBUG && targetEnvironment(simulator)
        if let u = URL(string: trimmed), u.path.isEmpty, u.query == nil, UITestEndpoint.accepts(u) { return u }
        #endif
        guard !trimmed.contains("\\"), !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
              var c = URLComponents(string: trimmed), let host = c.host, !host.isEmpty,
              let scheme = c.scheme?.lowercased(), scheme == "https",
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              (1...65535).contains(c.port ?? 443) else {
            throw LinkError("Use the HTTPS address from Open Manager. Leave out sign-in details, queries and fragments.")
        }
        c.scheme = scheme
        while c.path.hasSuffix("/") { c.path.removeLast() }
        guard let u = c.url else { throw LinkError("Check the Open Manager address.") }
        return u
    }

    static func managerHost(_ host: String, port: Int) throws -> URL {
        let local = try local(host, port: port)
        var parts = URLComponents(url: local, resolvingAgainstBaseURL: false)
        parts?.scheme = "https"
        guard let url = parts?.url else { throw LinkError("Invalid Open Manager address.") }
        return url
    }

    static func local(_ host: String, port: Int) throws -> URL {
        guard isLocal(host), (1...65535).contains(port),
              let url = URL(string: "http://\(host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host):\(port)") else {
            throw LinkError("Enter a local IP address or host name and a port from 1 to 65535.")
        }
        return url
    }

    static func isLocal(_ raw: String) -> Bool {
        var host = raw.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]"), host.contains(":") { host = String(host.dropFirst().dropLast()) }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            let a = UInt32(bigEndian: ipv4.s_addr)
            return a >> 24 == 10 || a >> 24 == 127 || a >> 20 == 0xAC1 || a >> 16 == 0xC0A8 || a >> 16 == 0xA9FE
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            let b = withUnsafeBytes(of: ipv6) { Array($0) }
            return (b.dropLast().allSatisfy { $0 == 0 } && b.last == 1) ||
                b[0] & 0xfe == 0xfc || (b[0] == 0xfe && b[1] & 0xc0 == 0x80)
        }
        if host.hasSuffix(".") { host.removeLast() }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !host.hasPrefix("0x"), host.utf8.count <= 253,
              labels.count == 1 || labels.last == "local",
              host.contains(where: { $0.isLetter }) else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}

/// Never follow a redirect with a pairing code, a Coach message or a Health export.
final class DirectRequests: NSObject, URLSessionTaskDelegate {
    private let pin: String?
    init(pin: String? = nil) { self.pin = pin }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        PinnedHTTPS.respond(to: challenge, pin: pin, completion: completionHandler)
    }
    static func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = false
        c.httpShouldSetCookies = false
        c.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
        ]
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return c
    }

    static func session() -> URLSession {
        URLSession(configuration: configuration(), delegate: DirectRequests(), delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    static func json(_ data: Data, _ response: URLResponse, name: String) throws -> [String: Any] {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard !(300...399).contains(status) else {
            throw LinkError("\(name) redirected the request. Check the address and enter the final URL.")
        }
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw LinkError("\(name) did not return a valid response. Check the address and port.")
        }
        if !(200...299).contains(status) {
            object["ok"] = false
            object["http_status"] = status
            if object["error"] as? String == nil {
                object["error"] = object["detail"] as? String ?? "\(name) returned HTTP \(status)."
            }
        }
        return object
    }
}

struct Pairing: Codable, Equatable {
    var host = ""
    var helper_host = ""
    var helper_port = 8765
    var helper_token = ""
    var helper_encrypted = false
    var manager_url = ""
    var manager_port = 5001
    var manager_token = ""
    var host_name = "Not paired"
    var manager_pin: String?

    /// A desktop can request encryption. It cannot silently downgrade a mode selected on this phone.
    static func helperEncryption(_ row: [String: Any], preservingEncrypted: Bool = false) throws -> Bool {
        guard let value = row["helper_encrypted"] else { return preservingEncrypted }
        guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
            throw LinkError("Invalid Wi-Fi mode. Pair again.")
        }
        return preservingEncrypted || flag.boolValue
    }

    /// Keychain and desktop installs may contain a Manager without a helper.
    /// Missing TLS metadata is never a reason to guess a plaintext endpoint.
    static func unpack(_ data: Data, preservingEncrypted: Bool = false) throws -> Pairing {
        guard let row = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LinkError("Invalid pairing. Connect again.")
        }
        let host = row["host"] as? String ?? ""
        let helper = row["helper_token"] as? String ?? ""
        let pin = row["manager_pin"] as? String
        if row["manager_pin"] != nil && !(row["manager_pin"] is NSNull) && pin == nil {
            throw LinkError("Invalid Manager certificate. Pair again.")
        }
        return Pairing(host: host, helper_host: row["helper_host"] as? String ?? (helper.isEmpty ? "" : host),
                       helper_port: row["helper_port"] as? Int ?? 8765, helper_token: helper,
                       helper_encrypted: try helperEncryption(row, preservingEncrypted: preservingEncrypted),
                       manager_url: row["manager_url"] as? String ?? "", manager_port: row["manager_port"] as? Int ?? 5001,
                       manager_token: row["manager_token"] as? String ?? "", host_name: row["host_name"] as? String ?? host,
                       manager_pin: pin)
    }

    var managerAddress: URL? {
        if !manager_url.isEmpty { return try? Endpoint.manager(manager_url) }
        guard !host.isEmpty, let manager_pin, PinnedHTTPS.validPin(manager_pin) else { return nil }
        return try? Endpoint.managerHost(host, port: manager_port)
    }

    var managerReady: Bool {
        managerAddress != nil && !manager_token.isEmpty && !manager_token.hasPrefix("opengm1.") &&
        manager_token.utf8.allSatisfy { (33...126).contains($0) } &&
        (manager_pin.map(PinnedHTTPS.validPin) ?? true)
    }
    var helperReady: Bool {
        !helper_token.isEmpty && (helper_host.isEmpty || ((1...65534).contains(helper_port) &&
            (try? Endpoint.local(helper_host, port: helper_port)) != nil))
    }
    var needsSecurePairing: Bool { !manager_token.isEmpty && !managerReady }

    func validated() throws -> Pairing {
        var p = self
        p.helper_host = helper_host.trimmingCharacters(in: .whitespacesAndNewlines)
        p.helper_token = helper_token.trimmingCharacters(in: .whitespacesAndNewlines)
        p.manager_url = manager_url.trimmingCharacters(in: .whitespacesAndNewlines)
        p.manager_token = manager_token.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.manager_token.hasPrefix("opengm1.") {
            let parts = p.manager_token.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, PinnedHTTPS.validPin(String(parts[1])), !parts[2].isEmpty,
                  !parts[2].hasPrefix("opengm1.") else { throw LinkError("Copy the complete certificate-bound token from Open Manager.") }
            p.manager_pin = String(parts[1])
            p.manager_token = String(parts[2])
        }
        if let pin = p.manager_pin, !PinnedHTTPS.validPin(pin) { throw LinkError("Invalid Manager certificate. Pair again.") }
        guard [p.helper_token, p.manager_token].allSatisfy({ value in
            value.unicodeScalars.allSatisfy { (33...126).contains($0.value) }
        }) else { throw LinkError("Check the pairing code and API token. They cannot contain spaces or line breaks.") }
        if !p.helper_host.isEmpty {
            guard (1...65534).contains(p.helper_port) else { throw LinkError("Use a helper port from 1 to 65534.") }
            _ = try Endpoint.local(p.helper_host, port: p.helper_port)
            guard !p.helper_token.isEmpty else { throw LinkError("Enter the pairing code from Open GM Helper.") }
        }
        if !p.manager_url.isEmpty {
            p.manager_url = try Endpoint.manager(p.manager_url).absoluteString
        } else if !p.host.isEmpty && !p.manager_token.isEmpty {
            guard let pin = p.manager_pin, PinnedHTTPS.validPin(pin) else {
                throw LinkError("Update Open Manager and pair again to use a secure connection.")
            }
            p.manager_url = try Endpoint.managerHost(p.host, port: p.manager_port).absoluteString
        }
        if p.managerAddress != nil && p.manager_token.isEmpty { throw LinkError("Enter an API token from Open Manager, or leave both Manager fields blank.") }
        if p.managerAddress == nil && !p.manager_token.isEmpty { throw LinkError("Enter the address of your Open Manager.") }
        guard p.helperReady || p.managerReady else { throw LinkError("Enter details for your Gym Monster or Open Manager.") }
        if p.host_name.isEmpty || p.host_name == "Not paired" {
            p.host_name = p.helper_host.isEmpty ? p.managerAddress?.host ?? "Gym Monster" : p.helper_host
        }
        return p
    }
}

final class ManagerConnection {
    private let session: URLSession?
    private let pairing: Pairing
    /// Answers in place of a computer: the Hub inside this app. Path, method, body and session.
    typealias Phone = (_ path: String, _ method: String, _ body: [String: Any]?, _ revision: String) async throws -> (Data, Int)
    private let phone: Phone?
    init(pairing: Pairing, phone: Phone? = nil) {
        self.pairing = pairing
        self.phone = phone
        self.session = try? PinnedHTTPS.session(pin: pairing.manager_pin)
    }
    deinit { close() }
    func close() { session?.invalidateAndCancel() }

    func request(_ method: String, _ path: String, _ body: [String: Any]? = nil,
                 query: [URLQueryItem] = []) async throws -> [String: Any] {
        if let phone {
            var url = URLComponents()
            url.path = "/" + path
            if !query.isEmpty { url.queryItems = query }
            let (data, status) = try await phone(url.string ?? url.path, method, body, "")
            guard let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LinkError("The Hub on this device did not return data.") }
            if let error = result["error"] as? String { throw LinkError(error) }
            guard (200...299).contains(status) else { throw LinkError("The Hub on this device answered \(status).") }
            return result
        }
        guard pairing.managerReady, let base = pairing.managerAddress else { throw LinkError("Connect to Open Manager first.") }
        var url = base.appendingPathComponent(path)
        if !query.isEmpty { url = url.appending(queryItems: query) }
        guard let session else { throw LinkError("Check the Manager certificate and pair again.") }
        return try await Self.http(method, url, body, token: pairing.manager_token, session: session)
    }

    /// The Hub's pages ask with the path and query already written, and read the answer and its status themselves.
    func send(_ path: String, _ method: String, _ body: [String: Any]?, revision: String) async throws -> (Data, Int) {
        if let phone { return try await phone(path, method, body, revision) }
        guard pairing.managerReady, let base = pairing.managerAddress, let session else { throw LinkError("Connect to Open Manager first.") }
        let root = base.absoluteString.hasSuffix("/") ? String(base.absoluteString.dropLast()) : base.absoluteString
        #if DEBUG && targetEnvironment(simulator)
        let fixture = pairing.manager_token == "demo-manager" && UITestEndpoint.accepts(base)
        #else
        let fixture = false
        #endif
        guard path.hasPrefix("/api/v1/"), let url = URL(string: root + path), url.scheme == "https" || fixture, url.host == base.host, url.port == base.port else {
            throw LinkError("Open Manager needs HTTPS. Update and pair again.")
        }
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = method
        request.setValue("Bearer \(pairing.manager_token)", forHTTPHeaderField: "Authorization")
        if !revision.isEmpty { request.setValue(revision, forHTTPHeaderField: "X-OpenGM-Session") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, !path.hasSuffix("/account/login") { throw LinkError("Your computer no longer accepts this phone. Pair again in Connect.") }
            return (data, status)
        } catch let e as URLError where e.code != .cancelled {
            throw LinkError(method == "GET" ? "Your computer didn’t answer. Check that Open GM is open on it and that you’re on the same Wi-Fi."
                            : "Your computer didn’t answer. Check whether the change was saved before trying again.")
        }
    }

    static func nearby(_ url: URL, _ body: [String: Any], session: URLSession) async throws -> [String: Any] {
        try await http("POST", url, body, token: "", session: session)
    }

    private static func http(_ method: String, _ url: URL, _ body: [String: Any]?, token: String, session: URLSession) async throws -> [String: Any] {
        #if DEBUG && targetEnvironment(simulator)
        let fixture = token == "demo-manager" && UITestEndpoint.accepts(url)
        #else
        let fixture = false
        #endif
        guard url.scheme == "https" || fixture else { throw LinkError("Open Manager needs HTTPS. Update and pair again.") }
        let draft = method == "POST" && url.path.hasSuffix("/api/v1/workout-builder/draft")
        var request = URLRequest(url: url, timeoutInterval: token.isEmpty ? 8 : draft ? 75 : method == "POST" ? 60 : 20)
        request.httpMethod = method
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        let result = try DirectRequests.json(data, response, name: "Open Manager")
        if let status = result["http_status"] as? Int, status == 401 {
            throw LinkError("Open Manager rejected this API token. Pair again or enter a new token in Connect.")
        }
        if let error = result["error"] as? String { throw LinkError(error) }
        return result
    }
}
