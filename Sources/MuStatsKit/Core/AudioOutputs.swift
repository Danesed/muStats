import CoreAudio
import Foundation

/// Somewhere sound can come out: the Mac, a monitor, headphones.
public struct AudioOutput: Sendable, Codable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Codable { case mac, monitor, headphones, airPlay, other }

    public var uid: String
    public var name: String
    public var kind: Kind
    public var id: String { uid }

    public init(uid: String, name: String, kind: Kind) {
        self.uid = uid
        self.name = name
        self.kind = kind
    }
}

/// The outputs, as Core Audio has them.
enum AudioOutputs {
    static func list() -> [(object: AudioObjectID, output: AudioOutput)] {
        AudioHAL.objects(AudioHAL.system, kAudioHardwarePropertyDevices).compactMap { id in
            guard let output = read(id) else { return nil }
            return (id, output)
        }
    }

    /// Makes an output the Mac's own, as System Settings does.
    static func choose(_ uid: String) {
        guard var id = list().first(where: { $0.output.uid == uid })?.object else { return }
        var address = AudioHAL.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectSetPropertyData(AudioHAL.system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id)
    }

    /// Nil for a device with no way out, and for an aggregate: ours are among them.
    private static func read(_ id: AudioObjectID) -> AudioOutput? {
        let scope = kAudioObjectPropertyScopeOutput
        let transport = AudioHAL.value(id, kAudioDevicePropertyTransportType, initial: UInt32(0)) ?? 0
        guard transport != kAudioDeviceTransportTypeAggregate,
              !AudioHAL.objects(id, kAudioDevicePropertyStreams, scope: scope).isEmpty,
              AudioHAL.value(id, kAudioDevicePropertyIsHidden, initial: UInt32(0)) ?? 0 == 0,
              let uid = AudioHAL.string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let source = AudioHAL.value(id, kAudioDevicePropertyDataSource, scope: scope, initial: UInt32(0))
        return AudioOutput(uid: uid, name: AudioHAL.string(id, kAudioObjectPropertyName) ?? uid,
                           kind: kind(transport: transport, source: source ?? 0))
    }

    static func kind(transport: UInt32, source: UInt32) -> AudioOutput.Kind {
        switch transport {
        // The headphone socket is a source of the Mac's own sound: 'hdpn'.
        case kAudioDeviceTransportTypeBuiltIn: source == 0x6864_706E ? .headphones : .mac
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .headphones
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: .monitor
        case kAudioDeviceTransportTypeAirPlay: .airPlay
        default: .other
        }
    }
}
