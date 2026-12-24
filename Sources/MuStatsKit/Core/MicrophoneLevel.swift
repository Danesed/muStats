import CoreAudio
import Foundation
import Observation

/// How loud the microphone in use hears, and keeping it there.
///
/// Call apps turn the microphone up and down by themselves. Locked, the level goes back to
/// the one the user set, for each microphone. Core Audio says when it changes; not locked
/// and with nobody looking, nothing runs.
@Observable @MainActor
public final class MicrophoneLevel {
    /// Core Audio, replaceable so the rest can be tested without touching a call.
    struct Wires {
        var inUse: () -> String?
        /// Nil for a microphone whose level the Mac cannot set.
        var level: (String) -> Double?
        var set: (String, Double) -> Void
        /// Calls back when the microphone in use changes, or the level of `uid`.
        var watch: (_ uid: String?, _ change: @escaping @MainActor () -> Void) -> [AnyObject]
        /// The least time between two corrections: an app that insists is answered, not raced.
        var pause: Duration
    }

    /// From 0 to 1. Nil with no microphone, with one that has no level, or with nobody looking.
    public private(set) var level: Double?

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let wires: Wires
    @ObservationIgnored private var watches: [AnyObject] = []
    @ObservationIgnored private var watched: String?
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var isHeld = false
    @ObservationIgnored private var lastCorrection: ContinuousClock.Instant?
    @ObservationIgnored private var correction: Task<Void, Never>?
    @ObservationIgnored private var last: State?

    private struct State: Equatable {
        var isLocked: Bool
        var isMuted: Bool
        var levels: [String: Double]
    }
    /// Microphones have steps: what is read back is not to the digit what was written.
    private static let tolerance = 0.011

    public convenience init(settings: SettingsStore) { self.init(settings: settings, wires: .live) }

    init(settings: SettingsStore, wires: Wires) {
        self.settings = settings
        self.wires = wires
    }

    private var state: State {
        let general = settings.settings.general
        return State(isLocked: general.locksMicrophoneLevel, isMuted: general.microphoneMuted, levels: general.microphoneLevels)
    }
    var isIdle: Bool { watches.isEmpty && correction == nil }

    /// Asked for by every settings change, so it does nothing when there is nothing to do.
    func apply() {
        let now = state
        guard now != last else { return }
        last = now
        follow()
    }

    /// Keeps `level` current for a view on screen, until the calling task is cancelled.
    public func watch() async {
        viewers += 1
        follow()
        await AppVolumeController.untilCancelled()
        viewers -= 1
        // A panel that closes under the finger ends the drag.
        if viewers == 0 { isHeld = false }
        follow()
    }

    func stop() {
        watches = []
        watched = nil
        correction?.cancel()
        correction = nil
    }

    /// The level under the finger; `isFinal` when it lifts.
    public func set(_ level: Double, isFinal: Bool) {
        guard let uid = wires.inUse(), !state.isMuted else { return }
        // Held until the new level is written down: the lock would put the old one back.
        isHeld = true
        wires.set(uid, level)
        if isFinal, state.isLocked { keep(uid) }
        isHeld = !isFinal
        look()
    }

    public func toggleLock() {
        // Locked at what it is now, not at what it was the last time.
        settings.update {
            $0.general.locksMicrophoneLevel.toggle()
            $0.general.microphoneLevels = [:]
        }
        apply()
    }

    private func keep(_ uid: String) {
        guard let level = wires.level(uid) else { return }
        settings.update { $0.general.microphoneLevels[uid] = level }
        last = state
    }

    private func follow() {
        guard state.isLocked || viewers > 0 else {
            stop()
            if level != nil { level = nil }
            return
        }
        look()
    }

    private func look() {
        let uid = wires.inUse()
        if watches.isEmpty || uid != watched {
            watched = uid
            watches = wires.watch(uid) { [weak self] in self?.look() }
        }
        let now = uid.flatMap(wires.level)
        let shown = viewers > 0 ? now : nil
        if shown != level { level = shown }

        let state = state
        // Muted, some microphones are at zero: that is ours, and not to be corrected.
        guard state.isLocked, !state.isMuted, !isHeld, let uid, let now else { return }
        guard let wanted = state.levels[uid] else { return keep(uid) }
        guard abs(now - wanted) > Self.tolerance, correction == nil else { return }
        let wait = lastCorrection.map { wires.pause - $0.duration(to: .now) } ?? .zero
        guard wait > .zero else {
            lastCorrection = .now
            return wires.set(uid, wanted)
        }
        correction = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            correction = nil
            look()
        }
    }
}

extension MicrophoneLevel.Wires {
    @MainActor static let live = MicrophoneLevel.Wires(
        inUse: Microphones.inUse,
        level: { Microphones.find($0).flatMap { AudioLevel.read($0, scope: kAudioObjectPropertyScopeInput) } },
        set: { uid, level in
            if let id = Microphones.find(uid) { AudioLevel.write(id, level, scope: kAudioObjectPropertyScopeInput) }
        },
        watch: { uid, change in
            var watches = [AudioListener(AudioHAL.system, kAudioHardwarePropertyDefaultInputDevice, handler: change)]
            if let id = uid.flatMap(Microphones.find) {
                watches += AudioLevel.elements(id, scope: kAudioObjectPropertyScopeInput).map {
                    AudioListener(id, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeInput,
                                  element: $0, handler: change)
                }
            }
            return watches.compactMap { $0 }
        },
        pause: .milliseconds(500))
}

/// The level of a device, which has one for all its channels or one for each.
enum AudioLevel {
    /// The ones that can be set: the main one, or the first two channels. Empty when none can.
    static func elements(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> [AudioObjectPropertyElement] {
        if isSettable(id, scope, kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        return [1, 2].filter { isSettable(id, scope, $0) }
    }

    static func read(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Double? {
        let levels = elements(id, scope: scope).compactMap { read(id, scope, $0) }
        return levels.max().map(Double.init)
    }

    static func write(_ id: AudioObjectID, _ level: Double, scope: AudioObjectPropertyScope) {
        for element in elements(id, scope: scope) { write(id, scope, element, Float32(min(max(level, 0), 1))) }
    }

    static func read(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope, _ element: AudioObjectPropertyElement) -> Float32? {
        AudioHAL.value(id, kAudioDevicePropertyVolumeScalar, scope: scope, element: element, initial: Float32(0))
    }

    static func write(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope, _ element: AudioObjectPropertyElement, _ level: Float32) {
        var address = AudioHAL.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: element), level = level
        AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &level)
    }

    private static func isSettable(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope, _ element: AudioObjectPropertyElement) -> Bool {
        var address = AudioHAL.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: element)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(id, &address) && AudioObjectIsPropertySettable(id, &address, &settable) == noErr
            && settable.boolValue
    }
}
