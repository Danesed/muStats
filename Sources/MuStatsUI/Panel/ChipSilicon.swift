import SwiftUI
import MuStatsKit

/// The pictures the live chip is made of, drawn the way a die looks under a microscope.
///
/// What makes a photograph of a die read as one is not colour but structure: every core
/// is the same layout, mirrored across the cluster; caches are regular arrays beside
/// logic that has no visible order; the memory interfaces run along the edge; and the
/// polished surface throws light back in the colours of a thin film. All of that is
/// worked out here, pixel by pixel, from a fixed seed, so a chip looks the same every
/// time it is opened.
///
/// Drawn once, on the processor, into plain bitmaps: about 2 MB held while the chip is
/// on screen, and nothing for the graphics chip to run.
@MainActor
struct ChipArt {
    /// The package, the die and the memory, with nothing lit.
    let silicon: CGImage
    /// One core of each cluster with its circuits glowing. Every core of a cluster is the
    /// same picture, so there is one, mirrored where the core is.
    let clusters: [CGImage?]
    /// The GPU glows as a whole, so its light is the whole block; one to a die that has any.
    let gpu: [CGImage?]

    static func make(_ plan: ChipFloorplan, scale: CGFloat, tiers: CoreTiers = .current) -> ChipArt? {
        let pixels = ChipPixels(plan: plan, scale: scale, tiers: tiers)
        guard let silicon = pixels.silicon() else { return nil }
        // The two dies of an Ultra are the same die: one picture serves both.
        var clusters: [CGImage?] = []
        for (index, cluster) in plan.clusters.enumerated() {
            let twin = plan.clusters[..<index].firstIndex {
                $0.kind == cluster.kind && $0.block.cells.first?.size == cluster.block.cells.first?.size
            }
            clusters.append(twin.map { clusters[$0] } ?? pixels.light(cluster))
        }
        return ChipArt(silicon: silicon, clusters: clusters, gpu: plan.gpu.map(pixels.gpuLight))
    }
}

/// Keeps the last chip drawn for as long as the view that shows it lives.
@MainActor
final class ChipArtCache {
    private var key: (plan: ChipFloorplan, scale: CGFloat)?
    private var art: ChipArt?

    func art(for plan: ChipFloorplan, scale: CGFloat) -> ChipArt? {
        if let key, key.plan == plan, key.scale == scale { return art }
        art = ChipArt.make(plan, scale: scale)
        key = (plan, scale)
        return art
    }
}

// MARK: - Structure

/// What is where on a piece of silicon, before it has any colour.
struct ChipRelief {
    enum Style {
        case performance, efficiency, gpu
        /// Arrays only: the shared cache of a cluster.
        case cache
        /// The rest of the system on the chip, between the named blocks.
        case fabric
        /// The memory and display interfaces along the edge of the die.
        case interface
    }

    let width: Int
    let height: Int
    /// How much light the surface throws back.
    private(set) var tone: [Float]
    /// How bright it glows when it works. Logic runs hotter than the arrays beside it.
    private(set) var heat: [Float]
    /// Where on the film's colours it falls: neighbouring blocks differ a little.
    private(set) var film: [Float]

    init(width: Int, height: Int, style: Style, unit: Int, seed: UInt64) {
        self.width = max(width, 1)
        self.height = max(height, 1)
        let count = self.width * self.height
        tone = [Float](repeating: 0.10, count: count)
        heat = [Float](repeating: 0.06, count: count)
        film = [Float](repeating: 0, count: count)
        var random = ChipRandom(seed: seed)
        let all = Area(x: 0, y: 0, width: self.width, height: self.height)
        switch style {
        case .performance:
            // The first-level caches sit together at one end, the rest is cut up below.
            let caches = all.height * 24 / 100
            let half = all.width / 2
            array(Area(x: 0, y: 0, width: half, height: caches), unit: unit, &random)
            array(Area(x: half, y: 0, width: all.width - half, height: caches), unit: unit, &random)
            divide(Area(x: 0, y: caches, width: all.width, height: all.height - caches),
                   smallest: 6 * unit, arrays: 0.34, unit: unit, &random)
        case .efficiency:
            divide(all, smallest: 6 * unit, arrays: 0.40, unit: unit, &random)
        case .gpu:
            // Two halves that mirror each other around a spine of memory.
            let spine = max(all.width / 7, 2)
            let half = (all.width - spine) / 2
            divide(Area(x: 0, y: 0, width: half, height: all.height),
                   smallest: 4 * unit, arrays: 0.45, unit: unit, &random)
            array(Area(x: half, y: 0, width: spine, height: all.height), unit: unit, &random)
            mirrorRight(from: half)
        case .cache:
            tileArrays(all, unit: unit, &random)
        case .fabric:
            divide(all, smallest: 9 * unit, arrays: 0.30, unit: unit, &random)
        case .interface:
            interface(all, unit: unit, &random)
        }
    }

