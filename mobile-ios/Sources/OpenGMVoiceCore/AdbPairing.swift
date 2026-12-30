import CryptoKit
import Foundation
import Security

// Android's Wireless debugging, as far as setting up a Gym Monster needs it. The Android app has the same code in shared-android.

typealias Bytes = [UInt8]

enum AdbError: LocalizedError, Equatable {
    case closed, refused, timeout, notPaired, wrongCode, other(String)
    var errorDescription: String? {
        switch self {
        case .closed: "The Gym Monster closed the connection."
        case .refused: "The code box has closed. Open it again and use the new code."
        case .timeout: "The Gym Monster did not answer. Check that it is on this Wi-Fi."
        case .notPaired: "The Gym Monster does not know this device. Pair it with a code first."
        case .wrongCode: "The code did not match. It changes each time the box opens, so check it and try again."
        case .other(let text): text
        }
    }
}

/// A plain blocking connection. Everything here runs away from the main thread.
final class Wire {
    private let fd: Int32
    private var ahead = Bytes(), at = 0

    init(_ host: String, _ port: Int, seconds: Double) throws {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        guard let p = UInt16(exactly: port), p > 0, inet_pton(AF_INET, host, &a.sin_addr) == 1 else { throw AdbError.other("Check the address and the port.") }
        a.sin_port = p.bigEndian
        fd = socket(AF_INET, SOCK_STREAM, 0)   // deinit closes it, also when this throws below
        guard fd >= 0 else { throw AdbError.other("This device could not open a connection.") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &one, 4)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let started = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var problem = started == 0 ? 0 : errno
        if problem == EINPROGRESS {
            var wait = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var size = socklen_t(4)
            if poll(&wait, 1, Int32(seconds * 1000)) <= 0 { problem = ETIMEDOUT } else { getsockopt(fd, SOL_SOCKET, SO_ERROR, &problem, &size) }
        }
        guard problem == 0 else { throw problem == ECONNREFUSED ? AdbError.refused : AdbError.timeout }
        _ = fcntl(fd, F_SETFL, flags)
        limit(seconds)
    }
    deinit { Darwin.close(fd) }

    func limit(_ seconds: Double) {
        var t = timeval(tv_sec: Int(seconds), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    }
    func write(_ data: Bytes) throws {
        var p = 0
        while p < data.count {
            let n = data.withUnsafeBytes { send(fd, $0.baseAddress! + p, data.count - p, 0) }
            if n > 0 { p += n } else if errno != EINTR { throw errno == EAGAIN ? AdbError.timeout : AdbError.closed }
        }
    }
    func read(_ size: Int) throws -> Bytes {
        while ahead.count - at < size {
            var part = Bytes(repeating: 0, count: 32_768)
            let n = recv(fd, &part, part.count, 0)
            if n > 0 { ahead = Bytes(ahead[at...]) + part[..<n]; at = 0 }
            else if n == 0 { throw AdbError.closed }
            else if errno != EINTR { throw errno == EAGAIN ? AdbError.timeout : AdbError.closed }
        }
        defer { at += size }
        return Bytes(ahead[at..<at + size])
    }
}

func u16(_ v: Int) -> Bytes { [UInt8(v >> 8 & 255), UInt8(v & 255)] }
func u32(_ v: Int) -> Bytes { u16(v >> 16) + u16(v & 0xffff) }
func little32(_ v: UInt32) -> Bytes { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
private func block16(_ b: Bytes) -> Bytes { u16(b.count) + b }
private func block24(_ b: Bytes) -> Bytes { [UInt8(b.count >> 16)] + u16(b.count & 0xffff) + b }
func sha256(_ b: Bytes) -> Bytes { Bytes(SHA256.hash(data: b)) }
func hmac(_ key: Bytes, _ data: Bytes) -> Bytes { Bytes(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))) }
func hkdfExpand(_ key: Bytes, _ info: Bytes, _ size: Int) -> Bytes {
    var last = Bytes(), out = Bytes(), n: UInt8 = 1
    while out.count < size { last = hmac(key, last + info + [n]); out += last; n += 1 }
    return Bytes(out.prefix(size))
}

/// The key this app shows to Android's Wireless debugging, with a certificate it signs itself.
final class AdbKey {
    let certificate: Bytes
    /// The public key as adb writes it: Android's own binary layout in Base64, then a name.
    let line: String
    private let key: SecKey

