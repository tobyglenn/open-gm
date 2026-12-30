import CoreAudio
import Foundation

struct AudioInputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let name: String
    let uid: String
    /// Something you connect: USB or Bluetooth.
    let external: Bool
}

/// Which microphone this Mac listens with. macOS often keeps its old input when a
/// USB microphone is connected, so Open GM notices new ones itself.
struct MicChoice: Codable, Equatable {
    /// nil is automatic. Kept by its lasting ID, because the number changes on every connection.
    private(set) var chosen: String?
    private(set) var chosenName: String?
    /// Microphones connected after the first run, newest last.
    private(set) var adopted: [String] = []
    /// Webcams, displays and docks that were already there. They come and go when the Mac sleeps.
    private(set) var usual: [String]?

    mutating func choose(_ device: AudioInputDevice?) {
        chosen = device?.uid
        chosenName = device?.name
    }

    mutating func noticed(_ devices: [AudioInputDevice], before: [AudioInputDevice]) {
        let external = devices.filter(\.external).map(\.uid)
        guard let known = usual else {
            usual = external
            return
        }
        for uid in external where !known.contains(uid) && !before.contains(where: { $0.uid == uid }) {
            adopted.removeAll { $0 == uid }
            adopted.append(uid)
        }
        adopted = adopted.suffix(12)
    }

    /// nil means whatever macOS uses.
    func active(_ devices: [AudioInputDevice]) -> AudioInputDevice? {
        if let chosen, let device = devices.first(where: { $0.uid == chosen }) { return device }
        for uid in adopted.reversed() {
            if let device = devices.first(where: { $0.uid == uid }) { return device }
        }
        return nil
    }

    func missingChoice(_ devices: [AudioInputDevice]) -> String? {
        guard let chosen, !devices.contains(where: { $0.uid == chosen }) else { return nil }
        return chosenName ?? "Your microphone"
    }

    static let key = "microphoneChoice"
    static func load(_ store: UserDefaults = .standard) -> MicChoice {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode(MicChoice.self, from: $0) } ?? MicChoice()
    }
    func save(_ store: UserDefaults = .standard) { store.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}

enum MicHardware {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var place = address(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &place, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func text(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var place = address(selector), value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &place, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func hasInput(_ id: AudioObjectID) -> Bool {
        var place = address(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &place, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &place, 0, nil, &size, raw) == noErr else { return false }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).contains { $0.mNumberChannels > 0 }
    }

    static var defaultInput: AudioDeviceID { number(system, kAudioHardwarePropertyDefaultInputDevice) ?? 0 }

    static func devices() -> [AudioInputDevice] {
        var place = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &place, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &place, 0, nil, &size, &ids) == noErr else { return [] }
        let standard = defaultInput
        return ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).compactMap { id in
            guard hasInput(id), let name = text(id, kAudioObjectPropertyName),
                  let uid = text(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("CADefaultDeviceAggregate") else { return nil }  // made by macOS while an app listens
            let link = number(id, kAudioDevicePropertyTransportType)
            // Loopback drivers such as BlackHole carry the Mac's own sound, not a voice.
            if link == kAudioDeviceTransportTypeVirtual && id != standard { return nil }
            return AudioInputDevice(id: id, name: name, uid: uid, external: [
                kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE
            ].contains(link))
        }
    }

    /// Calls back on the main queue for as long as the app runs.
    static func watch(_ changed: @escaping () -> Void) {
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var place = address(selector)
            AudioObjectAddPropertyListenerBlock(system, &place, .main) { _, _ in changed() }
        }
    }
}
