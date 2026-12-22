import SwiftUI
import MuStatsKit

/// Where everything on the live chip sits: the package, the silicon on it, the blocks on
/// each die and the cores in the blocks, and the memory modules beside it.
///
/// Worked out once from the size, the model and the core counts, and shared by the
/// drawing of the silicon and the lights laid over it, so a light cannot miss its core.
///
/// Each chip is arranged the way that chip is built: an M4 has its memory to the right,
/// an M4 Max between four modules, an M3 Ultra is two Max dies joined at the graphics,
/// an M5 Max a processor die beside a graphics die, an M5 Ultra two of those. Where on a
/// die a block lies is a drawing, and so is which of an Ultra's dies a core is on: macOS
/// says neither.
struct ChipFloorplan: Equatable {
    struct Block: Equatable {
        var frame: CGRect
        /// The strip the block's name and reading are set in.
        var label: CGRect
        /// One rectangle per core.
        var cells: [CGRect]
        /// Grid positions no core fills, drawn as cache so the block has no hole.
        var spare: [CGRect]
        /// The cache the cluster shares, lying between its cores.
        var cache: CGRect?
        /// How many cells make a row.
        var columns = 1

        /// Which way a core lies. Neighbours are mirror images of each other, as they are
        /// on a die, where two cores share the wiring between them.
        func flip(_ index: Int) -> (x: Bool, y: Bool) {
            ((index % columns) % 2 == 1, (index / columns) % 2 == 1)
        }
    }

    /// The cores of one kind on one die.
    struct Cluster: Equatable {
        var kind: CoreKind
        var block: Block
        /// Which of the kind's cores its first cell is.
        var first: Int
    }

    struct Die: Equatable {
        var frame: CGRect
        /// The strip along its edge that is left for the marking.
        var plate: CGRect
    }

    var size: CGSize
    var dies: [Die]
    /// The first cluster of each kind is the one that carries its reading.
    var clusters: [Cluster]
    /// The graphics cores, a block to a die that has any.
    var gpu: [Block]
    /// Where two dies are joined: the densest wiring on the package.
    var joins: [CGRect]
    var modules: [Block]
    /// Where the chip's name is set, and where its temperature is. The same strip on a
    /// chip that is one die.
    var nameplate: CGRect
    var heatplate: CGRect
    /// The blocks are too small for "P-cores", and say "P".
    var compact = false

    /// All of the silicon.
    var body: CGRect { dies.dropFirst().reduce(dies.first?.frame ?? .zero) { $0.union($1.frame) } }

    /// Memory cells in the order they fill: each module from its bottom row, the first
    /// module first.
    var memoryCells: [CGRect] { modules.flatMap(\.cells) }

    static let memoryColumns = 4
    static let memoryRows = 5

    /// An Ultra is two chips high.
    static func height(for model: ChipModel) -> CGFloat { model.tier == .ultra ? 336 : 268 }

    // MARK: Package

