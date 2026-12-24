import CoreAudio
import Foundation
import Observation

/// A speaker or a microphone in the user's order. Its name and kind are kept for when it
/// is not connected.
public struct RankedDevice: Sendable, Codable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Codable { case mac, headphones, monitor, phone, other }

    public var uid: String
    public var name: String
    public var kind: Kind
    /// Never moved to by itself. It can still be chosen by hand.
    public var isSkipped: Bool
    public var id: String { uid }

    public init(uid: String, name: String, kind: Kind, isSkipped: Bool = false) {
        self.uid = uid
        self.name = name
        self.kind = kind
        self.isSkipped = isSkipped
    }
}

/// Keeps the sound, or the microphone, on the device the user ranks highest.
///
/// macOS moves to whatever was connected last. With this on, a device that connects takes
/// over only if it is above the one in use, and when the one in use goes the next in the
/// order follows. A device chosen by hand stays: it is what the next arrival is compared
/// with. Core Audio says when something changes and nothing polls; off, nothing runs.
@Observable @MainActor
public final class AudioOrder {
    public enum Side: Sendable { case output, input }

    /// The machine, replaceable so the rest can be tested without unplugging anything.
    struct Wires {
        /// The real devices. One that is in use and not here, a virtual device or AirPlay,
        /// was the user's choice and is left alone.
        var devices: () -> [RankedDevice]
        var inUse: () -> String?
        var choose: (String) -> Void
        var lidIsClosed: () -> Bool = { false }
        var watch: (_ change: @escaping @MainActor () -> Void) -> [AnyObject]
        var now: () -> ContinuousClock.Instant = { .now }
    }

    /// What is connected now, while the order is kept.
    public private(set) var connected: Set<String> = []

    /// True while an app that is recording has a microphone of its own: that choice is the
    /// closer one, and undoing it here would be two tools pulling at one cord.
    @ObservationIgnored var isGiven: () -> Bool = { false }

    @ObservationIgnored private let side: Side
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let wires: Wires
    @ObservationIgnored private var watches: [AnyObject] = []
    @ObservationIgnored private var order: [RankedDevice] = []
    /// What could be used at the last look.
    @ObservationIgnored private var available: Set<String> = []
    @ObservationIgnored private var current: String?
    /// When each device came, for as long as macOS may still be moving to it.
    @ObservationIgnored private var arrivals: [String: ContinuousClock.Instant] = [:]
    /// When we last moved away from a device.
    @ObservationIgnored private var refusals: [String: ContinuousClock.Instant] = [:]

    /// How long after a device connects a move to it is taken for macOS's own.
    static let settling = Duration.seconds(5)
    /// A second move to the same device, this long after the first was undone, is the user.
    static let insisting = Duration.seconds(1)
    static let remembered = 12

    public convenience init(_ side: Side, settings: SettingsStore) {
        self.init(side, settings: settings, wires: side == .output ? .outputs : .microphones)
    }

    init(_ side: Side, settings: SettingsStore, wires: Wires) {
        self.side = side
        self.settings = settings
        self.wires = wires
    }

    private var keeps: Bool {
        let general = settings.settings.general
        return side == .output ? general.keepsOutputOrder : general.keepsMicrophoneOrder
    }
    private var list: WritableKeyPath<GeneralSettings, [RankedDevice]> {
        side == .output ? \.outputOrder : \.microphoneOrder
    }
    var isIdle: Bool { watches.isEmpty }

    /// Asked for by every settings change, so it does nothing when there is nothing to do.
    func apply() {
        guard keeps else { return stop() }
        let wanted = settings.settings.general[keyPath: list]
        guard watches.isEmpty || wanted != order else { return }
        order = wanted
        if watches.isEmpty { watches = wires.watch { [weak self] in self?.look() } }
        // Turned on, or put in another order: the first of the list, now.
        let devices = read()
        available = usable(devices)
        arrivals = [:]
        refusals = [:]
        current = wires.inUse()
        guard !isGiven(), devices.contains(where: { $0.uid == current }), let first = first() else { return }
        move(to: first)
    }

    /// Quitting leaves the devices as they are.
    func stop() {
        guard !watches.isEmpty else { return }
        watches = []
        order = []
        available = []
        current = nil
        if !connected.isEmpty { connected = [] }
    }

    private func look() {
        guard !watches.isEmpty else { return }
        let devices = read()
        // What changes meanwhile is looked at when the app has given the microphone back.
        guard !isGiven() else { return }
        let now = wires.now()
        let before = available
        available = usable(devices)
        let came = available.subtracting(before)
        arrivals = arrivals.filter { $0.value.duration(to: now) <= Self.settling && available.contains($0.key) }
        for uid in came {
            arrivals[uid] = now
            refusals[uid] = nil
        }

        let previous = current
        let found = wires.inUse()
        guard let found, devices.contains(where: { $0.uid == found }) else {
            current = nil
            return
        }
        current = found

        // The one in use went away, or is the Mac's microphone under a closed lid.
        if let previous, before.contains(previous), !available.contains(previous) || !available.contains(found) {
            if let first = first() { move(to: first) }
            return
        }
        let wasMoved = found != previous && arrivals[found] != nil
        if wasMoved, let refused = refusals[found], refused.duration(to: now) > Self.insisting { return }
        // Moved to something that was already there: a choice made by hand.
        guard wasMoved || (found == previous && !came.isEmpty) else { return }
        guard let previous else {
            if let first = first() { move(to: first) }
            return
        }
        // A skipped device chosen by hand has no place in the order: any arrival replaces it.
        let candidates = came.union([previous, found]).intersection(available)
        let best = order.first { !$0.isSkipped && candidates.contains($0.uid) }?.uid
        if let next = best ?? (available.contains(previous) ? previous : nil) { move(to: next) }
    }

