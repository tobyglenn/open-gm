import Foundation
import CryptoKit
import Security

/// SHA-256 is over the entire leaf certificate in DER. A supplied pin must match
/// even when the system would normally trust the server's certificate chain.
public enum PinnedHTTPS {
    public static func validPin(_ pin: String) -> Bool {
        pin.utf8.count == 64 && pin.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public static func session(pin: String? = nil) throws -> URLSession {
        if let pin, !validPin(pin) { throw LinkError("Invalid certificate fingerprint. Pair again.") }
        return URLSession(configuration: DirectRequests.configuration(), delegate: DirectRequests(pin: pin), delegateQueue: nil)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func verificationCode(pin: String, id: String, proofHash: String) throws -> String {
        guard validPin(pin), validPin(proofHash), (1...256).contains(id.utf8.count),
              id.utf8.allSatisfy({ (33...126).contains($0) && $0 != 58 }) else {
            throw LinkError("The pairing request was invalid. Update Open Manager and try again.")
        }
        let code = sha256(Data("opengm-manager-v1:\(pin):\(id):\(proofHash)".utf8)).prefix(8).uppercased()
        return "\(code.prefix(4)) \(code.suffix(4))"
    }

    static func respond(to challenge: URLAuthenticationChallenge, pin: String?,
                        completion: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completion(.cancelAuthenticationChallenge, nil)
            return
        }
        guard let pin else { completion(.performDefaultHandling, nil); return }
        guard validPin(pin), let trust = space.serverTrust,
              let certificates = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = certificates.first, sha256(SecCertificateCopyData(leaf) as Data) == pin else {
            completion(.cancelAuthenticationChallenge, nil)
            return
        }
        completion(.useCredential, URLCredential(trust: trust))
    }

    /// The discovery endpoint receives only an anonymous GET. Validate the signed
    /// origin, then use that certificate and the original host for all private data.
    static func helperPin(_ data: Data, token: String, port: Int) throws -> String {
        let outdated = LinkError("Update Open GM Helper on the Gym Monster to use secure Wi-Fi, then reconnect.")
        guard (1...65534).contains(port), !token.isEmpty, data.count <= 4096,
              let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = reply["version"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(), version == 1,
              let returned = reply["port"] as? NSNumber, CFGetTypeID(returned) != CFBooleanGetTypeID(), returned == NSNumber(value: port + 1),
              let pin = reply["pin"] as? String, validPin(pin),
              let proof = reply["proof"] as? String, validPin(proof) else { throw outdated }
        let proofBytes = Array(proof.utf8)
        func value(_ hex: UInt8) -> UInt8 { hex < 97 ? hex - 48 : hex - 87 }
        let bytes = stride(from: 0, to: proofBytes.count, by: 2).map { i in
            value(proofBytes[i]) << 4 | value(proofBytes[i + 1])
        }
        let authenticated = Data("opengm-helper-v1:\(pin):\(port + 1)".utf8)
        guard HMAC<SHA256>.isValidAuthenticationCode(bytes, authenticating: authenticated,
                                                   using: SymmetricKey(data: Data(token.utf8))) else {
            throw LinkError("Could not verify Open GM Helper. Check the pairing code on the machine and update the helper.")
        }
        return pin
    }
}

/// A nil pin is only used for an explicitly selected Original HTTP stream.
struct PinnedRequest {
    let request: URLRequest
    let pin: String?
}