    private struct Area { var x, y, width, height: Int }

    /// Cuts an area in two, again and again, until the pieces are the size of a macro.
    private mutating func divide(_ area: Area, smallest: Int, arrays: Float, unit: Int, _ random: inout ChipRandom) {
        let wide = area.width >= area.height
        let length = wide ? area.width : area.height
        guard length >= smallest * 2, !(length < smallest * 3 && random.next() < 0.3) else {
            if random.next() < arrays { array(area, unit: unit, &random) } else { logic(area, unit: unit, &random) }
            return
        }
        let cut = min(max(Int(Float(length) * (0.32 + 0.36 * random.next())), smallest), length - smallest)
        var first = area
        var second = area
        if wide {
            first.width = cut; second.x += cut; second.width -= cut
        } else {
            first.height = cut; second.y += cut; second.height -= cut
        }
        divide(first, smallest: smallest, arrays: arrays, unit: unit, &random)
        divide(second, smallest: smallest, arrays: arrays, unit: unit, &random)
    }

    /// A memory array: banks of fine columns, with the row decoder down the middle.
    private mutating func array(_ area: Area, unit: Int, _ random: inout ChipRandom) {
        let shade = 0.46 + 0.16 * random.next()
        let hue = random.next() - 0.5
        let bank = 4 * unit + Int(random.next() * Float(2 * unit))
        let spine = area.width / 2
        each(area) { x, y in
            if x == 0 || y == 0 { return (0.07, 0.03, hue) }
            if abs(x - spine) < max(unit / 2, 1), area.width > 6 * unit { return (0.16, 0.30, hue) }
            if y % bank == 0 { return (0.20, 0.16, hue) }
            let column: Float = x % 2 == 0 ? 0.05 : -0.05
            return (shade + column, 0.34 + column, hue)
        }
    }

    /// Placed logic: no order to be seen, only patches that are denser and hotter.
    private mutating func logic(_ area: Area, unit: Int, _ random: inout ChipRandom) {
        let shade = 0.22 + 0.16 * random.next()
        let hue = random.next() - 0.5
        let warm = 0.55 + 0.35 * random.next()
        let patches = ChipNoise(columns: area.width / (3 * unit) + 2, rows: area.height / (3 * unit) + 2, &random)
        // Rows of standard cells: runs of a few pixels each, brighter or darker.
        var run = 0
        var level: Float = 0
        each(area) { x, y in
            if x == 0 || y == 0 { return (0.07, 0.03, hue) }
            if run == 0 {
                run = 1 + Int(random.next() * 3)
                level = random.next() - 0.5
            }
            run -= 1
            let patch = patches.value(Float(x) / Float(3 * unit), Float(y) / Float(3 * unit))
            return (shade + 0.15 * level + 0.14 * (patch - 0.5),
                    warm * (0.35 + 0.95 * patch) + 0.16 * level, hue + 0.12 * level)
        }
    }

    /// A field of equal arrays, as a large cache is built.
    private mutating func tileArrays(_ area: Area, unit: Int, _ random: inout ChipRandom) {
        let columns = max(area.width / (9 * unit), 1)
        let rows = max(area.height / (6 * unit), 1)
        let hue = random.next() - 0.5
        for row in 0..<rows {
            for column in 0..<columns {
                let x = area.width * column / columns
                let y = area.height * row / rows
                // The same array each time: only the seed's first draw differs.
                var same = ChipRandom(seed: 41)
                array(Area(x: area.x + x, y: area.y + y,
                           width: area.width * (column + 1) / columns - x,
                           height: area.height * (row + 1) / rows - y), unit: unit, &same)
            }
        }
        for y in area.y..<area.y + area.height {
            for index in (y * width + area.x)..<(y * width + area.x + area.width) {
                film[index] = film[index] * 0.3 + hue * 0.4
            }
        }
    }

