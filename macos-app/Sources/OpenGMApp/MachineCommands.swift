import Foundation
import OpenGMVoiceCore

/// ADB may return status 0 even if the package or activity manager failed.
enum HelperInstaller {
    static func validToken(_ token: String) -> Bool {
        (8...128).contains(token.utf8.count) && token.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
    }

    static func installed(_ code: Int32, _ output: String) -> Bool {
        code == 0 && output.split(whereSeparator: \.isNewline).contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == "Success"
        }
    }

    static func launched(_ code: Int32, _ output: String) -> Bool {
        let status = output.lowercased()
        return code == 0 && !status.contains("error") && !status.contains("exception")
            && (status.contains("starting:") || status.contains("intent has been delivered"))
    }

    static func serial(host: String, port: String) -> String? {
        guard let number = UInt16(port), number != 0, String(number) == port,
              let endpoint = HelperClient(host: host, port: Int(number), token: "").baseURL.host else { return nil }
        return "\(endpoint):\(port)"
    }
}

/// Discovery and edits to a text field never authorize sending an existing
/// helper code to a different machine.
struct TrustedHelper: Equatable {
    let host: String
    let port: String
    let token: String
    let encrypted: Bool

    init?(host: String, port: String, token: String, encrypted: Bool = false) {
        guard HelperInstaller.serial(host: host, port: port) != nil, port != "65535", HelperInstaller.validToken(token) else { return nil }
        self.host = host
        self.port = port
        self.token = token
        self.encrypted = encrypted
    }

    var managerFields: [String: Any] {
        ["host": host, "port": Int(port) ?? 0, "token": token, "encrypted": encrypted]
    }
}

/// A saved Manager connection has a masked code. A new Manager has only
/// the default Wi-Fi choice. Reject old or malformed mode fields.
struct ManagerWifiSettings: Decodable {
    let host: String?
    let port: Int?
    let encrypted: Bool

    func matches(_ address: String, port number: Int) -> Bool {
        !address.isEmpty && host?.caseInsensitiveCompare(address) == .orderedSame && (port ?? 8765) == number
    }
}

/// A sequence belongs to one target. An explicit release interrupts it,
/// even when a previous HTTP request is still waiting for a reply.
@MainActor
final class MachineCommands {
    struct Step {
        let action: String
        let params: [String: Any]
        init(_ action: String, _ params: [String: Any] = [:]) { self.action = action; self.params = params }
        init(_ parsed: ParsedAction) {
            self.init(parsed.action, parsed.request)
        }
    }

    private var pending: UUID?
    func cancel() { pending = nil }

    func run(_ sequence: [Step],
             send: (Step, () -> Bool) async throws -> [String: Any],
             message: (String, Bool) -> Void) async {
        let release = sequence.first { $0.action == "turn_off" }
        guard pending == nil || release != nil else {
            message("A command is still in progress. Turn off is always available.", true)
            return
        }
        // A command asking both to engage and to release must never engage.
        let actions: [Step]
        if let release, pending != nil || sequence.contains(where: { $0.action == "turn_on" }) {
            actions = [release]
        } else { actions = sequence }
        let id = UUID()
        pending = id
        defer { if pending == id { pending = nil } }
        var failed = false
        for (index, step) in actions.enumerated() {
            guard pending == id, !Task.isCancelled else { return }
            if failed && step.action != "turn_off" { continue }
            let detail: String
            do {
                let reply = try await send(step) { self.pending == id && !Task.isCancelled }
                guard pending == id else { return }
                failed = failed || !commandConfirmed(reply)
                detail = describeReply(step.action, reply)
            } catch is CancellationError { return }
            catch {
                guard pending == id else { return }
                failed = true
                detail = error.localizedDescription
            }
            let stopped = failed && actions.dropFirst(index + 1).contains { $0.action != "turn_off" }
            message(detail + (stopped ? " Remaining commands stopped." : ""), failed)
        }
    }
}
