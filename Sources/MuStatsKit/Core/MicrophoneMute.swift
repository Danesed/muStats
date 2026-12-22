import CoreAudio
import Foundation
import Observation

/// Mutes every microphone of the Mac at once, for every app.
///
/// All of them and not only the chosen one, because a call can use a microphone that is
/// not the system's. Muted, it follows what is plugged in, so new earphones do not open a
/// microphone nobody expects. Not muted, nothing runs.
@Observable @MainActor
public final class MicrophoneMute {
    public struct Device: Equatable, Sendable {
        public var uid: String
        public var name: String
        /// The one the Mac uses unless an app chooses another.
        public var isDefault: Bool

        public init(uid: String, name: String, isDefault: Bool) {
            self.uid = uid
            self.name = name
            self.isDefault = isDefault
        }
    }

    /// Core Audio, replaceable so the rest can be tested without silencing anybody.
    struct Wires {
        var devices: () -> [Device]
        /// Mutes a microphone and gives the volume to put back. Nil when it cannot be.
        var mute: (String) -> Double?
        var unmute: (String, Double) -> Void
        /// Calls back when the microphones change, or when one of `uids` is touched by
        /// somebody else. What it returns keeps the watch alive.
        var watch: (_ uids: [String], _ change: @escaping () -> Void) -> [AnyObject]
    }

    public private(set) var device: Device?
    /// Microphones that stay open: an iPhone's, for one, has no mute the Mac can use.
    public private(set) var open: [String] = []

    private let settings: SettingsStore
    private let wires: Wires
    private var watches: [AnyObject] = []
    private var watched: [String] = []
    /// The volumes to put back, as in the settings: these can be replaced whole, by an
    /// import or a reset, while the microphones are shut.
    private var held: [String: Double] = [:]

    public convenience init(settings: SettingsStore) { self.init(settings: settings, wires: .live) }

    init(settings: SettingsStore, wires: Wires) {
        self.settings = settings
        self.wires = wires
    }

    public var isMuted: Bool { settings.settings.general.microphoneMuted }

    public func toggle() { settings.update { $0.general.microphoneMuted.toggle() } }

    /// Reads which microphone is in use. For a tool that is on screen; nothing is kept.
    public func look() {
        let now = wires.devices().first(where: \.isDefault)
        if now != device { device = now }
    }

    /// Brings the microphones in line with the setting. Asked for by every settings
    /// change, so it does nothing when there is nothing to do.
    func apply() {
        let general = settings.settings.general
        guard general.microphoneMuted else {
            watches = []
            watched = []
            if !open.isEmpty { open = [] }
            let volumes = general.microphoneVolumes.merging(held) { stored, _ in stored }
            guard !volumes.isEmpty else { return }
            held = [:]
            for (uid, volume) in volumes { wires.unmute(uid, volume) }
            if !general.microphoneVolumes.isEmpty { settings.update { $0.general.microphoneVolumes = [:] } }
            return
        }
        guard watches.isEmpty else { return }
        enforce()
    }

    private func enforce() {
        guard isMuted else { return }
        let devices = wires.devices()
        var volumes = settings.settings.general.microphoneVolumes
        var refused: [String] = []
        for device in devices {
            guard let volume = wires.mute(device.uid) else {
                refused.append(device.name)
                continue
            }
            // The first volume seen is the user's; after that it is our own zero.
            if volumes[device.uid] == nil { volumes[device.uid] = volume }
        }
        held = volumes
        if refused != open { open = refused }
        let uids = devices.map(\.uid)
        if watches.isEmpty || uids != watched {
            watched = uids
            watches = wires.watch(uids) { [weak self] in self?.enforce() }
        }
        if volumes != settings.settings.general.microphoneVolumes {
            settings.update { $0.general.microphoneVolumes = volumes }
        }
    }

    /// Quitting opens the microphones: with μStats gone nothing would say they are shut.
    func stop() {
        guard isMuted else { return }
        settings.update { $0.general.microphoneMuted = false }
        apply()
    }

    /// Renderer only.
    public func show(_ device: Device) { self.device = device }
}

extension MicrophoneMute.Wires {
    @MainActor static let live = MicrophoneMute.Wires(
        devices: {
            let chosen = AudioHAL.value(AudioHAL.system, kAudioHardwarePropertyDefaultInputDevice,
                                        initial: AudioHAL.unknown)
            return Microphones.all().compactMap { id in
                guard let uid = AudioHAL.string(id, kAudioDevicePropertyDeviceUID) else { return nil }
                return .init(uid: uid, name: AudioHAL.string(id, kAudioObjectPropertyName) ?? uid, isDefault: id == chosen)
            }
        },
        mute: { uid in
            guard let id = Microphones.find(uid) else { return nil }
            let volume = Microphones.volume(id)
            if Microphones.set(id, kAudioDevicePropertyMute, UInt32(1)) { return volume ?? 1 }
            guard let volume, Microphones.set(id, kAudioDevicePropertyVolumeScalar, Float32(0)) else { return nil }
            return volume
        },
        unmute: { uid, volume in
            guard let id = Microphones.find(uid) else { return }
            if Microphones.set(id, kAudioDevicePropertyMute, UInt32(0)) { return }
            _ = Microphones.set(id, kAudioDevicePropertyVolumeScalar, Float32(volume))
        },
        watch: { uids, change in
            var watches: [AnyObject] = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice].compactMap {
                AudioListener(AudioHAL.system, $0, handler: change)
            }
            for id in uids.compactMap(Microphones.find) {
                watches += [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar].compactMap {
                    AudioListener(id, $0, scope: kAudioObjectPropertyScopeInput, handler: change)
                }
            }
            return watches
        })
}

private enum Microphones {
    /// The real ones. A virtual device is the plumbing between two apps, and muting it
    /// would cut sound that is not a voice.
    static func all() -> [AudioObjectID] {
        AudioHAL.objects(AudioHAL.system, kAudioHardwarePropertyDevices).filter { id in
            guard !AudioHAL.objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty
            else { return false }
            let kind = AudioHAL.value(id, kAudioDevicePropertyTransportType, initial: UInt32(0))
            return kind != kAudioDeviceTransportTypeVirtual && kind != kAudioDeviceTransportTypeAggregate
        }
    }

    static func find(_ uid: String) -> AudioObjectID? {
        all().first { AudioHAL.string($0, kAudioDevicePropertyDeviceUID) == uid }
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
}
