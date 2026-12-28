import Foundation

/// Open Manager tells its owner when it is actually listening. No request, even
/// a health probe, is sent to an unrelated service occupying the usual port.
@MainActor
final class ManagerProcess {
    private let process = Process()
    private let input = Pipe()
    private let ready = Pipe()
    private let diagnostics = Pipe()

    var pid: Int32 { process.processIdentifier }
    var running: Bool { process.isRunning }

    /// Subscription sign-in belongs to the desktop user. A GUI launch may
    /// have only the system PATH and must not inherit provider API keys.
    nonisolated static func childEnvironment(_ source: [String: String]) -> [String: String] {
        var result = source.filter { name, _ in
            let key = name.uppercased()
            return !key.contains("API_KEY") && !key.hasSuffix("API_TOKEN")
                && !key.hasPrefix("OPENAI_") && !key.hasPrefix("ANTHROPIC_")
                && !key.hasPrefix("CLAUDE_CODE_OAUTH") && !key.hasPrefix("GEMINI_API_")
        }
        let home = source["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        result["HOME"] = home
        let paths = (source["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
        let extra = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.npm-global/bin"]
        result["PATH"] = (paths + extra.filter { !paths.contains($0) }).filter { $0.hasPrefix("/") }.joined(separator: ":")
        return result
    }

    nonisolated static func port(from line: String) -> Int? {
        guard line.hasPrefix("OPENGM_READY "), let num = UInt16(line.dropFirst(13)), num > 0 else { return nil }
        return Int(num)
    }

    /// The sign-in button and the local helper token must never go to an
    /// arbitrary web address supplied through a launch environment variable.
    nonisolated static func testingAddress(_ text: String) throws -> String {
        guard let parts = URLComponents(string: text), parts.scheme == "http",
              ["127.0.0.1", "localhost"].contains(parts.host ?? ""),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["", "/"].contains(parts.path), let port = parts.port, (1...65535).contains(port) else {
            throw HubError(errorDescription: "OPENGM_MANAGER_URL must be a local HTTP address with a port.")
        }
        return "http://127.0.0.1:\(port)"
    }

    func start(python: String, folder: String, environment: [String: String],
               port: Int = 5001, nearby: Bool,
               log: @escaping @MainActor (String) -> Void,
               stopped: @escaping @MainActor (ManagerProcess, Int32) -> Void) async throws -> Int {
        let script = URL(fileURLWithPath: folder).appendingPathComponent("tools/desktop_manager.py")
        guard FileManager.default.isExecutableFile(atPath: python), FileManager.default.fileExists(atPath: script.path) else {
            throw HubError(errorDescription: "The manager files are missing. Install the complete Open GM app or rebuild it from the project.")
        }
        process.executableURL = URL(fileURLWithPath: python)
        process.currentDirectoryURL = URL(fileURLWithPath: folder)
        process.arguments = ["-I", "-B", "-u", "-X", "utf8", script.path, "--port", String(port)] + (nearby ? ["--nearby"] : [])
        process.environment = Self.childEnvironment(environment)
        process.standardInput = input
        process.standardOutput = ready
        process.standardError = diagnostics
        diagnostics.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
            Task { @MainActor in log(line) }
        }
        process.terminationHandler = { [weak self] p in
            Task { @MainActor in
                guard let self else { return }
                stopped(self, p.terminationStatus)
            }
        }
        do { try process.run() }
        catch { diagnostics.fileHandleForReading.readabilityHandler = nil; throw error }
        let timeout = Task {
            try await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { stop() }
        }
        defer { timeout.cancel() }
        let reader = ready.fileHandleForReading
        let line = await Task.detached(priority: .userInitiated) { () -> String in
            var bytes: [UInt8] = []
            while bytes.count < 32, let next = try? reader.read(upToCount: 1)?.first {
                if next == 10 { return String(decoding: bytes, as: UTF8.self) }
                bytes.append(next)
            }
            return ""
        }.value
        guard let bound = Self.port(from: line), running else {
            stop()
            throw HubError(errorDescription: "Web Manager could not start. Check the Web Manager log and try again.")
        }
        return bound
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        if running { process.terminate() }
    }
}
