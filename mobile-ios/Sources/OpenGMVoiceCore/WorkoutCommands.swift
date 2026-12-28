import Foundation

/// Every queued request is bound to a single route. An old voice result or a retry can
/// never switch from a practice session to the real machine, or vice versa.
@MainActor final class WorkoutCommands {
    typealias Action = (String, [String: Any])
    typealias Result = (ok: Bool, text: String)
    typealias Reply = (_ action: String, _ response: [String: Any], _ duration: TimeInterval) -> Void

    private let link: LinkRouter
    private var outstanding: [UUID: Task<Result, Never>] = [:]
    private var last: Task<Result, Never>?
    private var active = true
    private var revision = 0
    private let now: () -> TimeInterval
    var pending: Bool { !outstanding.isEmpty }

    init(link: LinkRouter, now: (() -> TimeInterval)? = nil) {
        self.link = link
        // The continuous clock includes sleep, so a suspended app cannot run an expired start.
        let epoch = ContinuousClock.now
        self.now = now ?? {
            let elapsed = epoch.duration(to: .now).components
            return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        }
    }

    private func dropWaiting() {
        revision += 1
        for task in outstanding.values { task.cancel() }
        outstanding.removeAll()
        last = nil
    }

    func close() {
        active = false
        dropWaiting()
        link.invalidate()
    }

    @discardableResult
    func submit(_ actions: [Action], reply: @escaping Reply = { _, _, _ in },
                finished: @escaping (Result) -> Void = { _ in }) -> Task<Result, Never> {
        let release = actions.first?.0 == "turn_off"
        let cancel = actions.contains { $0.0 == "cancel_command" }
        if release || cancel { dropWaiting() }
        let id = UUID(), stamp = revision, before = last, enqueued = now()
        let task = Task { () -> Result in
            defer {
                outstanding[id] = nil
                if outstanding.isEmpty { last = nil }
            }
            _ = await before?.value
            guard active, stamp == revision, !Task.isCancelled else { return (false, "Cancelled") }
            let result: Result
            if !release && !cancel && now() - enqueued > 5 {
                result = (false, "That command waited too long. Check the machine and try again.")
            } else {
                result = await execute(cancel ? [("cancel_command", [:])] : actions, reply: reply)
            }
            guard active, stamp == revision, !Task.isCancelled else { return (false, "Cancelled") }
            finished(result)
            return result
        }
        last = task
        outstanding[id] = task
        return task
    }

    private func execute(_ actions: [Action], reply: Reply) async -> Result {
        var lines: [String] = []
        guard !actions.isEmpty else { return (false, "No command to run.") }
        for (index, item) in actions.enumerated() {
            let (action, params) = item
            let began = now()
            let r: [String: Any]
            do {
                try Task.checkCancellation()
                if action == "turn_on" {
                    let state = try await link.state()
                    guard state["controller_ready"] as? Bool == true, let on = state["weight_on"] as? Bool else {
                        return (false, "Cannot confirm that the weight is off. Check the machine before starting.")
                    }
                    if on { return (true, "The weight is already on.") }
                    guard now() - began <= 5 else { return (false, "Connection was too slow to start safely. Check the machine and try again.") }
                }
                if action == "change_weight", let from = Self.number(params["from_weight"]) {
                    let state = try await link.state()
                    let unit = params["unit"] as? String ?? "lbs"
                    guard let current = Self.number(state["weight_value"]), let currentUnit = state["unit"] as? String,
                          abs(Self.pounds(current, currentUnit) - Self.pounds(from, unit)) <= 0.5 else {
                        return (false, "The starting weight does not match the machine. Nothing changed.")
                    }
                }
                try Task.checkCancellation()
                r = try await link.command(action, params: params)
            } catch is CancellationError { return (false, "Cancelled") }
            catch { r = ["ok": false, "detail": error.localizedDescription] }
            guard active, !Task.isCancelled else { return (false, "Cancelled") }
            reply(action, r, now() - began)
            lines.append(describeReply(action, r))
            guard r["ok"] as? Bool == true else { return (false, lines.joined(separator: "\n")) }
            if index < actions.count - 1 && !commandConfirmed(r) {
                lines.append("Next command skipped. Check the machine first.")
                return (false, lines.joined(separator: "\n"))
            }
            if ["turn_off", "turn_on"].contains(action) && !commandConfirmed(r) {
                lines.append("Use the machine’s own controls if needed.")
                return (false, lines.joined(separator: "\n"))
            }
        }
        return (true, lines.joined(separator: "\n"))
    }

    private static func pounds(_ weight: Double, _ unit: String) -> Double { unit == "kg" ? weight * 2.2046226 : weight }
    private static func number(_ raw: Any?) -> Double? {
        (raw as? NSNumber)?.doubleValue ?? (raw as? String).flatMap(Double.init)
    }
}
