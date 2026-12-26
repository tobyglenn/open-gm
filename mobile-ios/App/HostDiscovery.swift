import Foundation

struct DiscoveredHost: Identifiable, Equatable {
    let id: String
    let name: String
    let kind: String // "opengm_mac" | "gm_adb_connect" | "gm_adb_pair"
    let address: String
    let helperPort: Int
    let managerPort: Int
    let fingerprint: String
}

/// Automatic Bonjour/mDNS discovery for OpenGM Mac companions and Gym Monsters.
final class HostDiscovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    @Published private(set) var hosts: [DiscoveredHost] = []

    private var browsers: [NetServiceBrowser] = []
    private var browserKinds: [ObjectIdentifier: String] = [:]
    private var resolving: [NetService] = []
    private var serviceKinds: [ObjectIdentifier: String] = [:]
    private var foundMap: [String: DiscoveredHost] = [:]
    private var active = false

    func start() {
        guard !active else { return }
        active = true
        let targets: [(String, String)] = [
            ("_opengm._tcp.", "opengm_mac"),
            ("_adb-tls-connect._tcp.", "gm_adb_connect"),
            ("_adb-tls-pairing._tcp.", "gm_adb_pair")
        ]
        for (type, kind) in targets {
            let b = NetServiceBrowser()
            b.delegate = self
            browserKinds[ObjectIdentifier(b)] = kind
            browsers.append(b)
            b.searchForServices(ofType: type, inDomain: "local.")
        }
    }

    func stop() {
        active = false
        browsers.forEach { $0.stop() }
        browsers.removeAll()
        browserKinds.removeAll()
        resolving.forEach { $0.stop() }
        resolving.removeAll()
        serviceKinds.removeAll()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let kind = browserKinds[ObjectIdentifier(browser)] ?? "opengm_mac"
        serviceKinds[ObjectIdentifier(service)] = kind
        service.delegate = self
        resolving.append(service)
        service.resolve(withTimeout: 6.0)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let kind = browserKinds[ObjectIdentifier(browser)] ?? "opengm_mac"
        let key = "\(kind):\(service.name)"
        foundMap.removeValue(forKey: key)
        DispatchQueue.main.async {
            self.hosts = Array(self.foundMap.values)
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        let kind = serviceKinds[ObjectIdentifier(sender)] ?? "opengm_mac"
        let txtDict: [String: String] = {
            guard let data = sender.txtRecordData() else { return [:] }
            let raw = NetService.dictionary(fromTXTRecord: data)
            var out: [String: String] = [:]
            for (k, v) in raw {
                if let s = String(data: v, encoding: .utf8) { out[k] = s }
            }
            return out
        }()

        let ipv4 = txtDict["ipv4"] ?? extractIPv4(from: sender.addresses ?? [])
        guard !ipv4.isEmpty, !ipv4.hasPrefix("127.") else { return }

        let label = txtDict["name"].flatMap { $0.isEmpty ? nil : $0 } ?? sender.name
        let hPort = Int(txtDict["mock_port"] ?? "") ?? (sender.port > 0 ? sender.port : 18765)
        let mPort = Int(txtDict["manager_port"] ?? "") ?? 5001
        let fp = txtDict["fingerprint"] ?? ""
        let key = "\(kind):\(sender.name)"

        let item = DiscoveredHost(
            id: key, name: label, kind: kind, address: ipv4,
            helperPort: hPort, managerPort: mPort, fingerprint: fp
        )
        foundMap[key] = item
        DispatchQueue.main.async {
            self.hosts = Array(self.foundMap.values)
        }
        resolving.removeAll { $0 === sender }
    }

    private func extractIPv4(from addresses: [Data]) -> String {
        for data in addresses {
            var storage = sockaddr_storage()
            (data as NSData).getBytes(&storage, length: min(data.count, MemoryLayout<sockaddr_storage>.size))
            if Int32(storage.ss_family) == AF_INET {
                var addr = sockaddr_in()
                memcpy(&addr, &storage, MemoryLayout<sockaddr_in>.size)
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &addr.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    return String(cString: buf)
                }
            }
        }
        return ""
    }
}
