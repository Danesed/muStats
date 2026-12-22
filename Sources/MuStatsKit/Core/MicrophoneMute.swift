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
    /// Core Audio, replaceable so the rest can be tested without silencing anybody.
    struct Wires {
        var devices: () -> [Microphone]
        /// Mutes a microphone and gives the volume to put back. Nil when it cannot be.
        var mute: (String) -> Double?
        var unmute: (String, Double) -> Void
        /// Calls back when the microphones change, or when one of `uids` is touched by
        /// somebody else. What it returns keeps the watch alive.
        var watch: (_ uids: [String], _ change: @escaping () -> Void) -> [AnyObject]
    }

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
}

extension MicrophoneMute.Wires {
    @MainActor static let live = MicrophoneMute.Wires(
        devices: Microphones.list,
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
