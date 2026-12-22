import Foundation

/// The tools of the Tools tab, in the order they come in before anybody moves one.
///
/// `microphone` and `keyboardLock` are next to each other because each needs only half
/// of the panel's width: together they make one row.
public enum PanelTool: String, Sendable, Codable, CaseIterable, Identifiable {
    case keepAwake, fans, monitors, sound, microphone, keyboardLock, disks, cable

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .keepAwake: return "Keep Awake"
        case .fans: return "Fans"
        case .monitors: return "Monitor"
        case .sound: return "Sound by App"
        case .microphone: return "Microphone"
        case .keyboardLock: return "Keyboard Lock"
        case .disks: return "Eject Disks"
        case .cable: return "USB-C Cable"
        }
    }

    public var symbolName: String {
        switch self {
        case .keepAwake: return "cup.and.saucer.fill"
        case .fans: return "fan.fill"
        case .monitors: return "display"
        case .sound: return "slider.horizontal.3"
        case .microphone: return "mic.fill"
        case .keyboardLock: return "keyboard.fill"
        case .disks: return "eject.fill"
        case .cable: return "cable.connector"
        }
    }

    /// When the tool is in the panel, for the ones that are not always there. Said where
    /// the tools are chosen, so a missing one is explained before it is looked for.
    public var condition: String? {
        switch self {
        case .monitors: return "With an external monitor"
        case .disks: return "With an external disk"
        case .cable: return "With a USB-C port in use"
        default: return nil
        }
    }

    /// False for a tool this Mac can never use: it is not offered at all.
    public var isAvailable: Bool {
        switch self {
        case .fans, .monitors, .cable:
            // The fan keys, the I²C lines and the port registry are Apple silicon's.
            #if arch(arm64)
            return true
            #else
            return false
            #endif
        case .sound: return AppVolumeController.isSupported
        default: return true
        }
    }
}
