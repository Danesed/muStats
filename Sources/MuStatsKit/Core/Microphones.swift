import CoreAudio
import Foundation

/// One microphone of the Mac, or one it can borrow.
public struct Microphone: Equatable, Sendable {
    public enum Kind: Sendable { case builtIn, headphones, phone, other }

    public var uid: String
    public var name: String
    public var kind: Kind
    /// The one the Mac uses unless an app chooses another.
    public var isDefault: Bool

    public init(uid: String, name: String, kind: Kind = .other, isDefault: Bool) {
        self.uid = uid
        self.name = name
        self.kind = kind
        self.isDefault = isDefault
    }
}

/// The microphones, as Core Audio has them.
enum Microphones {
    static func list() -> [Microphone] {
        let chosen = AudioHAL.value(AudioHAL.system, kAudioHardwarePropertyDefaultInputDevice, initial: AudioHAL.unknown)
        return all().compactMap { id in
            guard let uid = AudioHAL.string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return Microphone(uid: uid, name: AudioHAL.string(id, kAudioObjectPropertyName) ?? uid,
                              kind: kind(transport(id)), isDefault: id == chosen)
        }
    }

    /// The real ones. A virtual device is the plumbing between two apps, and muting it
    /// would cut sound that is not a voice.
    static func all() -> [AudioObjectID] {
        AudioHAL.objects(AudioHAL.system, kAudioHardwarePropertyDevices).filter { id in
            guard !AudioHAL.objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty
            else { return false }
            return !isVirtual(id)
        }
    }

    static func isVirtual(_ id: AudioObjectID) -> Bool {
        let kind = transport(id)
        return kind == kAudioDeviceTransportTypeVirtual || kind == kAudioDeviceTransportTypeAggregate
    }

    /// The Mac's microphone now, also when it is not one of `all()`.
    static func inUse() -> String? {
        AudioHAL.value(AudioHAL.system, kAudioHardwarePropertyDefaultInputDevice, initial: AudioHAL.unknown)
            .flatMap { AudioHAL.string($0, kAudioDevicePropertyDeviceUID) }
    }

    static func find(_ uid: String) -> AudioObjectID? {
        all().first { AudioHAL.string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    /// Makes a microphone the Mac's own, as System Settings does.
    static func choose(_ uid: String) {
        guard var id = find(uid) else { return }
        var address = AudioHAL.address(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectSetPropertyData(AudioHAL.system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id)
    }

    static func volume(_ id: AudioObjectID) -> Double? {
        AudioHAL.value(id, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeInput, initial: Float32(0))
            .map(Double.init)
    }

    /// Writes only what is different, so a listener that answers a change with this does
    /// not hear itself for ever.
    static func set<T: Equatable & BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) -> Bool {
        var address = AudioHAL.address(selector, scope: kAudioObjectPropertyScopeInput)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(id, &address), AudioObjectIsPropertySettable(id, &address, &settable) == noErr,
              settable.boolValue else { return false }
        if AudioHAL.value(id, selector, scope: kAudioObjectPropertyScopeInput, initial: value) == value { return true }
        var value = value
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }

    private static func transport(_ id: AudioObjectID) -> UInt32 {
        AudioHAL.value(id, kAudioDevicePropertyTransportType, initial: UInt32(0)) ?? 0
    }

    static func kind(_ transport: UInt32) -> Microphone.Kind {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .headphones
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: .phone
        default: .other
        }
    }
}
