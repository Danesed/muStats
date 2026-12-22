import Foundation

/// How a chip is put together: how many pieces of silicon, and how much memory beside
/// them. None of it can be asked of macOS, which gives a name and the core counts, so it
/// is worked out from the name.
///
/// Sources: Apple's announcements for the dies, teardowns for the memory packages of the
/// M1 family, the M2 Pro and the M3 Pro. The rest follows the width of the memory bus.
/// Not confirmed by anyone we could find: the packages of the M4 Pro, the M5 family and
/// the M6, which are drawn like the chip before them with the same bus.
public struct ChipModel: Sendable, Equatable {
    public enum Tier: String, Sendable, CaseIterable {
        case base = "", pro = "Pro", max = "Max", ultra = "Ultra"
    }

    /// How the silicon is divided.
    public enum Silicon: Sendable, Equatable {
        /// One die with everything on it.
        case single
        /// Two whole Max dies joined edge to edge: the M1, M2 and M3 Ultra.
        case pair
        /// A processor die beside a graphics die: the M5 Pro and Max.
        case split
        /// Two of those, joined at the graphics dies: the M5 Ultra.
        case splitPair
    }

    /// 4 for an M4. Nil for a chip that is not one of the M family.
    public var generation: Int?
    public var tier: Tier
    /// An iPhone's chip in a Mac, the A18 Pro of the MacBook Neo: one memory package.
    public var isPhoneChip: Bool

    public init(generation: Int?, tier: Tier = .base, isPhoneChip: Bool = false) {
        self.generation = generation
        self.tier = tier
        self.isPhoneChip = isPhoneChip
    }

    /// Reads "Apple M4 Pro", and "Apple M1 (Virtual)" as the M1 it stands on. An A18 Pro
    /// is not a Pro of the M family, and an Intel processor is none of this.
    public init(name: String) {
        let words = name.split(separator: " ")
        guard let index = words.firstIndex(where: { $0.first == "M" && Int($0.dropFirst()) != nil }) else {
            self.init(generation: nil, isPhoneChip: name.hasPrefix("Apple A"))
            return
        }
        let next = words.index(after: index)
        self.init(generation: Int(words[index].dropFirst()),
                  tier: next < words.endIndex ? Tier(rawValue: String(words[next])) ?? .base : .base)
    }

    /// A generation newer than the ones we know is taken to be built like the last.
    public var silicon: Silicon {
        switch (tier, generation ?? 0) {
        case (.base, _): return .single
        case (.ultra, ...4): return .pair
        case (.ultra, _): return .splitPair
        case (_, ...4): return .single
        default: return .split
        }
    }

    /// How many memory packages sit on each side of the silicon.
    public var memory: (left: Int, right: Int) {
        switch (tier, generation ?? 0) {
        case (.base, _): return (0, isPhoneChip ? 1 : 2)
        // Four of the smaller packages the M2 Air has, where the M1 Pro had two.
        case (.pro, 2): return (2, 2)
        // A narrower bus than any other Pro: three packages.
        case (.pro, 3): return (0, 3)
        case (.pro, _): return (1, 1)
        case (.max, _): return (2, 2)
        case (.ultra, _): return (4, 4)
        }
    }
}
