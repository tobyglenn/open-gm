import CoreBluetooth
import Foundation
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

/// Talks to the helper's Bluetooth service, with no Wi-Fi and no dongle. See LinkProtocol for the format.
// Mutable connection state and all Core Bluetooth callbacks are confined to the serial queue.
final class BleTransport: NSObject, Transport, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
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
    private var stepIDs: [String: UUID] = [:]
    private var retired = false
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

    func close() {
        queue.async {
            self.retired = true
            self.central?.stopScan()
            self.connecting?.cancel()
            self.drop(LinkError("Bluetooth closed"))
            self.central?.delegate = nil
        }
    }

    func request(_ method: String, _ path: String, body: [String: Any]?, timeout: TimeInterval) async throws -> [String: Any] {
        let began = ContinuousClock.now
        try await connected()
        try Task.checkCancellation()
        let action = body?["action"] as? String
        if method == "POST", path == "/command", action != "turn_off", action != "cancel_command",
           began.duration(to: .now) >= .seconds(5) {
            throw LinkError("Command expired while connecting. Check the machine first.")
        }
        let text = try body.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) } ?? ""
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<[String: Any], Error>) in
            queue.async {
                guard !self.retired, let p = self.peripheral, !self.nonce.isEmpty else { return c.resume(throwing: LinkError("Bluetooth dropped")) }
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
        if let p = peripheral { p.delegate = nil; central?.cancelPeripheralConnection(p) }
        // Ids are never reused. An old reply deadline cannot cancel a new command after reconnect.
        peripheral = nil; nonce = ""; outgoing = []; characteristics = [:]; inbox = LinkProtocol.Assembler()
        let w = waits, r = replies
        waits = [:]; stepIDs = [:]; replies = [:]
        w.values.forEach { $0(.failure(error)) }
        r.values.forEach { $0(.failure(error)) }
    }

    // Connecting

    private func connected() async throws {
        let task: Task<Void, Error> = queue.sync {
            if retired { return Task { throw CancellationError() } }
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
                guard !self.retired else { return c.resume(throwing: CancellationError()) }
                let id = UUID()
                self.stepIDs[key] = id
                self.waits[key] = { c.resume(with: $0) }
                self.queue.asyncAfter(deadline: .now() + seconds) {
                    if self.stepIDs[key] == id { self.done(key, LinkError(what)) }
                }
                start()
            }
        }
    }

    private func done(_ key: String, _ error: Error? = nil) {
        stepIDs[key] = nil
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
                guard let s = self.peripheral?.services?.first(where: { $0.uuid == service }) else {
                    return self.done("characteristics", LinkError("Update Open GM Helper for secure Bluetooth."))
                }
                self.peripheral?.discoverCharacteristics(nil, for: s)
            }
            try await step("subscribed", 30, "Check the Bluetooth pairing prompts and update Open GM Helper.") {
                if let c = self.characteristics[CBUUID(string: LinkProtocol.response)] { self.peripheral?.setNotifyValue(true, for: c) }
            }
            try await step("nonce", 20, "Check the Bluetooth pairing prompts on both devices.") {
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
    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { if p === peripheral { done("connected") } }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { if p === peripheral { done("connected", LinkError("Bluetooth connection failed")) } }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { if p === peripheral { peripheral = nil; drop(LinkError("Bluetooth dropped")) } }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) { if p === peripheral { done("services", error) } }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard p === peripheral, s.uuid == CBUUID(string: LinkProtocol.service) else { return }
        for c in s.characteristics ?? [] { characteristics[c.uuid] = c }
        done("characteristics", error)
    }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) { if p === peripheral { done("subscribed", error) } }
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral else { return }
        if let error { return drop(error) }
        if !outgoing.isEmpty { outgoing.removeFirst() }
        writeNext()
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral else { return }
        if let error { drop(error); return }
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
