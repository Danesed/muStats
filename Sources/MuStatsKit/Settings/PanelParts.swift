/// The pieces of the Today tab, in the order they come in before anybody moves one.
public enum TodayPart: String, Sendable, Codable, CaseIterable, Identifiable {
    case chart, events, processes

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .chart: "CPU, last 24 hours"
        case .events: "Events"
        case .processes: "Most active processes"
        }
    }

    public var symbolName: String {
        switch self {
        case .chart: "chart.xyaxis.line"
        case .events: "exclamationmark.triangle"
        case .processes: "list.number"
        }
    }
}

/// The pieces of the Chip tab.
public enum ChipPart: String, Sendable, Codable, CaseIterable, Identifiable {
    case drawing, legend

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .drawing: "Processor"
        case .legend: "Color legend"
        }
    }

    public var symbolName: String {
        switch self {
        case .drawing: "cpu"
        case .legend: "swatchpalette"
        }
    }
}
