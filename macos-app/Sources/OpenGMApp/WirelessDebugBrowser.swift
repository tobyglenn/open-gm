import Foundation

/// Watches the Wi-Fi for Android devices with Wireless debugging on. The connect service is there whenever it is on;
/// the pairing service only while the box with the 6-digit code is open.
@MainActor
final class WirelessDebugBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    var onChange: (([DiscoveredDevice]) -> Void)?
    var onProblem: ((String) -> Void)?
    private var browsers: [NetServiceBrowser] = []
    private var services: [NetService] = []
    var running: Bool { !browsers.isEmpty }

    func start() {
        stop()
        for type in ["_adb-tls-pairing._tcp.", "_adb-tls-connect._tcp."] {
            let b = NetServiceBrowser()
            b.delegate = self
            b.searchForServices(ofType: type, inDomain: "local.")
            browsers.append(b)
        }
    }

    func stop() {
        browsers.forEach { $0.stop() }
        services.forEach { $0.stop() }
        browsers = []; services = []
        onChange?([])
    }

    private func publish() {
        onChange?(services.compactMap { s in
            let ips = s.addresses?.compactMap(Self.ipv4) ?? []
            guard s.port > 0, let ip = ips.first(where: { !$0.hasPrefix("169.254.") }) ?? ips.first else { return nil }
            return DiscoveredDevice(id: "\(s.name)-\(s.type)", serviceName: s.name, serviceType: s.type, endpoint: "\(ip):\(s.port)")
        })
    }

    nonisolated static func ipv4(_ data: Data) -> String? {
        guard data.count >= MemoryLayout<sockaddr_in>.size else { return nil }
        var a = sockaddr_in()
        _ = withUnsafeMutableBytes(of: &a) { data.copyBytes(to: $0) }
        guard a.sin_family == sa_family_t(AF_INET), let c = inet_ntoa(a.sin_addr) else { return nil }
        return String(cString: c)
    }

    // The browsers run on the main run loop, so these always arrive on the main thread.
    nonisolated func netServiceBrowser(_ b: NetServiceBrowser, didFind s: NetService, moreComing: Bool) {
        MainActor.assumeIsolated { services.append(s); s.delegate = self; s.resolve(withTimeout: 10) }
    }
    nonisolated func netServiceBrowser(_ b: NetServiceBrowser, didRemove s: NetService, moreComing: Bool) {
        MainActor.assumeIsolated { services.removeAll { $0.name == s.name && $0.type == s.type }; publish() }
    }
    nonisolated func netServiceBrowser(_ b: NetServiceBrowser, didNotSearch e: [String: NSNumber]) {
        MainActor.assumeIsolated { onProblem?("This Mac may not look at your network. Turn on OpenGM in System Settings → Privacy & Security → Local Network, then open OpenGM again.") }
    }
    nonisolated func netServiceDidResolveAddress(_ s: NetService) { MainActor.assumeIsolated { publish() } }
}
