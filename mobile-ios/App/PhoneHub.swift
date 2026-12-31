import Foundation
#if canImport(OpenGMVoiceCore)
import OpenGMVoiceCore
#endif

/// Open Manager running inside this app, for a phone with no computer around. It opens no network port: each request goes straight
/// to it. The Speediance session it keeps is locked with a key from this device's Keychain. See phone-hub in the project.
enum PhoneHub {
    private typealias Start = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
    private typealias Call = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<UInt8>?, Int, UnsafePointer<CChar>,
                                             UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<CChar>?
    private static let lock = NSLock()
    private static var call: Call?
    private static var library: String { (Bundle.main.privateFrameworksPath ?? "") + "/opengmhub.framework/opengmhub" }

    /// Screen tests keep to their own sample computer unless they ask for the phone's Hub, which then starts empty.
    static let testing: Bool = {
        #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("-OpenGMUITesting")
        #else
        return false
        #endif
    }()
    /// False when the app was built without it.
    static let available = FileManager.default.fileExists(atPath: library) && (!testing || ProcessInfo.processInfo.environment["OPENGM_UI_PHONE_HUB"] != nil)

    /// One request. The first takes a moment longer, while the Hub starts.
    static func send(_ path: String, _ method: String, _ body: [String: Any]?, _ revision: String) async throws -> (Data, Int) {
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        return try await withCheckedThrowingContinuation { done in
            // Its own thread, because Python needs more stack than a shared one has and a request can take a while.
            let thread = Thread { done.resume(with: Result { try run(path, method, data, revision) }) }
            thread.stackSize = 8 << 20
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    private static func run(_ path: String, _ method: String, _ body: Data?, _ revision: String) throws -> (Data, Int) {
        let call = try started()
        var status: Int32 = 0, length = 0
        let answer: UnsafeMutablePointer<CChar>? = if let body {
            body.withUnsafeBytes { call(method, path, $0.bindMemory(to: UInt8.self).baseAddress, body.count, revision, &status, &length) }
        } else { call(method, path, nil, 0, revision, &status, &length) }
        guard let answer else { throw LinkError("The Hub on this device had a problem. Close the app and open it again.") }
        defer { free(answer) }
        guard status != 0 else { throw LinkError("The Hub on this device had a problem. Close the app and open it again.") }
        return (Data(bytes: answer, count: length), Int(status))
    }

    private static func started() throws -> Call {
        lock.lock(); defer { lock.unlock() }
        if let call { return call }
        func failed(_ why: String) -> LinkError { LinkError("The Hub on this device could not start. \(why)") }
        guard let handle = dlopen(library, RTLD_NOW | RTLD_LOCAL) else { throw failed(dlerror().map { String(cString: $0) } ?? "") }
        guard let start = dlsym(handle, "opengm_hub_start"), let ask = dlsym(handle, "opengm_hub_call") else { throw failed("Install the app again.") }
        let app = Bundle.main.bundlePath
        let data = try folder()
        if let problem = unsafeBitCast(start, to: Start.self)(app + "/python", app + "/hub", data.path, try key()) {
            defer { free(problem) }
            throw failed(String(cString: problem))
        }
        let ready = unsafeBitCast(ask, to: Call.self)
        call = ready
        return ready
    }

    /// Kept on this device and out of backups, because it holds training and health records.
    private static func folder() throws -> URL {
        let files = FileManager.default
        var url = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent(testing ? "hub-test" : "hub")
        if testing, ProcessInfo.processInfo.environment["OPENGM_UI_PHONE_HUB"] != "keep" { try? files.removeItem(at: url) }
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return url
    }

    private static func key() throws -> String {
        let store = PairingStore(account: testing ? "hub-key-test" : "hub-key")
        if let saved = store.load(), saved.count >= 32 { return String(decoding: saved, as: UTF8.self) }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw LinkError("This device could not make a key.") }
        let made = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        guard store.save(Data(made.utf8)) else { throw LinkError("Unlock this device and try again.") }
        return made
    }
}
