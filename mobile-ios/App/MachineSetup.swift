import Combine
import Foundation
import Security
import UIKit

/// The machines Android's Wireless debugging announces on this Wi-Fi, with the ports they use now.
final class MachineFinder: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    /// Addresses that show a pairing code.
    @Published private(set) var codes: [String] = []
    private let types = ["_adb-tls-pairing._tcp.", "_adb-tls-connect._tcp."]
    private var browsers: [NetServiceBrowser] = [], resolving: [NetService] = []
    private var names = Set<[String]>()
    private var found: [[String]: (host: String, port: Int)] = [:]
    private let lock = NSLock()
    private var asked = 0
    private var active = false

    func start() {
        guard !active else { return }
        active = true
        for type in types {
            let b = NetServiceBrowser()
            b.delegate = self
            browsers.append(b)
            b.searchForServices(ofType: type, inDomain: "local.")
        }
    }
    func stop() {
        active = false
        browsers.forEach { $0.delegate = nil; $0.stop() }
        resolving.forEach { $0.delegate = nil; $0.stop() }
        browsers = []; resolving = []; names = []
        lock.withLock { found = [:] }
        codes = []
    }

    /// Android keeps the name and changes the port each time, so the address is asked for again and again.
    func again() {
        guard active else { return }
        for n in names { resolve(NetService(domain: "local.", type: n[0], name: n[1])) }
    }

    /// For the installer, which waits away from the main thread.
    func ports(_ host: String, _ pairing: Bool) -> [Int] {
        DispatchQueue.main.async {
            self.asked += 1
            if self.asked % 8 == 0 { self.stop(); self.start() } else { self.again() }
        }
        return lock.withLock { found.filter { $0.key[0] == types[pairing ? 0 : 1] && $0.value.host == host }.map(\.value.port) }
    }

    private func resolve(_ s: NetService) {
        s.delegate = self
        resolving.append(s)
        s.resolve(withTimeout: 3)
    }
    private func publish() {
        let now = Set(lock.withLock { found.filter { $0.key[0] == types[0] }.map(\.value.host) }).sorted()
        if now != codes { codes = now }
    }
    private func key(_ s: NetService) -> [String] { [s.type, s.name] }

    func netServiceBrowser(_ b: NetServiceBrowser, didFind s: NetService, moreComing: Bool) {
        guard active else { return }
        names.insert(key(s))
        resolve(s)
    }
    func netServiceBrowser(_ b: NetServiceBrowser, didRemove s: NetService, moreComing: Bool) {
        names.remove(key(s))
        _ = lock.withLock { found.removeValue(forKey: key(s)) }
        publish()
    }
    func netServiceDidResolveAddress(_ s: NetService) {
        defer { resolving.removeAll { $0 === s } }
        guard active, names.contains(key(s)), s.port > 0 else { return }
        for data in s.addresses ?? [] {
            var a = sockaddr_in()
            guard data.count >= MemoryLayout<sockaddr_in>.size else { continue }
            _ = withUnsafeMutableBytes(of: &a) { data.copyBytes(to: $0) }
            guard Int32(a.sin_family) == AF_INET, let text = inet_ntoa(a.sin_addr) else { continue }
            let host = String(cString: text)
            guard (try? MachineInstaller.check(host)) != nil else { continue }
            lock.withLock { found[key(s)] = (host, s.port) }
            return publish()
        }
    }
    func netService(_ s: NetService, didNotResolve error: [String: NSNumber]) { resolving.removeAll { $0 === s } }
}

/// The helper packed with this copy of the app. A copy from the App Store comes without it.
enum PackedHelper {
    /// As the helper's build writes it: version, then build number.
    private static let facts: [String] = {
        guard Bundle.main.url(forResource: "open-gm-helper", withExtension: "apk") != nil,
              let u = Bundle.main.url(forResource: "open-gm-helper", withExtension: "version") else { return [] }
        let v = ((try? String(contentsOf: u, encoding: .utf8)) ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        return v.count == 2 ? v : []
    }()
    static var version: String? { facts.first }
    static var build: Int? { facts.last.flatMap(Int.init) }
    static func apk() throws -> Data {
        guard let u = Bundle.main.url(forResource: "open-gm-helper", withExtension: "apk") else { throw AdbError.other("This copy of Open GM came without the helper.") }
        return try Data(contentsOf: u, options: .mappedIfSafe)
    }
}

/// Setting up a Gym Monster from this phone, and looking after it later.
@MainActor final class MachineSetup: ObservableObject {
    let finder = MachineFinder()
    @Published var step = 1
    @Published var logo = false
    @Published var byHand = false
    @Published var host = ""
    @Published var pairPort = ""
    @Published var connectPort = ""
    @Published var code = ""
    @Published var pick = ""
    @Published private(set) var busy = false
    @Published private(set) var note = ""
    @Published private(set) var good = true
    @Published private(set) var machine: MachineInstaller.Machine?
    @Published private(set) var reading: HelperReading?
    @Published private(set) var scan: [String: Any]?
    private let remote: Remote
    private var typedPort: Int?
    private var client: HelperClient?
    private var clientFor: Pairing?
    private var timer: Timer?
    private var found: AnyCancellable?

