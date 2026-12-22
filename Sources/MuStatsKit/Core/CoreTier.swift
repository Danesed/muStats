import Foundation

/// What macOS calls a kind of core.
///
/// Not every Mac has performance and efficiency cores: an M5 has super and efficiency
/// cores, an M5 Max super and performance ones. So the word comes from the kernel, and
/// "E" is only ever said of a core macOS calls an efficiency core.
public enum CoreTier: String, Sendable, Equatable, Hashable, Codable {
    case superior = "Super"
    case performance = "Performance"
    case efficiency = "Efficiency"

    /// "S", "P" or "E".
    public var letter: String { String(rawValue.prefix(1)) }
    /// "P-cores", a key of the localized strings.
    public var coresLabel: String { letter + "-cores" }
}

/// The kinds of core in a Mac, by the names macOS gives them.
public struct CoreTiers: Sendable, Equatable {
    public var fast: CoreTier
    /// Only where there are three kinds: the M6 has super, performance and efficiency.
    public var middle: CoreTier?
    public var slow: CoreTier
    /// How many kinds there are. One on Intel and in most virtual machines, where
    /// neither name means anything.
    public var levels: Int

    /// The names from the fastest kind to the slowest. One that is missing or new to us
    /// falls back to the pair every Mac before the M5 has.
    public init(names: [String?], levels: Int) {
        fast = names.first.flatMap { $0 }.flatMap(CoreTier.init) ?? .performance
        slow = (names.count > 1 ? names.last.flatMap { $0 } : nil).flatMap(CoreTier.init) ?? .efficiency
        middle = levels == 3 && names.count == 3 ? names[1].flatMap(CoreTier.init) ?? .performance : nil
        self.levels = levels
    }

    public init(fast: String?, slow: String?, levels: Int) {
        self.init(names: [fast, slow], levels: levels)
    }

    /// Whether there is an efficiency core to move an app to.
    public var hasEfficiencyCores: Bool { levels >= 2 && slow == .efficiency }

    /// `MUSTATS_RENDER_CHIP="M5 Max"` stands in for another Mac, for renders.
    public static let current: CoreTiers = {
        if let chip = ChipFixture.rendered { return chip.tiers }
        let levels = sysctlInt("hw.nperflevels") ?? 1
        return CoreTiers(names: (0..<max(levels, 1)).map { SystemInfoCollector.sysctlString("hw.perflevel\($0).name") },
                         levels: levels)
    }()
}

extension CoreKind {
    /// The name this Mac has for the kind; nil when the cores are all alike.
    public func tier(in tiers: CoreTiers = .current) -> CoreTier? {
        switch self {
        case .performance: return tiers.fast
        case .middle: return tiers.middle
        case .efficiency: return tiers.slow
        case .unknown: return nil
        }
    }
}
