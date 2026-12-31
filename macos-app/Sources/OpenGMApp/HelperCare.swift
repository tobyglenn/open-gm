import Foundation

/// Keeps the helper on the Gym Monster working without anyone going there: installs the version packed in this app, and
/// starts touch control again after the machine restarts. The helper opens Wireless debugging for a moment when asked, this
/// Mac connects with the pairing it already has, does the one job, and has it closed again.
@MainActor
final class HelperCare {
    struct Reading: Equatable {
        /// `build` only ever goes up, so it decides what is newer. Helpers from before 1.0.0 do not say theirs, which leaves 0.
        var version = "", build = 0, accessibility = false, touch = false, canOpen = false
        /// A newer helper brings touch control back by itself after a restart.
        var selfCare = false
        var page: String?, weightOn: Bool?, scanning = false

        /// An update takes the helper away for a few seconds, so the weight has to be known to be off. Not known is not off.
        var safeToUpdate: Bool { weightOn == false || page == "home" && weightOn != true }
    }

    enum Job: Equatable { case update, touch, pairing, showStickSetup }

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// What it works with, so it can be tested without a Gym Monster.
    struct Machine {
        var adb: @MainActor ([String], TimeInterval) async -> (Int32, String)
        var open: @MainActor (Bool) async -> Bool
        var endpoints: @MainActor () -> [String]
        var read: @MainActor () async -> Reading?
        var pause: @MainActor (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    }

    /// Android forgets a paired computer after 7 days without a connection.
    static let pairingAge: TimeInterval = 3 * 86_400

    static func job(_ r: Reading, packed: Int, lastConnection: Date?, now: Date = Date()) -> Job? {
        guard r.canOpen, !r.scanning, !r.version.isEmpty else { return nil }
        if r.build < packed, r.safeToUpdate { return .update }
        if r.accessibility, !r.touch, !r.selfCare { return .touch }
        if now.timeIntervalSince(lastConnection ?? .distantPast) > pairingAge { return .pairing }
        return nil
    }

    /// Seconds to wait after so many failures in a row.
    static func delay(afterFailures n: Int) -> TimeInterval { n == 0 ? 20 : [60, 180, 600, 1800][min(n, 4) - 1] }

    let machine: Machine
    let packed: Int
    let apk: String, startTouch: String, turnOnScreenControl: String

    init(machine: Machine, apk: String, packed: Int, startTouch: String, turnOnScreenControl: String) {
        self.machine = machine; self.apk = apk; self.packed = packed
        self.startTouch = startTouch; self.turnOnScreenControl = turnOnScreenControl
    }

    func run(_ job: Job) async throws {
        guard await machine.open(true) else { throw Problem("The Gym Monster did not open a connection for this Mac.") }
        do {
            let serial = try await connect()
            do { try await work(job, serial) } catch { await leave(serial); throw error }
            await leave(serial)
        } catch {
            _ = await machine.open(false)
            throw error
        }
    }

    private func leave(_ serial: String) async {
        _ = await machine.open(false)
        _ = await machine.adb(["disconnect", serial], 10)
    }

    /// The previous port can stay announced for minutes after it closed, so try each one until the machine itself answers.
    private func connect() async throws -> String {
        var refused = false
        for _ in 0..<20 {
            for serial in machine.endpoints() {
                let (_, out) = await machine.adb(["connect", serial], 10)
                if out.localizedCaseInsensitiveContains("authenticate") || out.localizedCaseInsensitiveContains("unauthorized") { refused = true }
                let (c, state) = await machine.adb(["-s", serial, "get-state"], 8)
                if c == 0, state.split(whereSeparator: \.isWhitespace).last == "device" { return serial }
                _ = await machine.adb(["disconnect", serial], 8)
            }
            await machine.pause(1.5)
        }
        throw Problem(refused ? "The Gym Monster no longer knows this Mac. Pair it again under Wi-Fi Pairing."
                              : "This Mac could not reach the Gym Monster. If it shows a question about debugging, choose Always allow.")
    }

    private func work(_ job: Job, _ serial: String) async throws {
        if job == .pairing { return }
        if job == .showStickSetup {
            guard let before = await machine.read(), before.page == "home", before.safeToUpdate,
                  !before.scanning, before.build > 0 else {
                throw Problem("Return to the Speediance home screen with resistance off and wait for the helper to update.")
            }
            let (code, output) = await machine.adb(["-s", serial, "shell", "am", "start", "-n", "com.opengm.helper/.HelperLauncherActivity"], 15)
            guard HelperInstaller.launched(code, output) else { throw Problem("Check USB access in Open GM Helper on the machine.") }
            return
        }
        if job == .update {
            guard let before = await machine.read(), before.safeToUpdate, !before.scanning else { throw Problem("The helper update waits until the weight is off.") }
            let (c, out) = await machine.adb(["-s", serial, "install", "-r", apk], 180)
            guard HelperInstaller.installed(c, out) else {
                throw Problem("The helper update did not install: \(out.components(separatedBy: .newlines).last { !$0.isEmpty } ?? "no answer")")
            }
            let updated = await wait(20) { $0.build == self.packed && ($0.accessibility || !before.accessibility) }
            if updated == nil, before.accessibility {  // Android can drop a service during an update; put back what was on
                _ = await machine.adb(["-s", serial, "shell", turnOnScreenControl], 15)
                guard await wait(10, until: { $0.build == self.packed && $0.accessibility }) != nil else {
                    throw Problem("The helper was updated but did not start again. Open Open GM Helper on the Gym Monster.")
                }
            }
            if !before.accessibility { return }
        }
        let (c, out) = await machine.adb(["-s", serial, "shell", startTouch], 15)
        guard c == 0, await wait(12, until: { $0.touch }) != nil else { throw Problem("Touch control did not start.\(out.isEmpty ? "" : " \(out)")") }
    }

    private func wait(_ tries: Int, until good: (Reading) -> Bool) async -> Reading? {
        for _ in 0..<tries {
            if let r = await machine.read(), good(r) { return r }
            await machine.pause(1)
        }
        return nil
    }
}