    /// The same small driver over and over along the long side.
    private mutating func interface(_ area: Area, unit: Int, _ random: inout ChipRandom) {
        let tall = area.height > area.width
        let step = 5 * unit
        let hue = random.next() - 0.5
        each(area) { x, y in
            let along = (tall ? y : x) % step
            let across = tall ? x : y
            let depth = tall ? area.width : area.height
            if along == 0 { return (0.05, 0, hue) }
            if across < depth / 3 { return (0.52, 0, hue + 0.1) }
            if across == depth / 3 { return (0.08, 0, hue) }
            return (along % 2 == 0 ? 0.36 : 0.24, 0, hue)
        }
    }

    private mutating func each(_ area: Area, _ value: (_ x: Int, _ y: Int) -> (Float, Float, Float)) {
        for y in 0..<max(area.height, 0) {
            var index = (area.y + y) * width + area.x
            for x in 0..<max(area.width, 0) {
                let (t, h, f) = value(x, y)
                tone[index] = min(max(t, 0), 1)
                heat[index] = min(max(h, 0), 1)
                film[index] = f
                index += 1
            }
        }
    }

    /// Copies the first `half` columns to the right edge, back to front.
    private mutating func mirrorRight(from half: Int) {
        for y in 0..<height {
            for x in 0..<half {
                let source = y * width + x
                let target = y * width + (width - 1 - x)
                tone[target] = tone[source]
                heat[target] = heat[source]
                film[target] = film[source]
            }
        }
    }
}

/// SplitMix64: small, and the same numbers on every Mac.
struct ChipRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    /// 0 up to 1.
    mutating func next() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
    }
}

/// Smooth patches: random values on a coarse grid, blended between its points.
private struct ChipNoise {
    let columns: Int
    let rows: Int
    var values: [Float]

    init(columns: Int, rows: Int, _ random: inout ChipRandom) {
        self.columns = columns
        self.rows = rows
        values = (0..<columns * rows).map { _ in random.next() }
    }

    func value(_ x: Float, _ y: Float) -> Float {
        let column = min(Int(x), columns - 2)
        let row = min(Int(y), rows - 2)
        let fx = x - Float(column)
        let fy = y - Float(row)
        let index = row * columns + column
        let top = values[index] * (1 - fx) + values[index + 1] * fx
        let bottom = values[index + columns] * (1 - fx) + values[index + columns + 1] * fx
        return top * (1 - fy) + bottom * fy
    }
}

// MARK: - Colour

/// Turns the structure into pictures at one scale.
@MainActor
struct ChipPixels {
    let plan: ChipFloorplan
    let scale: CGFloat
    var tiers = CoreTiers.current

    typealias RGB = SIMD3<Float>

    /// The colours a film throws back as its thickness goes through one full turn.
    private static let films: [RGB] = (0..<256).map { step in
        let turn = 2 * Float.pi
        let phase = Float(step) / 256
        return RGB(0.5 + 0.5 * cosf(turn * phase), 0.5 + 0.5 * cosf(turn * (phase + 0.33)),
                   0.5 + 0.5 * cosf(turn * (phase + 0.67)))
    }

    static let superior = Hue(tint: RGB(1.00, 0.52, 0.68), lit: RGB(1.00, 0.88, 0.92))
    static let performance = Hue(tint: RGB(0.33, 0.74, 1.00), lit: RGB(0.80, 0.94, 1.00))
    static let efficiency = Hue(tint: RGB(0.36, 0.93, 0.78), lit: RGB(0.82, 1.00, 0.95))
    static let gpu = Hue(tint: RGB(0.72, 0.54, 1.00), lit: RGB(0.93, 0.87, 1.00))

    /// The colour goes with the name macOS gives a core, so a performance core is blue
    /// whether it is the fast one of an M4 or the slow one of an M5 Max.
    private func hue(_ kind: CoreKind) -> Hue {
        switch kind.tier(in: tiers) ?? .performance {
        case .superior: return Self.superior
        case .performance: return Self.performance
        case .efficiency: return Self.efficiency
        }
    }

    private static func style(_ kind: CoreKind) -> ChipRelief.Style { kind == .efficiency ? .efficiency : .performance }

    struct Hue {
        var tint: RGB
        var lit: RGB

        /// The colour of a circuit by how hot it runs: from the hue's own dark, through
        /// the hue, to nearly white.
        func glow(_ heat: Float) -> RGB {
            let h = min(max(heat, 0), 1)
            return h < 0.6 ? tint * (h * h * 2.2 + 0.05) : tint + (lit - tint) * ((h - 0.6) / 0.4)
        }
    }

    private var unit: Int { max(Int(scale.rounded()), 1) }