    static func make(size: CGSize, model: ChipModel = ChipModel(generation: nil), cores: [CoreKind: Int],
                     gpu: Int) -> ChipFloorplan {
        let inner = CGRect(origin: .zero, size: size).insetBy(dx: 11, dy: 11)
        let sides = model.memory
        let flanked = sides.left > 0
        let gap: CGFloat = flanked ? 8 : 11
        let memoryWidth: CGFloat = flanked ? 53 : (inner.width * 0.225).rounded()
        let room = inner.width - (memoryWidth + gap) * (flanked ? 2 : 1)

        // The silicon, as wide as it is and centred with its memory.
        var body = CGRect(x: inner.minX + (flanked ? memoryWidth + gap : 0), y: inner.minY,
                          width: room, height: inner.height)
        let processorWidth: CGFloat = 90
        let seam: CGFloat = 4
        if model.silicon == .split, model.tier == .pro {
            // The Pro has the Max's processor die and a smaller graphics die.
            let width = processorWidth + seam + 88
            body = CGRect(x: body.midX - width / 2, y: body.minY, width: width, height: body.height)
        } else if flanked, model.tier == .pro {
            body = body.insetBy(dx: 0, dy: (body.height * 0.07).rounded())
        }

        var plan = ChipFloorplan(size: size, dies: [], clusters: [], gpu: [], joins: [], modules: [],
                                 nameplate: .zero, heatplate: .zero)
        switch model.silicon {
        case .single:
            let die = body.insetBy(dx: 9, dy: 8)
            let (area, plate) = plan.addDie(body, content: die, plate: 17)
            if flanked { plan.stack(in: area, cores: cores, gpu: gpu) } else { plan.columns(in: area, cores: cores, gpu: gpu) }
            plan.nameplate = plate
            plan.heatplate = plate
        case .pair:
            plan.compact = true
            for (half, frame) in halves(of: body, seam: 7).enumerated() {
                let (area, plate) = plan.addDie(frame, content: frame.insetBy(dx: 9, dy: 6), plate: 14, atTop: half == 0)
                plan.stack(in: area, cores: share(cores, half: half), gpu: share(gpu, half: half),
                           first: half == 0 ? [:] : share(cores, half: 0), upsideDown: half == 1)
                if half == 0 { plan.nameplate = plate } else { plan.heatplate = plate }
            }
            plan.joins = [CGRect(x: body.minX + 8, y: body.midY - 4.5, width: body.width - 16, height: 9)]
        case .split, .splitPair:
            let isPair = model.silicon == .splitPair
            plan.compact = isPair
            for (half, row) in (isPair ? halves(of: body, seam: 7) : [body]).enumerated() {
                let processor = CGRect(x: row.minX, y: row.minY, width: processorWidth, height: row.height)
                let graphics = CGRect(x: processor.maxX + seam, y: row.minY,
                                      width: row.width - processorWidth - seam, height: row.height)
                let inset: CGFloat = isPair ? 6 : 8
                let plateHeight: CGFloat = isPair ? 14 : 17
                let (left, heat) = plan.addDie(processor, content: processor.insetBy(dx: 7, dy: inset),
                                               plate: plateHeight, atTop: isPair && half == 0)
                let (right, name) = plan.addDie(graphics, content: graphics.insetBy(dx: 7, dy: inset),
                                                plate: plateHeight, atTop: isPair && half == 0)
                plan.stackClusters(in: left, cores: isPair ? share(cores, half: half) : cores,
                                   first: half == 0 ? [:] : share(cores, half: 0))
                let count = isPair ? share(gpu, half: half) : max(gpu, 1)
                plan.gpu.append(block(right, count: count, gap: count > 24 ? 2 : 3, inset: isPair ? 3 : 4))
                if half == 0 { (plan.nameplate, plan.heatplate) = (name, heat) }
                plan.joins.append(CGRect(x: processor.maxX - 1, y: row.minY + 12, width: seam + 2, height: row.height - 24))
            }
            if isPair {
                let graphics = plan.dies[1].frame
                plan.joins.append(CGRect(x: graphics.minX + 8, y: body.midY - 4.5, width: graphics.width - 16, height: 9))
            }
        }

        // The memory, close against the silicon on each side that has any.
        for (count, x) in [(sides.left, plan.body.minX - gap - memoryWidth), (sides.right, plan.body.maxX + gap)]
        where count > 0 {
            let moduleGap: CGFloat = count > 2 ? 6 : 9
            // One package on its own is not as tall as the die it serves.
            let height = count == 1 ? min(plan.body.height, 134)
                : ((plan.body.height - moduleGap * CGFloat(count - 1)) / CGFloat(count)).rounded(.down)
            let top = count == 1 ? (plan.body.midY - height / 2).rounded() : plan.body.minY
            for index in 0..<count {
                plan.modules.append(memoryModule(CGRect(x: x, y: top + CGFloat(index) * (height + moduleGap),
                                                        width: memoryWidth, height: height)))
            }
        }
        return plan
    }