    init(_ key: SecKey, name: String) throws {
        self.key = key
        guard let pub = SecKeyCopyPublicKey(key), let raw = SecKeyCopyExternalRepresentation(pub, nil) as Data? else { throw AdbError.other("This device could not make a pairing key.") }
        let spki = Bytes(raw)
        guard let (n, e) = Self.numbers(spki), n.count == 256, n[0] >= 128, n[255] & 1 == 1 else { throw AdbError.other("Wireless debugging needs a 2048-bit RSA key.") }
        line = Data(Self.android(n, e)).base64EncodedString() + " " + name
        func der(_ tag: UInt8, _ parts: Bytes...) -> Bytes {
            let b = parts.flatMap { $0 }
            return [tag] + (b.count < 128 ? [UInt8(b.count)] : b.count < 256 ? [0x81, UInt8(b.count)] : [0x82] + u16(b.count)) + b
        }
        let how = der(0x30, [6, 9, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 11, 5, 0])     // SHA-256 with RSA
        let who = der(0x30, der(0x31, der(0x30, [6, 3, 0x55, 4, 3], der(0x0c, Bytes("Open GM".utf8)))))
        let when = der(0x30, der(0x17, Bytes("200101000000Z".utf8)), der(0x17, Bytes("491231235959Z".utf8)))
        let subject = der(0x30, der(0x30, [6, 9, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 1, 5, 0]), der(3, [0], spki))
        let body = der(0x30, der(0xa0, [2, 1, 2]), [2, 1, 1], how, who, when, who, subject)
        certificate = der(0x30, body, how, der(3, [0], try Self.sign(key, .rsaSignatureMessagePKCS1v15SHA256, body)))
    }

    private static func sign(_ key: SecKey, _ how: SecKeyAlgorithm, _ data: Bytes) throws -> Bytes {
        guard let s = SecKeyCreateSignature(key, how, Data(data) as CFData, nil) as Data? else { throw AdbError.other("This device could not use its pairing key. Unlock it and try again.") }
        return Bytes(s)
    }
    fileprivate func prove(_ data: Bytes) throws -> Bytes { try Self.sign(key, .rsaSignatureMessagePSSSHA256, data) }

    /// The two numbers in a PKCS#1 public key.
    private static func numbers(_ b: Bytes) -> (Bytes, Bytes)? {
        var p = 0
        func open(_ tag: UInt8) -> Int? {
            guard p + 2 <= b.count, b[p] == tag else { return nil }
            var size = Int(b[p + 1]); p += 2
            if size > 128 {
                let k = size - 128
                guard k <= 2, p + k <= b.count else { return nil }
                size = b[p..<p + k].reduce(0) { $0 << 8 | Int($1) }; p += k
            }
            return p + size <= b.count ? size : nil
        }
        guard open(0x30) != nil, let a = open(2) else { return nil }
        let n = Bytes(b[p..<p + a].drop { $0 == 0 }); p += a
        guard let c = open(2) else { return nil }
        return (n, Bytes(b[p..<p + c]))
    }

