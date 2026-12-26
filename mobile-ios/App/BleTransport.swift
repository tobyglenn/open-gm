import CoreBluetooth
import Foundation
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

/// Talks to the helper's Bluetooth service, with no Wi-Fi and no dongle. See LinkProtocol for the format.
final class BleTransport: NSObject, Transport, CBCentralManagerDelegate, CBPeripheralDelegate {
    let name = "Bluetooth"
    private let token: () -> String
    private let enabled: () -> Bool
    private let queue = DispatchQueue(label: "opengm.ble")
    // Everything below is touched on `queue` only.
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var nonce = ""
    private var nextId = 0
    private var inbox = LinkProtocol.Assembler()
    private var waits: [String: (Result<Void, Error>) -> Void] = [:]
    private var replies: [Int: (Result<[String: Any], Error>) -> Void] = [:]
    private var outgoing: [Data] = []
    private var retryAt = Date.distantPast
    private var connecting: Task<Void, Error>?

    init(token: @escaping () -> String, enabled: @escaping () -> Bool) { self.token = token; self.enabled = enabled }

    /// Asking for Bluetooth shows Apple's permission question, so it waits until a token is saved and Bluetooth is wanted.
    var available: Bool {
        guard enabled(), !token().isEmpty else { return false }
        return CBCentralManager.authorization != .denied && CBCentralManager.authorization != .restricted
    }

    func close() { queue.async { self.drop(LinkError("Bluetooth closed")) } }

    func request(_ method: String, _ path: String, body: [String: Any]?, timeout: TimeInterval) async throws -> [String: Any] {
        try await connected()
        let text = try body.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) } ?? ""
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<[String: Any], Error>) in
            queue.async {
                guard let p = self.peripheral, !self.nonce.isEmpty else { return c.resume(throwing: LinkError("Bluetooth dropped")) }
                self.nextId += 1
                let id = self.nextId
                self.replies[id] = { c.resume(with: $0) }
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    if let r = self.replies.removeValue(forKey: id) { r(.failure(LinkError("Bluetooth did not answer"))); self.drop(LinkError("Bluetooth did not answer")) }
                }
                let message = LinkProtocol.message(token: self.token(), nonce: self.nonce, id: id, method: method, path: path, body: text)
                // The size for writes without response is what fits in one packet; larger writes would be split up by iOS.
                let packets = LinkProtocol.split(message, packetSize: p.maximumWriteValueLength(for: .withoutResponse))
                let idle = self.outgoing.isEmpty
                self.outgoing += packets
                if idle { self.writeNext() }
            }
        }
    }

    private func writeNext() {
        guard let p = peripheral, let c = characteristics[CBUUID(string: LinkProtocol.request)], let packet = outgoing.first else { return }
        p.writeValue(packet, for: c, type: .withResponse)
    }

    private func drop(_ error: Error) {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil; nonce = ""; nextId = 0; outgoing = []; characteristics = [:]; inbox = LinkProtocol.Assembler()
        let w = waits, r = replies
        waits = [:]; replies = [:]
        w.values.forEach { $0(.failure(error)) }
        r.values.forEach { $0(.failure(error)) }
    }

    // Connecting

    private func connected() async throws {
        let task: Task<Void, Error> = queue.sync {
            if let t = connecting { return t }
            if peripheral != nil, !nonce.isEmpty { return Task {} }
            let t = Task { try await self.connect() }
            connecting = t
            return t
        }
        defer { queue.async { if self.connecting == task { self.connecting = nil } } }
        try await task.value
    }

    private func step(_ key: String, _ seconds: Double, _ what: String, _ start: @escaping () -> Void) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                self.waits[key] = { c.resume(with: $0) }
                self.queue.asyncAfter(deadline: .now() + seconds) { self.done(key, LinkError(what)) }
                start()
            }
        }
    }

    private func done(_ key: String, _ error: Error? = nil) {
        waits.removeValue(forKey: key)?(error.map { .failure($0) } ?? .success(()))
    }

    private func connect() async throws {
        guard queue.sync(execute: { Date() >= retryAt }) else { throw LinkError("Gym Monster not in Bluetooth range") }
        let service = CBUUID(string: LinkProtocol.service)
        do {
            if queue.sync(execute: { central?.state != .poweredOn }) {
                try await step("power", 5, "Bluetooth is off") {
                    if self.central == nil { self.central = CBCentralManager(delegate: self, queue: self.queue, options: [CBCentralManagerOptionShowPowerAlertKey: false]) }
                    else if self.central?.state == .poweredOn { self.done("power") }
                }
            }
            try await step("found", 6, "Gym Monster not found over Bluetooth") { self.central?.scanForPeripherals(withServices: [service]) }
            try await step("connected", 8, "Bluetooth connection failed") { if let p = self.peripheral { self.central?.connect(p) } }
            try await step("services", 8, "Bluetooth: no answer") { self.peripheral?.discoverServices([service]) }
            try await step("characteristics", 8, "Bluetooth: no answer") {
                guard let s = self.peripheral?.services?.first else { return self.done("characteristics", LinkError("Open GM Helper not found")) }
                self.peripheral?.discoverCharacteristics(nil, for: s)
            }
            try await step("subscribed", 4, "Bluetooth: could not subscribe") {
                if let c = self.characteristics[CBUUID(string: LinkProtocol.response)] { self.peripheral?.setNotifyValue(true, for: c) }
            }
            try await step("nonce", 4, "Bluetooth: handshake failed") {
                if let c = self.characteristics[CBUUID(string: LinkProtocol.nonce)] { self.peripheral?.readValue(for: c) }
            }
        } catch {
            queue.sync { self.central?.stopScan(); self.retryAt = Date().addingTimeInterval(5); self.drop(error) }
            throw error
        }
    }

    // Core Bluetooth callbacks, all on `queue`

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn { done("power") } else if c.state != .unknown && c.state != .resetting { done("power", LinkError("Bluetooth is off or not allowed")); drop(LinkError("Bluetooth is off")) }
    }
    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        guard waits["found"] != nil else { return }
        c.stopScan()
        peripheral = p
        p.delegate = self
        done("found")
    }
    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { done("connected") }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { done("connected", LinkError("Bluetooth connection failed")) }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { if p === peripheral { peripheral = nil; drop(LinkError("Bluetooth dropped")) } }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) { done("services", error) }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] { characteristics[c.uuid] = c }
        done("characteristics", error)
    }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) { done("subscribed", error) }
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        if let error { return drop(error) }
        if !outgoing.isEmpty { outgoing.removeFirst() }
        writeNext()
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let v = c.value else { return }
        if c.uuid == CBUUID(string: LinkProtocol.nonce) {
            nonce = String(decoding: v, as: UTF8.self)
            return done("nonce", nonce.isEmpty ? LinkError("Bluetooth: handshake failed") : nil)
        }
        guard let whole = inbox.add(v), let o = try? JSONSerialization.jsonObject(with: whole) as? [String: Any],
              let id = o["id"] as? Int, let reply = replies.removeValue(forKey: id) else { return }
        var body = o["body"] as? [String: Any] ?? [:]
        if let status = o["status"] as? Int, status >= 400 { body["ok"] = false; body["http_status"] = status }
        reply(.success(body))
    }
}
