import Foundation

/// One Wireless debugging connection. Runs one thing at a time, which is all that setting up a machine needs.
final class AdbConnection {
    struct Result { let code: Int, out: String; var ok: Bool { code == 0 } }
    private struct Message { let command: UInt32, arg0: UInt32, arg1: UInt32, body: Bytes }
    private static func word(_ s: String) -> UInt32 { s.utf8.reversed().reduce(0) { $0 << 8 | UInt32($1) } }
    private static let cnxn = word("CNXN"), stls = word("STLS"), open = word("OPEN"), okay = word("OKAY"), wrte = word("WRTE"), clse = word("CLSE")
    private static let most = 1024 * 1024

    private let tls: AdbTls
    private var maxData = 4096, nextId: UInt32 = 1

    init(_ host: String, _ port: Int, key: AdbKey, seconds: Double = 10) throws {
        let wire = try Wire(host, port, seconds: seconds)
        try wire.write(Self.message(Self.cnxn, 0x0100_0001, UInt32(Self.most), Bytes("host::features=shell_v2,cmd".utf8)))
        guard try Self.next(wire.read).command == Self.stls else { throw AdbError.other("Use the port on the Wireless debugging page.") }
        try wire.write(Self.message(Self.stls, 0x0100_0000, 0))
        tls = try AdbTls(wire, key)
        let hello = try Self.next(tls.read)
        guard hello.command == Self.cnxn else { throw AdbError.other("The Gym Monster did not accept the connection.") }
        maxData = min(max(Int(hello.arg1), 4096), Self.most)
    }

    /// Runs a command as Android's shell user and waits for it.
    func shell(_ command: String, seconds: Double = 15) throws -> Result {
        var b = Bytes(), text = Bytes(), code = -1, p = 0
        try stream("shell,v2,raw:" + command, seconds) { b += $0 }
        while p + 5 <= b.count {
            let size = (0..<4).reduce(0) { $0 | Int(b[p + 1 + $1]) << (8 * $1) }, id = b[p]
            p += 5
            guard p + size <= b.count else { break }
            if id == 1 || id == 2 { text += b[p..<p + size] }
            if id == 3, size > 0 { code = Int(b[p]) }
            p += size
        }
        return Result(code: code, out: String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Installs or updates an app and keeps its data. The app is streamed and never stored on the machine.
    func install(_ apk: Data, progress: (Int) -> Void = { _ in }) throws -> Result {
        var answer = Bytes(), sent = 0
        try stream("exec:cmd package install -r -S \(apk.count)", 180, source: { size in
            let part = Bytes(apk[apk.startIndex + sent..<apk.startIndex + min(sent + size, apk.count)])
            sent += part.count
            progress(sent * 100 / max(apk.count, 1))
            return part
        }) { answer += $0 }
        let out = String(decoding: answer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(code: out.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "Success" } ? 0 : 1, out: out)
    }

    private func stream(_ service: String, _ seconds: Double, source: (Int) -> Bytes = { _ in [] }, sink: (Bytes) -> Void) throws {
        let id = nextId
        nextId += 1
        tls.limit(seconds)
        try tls.write(Self.message(Self.open, id, 0, Bytes(service.utf8) + [0]))
        var remote: UInt32 = 0, more = true
        while true {
            let m = try Self.next(tls.read)
            guard m.arg1 == id else { continue }   // left over from an earlier command
            if m.command == Self.okay {
                remote = m.arg0
                if more {
                    let part = source(min(maxData, 256 * 1024))
                    if part.isEmpty { more = false } else { try tls.write(Self.message(Self.wrte, id, remote, part)) }
                }
            } else if m.command == Self.wrte {
                sink(m.body)
                try tls.write(Self.message(Self.okay, id, m.arg0))
            } else if m.command == Self.clse {
                guard remote != 0 else { throw AdbError.other("The Gym Monster refused the command.") }
                return try tls.write(Self.message(Self.clse, id, m.arg0))
            }
        }
    }

    private static func next(_ take: (Int) throws -> Bytes) throws -> Message {
        let h = try take(24)
        func at(_ i: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(h[i * 4 + $1]) << UInt32(8 * $1) } }
        guard at(5) == ~at(0), at(3) <= UInt32(most) else { throw AdbError.other("This is not Android's Wireless debugging.") }
        return Message(command: at(0), arg0: at(1), arg1: at(2), body: at(3) == 0 ? [] : try take(Int(at(3))))
    }
    private static func message(_ command: UInt32, _ a: UInt32, _ b: UInt32, _ body: Bytes = []) -> Bytes {
        [command, a, b, UInt32(body.count), body.reduce(UInt32(0)) { $0 &+ UInt32($1) }, ~command].flatMap(little32) + body
    }
}

/// Puts Open GM Helper on a Gym Monster without a computer. The same lines are in shared-android/HelperShell.kt and the Mac app.
struct MachineInstaller {
    struct Machine: Equatable { let host: String, port: Int, name: String, helper: Bool }
    static let package = "com.opengm.helper"
    /// Android can undo it while it is still noticing a new app, so this looks again and repeats.
    static let screenControl = "s=com.opengm.helper/com.opengm.helper.SpeedianceAccessibilityService; for i in 1 2 3 4; do c=$(settings get secure enabled_accessibility_services); "
        + "case \"$c\" in *com.opengm.helper/*) ;; null|'') settings put secure enabled_accessibility_services $s;; *) settings put secure enabled_accessibility_services \"$c:$s\";; esac; settings put secure accessibility_enabled 1; sleep 2; case \"$(settings get secure enabled_accessibility_services)\" in *com.opengm.helper/*) exit 0;; esac; done; exit 1"
    static let startTouch = "u=$(pm list packages -U com.opengm.helper | sed -n 's/^package:com.opengm.helper uid://p'); p=$(pm path com.opengm.helper | head -1 | cut -d: -f2); "
        + "[ -n \"$u\" ] && [ -n \"$p\" ] && (CLASSPATH=$p setsid app_process / --nice-name=opengm-touch com.opengm.helper.TouchServer $u </dev/null >/dev/null 2>&1 &)"

