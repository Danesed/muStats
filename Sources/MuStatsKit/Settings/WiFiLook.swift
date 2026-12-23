/// The drawings of the Wi-Fi indicator in the menu bar.
public enum WiFiLook: String, Sendable, Codable, CaseIterable, Identifiable {
    /// The waves, as macOS draws them.
    case system
    case wedge, radio, badge, ring, gauge, disc, pie, signal, dots, slider, number

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: "Same as macOS"
        case .wedge: "Wedge"
        case .radio: "Antenna"
        case .badge: "Badge"
        case .ring: "Ring"
        case .gauge: "Gauge"
        case .disc: "Disc"
        case .pie: "Pie"
        case .signal: "Steps"
        case .dots: "Dots"
        case .slider: "Slider"
        case .number: "Number"
        }
    }

    /// The number is the drawing: the percentage cannot be turned off.
    public var needsPercentage: Bool { self == .number }
}
