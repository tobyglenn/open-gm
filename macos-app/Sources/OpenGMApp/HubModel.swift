import SwiftUI
#if os(macOS)
import AppKit
#endif

/// A value from the Web Manager's answers. Missing pieces read as empty, never crash.
struct J {
    let v: Any?
    init(_ v: Any? = nil) { self.v = v is NSNull ? nil : v }
    subscript(_ key: String) -> J { J((v as? [String: Any])?[key]) }
    subscript(_ i: Int) -> J { let a = v as? [Any] ?? []; return a.indices.contains(i) ? J(a[i]) : J() }
    var exists: Bool { v != nil }
    var text: String { v as? String ?? (v as? NSNumber)?.stringValue ?? "" }
    var number: Double {
        let result = (v as? NSNumber)?.doubleValue ?? Double(text) ?? 0
        return result.isFinite ? result : 0
    }
    var int: Int { Int(text) ?? (v as? NSNumber)?.intValue ?? 0 }
    var bool: Bool { (v as? NSNumber)?.boolValue ?? false }
    var list: [J] { (v as? [Any] ?? []).map { J($0) } }
    var texts: [String] { list.map(\.text) }
    var ints: [Int] { list.map(\.int) }
    var dict: [String: J] { (v as? [String: Any] ?? [:]).mapValues { J($0) } }
    /// A whole number with separators, as "1,240".
    var count: String { number.formatted(.number.precision(.fractionLength(0))) }
    /// A number without needless decimals, as "42.5" or "40".
    var short: String { number.formatted(.number.precision(.fractionLength(0...1))) }
    /// "2026-12-26T01:07" as "Dec 26".
    var day: String { J.date(text)?.formatted(.dateTime.month(.abbreviated).day()) ?? text }

