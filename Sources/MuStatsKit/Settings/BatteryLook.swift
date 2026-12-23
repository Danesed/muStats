/// The drawings of the battery indicator in the menu bar.
public enum BatteryLook: String, Sendable, Codable, CaseIterable, Identifiable {
    /// The one this version of macOS draws.
    case system
    case outline, ring, gauge, disc, pie, vertical, segments, signal, dots, slider, number

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: "Same as macOS"
        case .outline: "Outline"
        case .ring: "Ring"
        case .gauge: "Gauge"
        case .disc: "Disc"
        case .pie: "Pie"
        case .vertical: "Vertical"
        case .segments: "Segments"
        case .signal: "Steps"
        case .dots: "Dots"
        case .slider: "Slider"
        case .number: "Number"
        }
    }

    /// The number is the drawing: the percentage cannot be turned off.
    public var needsPercentage: Bool { self == .number }
}
