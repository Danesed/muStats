import CoreAudio
import Foundation

/// Keeps left and right equal on the output in use.
///
/// macOS sometimes leaves the balance off centre, mostly with Bluetooth headphones. Core
/// Audio says when it moves, and nothing runs in between or while this is off.
@MainActor
public final class BalanceKeeper {
    /// The output, replaceable so the rest can be tested without moving anybody's sound.
    struct Wires {
        /// Puts the balance at the centre, when it is not there.
        var center: () -> Void
        /// Calls back when the output in use or its balance changes.
        var watch: (_ change: @escaping @MainActor () -> Void) -> [AnyObject]
        /// A change of volume moves one side after the other: only what stays is a balance.
        var settling: Duration
    }

    private let wires: Wires
    private var watches: [AnyObject] = []
    private var check: Task<Void, Never>?

    public convenience init() { self.init(wires: .live) }
    init(wires: Wires) { self.wires = wires }

    public var isOn: Bool {
        get { !watches.isEmpty }
        set {
            guard newValue != isOn else { return }
            check?.cancel()
            check = nil
            guard newValue else { return watches = [] }
            follow()
            wires.center()
        }
    }

    private func follow() { watches = wires.watch { [weak self] in self?.changed() } }

    private func changed() {
        check?.cancel()
        check = Task { [weak self, settling = wires.settling] in
            try? await Task.sleep(for: settling)
            guard !Task.isCancelled, let self, isOn else { return }
            check = nil
            // Again, since it may be another output.
            follow()
            wires.center()
        }
    }
}

extension BalanceKeeper.Wires {
    private static let scope = kAudioObjectPropertyScopeOutput

    @MainActor static let live = BalanceKeeper.Wires(
        center: {
            guard let id = AudioHAL.defaultOutputDevice() else { return }
            if let pan = AudioHAL.value(id, kAudioDevicePropertyStereoPan, scope: scope, initial: Float32(0)) {
                guard abs(pan - 0.5) > 0.005 else { return }
                var address = AudioHAL.address(kAudioDevicePropertyStereoPan, scope: scope), middle = Float32(0.5)
                AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &middle)
            } else if let left = AudioLevel.read(id, scope, 1), let right = AudioLevel.read(id, scope, 2),
                      abs(left - right) > 0.005 {
                AudioLevel.write(id, scope, left < right ? 1 : 2, max(left, right))
            }
        },
        watch: { change in
            var watches = [AudioListener(AudioHAL.system, kAudioHardwarePropertyDefaultOutputDevice, handler: change)]
            if let id = AudioHAL.defaultOutputDevice() {
                if AudioHAL.value(id, kAudioDevicePropertyStereoPan, scope: scope, initial: Float32(0)) != nil {
                    watches.append(AudioListener(id, kAudioDevicePropertyStereoPan, scope: scope, handler: change))
                } else {
                    watches += [1, 2].filter { AudioLevel.read(id, scope, $0) != nil }.map {
                        AudioListener(id, kAudioDevicePropertyVolumeScalar, scope: scope, element: $0, handler: change)
                    }
                }
            }
            return watches.compactMap { $0 }
        },
        settling: .milliseconds(300))
}
