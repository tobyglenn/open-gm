import Foundation
import OpenGMVoiceCore

/// The desktop owns an HTTP listener on loopback and a separate pinned TLS
/// listener for phones. Never derive one address from the other's port.
struct ManagerTransport: Decodable, Equatable {
    let port: Int
    let pin: String

    static func read(_ data: Data, excluding localPort: Int) -> Self? {
        guard let info = try? JSONDecoder().decode(Self.self, from: data),
              (1...65535).contains(info.port), info.port != localPort,
              PinnedHTTPS.validPin(info.pin) else { return nil }
        return info
    }

    func record(name: String, address: String) -> [String: Data] {
        var fields = [
            "name": Data(name.prefix(60).utf8),
            "manager_port": Data(String(port).utf8),
            "manager_pin": Data(pin.utf8),
            "pairing": Data("2".utf8)
        ]
        if address != "127.0.0.1" { fields["ipv4"] = Data(address.utf8) }
        return fields
    }

    func credentials(address: String, name: String, token: String, helper: TrustedHelper?) -> [String: Any]? {
        guard !token.isEmpty, address != "127.0.0.1",
              let host = HelperClient(host: address, port: port).baseURL.host else { return nil }
        var result: [String: Any] = [
            "host": host, "host_name": name, "manager_port": port, "manager_pin": pin,
            "manager_url": "https://\(host):\(port)", "manager_token": token
        ]
        if let helper {
            result["helper_host"] = helper.host == "127.0.0.1" ? host : helper.host
            result["helper_port"] = Int(helper.port)
            result["helper_token"] = helper.token
            result["helper_encrypted"] = helper.encrypted
        }
        return result
    }
}

struct PendingPairRequest: Identifiable, Equatable, Decodable {
    let id: String
    let name: String
    let address: String
    let requiresCode: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, address
        case requiresCode = "requires_code"
    }

    static func code(_ entered: String) -> String? {
        let compact = entered.filter { $0 != " " && $0 != "-" }
        guard compact.count == 8, compact.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return compact.uppercased()
    }

    func decision(allow: Bool, code: String = "", helper: TrustedHelper? = nil) -> [String: Any]? {
        var body: [String: Any] = ["id": id, "allow": allow]
        guard allow else { return body }
        // Only the app's own installation flow can approve a loopback request
        // without typing. Even a malformed remote row must require a code.
        if requiresCode || !["127.0.0.1", "::1"].contains(address) {
            guard let entered = Self.code(code) else { return nil }
            body["verification_code"] = entered
        }
        body["device_name"] = name
        if let helper {
            body["helper_host"] = helper.host == "127.0.0.1" ? "" : helper.host
            body["helper_port"] = Int(helper.port)
            body["helper_token"] = helper.token
            body["helper_encrypted"] = helper.encrypted
        } else {
            body["manager_only"] = true
        }
        return body
    }
}

struct PendingPairList: Decodable {
    let requests: [PendingPairRequest]
}