    let key: AdbKey
    /// The ports a machine announces now. Asked again while waiting, because closed ones stay announced for a while.
    let ports: (_ host: String, _ pairing: Bool) -> [Int]
    var pause: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }

    static func newCode() -> String {
        let letters = Array("abcdefghijkmnpqrstuvwxyz23456789")
        return String((0..<16).map { _ in letters.randomElement()! })   // the system's secure generator
    }
    static func check(_ host: String) throws {
        var a = in_addr()
        #if targetEnvironment(simulator) || os(macOS)
        let loopback = false   // tests reach their device through this Mac
        #else
        let loopback = host.hasPrefix("127.")
        #endif
        guard inet_pton(AF_INET, host, &a) == 1, Endpoint.isLocal(host), !loopback else { throw AdbError.other("Use the Gym Monster's own Wi-Fi address, such as 192.168.1.20.") }
    }

    func pair(_ host: String, port: Int?, code: String) throws {
        try Self.check(host)
        for turn in 0..<4 {
            if turn > 0 { pause(1.5) }
            for p in port.map({ [$0] }) ?? ports(host, true) {
                do { return try AdbPairing.pair(host, p, code: code, key: key) } catch AdbError.refused {}
            }
        }
        throw AdbError.refused
    }

    private func open(_ host: String, _ port: Int?) throws -> (AdbConnection, Int) {
        try Self.check(host)
        if let port {
            do {
                // Nothing has been run yet when it closes this early, so trying once more is safe.
                do { return (try AdbConnection(host, port, key: key), port) } catch AdbError.closed { pause(1); return (try AdbConnection(host, port, key: key), port) }
            } catch AdbError.refused { throw AdbError.other("Check the port on the Wireless debugging page.") }
        }
        var last: Error?
        for _ in 0..<20 {
            for p in ports(host, false) {
                do { return (try AdbConnection(host, p, key: key, seconds: 6), p) }
                catch AdbError.notPaired { throw AdbError.notPaired }
                catch AdbError.refused { last = nil }
                catch { last = error }
            }
            pause(1)
        }
        throw last ?? AdbError.other("The Gym Monster did not announce its connection port. Enter the port from the Wireless debugging page by hand.")
    }