    private static func halves(of frame: CGRect, seam: CGFloat) -> [CGRect] {
        let height = ((frame.height - seam) / 2).rounded(.down)
        return [CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height),
                CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)]
    }

    /// Half of the cores, the odd one with the first half.
    private static func share(_ count: Int, half: Int) -> Int { half == 0 ? (count + 1) / 2 : count / 2 }
    private static func share(_ cores: [CoreKind: Int], half: Int) -> [CoreKind: Int] {
        cores.mapValues { share($0, half: half) }
    }

    // MARK: Dies

    /// Adds a die and gives back the part of it for the blocks, and its marking strip.
    private mutating func addDie(_ frame: CGRect, content: CGRect, plate height: CGFloat,
                                 atTop: Bool = false) -> (area: CGRect, plate: CGRect) {
        let gap: CGFloat = height > 15 ? 5 : 4
        let plate = CGRect(x: content.minX, y: atTop ? content.minY : content.maxY - height,
                           width: content.width, height: height)
        dies.append(Die(frame: frame, plate: plate))
        return (CGRect(x: content.minX, y: atTop ? plate.maxY + gap : content.minY, width: content.width,
                       height: content.height - height - gap), plate)
    }

    private static let split: CGFloat = 5

    /// The processor in a column on the left, the graphics in one on the right: the
    /// smaller chips.
    private mutating func columns(in area: CGRect, cores: [CoreKind: Int], gpu count: Int) {
        let width = ((area.width - Self.split) * 0.55).rounded()
        stackClusters(in: CGRect(x: area.minX, y: area.minY, width: width, height: area.height), cores: cores)
        gpu.append(Self.block(CGRect(x: area.minX + width + Self.split, y: area.minY,
                                     width: area.width - width - Self.split, height: area.height),
                              count: max(count, 1), gap: count > 40 ? 2 : 3))
    }

    /// The clusters one above the other, the fastest cores at the top.
    private mutating func stackClusters(in column: CGRect, cores: [CoreKind: Int], first: [CoreKind: Int] = [:]) {
        // A faster core is a larger core, so its block takes more of the column than its
        // count alone would give it; and no block is squeezed until its cores are lost.
        let weights: [(kind: CoreKind, weight: Double)] = [(.performance, 1.7), (.middle, 1.25), (.efficiency, 1.0)]
            .compactMap { kind, weight in cores[kind].flatMap { $0 > 0 ? (kind, Double($0) * weight) : nil } }
        guard !weights.isEmpty else {
            clusters.append(Cluster(kind: .performance, block: Self.block(column, count: 0, gap: 2.5), first: 0))
            return
        }
        let total = weights.reduce(0) { $0 + $1.weight }
        let least = weights.count == 2 ? 0.32 : 0.30
        var shares = weights.map { max($0.weight / total, least) }
        // The fastest never gets less than an even part.
        if weights.count == 2 { shares[0] = max(shares[0], 0.45) }
        let over = shares.reduce(0, +)
        let room = column.height - Self.split * CGFloat(weights.count - 1)
        var y = column.minY
        for (index, item) in weights.enumerated() {
            let isLast = index == weights.count - 1
            let height = isLast ? column.maxY - y : (room * shares[index] / over).rounded()
            let frame = CGRect(x: column.minX, y: y, width: column.width, height: height)
            // A small block spends less of itself on the cache.
            let cache: CGFloat = item.kind == .performance ? (height > 80 ? 12 : 7) : (height > 56 ? 7 : 5)
            clusters.append(Cluster(kind: item.kind,
                                    block: Self.block(frame, count: cores[item.kind] ?? 0, gap: 2.5, cache: cache,
                                                      inset: compact ? 3 : 4),
                                    first: first[item.kind] ?? 0))
            y += height + Self.split
        }
    }

    /// The processor across the top and the graphics across the bottom, as a Pro or a Max
    /// is laid out; the other way up on the second die of an Ultra.
    private mutating func stack(in area: CGRect, cores: [CoreKind: Int], gpu count: Int,
                                first: [CoreKind: Int] = [:], upsideDown: Bool = false) {
        let split: CGFloat = compact ? 4 : Self.split
        let slow = cores[.efficiency] ?? 0
        let strip: CGFloat = slow > 0 ? (compact ? 22 : 30) : 0
        let rest = area.height - split - (slow > 0 ? strip + split : 0)
        let fast = (rest * (count > 24 && !compact ? 0.46 : 0.50)).rounded()
        var y = upsideDown ? area.maxY : area.minY
        func take(_ height: CGFloat) -> CGRect {
            defer { y += (height + split) * (upsideDown ? -1 : 1) }
            return CGRect(x: area.minX, y: upsideDown ? y - height : y, width: area.width, height: height)
        }
        let inset: CGFloat = compact ? 3 : 4
        clusters.append(Cluster(kind: .performance,
                                block: Self.block(take(fast), count: cores[.performance] ?? 0, gap: 2.5,
                                                  cache: compact ? 5 : 8, inset: inset),
                                first: first[.performance] ?? 0))
        if slow > 0 {
            clusters.append(Cluster(kind: .efficiency,
                                    block: Self.strip(take(strip), count: slow, gap: 2.5, inset: inset,
                                                      labelWidth: compact ? 36 : 70),
                                    first: first[.efficiency] ?? 0))
        }
        gpu.append(Self.block(take(rest - fast), count: max(count, 1), gap: count > 24 ? 2 : 3, inset: inset))
    }

    // MARK: Blocks

    /// A block with its label strip and `count` cores tiled under it. A `cache` of that
    /// height lies between the rows of cores, or under the only row.
    static func block(_ frame: CGRect, count: Int, gap: CGFloat, cache: CGFloat = 0, inset: CGFloat = 4) -> Block {
        let content = frame.insetBy(dx: inset, dy: inset)
        let labelHeight: CGFloat = 11
        let label = CGRect(x: content.minX + 1, y: content.minY + 1, width: content.width - 1, height: labelHeight)
        let under = labelHeight + inset
        let area = CGRect(x: content.minX, y: content.minY + under,
                          width: content.width, height: content.height - under)
        let shared = cache > 0 && count > 0 ? cache + gap : 0
        var slots = grid(count: count, in: CGRect(x: area.minX, y: area.minY, width: area.width,
                                                  height: area.height - shared), gap: gap)
        let columns = max(slots.prefix { $0.minY == slots[0].minY }.count, 1)
        let rows = slots.count / columns
        var strip: CGRect?
        if shared > 0, rows > 0 {
            let above = max(rows / 2, 1)
            strip = CGRect(x: area.minX, y: slots[(above - 1) * columns].maxY + gap, width: area.width, height: cache)
            for index in slots.indices where index / columns >= above { slots[index].origin.y += shared }
        }
        return Block(frame: frame, label: label, cells: Array(slots.prefix(count)),
                     spare: Array(slots.dropFirst(count)), cache: strip, columns: columns)
    }

    /// A low block: its label at the left, its cores in one row after it, and the cache
    /// they share at the end of the row.
    static func strip(_ frame: CGRect, count: Int, gap: CGFloat, inset: CGFloat, labelWidth: CGFloat) -> Block {
        let content = frame.insetBy(dx: inset, dy: inset)
        let label = CGRect(x: content.minX + 1, y: content.midY - 5.5, width: labelWidth, height: 11)
        let row = CGRect(x: label.maxX + 2, y: content.minY, width: content.maxX - label.maxX - 2, height: content.height)
        let width = min((row.width - gap * CGFloat(count)) / (CGFloat(count) + 0.6), row.height * 1.25)
        let cells = (0..<count).map {
            CGRect(x: row.minX + CGFloat($0) * (width + gap), y: row.minY, width: width, height: row.height)
        }
        let end = row.minX + CGFloat(count) * (width + gap)
        return Block(frame: frame, label: label, cells: cells, spare: [],
                     cache: CGRect(x: end, y: row.minY, width: row.maxX - end, height: row.height), columns: count)
    }

    /// A memory module: its label, and a bank of cells that fills from the bottom.
    static func memoryModule(_ frame: CGRect) -> Block {
        let isNarrow = frame.width < 60
        let content = frame.insetBy(dx: isNarrow ? 3.5 : 6, dy: isNarrow ? 4 : 5)
        let labelHeight: CGFloat = 11
        let label = CGRect(x: content.minX, y: content.minY, width: content.width, height: labelHeight)
        let area = CGRect(x: content.minX, y: content.minY + labelHeight + 4,
                          width: content.width, height: content.height - labelHeight - 4)
        let rows = frame.height < 100 ? 3 : memoryRows
        let gap: CGFloat = 2
        let width = (area.width - CGFloat(memoryColumns - 1) * gap) / CGFloat(memoryColumns)
        let height = (area.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
        var cells: [CGRect] = []
        for row in (0..<rows).reversed() {
            for column in 0..<memoryColumns {
                cells.append(CGRect(x: area.minX + CGFloat(column) * (width + gap),
                                    y: area.minY + CGFloat(row) * (height + gap),
                                    width: width, height: height))
            }
        }
        return Block(frame: frame, label: label, cells: cells, spare: [], columns: memoryColumns)
    }

    /// `count` cells tiled to fill `area`, row by row, in the arrangement whose cells
    /// come out nearest to square with the fewest positions left over. Four cores are
    /// a two-by-two of large ones, twenty-four a tight grid of small ones, and both
    /// fill their block the way cores fill a die.
    static func grid(count: Int, in area: CGRect, gap: CGFloat) -> [CGRect] {
        guard count > 0, area.width > 0, area.height > 0 else { return [] }
        var best: (columns: Int, rows: Int, score: Double)?
        for columns in 1...count {
            let rows = (count + columns - 1) / columns
            let width = (area.width - CGFloat(columns - 1) * gap) / CGFloat(columns)
            let height = (area.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
            guard width >= 2, height >= 2 else { continue }
            let shape = abs(log(Double(width / height)))
            let spare = Double(columns * rows - count) / Double(count)
            let score = shape + spare * 1.4
            if best == nil || score < best!.score { best = (columns, rows, score) }
        }
        guard let best else { return [] }
        let width = (area.width - CGFloat(best.columns - 1) * gap) / CGFloat(best.columns)
        let height = (area.height - CGFloat(best.rows - 1) * gap) / CGFloat(best.rows)
        var slots: [CGRect] = []
        slots.reserveCapacity(best.columns * best.rows)
        for row in 0..<best.rows {
            for column in 0..<best.columns {
                slots.append(CGRect(x: area.minX + CGFloat(column) * (width + gap),
                                    y: area.minY + CGFloat(row) * (height + gap),
                                    width: width, height: height))
            }
        }
        return slots
    }
}