    static func date(_ s: String) -> Date? {
        let p = s.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12)),
              iso(date) == s.prefix(10) else { return nil }
        return date
    }
    static func iso(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

struct HubError: LocalizedError {
    let errorDescription: String?
    var status = 0
}

/// A local request must never follow a redirect with a token or personal data.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Reads and changes what GM Hub shows, through the Web Manager running on this Mac. On a phone, through the Hub it is paired with.
@MainActor
final class HubModel: ObservableObject {
    static private(set) var web = ""
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func configure(_ address: String) {
        guard web != address else { return }
        web = address
        shared.resetSession()
    }

    /// How a phone reaches its Hub: path, method, body and the session it belongs to. Nil on the Mac, which asks its own Web Manager.
    typealias Sender = (_ path: String, _ method: String, _ body: [String: Any]?, _ revision: String) async throws -> (Data, Int)
    private static var sender: Sender?
    /// The Hub runs inside the phone app itself, with no computer.
    private(set) var onPhone = false
    static func connect(_ sender: Sender?, onPhone: Bool = false) {
        self.sender = sender
        shared.onPhone = onPhone
        shared.resetSession()
    }
    /// A finished export or file on a phone, ready for the share sheet.
    @Published var shared: URL?

    static let shared = HubModel()

    @Published private var answers: [String: J] = [:]
    @Published private(set) var generation = 0
    @Published var savingWorkout = false
    @Published var openingWorkout = false
    var connected: Bool { self["account"]["connected"].bool }
    var revision: String { self["account"]["session_revision"].text }

    func confirmClosingEditor(_ action: String) -> Bool {
        guard savingWorkout || (draft != nil && draft != savedDraft) else { return true }
        #if os(macOS)
        let alert = NSAlert()
        alert.messageText = savingWorkout ? "A workout is being saved." : "\(action) without saving your workout?"
        alert.informativeText = savingWorkout
            ? "Wait for Speediance to confirm the save before closing the editor."
            : "Changes to your open workout will be lost."
        alert.addButton(withTitle: "Cancel")
        if !savingWorkout { alert.addButton(withTitle: action).hasDestructiveAction = true }
        return alert.runModal() == .alertSecondButtonReturn
        #else
        if savingWorkout { say("Wait for Speediance to confirm the save first.", bad: true) }
        else { ask("Your open workout has changes that aren’t saved.", "Discard them") { self.draft = nil; self.savedDraft = nil } }
        return false
        #endif
    }

    private func resetSession() {
        let hadChanges = draft != nil && draft != savedDraft
        generation &+= 1
        answers.removeAll()
        draft = nil
        savedDraft = nil
        question = nil
        library.removeAll()
        synced = false
        noticeTask?.cancel()
        notice = ""
        if hadChanges { say("The Speediance session changed. The open draft was closed to keep it separate from the new session.", bad: true) }
    }

    func refreshAccount() async throws {
        let account = try await api("account")
        guard account["connected"].exists, ["kg", "lbs"].contains(account["unit"].text) else {
            throw HubError(errorDescription: "Open GM did not return account settings. Close it and open it again.")
        }
        if loaded("account"), revision != account["session_revision"].text ||
            connected != account["connected"].bool || self["account"]["unit"].text != account["unit"].text {
            resetSession()
        }
        answers["account"] = account
    }

    @Published var signingIn = false

    /// The Web Manager keeps the session, so its pages in the browser are signed in too. The password is not kept.
    func signIn(email: String, password: String, region: String) async throws {
        do { _ = try await api("account/login", "POST", ["email": email, "password": password, "region": region]) }
        catch is CancellationError {}  // the account was read again while Speediance was answering
        try await refreshAccount()
        guard connected else { throw HubError(errorDescription: "You are not signed in yet. Try again.") }
        say("Signed in to Speediance.")
    }

    /// Notices a sign-in made on the web pages, without a click here.
    func watchForSignIn() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled, loaded("account"), !connected, !signingIn { try? await refreshAccount() }
        }
    }

    @Published var draft: WorkoutDraft?   // the workout being edited, kept when you look at another page
    var savedDraft: WorkoutDraft?         // how it was when last saved
    @Published var syncNote = ""
    @Published var syncing = false
    private var synced = false
    @Published var working = 0
    @Published var notice = ""
    @Published var noticeIsBad = false
    @Published var question: Question?
    @Published var library: [String: String] = [:]   // exercise name to its Speediance number
    private var noticeTask: Task<Void, Never>?

    struct Question: Identifiable {
        let id = UUID()
        let title: String
        let button: String
        let action: () async throws -> Void
    }

    subscript(_ path: String) -> J { answers[path] ?? J() }
    func loaded(_ path: String) -> Bool { answers[path] != nil }

    static func decode(_ data: Data, status: Int) throws -> J {
        let answer = J(try? JSONSerialization.jsonObject(with: data))
        guard 200..<300 ~= status else {
            let detail = answer["error"].text
            throw HubError(errorDescription: detail.isEmpty ? "Web Manager returned an error (\(status))." : detail, status: status)
        }
        guard answer.exists else {
            throw HubError(errorDescription: "Web Manager returned an unexpected response. Check the result before trying again.")
        }
        return answer
    }

    /// A path starting with a slash is one of the web pages' own addresses.
    func api(_ path: String, _ method: String = "GET", _ body: [String: Any]? = nil) async throws -> J {
        if method != "GET", !loaded("account") { try await refreshAccount() }
        let current = generation
        if let sender = Self.sender {
            if let body, !JSONSerialization.isValidJSONObject(body) { throw HubError(errorDescription: "Check the values and try again.") }
            let (data, code) = try await sender(path.hasPrefix("/") ? path : "/api/v1/" + path, method, body, method == "GET" ? "" : revision)
            guard current == generation else { throw CancellationError() }
            if code == 409, method != "GET" { try? await refreshAccount() }
            return try Self.decode(data, status: code)
        }
        guard !Self.web.isEmpty, let url = URL(string: Self.web + (path.hasPrefix("/") ? "" : "/api/v1/") + path) else {
            throw HubError(errorDescription: "Start Web Manager on the Overview page.")
        }
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = method
        if method != "GET", !revision.isEmpty { req.setValue(revision, forHTTPHeaderField: "X-OpenGM-Session") }
        if let body {
            guard JSONSerialization.isValidJSONObject(body) else { throw HubError(errorDescription: "Check the values and try again.") }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await Self.session.data(for: req)
            guard current == generation else { throw CancellationError() }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 409, method != "GET" { try? await refreshAccount() }
            return try Self.decode(data, status: code)
        } catch let e as URLError where e.code != .cancelled {
            let next = method == "GET" ? "Start it again on the Overview page." : "Check whether the change was saved before trying again."
            throw HubError(errorDescription: "Web Manager did not answer. \(next)")
        }
    }

    /// A delayed response must not refill the cache after the account changes.
    func load(_ paths: String...) async throws {
        if paths.contains("account") { try await refreshAccount() }
        let current = generation
        try await withThrowingTaskGroup(of: (String, J).self) { group in
            for p in paths where p != "account" { group.addTask { (p, try await self.api(p)) } }
            for try await (p, answer) in group {
                guard current == generation else { throw CancellationError() }
                answers[p] = answer
            }
        }
    }

    func forget(_ path: String) { answers[path] = nil }

    /// Copies finished sessions from Speediance. Runs by itself once each time the app is opened.
    func syncHistory(again: Bool, then reload: () async throws -> Void) async throws {
        guard !syncing, again || !synced else { return }
        let current = generation
        syncing = true
        defer { syncing = false; syncNote = "" }
        var read = 0, left = 0
        repeat {
            try Task.checkCancellation()
            let r = try await api("history/sync", "POST")
            let remaining = r["remaining"].int
            guard r["read"].exists, r["remaining"].exists, remaining >= 0, left == 0 || remaining < left else {
                throw HubError(errorDescription: "History sync paused because no progress was reported. Try syncing again later.")
            }
            read += r["read"].int; left = remaining
            syncNote = left > 0 ? "Copying your sessions: \(read) done, \(left) to go." : ""
        } while left > 0
        try await reload()
        guard current == generation else { return }
        synced = true
        if again { say(read > 0 ? "\(read) session\(read == 1 ? "" : "s") copied." : "Your history is up to date.") }
    }

    /// Runs an action and shows what went wrong if it fails.
    func run(_ action: @escaping () async throws -> Void) { Task { await attempt(action) } }

    func attempt(_ action: () async throws -> Void) async {
        working += 1
        defer { working -= 1 }
        do { try await action() }
        catch is CancellationError {}
        catch let e as URLError where e.code == .cancelled {}
        catch { say(error.localizedDescription, bad: true) }
    }

    func say(_ text: String, bad: Bool = false) {
        noticeTask?.cancel()
        withAnimation { notice = text; noticeIsBad = bad }
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(bad ? 12 : 5))
            if !Task.isCancelled { withAnimation { notice = "" } }
        }
    }

    func ask(_ title: String, _ button: String, _ action: @escaping () async throws -> Void) { question = Question(title: title, button: button, action: action) }

    func loadLibrary() async throws {
        guard library.isEmpty else { return }
        let rows = try await api("library?limit=2000&hidden=1")["exercises"].list
        for (name, group) in Dictionary(grouping: rows, by: { $0["name"].text }) {
            for e in group {
                let id = e["exercise_id"].text
                library[group.count > 1 ? "\(name) (\(id))" : name] = id
            }
        }
    }

    func exerciseID(_ name: String) throws -> String {
        guard let id = library[name] else { throw HubError(errorDescription: "Pick an exercise from the list.") }
        return id
    }

    static func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }

    #if os(macOS)
    func openWeb(_ page: String) { if !Self.web.isEmpty, let u = URL(string: Self.web + page) { NSWorkspace.shared.open(u) } }
    #endif

    /// Asks where to save an export, then saves it.
    func export(_ path: String, as name: String) {
        #if os(iOS)
        run {
            guard let sender = Self.sender else { return }
            let current = self.generation
            let (data, code) = try await sender("/api/v1/" + path, "GET", nil, "")
            guard current == self.generation else { return }
            guard code == 200 else { _ = try Self.decode(data, status: code); return }
            try self.share(data, as: name)
        }
        #else
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let file = panel.url, let url = URL(string: Self.web + "/api/v1/" + path) else { return }
        run {
            let current = self.generation
            let (data, response) = try await Self.session.data(from: url)
            guard current == self.generation else { return }
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType != "text/html" else {
                let why = J(try? JSONSerialization.jsonObject(with: data))["error"]
                throw HubError(errorDescription: why.exists ? why.text : "Could not make that file.")
            }
            try data.write(to: file, options: .atomic)
            self.say("Saved \(file.lastPathComponent).")
        }
        #endif
    }

    #if os(iOS)
    func share(_ data: Data, as name: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("exports", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        shared = file
    }
    #endif
}
