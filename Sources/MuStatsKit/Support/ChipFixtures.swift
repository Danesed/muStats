import Foundation

/// The Macs' chips, to draw and test the live chip as each of them without owning one:
/// `MUSTATS_RENDER_CHIP="M5 Max"`. The app itself never reads this: on a Mac the core
/// counts come from macOS.
///
/// The fullest version of each, from Apple's specifications.
public struct ChipFixture: Sendable, Equatable {
    public var name: String
    /// How many cores of each kind, the fastest first, with macOS's name for the kind.
    public var cores: [(tier: CoreTier, count: Int)]
    public var gpu: Int
    public var memoryGB: Int

    public static func == (a: ChipFixture, b: ChipFixture) -> Bool { a.name == b.name }

    private init(_ name: String, _ cores: [(CoreTier, Int)], gpu: Int, memory: Int) {
        self.name = name
        self.cores = cores.map { (tier: $0.0, count: $0.1) }
        self.gpu = gpu
        memoryGB = memory
    }

    public static let all: [ChipFixture] = [
        ChipFixture("Apple M1", [(.performance, 4), (.efficiency, 4)], gpu: 8, memory: 16),
        ChipFixture("Apple M1 Pro", [(.performance, 8), (.efficiency, 2)], gpu: 16, memory: 32),
        ChipFixture("Apple M1 Max", [(.performance, 8), (.efficiency, 2)], gpu: 32, memory: 64),
        ChipFixture("Apple M1 Ultra", [(.performance, 16), (.efficiency, 4)], gpu: 64, memory: 128),
        ChipFixture("Apple M2", [(.performance, 4), (.efficiency, 4)], gpu: 10, memory: 24),
        ChipFixture("Apple M2 Pro", [(.performance, 8), (.efficiency, 4)], gpu: 19, memory: 32),
        ChipFixture("Apple M2 Max", [(.performance, 8), (.efficiency, 4)], gpu: 38, memory: 96),
        ChipFixture("Apple M2 Ultra", [(.performance, 16), (.efficiency, 8)], gpu: 76, memory: 192),
        ChipFixture("Apple M3", [(.performance, 4), (.efficiency, 4)], gpu: 10, memory: 24),
        ChipFixture("Apple M3 Pro", [(.performance, 6), (.efficiency, 6)], gpu: 18, memory: 36),
        ChipFixture("Apple M3 Max", [(.performance, 12), (.efficiency, 4)], gpu: 40, memory: 128),
        ChipFixture("Apple M3 Ultra", [(.performance, 24), (.efficiency, 8)], gpu: 80, memory: 512),
        ChipFixture("Apple M4", [(.performance, 4), (.efficiency, 6)], gpu: 10, memory: 32),
        ChipFixture("Apple M4 Pro", [(.performance, 10), (.efficiency, 4)], gpu: 20, memory: 64),
        ChipFixture("Apple M4 Max", [(.performance, 12), (.efficiency, 4)], gpu: 40, memory: 128),
        ChipFixture("Apple M5", [(.superior, 4), (.efficiency, 6)], gpu: 10, memory: 32),
        ChipFixture("Apple M5 Pro", [(.superior, 6), (.performance, 12)], gpu: 20, memory: 64),
        ChipFixture("Apple M5 Max", [(.superior, 6), (.performance, 12)], gpu: 40, memory: 128),
        ChipFixture("Apple M5 Ultra", [(.superior, 12), (.performance, 24)], gpu: 80, memory: 512),
        ChipFixture("Apple M6", [(.superior, 2), (.performance, 4), (.efficiency, 6)], gpu: 12, memory: 32),
        // Not of the M family: a chip from an iPhone, and one kind of core.
        ChipFixture("Apple A18 Pro", [(.performance, 2), (.efficiency, 4)], gpu: 5, memory: 8),
        ChipFixture("Intel Core i9", [(.performance, 8)], gpu: 1, memory: 32),
    ]

    /// The chip `MUSTATS_RENDER_CHIP` names, with or without "Apple".
    public static let rendered: ChipFixture? = {
        guard let name = ProcessInfo.processInfo.environment["MUSTATS_RENDER_CHIP"] else { return nil }
        return all.first { $0.name == name || $0.name == "Apple " + name }
    }()

    public var tiers: CoreTiers { CoreTiers(names: cores.map(\.tier.rawValue), levels: cores.count) }

    /// `snapshot` as this chip would report it: the same load, over these cores.
    public func applied(to snapshot: SystemSnapshot) -> SystemSnapshot {
        var snapshot = snapshot
        if var cpu = snapshot.cpu.value {
            let kinds: [CoreKind] = cores.count == 3 ? [.performance, .middle, .efficiency]
                : cores.count == 2 ? [.performance, .efficiency] : [.unknown]
            // The kernel lists the slowest kind first.
            cpu.coreKinds = zip(kinds, cores).reversed().flatMap { Array(repeating: $0, count: $1.count) }
            let busy = cpu.total.busy
            cpu.perCore = cpu.coreKinds.indices.map { index in
                let load = min(1, busy * (0.35 + 1.3 * Double((index * 7 + 3) % 11) / 10))
                return CPULoad(user: load * 0.62, system: load * 0.38, idle: 1 - load, nice: 0)
            }
            func mean(_ kind: CoreKind) -> Double? {
                let loads = zip(cpu.coreKinds, cpu.perCore).filter { $0.0 == kind }.map(\.1.busy)
                return loads.isEmpty ? nil : loads.reduce(0, +) / Double(loads.count)
            }
            (cpu.performanceBusy, cpu.middleBusy, cpu.efficiencyBusy) = (mean(.performance), mean(.middle), mean(.efficiency))
            snapshot.cpu = .value(cpu)
        }
        if var gpus = snapshot.gpu.value, !gpus.devices.isEmpty {
            gpus.devices[0].coreCount = gpu
            snapshot.gpu = .value(gpus)
        }
        if var memory = snapshot.memory.value, memory.totalBytes > 0 {
            let factor = Double(memoryGB) * 1_073_741_824 / Double(memory.totalBytes)
            for path in [\MemorySnapshot.totalBytes, \.appBytes, \.wiredBytes, \.compressedBytes, \.cachedBytes,
                         \.freeBytes, \.usedBytes] {
                memory[keyPath: path] = UInt64(Double(memory[keyPath: path]) * factor)
            }
            snapshot.memory = .value(memory)
        }
        if var system = snapshot.system.value {
            system.chipName = name
            system.logicalCores = cores.reduce(0) { $0 + $1.count }
            system.physicalCores = system.logicalCores
            system.performanceCores = cores.count > 1 ? cores[0].count : 0
            system.middleCores = cores.count == 3 ? cores[1].count : 0
            system.efficiencyCores = cores.count > 1 ? cores[cores.count - 1].count : 0
            system.gpuCoreCount = gpu
            snapshot.system = .value(system)
        }
        return snapshot
    }
}