    init(remote: Remote) {
        self.remote = remote
        found = finder.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        if !remote.pairing.helper_host.isEmpty, remote.pairing.helperReady { step = 5 }
    }

    var paired: Bool { !remote.pairing.helper_host.isEmpty && remote.pairing.helperReady }
    var target: String { byHand ? host.trimmingCharacters(in: .whitespaces) : finder.codes.contains(pick) ? pick : finder.codes.first ?? "" }

    func appear() {
        finder.start()
        UIApplication.shared.isIdleTimerDisabled = true
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        tick()
    }
    func disappear() {
        timer?.invalidate(); timer = nil
        finder.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        client?.close(); client = nil; clientFor = nil
        code = ""
    }
    private func tick() {
        guard !busy else { return }
        if step == 2 { finder.again() }
        if step >= 4 { Task { await look() } }
    }

    func say(_ text: String, _ ok: Bool = true) { note = text; good = ok }
    func go(_ n: Int) { if !busy { step = n; note = "" } }

    // The helper

    private func ask(_ method: String, _ path: String, _ body: [String: Any]? = nil, seconds: Double = 6) async throws -> [String: Any] {
        let p = remote.pairing
        if clientFor != p { client?.close(); client = HelperClient(host: p.helper_host, port: p.helper_port, token: p.helper_token, encrypted: p.helper_encrypted); clientFor = p }
        guard let client else { throw AdbError.other("Connect to the Gym Monster first.") }
        var r = URLRequest(url: client.baseURL.appendingPathComponent(path), timeoutInterval: seconds)
        r.httpMethod = method
        if let body { r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await client.data(for: r)
        return try DirectRequests.json(data, response, name: "Open GM Helper")
    }
    private func read() async -> HelperReading? {
        guard let health = try? await ask("GET", "health"), health["status"] as? String == "ok", let state = try? await ask("GET", "state") else { return nil }
        return HelperReading(health: health, state: state)
    }
    /// Reads only. It never sends a command that could change resistance.
    private func look() async {
        guard !remote.settings.demo, paired else { return }
        let r = await read()
        var s: [String: Any]?
        if r?.screen == true { s = try? await ask("GET", "scan"); if s?["state"] == nil { s = nil } }
        guard !busy else { return }
        if reading != r { reading = r }
        if (scan as NSDictionary?) != (s as NSDictionary?) { scan = s }
    }

    // The work

    private func work(_ start: String, _ job: @escaping () async throws -> Void) {
        guard !busy else { return }
        guard !remote.settings.demo else { return say("Leave Demo Mode first.", false) }
        busy = true
        say(start)
        Task {
            do { try await job() } catch { say(error.localizedDescription, false) }
            busy = false
            tick()
        }
    }
    private nonisolated static func away<T>(_ job: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result { try job() }) } }
    }
    private func installer() throws -> MachineInstaller {
        let finder = finder
        return MachineInstaller(key: try Self.key(), ports: { finder.ports($0, $1) })
    }
    /// Made once and kept in this device's Keychain.
    private static func key() throws -> AdbKey {
        let tag = Data("com.imobuild.opengmvoice.wireless-debugging".utf8)
        var item: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: tag, kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                    kSecAttrKeyClass as String: kSecAttrKeyClassPrivate, kSecReturnRef as String: true]
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let item, CFGetTypeID(item) == SecKeyGetTypeID() { return try AdbKey(item as! SecKey, name: "OpenGM@phone") }
        guard status == errSecItemNotFound else { throw AdbError.other("Unlock this device and try again.") }
        return try AdbKey(AdbKey.make(attributes: [kSecPrivateKeyAttrs as String: [kSecAttrIsPermanent as String: true, kSecAttrApplicationTag as String: tag,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String: Any]]), name: "OpenGM@phone")
    }

    func pair() {
        let digits = code.filter(\.isNumber), to = target, hand = byHand
        guard digits.count == 6 else { return say("The code has 6 digits.", false) }
        guard !to.isEmpty else { return say("The Gym Monster is not showing a code yet. Open “Pair device with pairing code” and leave it open.", false) }
        func port(_ s: String) -> Int? { Int(s.trimmingCharacters(in: .whitespaces)).flatMap { (1...65535).contains($0) ? $0 : nil } }
        if hand, port(pairPort) == nil || !connectPort.isEmpty && port(connectPort) == nil { return say("Check the port numbers.", false) }
        let first = hand ? port(pairPort) : nil
        typedPort = hand ? port(connectPort) : nil
        let second = typedPort
        work("Pairing…") { [self] in
            let i = try installer()
            try await Self.away { try i.pair(to, port: first, code: digits) }
            say("Paired. Connecting…")
            machine = try await Self.away { try i.find(to, port: second) }
            code = ""; step = 3
            say("Connected to \(machine?.name ?? to).")
        }
    }
    func connectAgain() {
        let to = remote.pairing.helper_host
        typedPort = nil
        work("Connecting…") { [self] in
            let i = try installer()
            machine = try await Self.away { try i.find(to, port: nil) }
            step = 3
            say("Connected to \(machine?.name ?? to).")
        }
    }

    func install() {
        guard let m = machine else { return }
        var next = remote.pairing
        let same = next.helper_host == m.host && !next.helper_token.isEmpty
        if !same { next.helper_host = m.host; next.helper_port = 8765; next.helper_encrypted = false; next.helper_token = MachineInstaller.newCode() }   // the same machine keeps its code
        next.host_name = String(m.name.prefix(80))
        let pairing = next, port = typedPort ?? m.port
        work("Installing Open GM Helper…") { [self] in
            let screen = try await putHelper(m.host, port, pairing.helper_token)
            do { try remote.savePairing(pairing) } catch { throw AdbError.other("Installed, but this phone could not save the pairing. \(error.localizedDescription)") }
            step = 4
            say(screen ? "The helper is installed and this phone is paired." : "Installed. Now turn on screen control on the Gym Monster.", screen)
        }
    }
    private func putHelper(_ host: String, _ port: Int?, _ token: String) async throws -> Bool {
        let i = try installer(), apk = try PackedHelper.apk()
        return try await Self.away { try i.install(host, port: port, apk: apk, token: token) { text in Task { @MainActor in if self.busy { self.say(text) } } } }
    }

    /// The helper opens Wireless debugging for a moment, this phone does one job, and it is closed again.
    private func visit(_ job: () async throws -> Void) async throws {
        let opened = try await ask("POST", "debugging", ["enabled": true], seconds: 15)
        guard opened["ok"] as? Bool == true else { throw AdbError.other(opened["detail"] as? String ?? opened["error"] as? String ?? "The Gym Monster did not open a connection.") }
        let result: Error?
        do { try await job(); result = nil } catch { result = error }
        _ = try? await ask("POST", "debugging", ["enabled": false], seconds: 15)
        if let result { throw result }
    }
    private static let waits = "Turn the weight off or go to Speediance's home page first."

    func update() {
        guard reading?.safeToUpdate == true else { return say(Self.waits, false) }
        work("Updating the helper…") { [self] in
            try await visit {
                guard await self.read()?.safeToUpdate == true else { throw AdbError.other(Self.waits) }
                _ = try await self.putHelper(self.remote.pairing.helper_host, nil, self.remote.pairing.helper_token)
                for _ in 0..<25 {
                    try await Task.sleep(for: .seconds(1))
                    if let r = await self.read(), r.build == PackedHelper.build { self.reading = r; return }
                }
                throw AdbError.other("The helper was updated but has not answered yet. Open Open GM Helper on the Gym Monster.")
            }
            say("The helper is up to date.")
        }
    }
    func startTouch() {
        let to = remote.pairing.helper_host
        work("Starting touch control…") { [self] in
            // A helper that is already set up for it does this by itself.
            if reading?.selfCare == true, let r = try? await ask("POST", "touch/start", [:], seconds: 60), r["ok"] as? Bool == true { return say("Touch control is on.") }
            let i = try installer()
            try await visit {
                try await Self.away { try i.touch(to) }
                for _ in 0..<12 { try await Task.sleep(for: .seconds(1)); if await self.read()?.touch == true { return } }
                throw AdbError.other("Touch control did not start.")
            }
            say("Touch control is on.")
        }
    }
    func startScan(all: Bool) {
        work("Starting the scan…") { [self] in
            let r = try await ask("POST", "scan", ["only_current": !all])
            guard r["ok"] as? Bool == true else { throw AdbError.other(r["detail"] as? String ?? r["error"] as? String ?? "The scan did not start.") }
            scan = r
            say("Scanning. You can watch it on the Gym Monster.")
        }
    }
    func stopScan() { Task { _ = try? await ask("DELETE", "scan"); await look() } }
}
