import Foundation

public struct FieldDebugMarker: Codable, Equatable, Sendable {
    public let offsetMs: Int
    public let label: String
    public let note: String
    public let clip: String?
    enum CodingKeys: String, CodingKey { case offsetMs = "offset_ms", label, note, clip }
}

/// Records what the app heard and did, so a missed command can be looked into. Audio is kept only while a
/// session is recording, stays on the phone, and leaves it only when the user shares the zip.
public final class FieldDebugSession {
    public private(set) var sessionId: String?
    public private(set) var markers: [FieldDebugMarker] = []
    public private(set) var pipelineEvents: [String] = []
    private var clips: [(name: String, wav: Data)] = []
    private var clipCount = 0
    private var startDate: Date?
    public var isRecording: Bool { startDate != nil }

    public init() {}

    @discardableResult public func start() -> String {
        let id = "fd-\(UUID().uuidString.prefix(8).lowercased())"
        sessionId = id
        startDate = Date()
        markers = []; pipelineEvents = []; clips = []; clipCount = 0
        log("session_started")
        return id
    }

    private var offset: Int { Int(Date().timeIntervalSince(startDate ?? Date()) * 1000) }

    public func log(_ event: String, _ detail: [String: Any] = [:]) {
        guard isRecording else { return }
        let o: [String: Any] = ["offset_ms": offset, "event": event, "detail": detail]
        if let d = try? JSONSerialization.data(withJSONObject: o, options: .sortedKeys) { pipelineEvents.append(String(decoding: d, as: UTF8.self)) }
    }

    /// Saves one utterance as a 16 kHz WAV and returns its name. Keeps the latest 200.
    @discardableResult public func addClip(_ samples: [Float]) -> String? {
        guard isRecording else { return nil }
        clipCount += 1
        let name = String(format: "audio/%04d.wav", clipCount)
        clips.append((name, Self.wav(samples)))
        if clips.count > 200 { clips.removeFirst() }
        return name
    }

    /// Flags the most recent utterance as a command that should have worked.
    public func addMarker(label: String = "missed", note: String = "") {
        guard isRecording else { return }
        markers.append(FieldDebugMarker(offsetMs: offset, label: label, note: note, clip: clips.last?.name))
    }

    public func buildBundleFiles(deviceInfo: [String: Any] = [:]) throws -> [String: Data] {
        guard let id = sessionId, let start = startDate else { return [:] }
        var device = deviceInfo
        #if os(iOS)
        let platform = "ios"
        #else
        let platform = "macos"
        #endif
        var manifest: [String: Any] = ["session_id": id, "started_at_ms": Int(start.timeIntervalSince1970 * 1000),
                                       "ended_at_ms": Int(Date().timeIntervalSince1970 * 1000),
                                       "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development", "platform": platform]
        for k in ["locale", "wake_word_enabled", "voice_guard_enabled", "connection_mode"] { if let v = device.removeValue(forKey: k) { manifest[k] = v } }
        var out = ["manifest.json": try JSONSerialization.data(withJSONObject: manifest, options: .prettyPrinted),
                   "device.json": try JSONSerialization.data(withJSONObject: device, options: .prettyPrinted),
                   "pipeline.log": Data(pipelineEvents.joined(separator: "\n").utf8),
                   "markers.json": try JSONEncoder().encode(markers)]
        for c in clips { out[c.name] = c.wav }
        return out
    }

    /// Ends the session and writes everything into one zip.
    public func stopAndExportZip(to directory: URL, deviceInfo: [String: Any] = [:]) throws -> URL? {
        guard let id = sessionId, isRecording else { return nil }
        let files = try buildBundleFiles(deviceInfo: deviceInfo)
        let url = directory.appendingPathComponent("field_debug_\(id).zip")
        #if os(iOS)
        try Self.zip(files).write(to: url, options: [.atomic, .completeFileProtection])
        #else
        // macOS CLI and desktop builds cannot always use iOS data protection.
        // Publish an owner-only file after the entire archive is written.
        let fm = FileManager.default
        let work = directory.appendingPathComponent(".debug-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let scratch = work.appendingPathComponent(url.lastPathComponent)
        try Self.zip(files).write(to: scratch, options: .withoutOverwriting)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: scratch.path)
        try fm.moveItem(at: scratch, to: url)
        #endif
        discard()
        return url
    }

    public func discard() {
        startDate = nil
        clips = []
        markers = []
        pipelineEvents = []
        sessionId = nil
    }

    public static func wav(_ x: [Float]) -> Data {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        d.append(Data("RIFF".utf8)); u32(36 + x.count * 2); d.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(1)
        u32(16000); u32(32000); u16(2); u16(16); d.append(Data("data".utf8)); u32(x.count * 2)
        for v in x { withUnsafeBytes(of: Int16(max(-1, min(1, v)) * 32767).littleEndian) { d.append(contentsOf: $0) } }
        return d
    }

    private static let crcTable: [UInt32] = (0..<256).map { i in (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 } }

    /// A plain zip without compression, which needs no extra library.
    static func zip(_ files: [String: Data]) -> Data {
        var out = Data(), directory = Data()
        func put<T: FixedWidthInteger>(_ v: T, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        for (name, body) in files.sorted(by: { $0.key < $1.key }) {
            let crc = ~body.reduce(UInt32.max) { crcTable[Int(($0 ^ UInt32($1)) & 255)] ^ ($0 >> 8) }
            let start = UInt32(out.count)
            var common = Data()
            put(UInt16(20), &common); put(UInt16(0x0800), &common); put(UInt16(0), &common); put(UInt16(0), &common); put(UInt16(0x21), &common)
            put(crc, &common); put(UInt32(body.count), &common); put(UInt32(body.count), &common)
            put(UInt16(name.utf8.count), &common); put(UInt16(0), &common)
            put(UInt32(0x04034b50), &out); out.append(common); out.append(Data(name.utf8)); out.append(body)
            put(UInt32(0x02014b50), &directory); put(UInt16(20), &directory); directory.append(common)
            put(UInt16(0), &directory); put(UInt16(0), &directory); put(UInt16(0), &directory); put(UInt32(0), &directory); put(start, &directory)
            directory.append(Data(name.utf8))
        }
        let at = UInt32(out.count)
        out.append(directory)
        put(UInt32(0x06054b50), &out); put(UInt16(0), &out); put(UInt16(0), &out); put(UInt16(files.count), &out); put(UInt16(files.count), &out)
        put(UInt32(directory.count), &out); put(at, &out); put(UInt16(0), &out)
        return out
    }
}