    private func move(to uid: String) {
        guard uid != current else { return }
        if let current { refusals[current] = wires.now() }
        current = uid
        wires.choose(uid)
    }

    /// The highest that can be used. An iPhone is not reached for just because nothing
    /// else is left.
    private func first() -> String? {
        let ready = order.filter { !$0.isSkipped && available.contains($0.uid) }
        guard let first = ready.first, ready.count > 1 || first.kind != .phone else { return nil }
        return first.uid
    }

    /// Under a closed lid the Mac's microphone hears nothing.
    private func usable(_ devices: [RankedDevice]) -> Set<String> {
        let isShut = side == .input && wires.lidIsClosed()
        return Set(devices.filter { !(isShut && $0.kind == .mac) }.map(\.uid))
    }

    /// Reads the devices, and gives a new one its place in the order.
    private func read() -> [RankedDevice] {
        let devices = wires.devices()
        let uids = Set(devices.map(\.uid))
        if uids != connected { connected = uids }
        let next = Self.merged(order, with: devices, side: side, inUse: wires.inUse())
        if next != order {
            order = next
            settings.update { $0.general[keyPath: list] = next }
        }
        return devices
    }

    /// `order` with the devices it does not have yet, each after those of its own kind. The
    /// first time the sound stays where it is: turning this on is not a wish to move it.
    static func merged(_ order: [RankedDevice], with devices: [RankedDevice], side: Side, inUse: String?) -> [RankedDevice] {
        var next = order
        for device in devices {
            if let index = next.firstIndex(where: { $0.uid == device.uid }) {
                next[index].name = device.name
                next[index].kind = device.kind
            } else if side == .output, order.isEmpty, device.uid == inUse {
                next.insert(device, at: 0)
            } else {
                let place = rank(device.kind, side)
                let start = side == .output && order.isEmpty && next.first?.uid == inUse && inUse != nil ? 1 : 0
                let index = next.indices.dropFirst(start).last { rank(next[$0].kind, side) <= place }.map { $0 + 1 } ?? start
                next.insert(device, at: min(index, next.count))
            }
        }
        // The list is for people: the oldest strangers go first.
        let here = Set(devices.map(\.uid))
        while next.count > remembered, let gone = next.lastIndex(where: { !here.contains($0.uid) }) { next.remove(at: gone) }
        return next
    }

    private static func rank(_ kind: RankedDevice.Kind, _ side: Side) -> Int {
        let ranks: [RankedDevice.Kind] = side == .output
            ? [.headphones, .mac, .other, .monitor, .phone]
            // Bluetooth headphones sound worse while their microphone is in use.
            : [.other, .mac, .monitor, .headphones, .phone]
        return ranks.firstIndex(of: kind) ?? ranks.count
    }
}

extension AudioOrder.Wires {
    @MainActor static let outputs = AudioOrder.Wires(
        devices: {
            AudioOutputs.list().compactMap { id, output in
                guard output.kind != .airPlay, !Microphones.isVirtual(id) else { return nil }
                let kind: RankedDevice.Kind = switch output.kind {
                case .mac: .mac
                case .monitor: .monitor
                case .headphones: .headphones
                case .airPlay, .other: .other
                }
                return RankedDevice(uid: output.uid, name: output.name, kind: kind)
            }
        },
        inUse: { AudioHAL.defaultOutputDevice().flatMap { AudioHAL.string($0, kAudioDevicePropertyDeviceUID) } },
        choose: AudioOutputs.choose,
        watch: { change in
            [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice]
                .compactMap { AudioListener(AudioHAL.system, $0, handler: change) }
        })

    @MainActor static let microphones = AudioOrder.Wires(
        devices: {
            Microphones.list().map { microphone in
                let kind: RankedDevice.Kind = switch microphone.kind {
                case .builtIn: .mac
                case .headphones: .headphones
                case .phone: .phone
                case .other: .other
                }
                return RankedDevice(uid: microphone.uid, name: microphone.name, kind: kind)
            }
        },
        inUse: Microphones.inUse,
        choose: Microphones.choose,
        lidIsClosed: { Lid.isClosed },
        watch: { change in
            let audio: [AnyObject] = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]
                .compactMap { AudioListener(AudioHAL.system, $0, handler: change) }
            guard let lid = Lid.Watch(change) else { return audio }
            return audio + [lid]
        })
}