    /// A rectangle on whole pixels, so a light falls exactly on its core.
    static func snapped(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let x = (rect.minX * scale).rounded() / scale
        let y = (rect.minY * scale).rounded() / scale
        return CGRect(x: x, y: y, width: max((rect.width * scale).rounded(), 1) / scale,
                      height: max((rect.height * scale).rounded(), 1) / scale)
    }

    private func relief(_ rect: CGRect, _ style: ChipRelief.Style, seed: UInt64) -> ChipRelief {
        ChipRelief(width: Int((rect.width * scale).rounded()), height: Int((rect.height * scale).rounded()),
                   style: style, unit: unit, seed: seed)
    }

    // MARK: Lights

    func light(_ cluster: ChipFloorplan.Cluster) -> CGImage? {
        guard let cell = cluster.block.cells.first else { return nil }
        let relief = relief(cell, Self.style(cluster.kind), seed: Self.seed(cluster.kind))
        let hue = hue(cluster.kind)
        var canvas = Canvas(width: relief.width, height: relief.height)
        for index in relief.heat.indices { canvas.set(index, hue.glow(relief.heat[index])) }
        return canvas.image()
    }

    func gpuLight(_ block: ChipFloorplan.Block) -> CGImage? {
        guard let cell = block.cells.first else { return nil }
        let relief = relief(cell, .gpu, seed: Self.gpuSeed)
        let frame = Self.snapped(block.frame, scale: scale)
        var canvas = Canvas(width: Int((frame.width * scale).rounded()), height: Int((frame.height * scale).rounded()))
        for (index, cell) in block.cells.enumerated() {
            canvas.stamp(relief, at: origin(cell, from: frame.origin), flip: block.flip(index)) { heat, _, _, _, _ in
                (Self.gpu.glow(heat), 1)
            } reading: { $0.heat }
        }
        return canvas.image()
    }

    private static let gpuSeed: UInt64 = 5
    private static func seed(_ kind: CoreKind) -> UInt64 {
        switch kind {
        case .performance, .unknown: return 11
        case .middle: return 47
        case .efficiency: return 29
        }
    }

    private func origin(_ rect: CGRect, from corner: CGPoint) -> (x: Int, y: Int) {
        (Int((rect.minX * scale).rounded()) - Int((corner.x * scale).rounded()),
         Int((rect.minY * scale).rounded()) - Int((corner.y * scale).rounded()))
    }

    // MARK: Silicon

    /// One die alone, on whole pixels.
    private func picture(of die: ChipFloorplan.Die) -> (image: CGImage, frame: CGRect)? {
        let frame = Self.snapped(die.frame, scale: scale)
        var canvas = Canvas(width: Int((frame.width * scale).rounded()), height: Int((frame.height * scale).rounded()))
        let (width, height) = (Float(canvas.width), Float(canvas.height))

        /// Light thrown back by a thin film changes colour across the die.
        func surface(_ tone: Float, _ film: Float, _ x: Int, _ y: Int, tint: RGB?, gain: Float) -> RGB {
            let phase = 0.50 + 0.42 * Float(x) / width + 0.30 * Float(y) / height + 0.20 * film
            let colour = Self.films[Int((phase - phase.rounded(.down)) * 255)]
            var body = RGB(0.60, 0.68, 0.84) * 0.52 + colour * 0.48
            if let tint { body = body * 0.84 + tint * 0.16 }
            // A lamp above the top left corner.
            let lamp = 1.16 - 0.42 * (Float(x) / width * 0.5 + Float(y) / height * 0.5)
            return body * tone * gain * lamp
        }
        func paint(_ relief: ChipRelief, _ rect: CGRect, flip: (x: Bool, y: Bool) = (false, false),
                   tint: RGB? = nil, gain: Float) {
            canvas.stamp(relief, at: origin(rect, from: frame.origin), flip: flip) { tone, film, x, y, _ in
                (surface(tone, film, x, y, tint: tint, gain: gain), 1)
            } reading: { $0.tone }
        }

        paint(relief(frame, .fabric, seed: 83), frame, gain: 0.62)
        // The interfaces: a strip along each edge, deepest beside the memory.
        for (rect, seed) in edges(of: frame) { paint(relief(rect, .interface, seed: seed), rect, gain: 0.78) }

        for (block, style, seed, hue) in blocks where die.frame.contains(block.frame) {
            canvas.shade(origin(block.frame, from: frame.origin),
                         width: Int(block.frame.width * scale), height: Int(block.frame.height * scale), by: 0.24)
            if let cache = block.cache { paint(relief(cache, .cache, seed: 7), cache, tint: hue.tint, gain: 0.62) }
            for cell in block.spare { paint(relief(cell, .cache, seed: 7), cell, gain: 0.46) }
            guard let first = block.cells.first else { continue }
            let core = relief(first, style, seed: seed)
            for (index, cell) in block.cells.enumerated() {
                paint(core, cell, flip: block.flip(index), tint: hue.tint, gain: 0.70)
            }
        }
        canvas.shade(origin(die.plate, from: frame.origin), width: Int(die.plate.width * scale),
                     height: Int(die.plate.height * scale), by: 0.30)
        return canvas.image().map { ($0, frame) }
    }