    static func android(_ n: Bytes, _ e: Bytes) -> Bytes {
        let words = stride(from: n.count - 4, through: 0, by: -4).map { i in n[i..<i + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        var inverse: UInt32 = 1
        for _ in 0..<6 { inverse = inverse &* (2 &- words[0] &* inverse) }
        // 2^4096 mod n, by doubling.
        var r = [UInt32](repeating: 0, count: 64); r[0] = 1
        for _ in 0..<4096 {
            var carry: UInt32 = 0
            for i in 0..<64 { let v = r[i]; r[i] = v << 1 | carry; carry = v >> 31 }
            if carry == 1 || !zip(r.reversed(), words.reversed()).lazy.filter({ $0 != $1 }).prefix(1).contains(where: { $0 < $1 }) {
                var borrow: Int64 = 0
                for i in 0..<64 { let d = Int64(r[i]) - Int64(words[i]) + borrow; r[i] = UInt32(truncatingIfNeeded: d); borrow = d < 0 ? -1 : 0 }
            }
        }
        let small = e.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return little32(64) + little32(0 &- inverse) + words.flatMap(little32) + r.flatMap(little32) + little32(small)
    }

    static func make(attributes: [String: Any] = [:]) throws -> SecKey {
        var all: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        all.merge(attributes) { $1 }
        guard let k = SecKeyCreateRandomKey(all as CFDictionary, nil) else { throw AdbError.other("This device could not make a pairing key.") }
        return k
    }
}

/// The part of TLS 1.3 (RFC 8446) that Android's debugging service speaks. One cipher and one curve, client side only.
///
/// The server's certificate is NOT checked, as in adb itself: there is nothing to check it against. While pairing, the
/// six-digit code proves both sides, because it is combined with a secret of this session. Use this for nothing else.
final class AdbTls {
    private struct Keys {
        let key: SymmetricKey, iv: Bytes
        var count: UInt64 = 0
        init(_ secret: Bytes) { key = SymmetricKey(data: label(secret, Bytes("key".utf8), [], 16)); iv = label(secret, Bytes("iv".utf8), [], 12) }
        mutating func nonce() throws -> AES.GCM.Nonce {
            var n = iv
            for i in 0..<8 { n[11 - i] ^= UInt8(truncatingIfNeeded: count >> (8 * UInt64(i))) }
            count += 1
            return try AES.GCM.Nonce(data: n)
        }
        mutating func seal(_ data: Bytes, _ head: Bytes) throws -> Bytes {
            let b = try AES.GCM.seal(data, using: key, nonce: nonce(), authenticating: head)
            return Bytes(b.ciphertext) + Bytes(b.tag)
        }
        mutating func open(_ data: Bytes, _ head: Bytes) throws -> Bytes {
            guard data.count > 16 else { throw AdbError.other("The answer was not encrypted as expected.") }
            return Bytes(try AES.GCM.open(.init(nonce: nonce(), ciphertext: data.dropLast(16), tag: data.suffix(16)), using: key, authenticating: head))
        }
    }

    private let wire: Wire
    private var transcript = Bytes(), handshake = Bytes(), ready = Bytes(), at = 0
    private var reading: Keys?, writing: Keys?
    private var exporter = Bytes()

    init(_ wire: Wire, _ key: AdbKey) throws {
        self.wire = wire
        let mine = P256.KeyAgreement.PrivateKey()
        func ext(_ type: Int, _ b: Bytes) -> Bytes { u16(type) + block16(b) }
        var random = Bytes(repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &random) == errSecSuccess else { throw AdbError.other("No random numbers.") }
        let extensions = ext(43, [2, 3, 4]) + ext(10, u16(2) + u16(23)) + ext(13, u16(6) + u16(0x0804) + u16(0x0403) + u16(0x0805)) +
            ext(51, block16(u16(23) + block16(Bytes(mine.publicKey.x963Representation))))
        var hello0 = u16(0x0303) + random + [0]
        hello0 += block16(u16(0x1301)) + [1, 0] + block16(extensions)
        try sendHandshake(1, hello0)

        let hello = try nextHandshake(2)
        let bad = AdbError.other("The Gym Monster did not agree on TLS 1.3.")
        guard hello.count > 38 else { throw bad }
        var p = 35 + Int(hello[34])
        guard hello.count >= p + 5, Bytes(hello[p..<p + 2]) == u16(0x1301) else { throw bad }
        p += 5
        var theirs = Bytes(), version = Bytes()
        while p + 4 <= hello.count {
            let type = Int(hello[p]) << 8 | Int(hello[p + 1]), size = Int(hello[p + 2]) << 8 | Int(hello[p + 3])
            p += 4
            guard p + size <= hello.count else { throw bad }
            if type == 43 { version = Bytes(hello[p..<p + size]) }
            if type == 51, size > 4 { theirs = Bytes(hello[p + 4..<p + size]) }
            p += size
        }
        guard version == [3, 4], let peer = try? P256.KeyAgreement.PublicKey(x963Representation: theirs) else { throw bad }
        let shared = try mine.sharedSecretFromKeyAgreement(with: peer).withUnsafeBytes { Bytes($0) }

        let empty = sha256([]), zero = Bytes(repeating: 0, count: 32)
        func derive(_ s: Bytes, _ name: String, _ context: Bytes) -> Bytes { label(s, Bytes(name.utf8), context, 32) }
        let secret = hmac(derive(hmac(zero, zero), "derived", empty), shared)
        let client = derive(secret, "c hs traffic", sha256(transcript)), server = derive(secret, "s hs traffic", sha256(transcript))
        reading = Keys(server)
        _ = try nextHandshake(8)
        var asked: Bytes?
        reply: while true {
            let before = sha256(transcript)
            let (type, body) = try anyHandshake()
            switch type {
            case 13:
                guard let n = body.first, body.count > Int(n) else { throw bad }
                asked = Bytes(body[1..<1 + Int(n)])
            case 11, 15: break
            case 20:
                guard HMAC<SHA256>.isValidAuthenticationCode(body, authenticating: before, using: SymmetricKey(data: derive(server, "finished", []))) else {
                    throw AdbError.other("The encrypted connection could not be checked.")
                }
                break reply
            default: throw AdbError.other("Unexpected TLS message \(type).")
            }
        }
        let master = hmac(derive(secret, "derived", empty), zero), whole = sha256(transcript)
        let clientApp = derive(master, "c ap traffic", whole), serverApp = derive(master, "s ap traffic", whole)
        exporter = derive(master, "exp master", whole)
        writing = Keys(client)
        if let asked {
            try sendHandshake(11, [UInt8(asked.count)] + asked + block24(block24(key.certificate) + u16(0)))
            let text = Bytes(repeating: 32, count: 64) + Bytes("TLS 1.3, client CertificateVerify".utf8) + [0] + sha256(transcript)
            try sendHandshake(15, u16(0x0804) + block16(try key.prove(text)))
        }
        try sendHandshake(20, hmac(derive(client, "finished", []), sha256(transcript)))
        writing = Keys(clientApp)
        reading = Keys(serverApp)
    }

    /// RFC 8446, 7.5, with an empty context.
    func export(_ name: Bytes, _ size: Int) -> Bytes { label(label(exporter, name, sha256([]), 32), Bytes("exporter".utf8), sha256([]), size) }

    func limit(_ seconds: Double) { wire.limit(seconds) }
    func write(_ data: Bytes) throws {
        for p in stride(from: 0, to: data.count, by: 16_384) { try record(23, Bytes(data[p..<min(p + 16_384, data.count)])) }
    }
    func read(_ size: Int) throws -> Bytes {
        while ready.count - at < size {
            let (type, body) = try nextRecord()
            if type == 23 { ready = Bytes(ready[at...]) + body; at = 0 }
            else if type != 22 || body.first != 4 { throw AdbError.other("Unexpected TLS message.") }   // 4: a session ticket, not used
        }
        defer { at += size }
        return Bytes(ready[at..<at + size])
    }

    private func sendHandshake(_ type: UInt8, _ body: Bytes) throws {
        let m = [type] + block24(body)
        transcript += m
        try record(22, m)
    }
    private func record(_ type: UInt8, _ body: Bytes) throws {
        guard writing != nil else { return try wire.write([type, 3, 1] + block16(body)) }
        let head: Bytes = [23, 3, 3] + u16(body.count + 17)
        try wire.write(head + writing!.seal(body + [type], head))
    }
    private func nextRecord() throws -> (UInt8, Bytes) {
        while true {
            let head = try wire.read(5), size = Int(head[3]) << 8 | Int(head[4])
            guard size <= 16_640 else { throw AdbError.other("The answer was not encrypted as expected.") }
            var body = try wire.read(size), type = head[0]
            if type == 20 { continue }   // sent only to please old network equipment
            if reading != nil, type == 23 {
                body = try reading!.open(body, head)
                guard let end = body.lastIndex(where: { $0 != 0 }) else { throw AdbError.other("Empty TLS record.") }
                type = body[end]
                body = Bytes(body[..<end])
            } else if reading != nil, type != 21 { throw AdbError.other("The answer was not encrypted.") }
            if type == 21 {
                let code = body.count > 1 ? Int(body[1]) : 0
                if (41...49).contains(code) || code == 116 { throw AdbError.notPaired }
                throw code == 0 ? AdbError.closed : AdbError.other("The Gym Monster refused the connection (\(code)).")
            }
            return (type, body)
        }
    }
    private func anyHandshake() throws -> (UInt8, Bytes) {
        func size() -> Int { 4 + (Int(handshake[1]) << 16 | Int(handshake[2]) << 8 | Int(handshake[3])) }
        while handshake.count < 4 || handshake.count < size() {
            let (type, body) = try nextRecord()
            guard type == 22 else { throw AdbError.other("Unexpected TLS record.") }
            handshake += body
            guard handshake.count <= 200_000 else { throw AdbError.other("The answer is too long.") }
        }
        let m = Bytes(handshake.prefix(size()))
        handshake.removeFirst(m.count)
        transcript += m
        return (m[0], Bytes(m[4...]))
    }
    private func nextHandshake(_ wanted: UInt8) throws -> Bytes {
        let (type, body) = try anyHandshake()
        guard type == wanted else { throw AdbError.other("Unexpected TLS message \(type).") }
        return body
    }
}
private func label(_ secret: Bytes, _ name: Bytes, _ context: Bytes, _ size: Int) -> Bytes {
    let full = Bytes("tls13 ".utf8) + name
    return hkdfExpand(secret, u16(size) + [UInt8(full.count)] + full + [UInt8(context.count)] + context, size)
}

/// Numbers modulo 2^255 - 19. Kept below 2^256 and brought into range only where it matters.
struct Fe: Equatable {
    var v: [UInt64]
    static let zero = Fe(v: [0, 0, 0, 0]), one = Fe(v: [1, 0, 0, 0])
    static let p: [UInt64] = [0xffff_ffff_ffff_ffed, .max, .max, 0x7fff_ffff_ffff_ffff]
    init(v: [UInt64]) { self.v = v }
    init(_ n: UInt64) { v = [n, 0, 0, 0] }

    private static func fold(_ low: [UInt64], _ carry: UInt64) -> Fe {   // 2^256 is 38 here
        var r = low, add = carry
        while add > 0 {
            let first = add.multipliedReportingOverflow(by: 38).partialValue
            add = 0
            var c = first
            for i in 0..<4 { let (s, o) = r[i].addingReportingOverflow(c); r[i] = s; c = o ? 1 : 0 }
            add = c
        }
        return Fe(v: r)
    }
    static func + (a: Fe, b: Fe) -> Fe {
        let (r, c) = Limbs.add(a.v, b.v)
        return fold(r, c)
    }
    static func - (a: Fe, b: Fe) -> Fe {
        var (r, borrow) = Limbs.sub(a.v, b.v)
        while borrow { (r, borrow) = Limbs.sub(r, [38, 0, 0, 0]) }
        return Fe(v: r)
    }
    static func * (a: Fe, b: Fe) -> Fe {
        var t = [UInt64](repeating: 0, count: 8)
        for i in 0..<4 {
            var carry: UInt64 = 0
            for j in 0..<4 {
                let (hi, lo) = a.v[i].multipliedFullWidth(by: b.v[j])
                let (s, o1) = t[i + j].addingReportingOverflow(lo)
                let (s2, o2) = s.addingReportingOverflow(carry)
                t[i + j] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            t[i + 4] = carry
        }
        var r = Array(t[0..<4]), carry: UInt64 = 0
        for i in 0..<4 {
            let (hi, lo) = t[i + 4].multipliedFullWidth(by: 38)
            let (s, o1) = r[i].addingReportingOverflow(lo)
            let (s2, o2) = s.addingReportingOverflow(carry)
            r[i] = s2
            carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
        }
        return fold(r, carry)
    }
    func power(_ e: [UInt64]) -> Fe {
        var r = Fe.one
        for i in stride(from: 255, through: 0, by: -1) { r = r * r; if e[i / 64] >> UInt64(i % 64) & 1 == 1 { r = r * self } }
        return r
    }
    var inverse: Fe { power([0xffff_ffff_ffff_ffeb, .max, .max, 0x7fff_ffff_ffff_ffff]) }
    var reduced: [UInt64] {
        var r = v
        while Limbs.atLeast(r, Fe.p) { r = Limbs.sub(r, Fe.p).0 }
        return r
    }
    static func == (a: Fe, b: Fe) -> Bool { a.reduced == b.reduced }
}
enum Limbs {
    static func add(_ a: [UInt64], _ b: [UInt64]) -> ([UInt64], UInt64) {
        var r = a, c: UInt64 = 0
        for i in 0..<4 { let (s, o) = a[i].addingReportingOverflow(b[i]); let (s2, o2) = s.addingReportingOverflow(c); r[i] = s2; c = o || o2 ? 1 : 0 }
        return (r, c)
    }
    static func sub(_ a: [UInt64], _ b: [UInt64]) -> ([UInt64], Bool) {
        var r = a, c = false
        for i in 0..<4 { let (s, o) = a[i].subtractingReportingOverflow(b[i]); let (s2, o2) = s.subtractingReportingOverflow(c ? 1 : 0); r[i] = s2; c = o || o2 }
        return (r, c)
    }
    static func atLeast(_ a: [UInt64], _ b: [UInt64]) -> Bool {
        for i in stride(from: 3, through: 0, by: -1) where a[i] != b[i] { return a[i] > b[i] }
        return true
    }
    static func from(_ b: Bytes) -> [UInt64] { (0..<4).map { i in (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[i * 8 + $1]) << UInt64(8 * $1) } } }
    static func bytes(_ v: [UInt64]) -> Bytes { v.flatMap { w in (0..<8).map { UInt8(truncatingIfNeeded: w >> UInt64(8 * $0)) } } }
}

/// Points on edwards25519, only as much as the pairing exchange needs. Used once per code, so speed does not matter.
struct EdPoint {
    let x: Fe, y: Fe, z: Fe, t: Fe
    static let order: [UInt64] = [0x5812_631a_5cf5_d3ed, 0x14de_f9de_a2f7_9cd6, 0, 0x1000_0000_0000_0000]
    static let d = (Fe.zero - Fe(121_665)) * Fe(121_666).inverse
    static let root = Fe(2).power([0xffff_ffff_ffff_fffb, .max, .max, 0x1fff_ffff_ffff_ffff])
    static let zero = EdPoint(x: .zero, y: .one, z: .one, t: .zero)
    static let base = EdPoint([0x58] + Bytes(repeating: 0x66, count: 31))!

    init(x: Fe, y: Fe, z: Fe, t: Fe) { self.x = x; self.y = y; self.z = z; self.t = t }
    init?(_ b: Bytes) {
        guard b.count == 32 else { return nil }
        var low = b
        low[31] &= 0x7f
        let y = Fe(v: Limbs.from(low))
        guard !Limbs.atLeast(y.v, Fe.p) else { return nil }
        let yy = y * y, xx = (yy - .one) * (Self.d * yy + .one).inverse
        var x = xx.power([0xffff_ffff_ffff_fffe, .max, .max, 0x0fff_ffff_ffff_ffff])
        if x * x != xx { x = x * Self.root }
        guard x * x == xx else { return nil }
        if x.reduced[0] & 1 != UInt64(b[31] >> 7) { x = .zero - x }
        self.init(x: x, y: y, z: .one, t: x * y)
    }
    static func + (p: EdPoint, q: EdPoint) -> EdPoint {
        let a = (p.y - p.x) * (q.y - q.x), b = (p.y + p.x) * (q.y + q.x)
        let c = p.t * Fe(2) * d * q.t, dd = p.z * Fe(2) * q.z
        let e = b - a, f = dd - c, g = dd + c, h = b + a
        return EdPoint(x: e * f, y: g * h, z: f * g, t: e * h)
    }
    static prefix func - (p: EdPoint) -> EdPoint { EdPoint(x: .zero - p.x, y: p.y, z: p.z, t: .zero - p.t) }
    static func * (p: EdPoint, n: [UInt64]) -> EdPoint {
        var r = zero
        for i in stride(from: 255, through: 0, by: -1) { r = r + r; if n[i / 64] >> UInt64(i % 64) & 1 == 1 { r = r + p } }
        return r
    }
    var encoded: Bytes {
        let i = z.inverse
        var out = Limbs.bytes((y * i).reduced)
        if (x * i).reduced[0] & 1 == 1 { out[31] |= 0x80 }
        return out
    }
    /// Any 64 bytes, modulo the group order.
    static func scalar(_ b: Bytes) -> [UInt64] {
        var r: [UInt64] = [0, 0, 0, 0]
        for i in stride(from: 511, through: 0, by: -1) {
            r = Limbs.add(r, r).0
            r[0] |= UInt64(b[i / 8] >> UInt8(i % 8) & 1)
            if Limbs.atLeast(r, order) { r = Limbs.sub(r, order).0 }
        }
        return r
    }
}

/// SPAKE2 as BoringSSL does it, the "Alice" side: both ends prove they know the code without ever sending it.
struct Spake2 {
    static func point(_ s: String) -> EdPoint { EdPoint(stride(from: 0, to: 64, by: 2).map { i in UInt8(s.dropFirst(i).prefix(2), radix: 16)! })! }
    static let m = point("5ada7e4bf6ddd9adb6626d32131c6b5c51a1e347a3478f53cfcf441b88eed12e")
    static let n = point("10e3df0ae37d8e7a99b5fe74b44672103dbddcbd06af680d71329a11693bc778")
    let message: Bytes
    private let hash: Bytes, code: [UInt64], secret: [UInt64], me: Bytes, other: Bytes

    init(_ password: Bytes, me: Bytes, other: Bytes) {
        var seed = Bytes(repeating: 0, count: 64)
        precondition(SecRandomCopyBytes(kSecRandomDefault, 64, &seed) == errSecSuccess)
        self.me = me; self.other = other
        hash = Bytes(SHA512.hash(data: password))
        // BoringSSL makes this a multiple of eight by adding the group order, and both sides have to do the same.
        var c = EdPoint.scalar(hash)
        while c[0] & 7 != 0 { c = Limbs.add(c, EdPoint.order).0 }
        code = c
        let s = EdPoint.scalar(seed)
        secret = (0..<4).map { s[$0] << 3 | ($0 > 0 ? s[$0 - 1] >> 61 : 0) }
        message = (EdPoint.base * secret + Self.m * code).encoded
    }
    func key(_ theirs: Bytes) throws -> Bytes {
        guard let p = EdPoint(theirs) else { throw AdbError.other("The pairing answer was not valid.") }
        let shared = ((p + -(Self.n * code)) * secret).encoded
        var all = Bytes()
        for part in [me, other, message, theirs, shared, hash] { all += little32(UInt32(part.count)) + [0, 0, 0, 0] + part }
        return Bytes(SHA512.hash(data: all))
    }
}

/// Android's "Pair device with pairing code": afterwards the machine accepts the key for Wireless debugging.
enum AdbPairing {
    private static let info = 8192

    static func pair(_ host: String, _ port: Int, code: String, key: AdbKey, seconds: Double = 15) throws {
        let tls = try AdbTls(Wire(host, port, seconds: seconds), key)
        let spake = Spake2(Bytes(code.utf8) + tls.export(Bytes("adb-label\0".utf8), 64), me: Bytes("adb pair client\0".utf8), other: Bytes("adb pair server\0".utf8))
        try tls.write([1, 0] + u32(spake.message.count) + spake.message)
        let raw = hkdfExpand(hmac(Bytes(repeating: 0, count: 32), try spake.key(answer(tls, 0))), Bytes("adb pairing_auth aes-128-gcm key".utf8), 16)
        let aes = SymmetricKey(data: raw), nonce = try AES.GCM.Nonce(data: Bytes(repeating: 0, count: 12))   // each direction uses its counter once
        let mine = [0] + Bytes(key.line.utf8)
        let sealed = try AES.GCM.seal(mine + Bytes(repeating: 0, count: info - mine.count), using: aes, nonce: nonce)
        let body = Bytes(sealed.ciphertext) + Bytes(sealed.tag)
        try tls.write([1, 1] + u32(body.count) + body)
        // With a wrong code Android simply hangs up here.
        let reply: Bytes
        do { reply = try answer(tls, 1) } catch AdbError.closed { throw AdbError.wrongCode }
        guard reply.count == info + 16, (try? AES.GCM.open(.init(nonce: nonce, ciphertext: reply.dropLast(16), tag: reply.suffix(16)), using: aes)) != nil else { throw AdbError.wrongCode }
    }

    private static func answer(_ tls: AdbTls, _ type: UInt8) throws -> Bytes {
        let head = try tls.read(6)
        guard head[0] == 1, head[1] == type else { throw AdbError.other("This is not an Android pairing service.") }
        let size = head[2...].reduce(0) { $0 << 8 | Int($1) }
        guard (1...info * 2).contains(size) else { throw AdbError.other("The pairing answer was not valid.") }
        return try tls.read(size)
    }
}
