import CryptoKit
import Foundation

/// Bluetooth LE message format shared with the helper on the Gym Monster. Kotlin twin and full
/// description: shared-android/LinkProtocol.kt. Both sides are checked against contracts/link-fixture.txt.
public enum LinkProtocol {
    // Only discover the service whose helper requires encrypted GATT access.
    public static let service = "8F0E6A20-6D1C-4C1B-9B1E-0F6A4F50474D"
    public static let nonce = "8F0E6A11-6D1C-4C1B-9B1E-0F6A4F50474D"
    public static let request = "8F0E6A12-6D1C-4C1B-9B1E-0F6A4F50474D"
    public static let response = "8F0E6A13-6D1C-4C1B-9B1E-0F6A4F50474D"
    static let maxMessage = 256 * 1024

    public static func sign(token: String, nonce: String, id: Int, method: String, path: String, body: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("\(nonce)|\(id)|\(method)|\(path)|\(body)".utf8), using: SymmetricKey(data: Data(token.utf8)))
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    public static func message(token: String, nonce: String, id: Int, method: String, path: String, body: String) -> Data {
        let o: [String: Any] = ["id": id, "method": method, "path": path, "body": body,
                                "mac": sign(token: token, nonce: nonce, id: id, method: method, path: path, body: body)]
        return (try? JSONSerialization.data(withJSONObject: o)) ?? Data()
    }

    /// Packets of [flags, payload]; flag 1 marks the first, 2 the last. Bluetooth values may not exceed 512 bytes.
    public static func split(_ message: Data, packetSize: Int) -> [Data] {
        let room = max(1, min(packetSize, 512) - 1)
        let bytes = [UInt8](message)
        let count = max(1, (bytes.count + room - 1) / room)
        return (0..<count).map { i in
            let flags: UInt8 = (i == 0 ? 1 : 0) | (i == count - 1 ? 2 : 0)
            return Data([flags] + bytes[(i * room)..<min(bytes.count, (i + 1) * room)])
        }
    }

    public struct Assembler {
        private var buffer = Data()
        private var open = false
        public init() {}

        /// Returns the whole message once its last packet arrives.
        public mutating func add(_ packet: Data) -> Data? {
            guard let flags = packet.first else { return nil }
            if flags & 1 != 0 { buffer = Data(); open = true }
            guard open else { return nil }
            guard buffer.count + packet.count <= LinkProtocol.maxMessage else { open = false; buffer = Data(); return nil }
            buffer.append(packet.dropFirst())
            guard flags & 2 != 0 else { return nil }
            open = false
            return buffer
        }
    }
}
