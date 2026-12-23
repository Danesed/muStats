import CoreAudio
import Foundation
import Observation

/// Keeps Bluetooth headphones from being the microphone.
///
/// When they connect macOS moves to their microphone, and while an app uses it their sound
/// drops to the quality of a call. With the setting on, the microphone goes back to the one
/// in use before them. Core Audio says when something changes and nothing polls; with the
/// setting off and the tool out of sight, nothing runs.
@Observable @MainActor
public final class MicrophoneChoice {
    /// What there is to choose between, while Bluetooth headphones with a microphone are
    /// connected and there is another one to use.
    public struct Offer: Equatable, Sendable {
        public var inUse: Microphone
        public var instead: Microphone

        public init(inUse: Microphone, instead: Microphone) {
            self.inUse = inUse
            self.instead = instead
        }
    }

    /// The machine, replaceable so the rest can be tested without headphones.
    struct Wires {
        var devices: () -> [Microphone]
        var choose: (String) -> Void
        var lidIsClosed: () -> Bool
        /// Calls back when the microphones, the one in use or the lid change. What it
        /// returns keeps the watch alive.
        var watch: (_ change: @escaping @MainActor () -> Void) -> [AnyObject]
    }

    public private(set) var offer: Offer?

    private let settings: SettingsStore
    private let wires: Wires
    private var watches: [AnyObject] = []
    private var viewers = 0
    private var wasKeeping = false
    /// The microphone in use before the headphones.
    private var usual: String?
    /// The headphones we took the microphone from, to give it back when the setting goes off.
    private var replaced: String?
    /// When we last chose, so another app that insists on the headphones is not fought for ever.
    private var choices: [ContinuousClock.Instant] = []

    public convenience init(settings: SettingsStore) { self.init(settings: settings, wires: .live) }

    init(settings: SettingsStore, wires: Wires) {
        self.settings = settings
        self.wires = wires
    }

    /// True while an app that is recording has a microphone of its own: that choice is
    /// the closer one, and undoing it here would be two tools pulling at one cord.
    @ObservationIgnored var isGiven: () -> Bool = { false }

    private var keeps: Bool { settings.settings.general.keepsMacMicrophone }

    /// Asked for by every settings change, so it does nothing when there is nothing to do.
    func apply() {
        guard keeps != wasKeeping else { return }
        wasKeeping = keeps
        choices = []
        if !keeps, let headphones = replaced {
            replaced = nil
            if wires.devices().contains(where: { $0.uid == headphones }) { wires.choose(headphones) }
        }
        follow()
    }

    /// Keeps `offer` current for a view on screen, until the calling task is cancelled.
    public func watch() async {
        viewers += 1
        follow()
        await AppVolumeController.untilCancelled()
        viewers -= 1
        follow()
    }

    /// Quitting leaves the microphone as it is: nobody wants it to change on the way out.
    func stop() { watches = [] }

    private func follow() {
        guard keeps || viewers > 0 else {
            watches = []
            usual = nil
            if offer != nil { offer = nil }
            return
        }
        if watches.isEmpty { watches = wires.watch { [weak self] in self?.look() } }
        look()
    }

    private func look() {
        let devices = wires.devices()
        let lidIsClosed = wires.lidIsClosed()
        let headphones = devices.first { $0.kind == .headphones }
        let inUse = devices.first(where: \.isDefault)
        let isGiven = isGiven()
        if !isGiven, let inUse, inUse.kind != .headphones { usual = inUse.uid }
        let instead = Self.instead(devices, usual: usual, lidIsClosed: lidIsClosed)

        var now: Offer?
        if headphones != nil, let inUse, let instead { now = Offer(inUse: inUse, instead: instead) }
        if now != offer { offer = now }

        // Last, since what it changes calls back here.
        if keeps, !isGiven, let headphones, let inUse {
            if inUse.kind == .headphones, let instead {
                replaced = inUse.uid
                choose(instead)
            } else if inUse.kind == .builtIn, lidIsClosed {
                // Under a closed lid the Mac's microphone hears nothing.
                choose(instead ?? headphones)
            }
        }
    }

    private func choose(_ microphone: Microphone) {
        let now = ContinuousClock.now
        choices.removeAll { $0.duration(to: now) > .seconds(10) }
        guard choices.count < 5 else { return }
        choices.append(now)
        wires.choose(microphone.uid)
    }

    /// The microphone to use and not the headphones': the one before them, the Mac's own,
    /// or whatever else is plugged in. Never an iPhone that was not already in use.
    static func instead(_ devices: [Microphone], usual: String?, lidIsClosed: Bool) -> Microphone? {
        let usable = devices.filter { $0.kind != .headphones && !($0.kind == .builtIn && lidIsClosed) }
        return usable.first { $0.uid == usual }
            ?? usable.first { $0.kind == .builtIn }
            ?? usable.first { $0.kind == .other }
    }
}

extension MicrophoneChoice.Wires {
    @MainActor static let live = MicrophoneChoice.Wires(
        devices: Microphones.list,
        choose: Microphones.choose,
        lidIsClosed: { Lid.isClosed },
        watch: { change in
            let audio: [AnyObject] = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]
                .compactMap { AudioListener(AudioHAL.system, $0, handler: change) }
            guard let lid = Lid.Watch(change) else { return audio }
            return audio + [lid]
        })
}
