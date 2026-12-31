import CryptoKit
import XCTest
@testable import OpenGMVoiceCore

/// Fixed numbers, and what the phone may do to the helper. Set OPENGM_LIVE_* to try it on a test device as well.
final class MachineSetupTests: XCTestCase {
    private func hex(_ b: Bytes) -> String { b.map { String(format: "%02x", $0) }.joined() }

    func testCurveNumbers() {
        XCTAssertEqual(hex(EdPoint.base.encoded), "58" + String(repeating: "66", count: 31))
        XCTAssertEqual((EdPoint.base * EdPoint.order).encoded, EdPoint.zero.encoded)
        // RFC 8032, test 1: secret key to public key.
        let secret = stride(from: 0, to: 64, by: 2).map { UInt8("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60".dropFirst($0).prefix(2), radix: 16)! }
        var h = Bytes(SHA512.hash(data: secret))
        h[0] &= 248; h[31] = h[31] & 127 | 64
        XCTAssertEqual(hex((EdPoint.base * Limbs.from(Bytes(h.prefix(32)))).encoded), "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
        // The two fixed points come from hashing these sentences, so a typing mistake in them cannot hide.
        for (name, point) in [("M", Spake2.m), ("N", Spake2.n)] {
            var v = sha256(Bytes("edwards25519 point generation seed (\(name))".utf8))
            while EdPoint(v) == nil { v = sha256(v) }
            XCTAssertEqual(v, point.encoded, "SPAKE2 point \(name)")
        }
        // RFC 5869, test 1.
        let prk = hmac((0..<13).map { UInt8($0) }, Bytes(repeating: 11, count: 22))
        XCTAssertEqual(hex(hkdfExpand(prk, (0xf0...0xf9).map { UInt8($0) }, 42)), "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")
    }

    func testFieldAgreesWithItself() {
        let near = Fe(v: [0xffff_ffff_ffff_ffff, .max, .max, .max])   // above the modulus on purpose
        XCTAssertEqual((near + near).reduced, (near * Fe(2)).reduced)
        XCTAssertEqual(near - near, .zero)
        XCTAssertEqual(Fe.zero - near + near, .zero)
        XCTAssertEqual(near * near.inverse, .one)
    }

    func testCertificateAndAndroidKey() throws {
        let key = try AdbKey(AdbKey.make(), name: "OpenGM")
        let cert = try XCTUnwrap(SecCertificateCreateWithData(nil, Data(key.certificate) as CFData))
        XCTAssertEqual(SecCertificateCopySubjectSummary(cert) as String?, "Open GM")
        let pub = try XCTUnwrap(SecCertificateCopyKey(cert))
        XCTAssertEqual(SecKeyGetBlockSize(pub), 256)
        XCTAssertEqual(Data(base64Encoded: String(key.line.split(separator: " ")[0]))?.count, 524)
        // With n = 2^2048 - 1, 2^4096 leaves 1, and the inverse part is 1.
        let easy = AdbKey.android(Bytes(repeating: 255, count: 256), [1, 0, 1])
        XCTAssertEqual(Bytes(easy[4..<8]), [1, 0, 0, 0])
        XCTAssertEqual(Bytes(easy[264..<520]), [1] + Bytes(repeating: 0, count: 255))
        XCTAssertEqual(Bytes(easy[520...]), [1, 0, 1, 0])
    }

    func testUpdatesOnlyWithTheWeightOff() {
        func r(_ state: [String: Any], _ version: String = "1.0.0", build: Int? = 33) -> HelperReading {
            HelperReading(health: ["version": version, "build": build as Any, "capabilities": ["accessibility": true, "touch": false, "self_care": true]], state: state)
        }
        XCTAssertTrue(r(["weight_on": false, "page": "lift"]).safeToUpdate)
        XCTAssertFalse(r(["weight_on": true, "page": "home"]).safeToUpdate)
        XCTAssertFalse(r(["weight_on": NSNull(), "page": "lift"]).safeToUpdate, "not known is not off")
        XCTAssertFalse(r([:]).safeToUpdate)
        XCTAssertTrue(r(["page": "home"]).safeToUpdate)
        XCTAssertTrue(r([:]).older(than: 34))
        XCTAssertFalse(r([:]).older(than: 33))
        XCTAssertFalse(r([:]).older(than: 32))
        XCTAssertFalse(r([:], "").older(than: 34))
        XCTAssertTrue(r([:], "1.4.19", build: nil).older(than: 32), "1.0.0 replaces the test versions numbered above it")
        XCTAssertFalse(r([:]).older(than: nil))
    }

    func testAddressesAndCodes() {
        for bad in ["8.8.8.8", "machine.local", "", "192.168.1.5; reboot"] { XCTAssertThrowsError(try MachineInstaller.check(bad)) }
        XCTAssertNoThrow(try MachineInstaller.check("192.168.1.5"))
        XCTAssertEqual(MachineInstaller.newCode().count, 16)
        XCTAssertNotEqual(MachineInstaller.newCode(), MachineInstaller.newCode())
        XCTAssertThrowsError(try MachineInstaller(key: AdbKey(AdbKey.make(), name: "t"), ports: { _, _ in [] }).install("192.168.1.5", port: 1, apk: Data(), token: "bad code; rm -rf /") { _ in })
    }

    func testLiveDevice() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["OPENGM_LIVE_CODE"], let pairPort = env["OPENGM_LIVE_PAIR_PORT"].flatMap(Int.init), let port = env["OPENGM_LIVE_PORT"].flatMap(Int.init),
              let apk = env["OPENGM_LIVE_APK"], let token = env["OPENGM_LIVE_TOKEN"] else { throw XCTSkip("Needs a test device.") }
        if env["OPENGM_LIVE_STRICT"] != nil {   // some emulators accept every key
            let stranger = MachineInstaller(key: try AdbKey(AdbKey.make(), name: "stranger"), ports: { _, _ in [] })
            XCTAssertThrowsError(try stranger.find("127.0.0.1", port: port)) { XCTAssertEqual($0 as? AdbError, .notPaired) }
        }
        let me = MachineInstaller(key: try AdbKey(AdbKey.make(), name: "OpenGM@test"), ports: { _, _ in [] })
        try me.pair("127.0.0.1", port: pairPort, code: code)
        let machine = try me.find("127.0.0.1", port: port)
        print("live: \(machine)")
        for n in 1...10 { do { _ = try me.find("127.0.0.1", port: port) } catch { print("live: visit \(n) ended with \(error)") } }
        XCTAssertTrue(try me.install("127.0.0.1", port: port, apk: Data(contentsOf: URL(fileURLWithPath: apk)), token: token) { print("live:", $0) })
    }
}
