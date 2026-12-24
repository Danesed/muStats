import Foundation

/// How much of the Tools tab one tool takes, in the manner of a Control Center tile.
public enum ToolSize: String, Sendable, Codable, CaseIterable {
    /// The icon and its name: one press switches the tool.
    case small
    /// Half the width, with the controls used most.
    case medium
    /// The whole width, with everything the tool can do.
    case large

    /// Out of the four columns of the tab.
    public var columns: Int {
        switch self {
        case .small: 1
        case .medium: 2
        case .large: 4
        }
    }

    public var label: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
}

/// The tools of the Tools tab, in the order they come in before anybody moves one.
public enum PanelTool: String, Sendable, Codable, CodingKeyRepresentable, CaseIterable, Identifiable {
    case keepAwake, fans, monitors, sound, microphone, disks, cable, secureInput

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .keepAwake: return "Keep Awake"
        case .fans: return "Fans"
        case .monitors: return "Monitor"
        case .sound: return "Sound by App"
        case .microphone: return "Microphone"
        case .disks: return "Eject Disks"
        case .cable: return "USB-C Cable"
        case .secureInput: return "Blocked Shortcuts"
        }
    }

    public var symbolName: String {
        switch self {
        case .keepAwake: return "cup.and.saucer.fill"
        case .fans: return "fan.fill"
        case .monitors: return "display"
        case .sound: return "slider.horizontal.3"
        case .microphone: return "mic.fill"
        case .disks: return "eject.fill"
        case .cable: return "cable.connector"
        case .secureInput: return "lock.fill"
        }
    }

    /// The sizes the tool makes sense in. A monitor and a cable have nothing one press
    /// could do.
    public var sizes: [ToolSize] {
        switch self {
        case .monitors, .cable, .secureInput: [.medium, .large]
        default: ToolSize.allCases
        }
    }

    public var defaultSize: ToolSize {
        switch self {
        case .microphone, .monitors, .sound, .secureInput: .large
        default: .medium
        }
    }

    /// When the tool is in the panel, for the ones that are not always there. Said where
    /// the tools are chosen, so a missing one is explained before it is looked for.
    public var condition: String? {
        switch self {
        case .monitors: return "With an external monitor"
        case .disks: return "With an external disk"
        case .cable: return "With a USB-C port in use"
        case .secureInput: return "While an app blocks shortcuts"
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