    private var blocks: [(ChipFloorplan.Block, ChipRelief.Style, UInt64, Hue)] {
        plan.clusters.map { ($0.block, Self.style($0.kind), Self.seed($0.kind), hue($0.kind)) }
            + plan.gpu.map { ($0, .gpu, Self.gpuSeed, Self.gpu) }
    }

    private func edges(of die: CGRect) -> [(CGRect, UInt64)] {
        let depth: CGFloat = 6
        let inset: CGFloat = 1.5
        let run = die.insetBy(dx: inset, dy: inset)
        return [
            (CGRect(x: run.maxX - depth, y: run.minY + depth, width: depth, height: run.height - 2 * depth), 3),
            (CGRect(x: run.minX, y: run.minY + depth, width: depth, height: run.height - 2 * depth), 4),
            (CGRect(x: run.minX, y: run.minY, width: run.width, height: depth - 1), 6),
            (CGRect(x: run.minX, y: run.maxY - depth + 1, width: run.width, height: depth - 1), 9),
        ]
    }

    func silicon() -> CGImage? {
        let (width, height) = (Int((plan.size.width * scale).rounded(.up)), Int((plan.size.height * scale).rounded(.up)))
        let dies = plan.dies.compactMap(picture)
        guard width > 0, height > 0, dies.count == plan.dies.count,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: Canvas.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // Top left is the origin from here on, as in the floorplan.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        ChipPackage.board(plan, in: context, scale: scale)
        for module in plan.modules { ChipPackage.module(module, in: context, scale: scale) }
        for die in dies { ChipPackage.mount(die.image, at: die.frame, in: context) }
        for join in plan.joins { ChipPackage.join(join, in: context, scale: scale) }
        return context.makeImage()
    }

    // MARK: Pixels

    /// A bitmap that is written to by hand.
    private struct Canvas {
        static let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        let width: Int
        let height: Int
        private var bytes: [UInt8]

        init(width: Int, height: Int) {
            self.width = max(width, 1)
            self.height = max(height, 1)
            bytes = [UInt8](repeating: 0, count: self.width * self.height * 4)
        }

        mutating func set(_ index: Int, _ colour: RGB) {
            let value = (colour.clamped(lowerBound: .zero, upperBound: .one) * 255).rounded(.toNearestOrEven)
            bytes[index * 4] = UInt8(value.x)
            bytes[index * 4 + 1] = UInt8(value.y)
            bytes[index * 4 + 2] = UInt8(value.z)
            bytes[index * 4 + 3] = 255
        }

        /// Darkens what is already there.
        mutating func shade(_ origin: (x: Int, y: Int), width w: Int, height h: Int, by factor: Float) {
            for y in max(origin.y, 0)..<max(min(origin.y + h, height), max(origin.y, 0)) {
                for x in max(origin.x, 0)..<max(min(origin.x + w, width), max(origin.x, 0)) {
                    let index = (y * width + x) * 4
                    for channel in 0..<3 { bytes[index + channel] = UInt8(Float(bytes[index + channel]) * factor) }
                }
            }
        }

        /// Puts a piece of silicon down, mirrored or not, through a colour.
        mutating func stamp(_ relief: ChipRelief, at origin: (x: Int, y: Int), flip: (x: Bool, y: Bool),
                            _ colour: (_ value: Float, _ film: Float, _ x: Int, _ y: Int, _ index: Int) -> (RGB, Float),
                            reading: (ChipRelief) -> [Float]) {
            let values = reading(relief)
            for y in 0..<relief.height {
                let py = origin.y + y
                guard py >= 0, py < height else { continue }
                let row = (flip.y ? relief.height - 1 - y : y) * relief.width
                for x in 0..<relief.width {
                    let px = origin.x + x
                    guard px >= 0, px < width else { continue }
                    let source = row + (flip.x ? relief.width - 1 - x : x)
                    set(py * width + px, colour(values[source], relief.film[source], px, py, source).0)
                }
            }
        }

        func image() -> CGImage? {
            guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                           space: Self.space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}