    func find(_ host: String, port: Int?) throws -> Machine {
        let (c, p) = try open(host, port)
        let name = try c.shell("echo $(getprop ro.product.manufacturer) $(getprop ro.product.model), Android $(getprop ro.build.version.release)")
        guard name.ok else { throw AdbError.other("The Gym Monster connected but did not answer.") }
        return Machine(host: host, port: p, name: name.out, helper: try c.shell("pm list packages " + Self.package).out.contains(Self.package))
    }

    /// Installs or updates the helper, gives it what it needs, and opens it with this pairing code. False when screen control has to be turned on by hand.
    func install(_ host: String, port: Int?, apk: Data, token: String, step: (String) -> Void) throws -> Bool {
        guard token.range(of: "^[A-Za-z0-9_-]{8,256}$", options: .regularExpression) != nil else { throw AdbError.other("The pairing code has characters that cannot be sent.") }
        let c = try open(host, port).0
        var shown = -1
        let r = try c.install(apk) { if $0 / 10 != shown { shown = $0 / 10; step("Installing Open GM Helper… \($0)%") } }
        guard r.ok else {
            throw AdbError.other(r.out.contains("UPDATE_INCOMPATIBLE") || r.out.contains("signatures do not match")
                ? "The helper on the Gym Monster comes from someone else, so it was left alone. Update it from where you got it."
                : "The helper did not install. \(r.out.split(separator: "\n").last ?? "")")
        }
        step("Turning on screen control…")
        _ = try c.shell("appops set \(Self.package) SYSTEM_ALERT_WINDOW allow")
        _ = try c.shell("pm grant \(Self.package) android.permission.WRITE_SECURE_SETTINGS")
        let screen = try c.shell(Self.screenControl).ok
        let opened = try c.shell("am start --activity-clear-top -n \(Self.package)/.SetupActivity --es pairing_token \(token)")
        guard opened.ok, !opened.out.contains("Error") else { throw AdbError.other("The helper installed but did not open. Open it on the Gym Monster, then try again.") }
        step("Starting touch control…")
        _ = try c.shell(Self.startTouch)
        return screen
    }

    func touch(_ host: String) throws {
        let r = try open(host, nil).0.shell(Self.startTouch)
        guard r.ok else { throw AdbError.other("Touch control did not start. \(r.out)") }
    }
}

/// What the helper on the machine says about itself, and what that allows.
struct HelperReading: Equatable {
    let version: String, build: Int, screen: Bool, touch: Bool, bluetooth: Bool, canOpen: Bool, selfCare: Bool, safeToUpdate: Bool

    init(health: [String: Any], state: [String: Any]) {
        let on = health["capabilities"] as? [String: Any] ?? [:]
        func has(_ k: String) -> Bool { on[k] as? Bool == true }
        version = health["version"] as? String ?? ""
        build = health["build"] as? Int ?? 0  // helpers from before 1.0.0 do not say
        screen = has("accessibility"); touch = has("touch"); bluetooth = has("bluetooth"); canOpen = has("remote_care"); selfCare = has("self_care")
        // An update takes the helper away for some seconds, so the weight has to be known to be off. Not known is not off.
        let weight = state["weight_on"] as? Bool
        safeToUpdate = weight == false || state["page"] as? String == "home" && weight != true
    }
    /// The version went back to 1.0.0, but the build number only ever goes up.
    func older(than packed: Int?) -> Bool {
        guard let packed, !version.isEmpty else { return false }
        return build < packed
    }
}
