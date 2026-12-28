import XCTest
@testable import OpenGMVoiceCore

final class PinnedHTTPSTests: XCTestCase {
    private let pin = String(repeating: "a2", count: 32)
    private let proofHash = String(repeating: "b1", count: 32)
    private let proof = "f604d40d664090b21f115f412819842189ceb7f0e46b5608eae1e17cc9ab7531"

    func testSignedDiscoveryMatchesPythonAndRejectsMismatches() throws {
        let valid: [String: Any] = ["version": 1, "port": 8766, "pin": pin, "proof": proof]
        func descriptor(_ replacements: [String: Any] = [:]) throws -> Data {
            try JSONSerialization.data(withJSONObject: valid.merging(replacements) { _, new in new })
        }
        let data = try descriptor()
        XCTAssertEqual(try PinnedHTTPS.helperPin(data, token: "sample-credential", port: 8765), pin)
        XCTAssertThrowsError(try PinnedHTTPS.helperPin(data, token: "other", port: 8765))
        XCTAssertThrowsError(try PinnedHTTPS.helperPin(data, token: "", port: 8765))
        XCTAssertThrowsError(try PinnedHTTPS.helperPin(data, token: "sample-credential", port: 8764))
        XCTAssertThrowsError(try PinnedHTTPS.helperPin(Data("{}".utf8), token: "sample-credential", port: 8765))
        for replacement: [String: Any] in [
            ["version": true], ["version": 0], ["port": "8766"], ["port": 8787], ["pin": pin.uppercased()],
            ["pin": String(pin.prefix(63))], ["pin": proofHash], ["proof": proofHash], ["proof": proof.uppercased()],
            ["proof": NSNull()], ["proof": String(repeating: "0", count: 65)]
        ] {
            XCTAssertThrowsError(try PinnedHTTPS.helperPin(descriptor(replacement), token: "sample-credential", port: 8765))
        }
    }

    func testNearbyConfirmationCodeUsesCertificatePairingIDAndProof() throws {
        let code = try PinnedHTTPS.verificationCode(pin: pin, id: "request-id", proofHash: proofHash)
        XCTAssertEqual(code, "D632 838B")
        XCTAssertNotEqual(try PinnedHTTPS.verificationCode(pin: proofHash, id: "request-id", proofHash: proofHash), code)
        XCTAssertNotEqual(try PinnedHTTPS.verificationCode(pin: pin, id: "another", proofHash: proofHash), code)
        XCTAssertNotEqual(try PinnedHTTPS.verificationCode(pin: pin, id: "request-id", proofHash: pin), code)
        XCTAssertThrowsError(try PinnedHTTPS.verificationCode(pin: pin, id: "", proofHash: proofHash))
        XCTAssertThrowsError(try PinnedHTTPS.verificationCode(pin: pin, id: "a:b", proofHash: proofHash))
        XCTAssertThrowsError(try PinnedHTTPS.verificationCode(pin: pin, id: "id", proofHash: "short"))
        XCTAssertThrowsError(try PinnedHTTPS.session(pin: ""))
    }

    func testCertificateBoundManualAndManagerOnlyInstallations() throws {
        let wrapped = "opengm1.\(pin).sample.token"
        let p = try Pairing(manager_url: "https://desk.local:5001/", manager_token: wrapped).validated()
        XCTAssertEqual(p.manager_pin, pin)
        XCTAssertEqual(p.manager_token, "sample.token")
        XCTAssertTrue(p.managerReady)
        XCTAssertFalse(p.helperReady)
        XCTAssertEqual(try Pairing.unpack(JSONEncoder().encode(p)), p)
        let fields: [String: Any] = ["host": "10.0.0.3", "manager_port": 5588, "manager_token": "sample", "manager_pin": pin]
        let installed = try Pairing.unpack(JSONSerialization.data(withJSONObject: fields)).validated()
        XCTAssertEqual(installed.managerAddress?.absoluteString, "https://10.0.0.3:5588")
        XCTAssertFalse(installed.helperReady)
        XCTAssertTrue(installed.managerReady)
        for bad in ["opengm1..sample", "opengm1.\(pin).", "opengm1.invalid.token", "opengm1.\(pin).\(wrapped)"] {
            XCTAssertThrowsError(try Pairing(manager_url: "https://desk.local", manager_token: bad).validated())
        }
        let old = Pairing(host: "10.0.0.3", helper_host: "gym.local", helper_token: "code", manager_url: "http://desk.local", manager_token: "sample")
        XCTAssertTrue(old.helperReady)
        XCTAssertTrue(old.needsSecurePairing)
        XCTAssertFalse(old.managerReady)
        XCTAssertThrowsError(try old.validated())
        XCTAssertThrowsError(try Pairing(helper_host: "gym.local", helper_port: 65535, helper_token: "sample").validated())
    }

    func testClientRejectsInvalidOriginsBeforeOpeningAnyConnection() async {
        let client = HelperClient(host: "127.0.0.1", port: 8765, token: "sample")
        defer { client.close() }
        for uri in ["http://127.0.0.1:8765/opengm-tls", "http://127.0.0.1:8766/state", "http://127.0.0.1:8765/state?token=test",
                    "http://someone@127.0.0.1:8765/state", "http://localhost:8765/state", "https://127.0.0.1:8765/state"] {
            do { _ = try await client.data(for: URLRequest(url: URL(string: uri)!)); XCTFail("Rejected URL was accepted") }
            catch { XCTAssertTrue(error is LinkError) }
        }
        do { _ = try await client.stream("unknown"); XCTFail("Unknown stream was accepted") }
        catch { XCTAssertTrue(error is LinkError) }
    }
}
