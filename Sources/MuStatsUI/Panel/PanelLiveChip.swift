import SwiftUI
import MuStatsKit

/// The live chip: this Mac's processor drawn as the package it is, lit by its load.
///
/// An extra, off by default. Nothing here samples: it draws the snapshot the panel
/// already holds, and only while its tab is the one on screen.
///
/// The picture is the one Apple shows of these chips: a die on a package with the
/// memory modules beside it, because on Apple silicon the memory sits on the package.
/// Every part that lights is a reading. Each core is its own cell and its circuits glow
/// with its own busy fraction; the GPU reports one utilisation, so its cores glow
/// together; the memory cells fill with what is in use, in the three kinds the memory
/// module lists; and the die warms with the processor's temperature. The structure
/// inside a core is drawing (see `ChipArt`), and so is what lies between the cores:
/// nothing that is only drawing lights up on its own.
///
/// Two layers. The silicon is one picture, drawn once and kept while the chip is shown.
/// The lights are the same circuits glowing, laid over it, and only their opacity
/// follows the readings: a new sample is a handful of fades for the compositor and not a
/// redraw.
struct PanelLiveChip: View {
    let engine: MetricsEngine
    var parts = ChipPart.allCases

    @Environment(\.metricFormatter) private var formatter
    @Environment(\.displayScale) private var displayScale
    @State private var pictures = ChipArtCache()

    /// One hue per kind of block, the way the chip is shown on a keynote slide.
    enum Tint {
        static let superior = Color(red: 1.00, green: 0.52, blue: 0.68)
        static let performance = Color(red: 0.33, green: 0.74, blue: 1.00)
        static let efficiency = Color(red: 0.36, green: 0.93, blue: 0.78)
        static let gpu = Color(red: 0.72, green: 0.54, blue: 1.00)
        static let app = Color(red: 0.42, green: 0.74, blue: 1.00)
        static let wired = Color(red: 0.25, green: 0.47, blue: 0.95)
        static let compressed = Color(red: 0.60, green: 0.48, blue: 0.98)
        static let heat = Color(red: 1.00, green: 0.52, blue: 0.20)

        static func cores(_ kind: CoreKind) -> Color {
            switch kind.tier() ?? .performance {
            case .superior: return superior
            case .performance: return performance
            case .efficiency: return efficiency
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.s) {
            ForEach(parts) { part in
                switch part {
                case .drawing: drawing
                case .legend: legend
                }
            }
        }
        .padding(.horizontal, Design.Space.m)
        .padding(.vertical, Design.Space.s)
    }

    private var drawing: some View {
        let cpu = engine.cpu.value
        let gpu = engine.gpu.value?.primary
        let memory = engine.memory.value
        let cores = Self.cores(cpu)
        let model = ChipModel(name: engine.system.value?.chipName ?? "")
        let height = ChipFloorplan.height(for: model)
        return GeometryReader { proxy in
            let plan = ChipFloorplan.make(
                size: CGSize(width: proxy.size.width, height: height), model: model,
                cores: cores.mapValues(\.count), gpu: Self.gpuCoreCount(gpu))
            ZStack(alignment: .topLeading) {
                if let art = pictures.art(for: plan, scale: displayScale) {
                    Image(decorative: art.silicon, scale: displayScale)
                    lights(plan, art: art, cores: cores, gpu: gpu, memory: memory)
                }
                ChipEtching(cells: plan.memoryCells).equatable()
                labels(plan, cores: cores, gpu: gpu, memory: memory)
            }
            .frame(width: plan.size.width, height: plan.size.height, alignment: .topLeading)
        }
        .frame(height: height)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary(cpu: cpu, gpu: gpu, memory: memory))
    }

    // MARK: Lights

    @ViewBuilder
    private func lights(_ plan: ChipFloorplan, art: ChipArt, cores: [CoreKind: [Double]],
                        gpu: GPUDevice?, memory: MemorySnapshot?) -> some View {
        // The die's own warmth, under the cores so they shine through it.
        if let celsius = engine.thermal.value?.cpuCelsius {
            let body = plan.body
            RadialGradient(colors: [Tint.heat.opacity(Self.warmth(celsius)), .clear],
                           center: .center, startRadius: 0, endRadius: max(body.width, body.height) * 0.58)
                .clipShape(ChipCells(cells: plan.dies.map { $0.frame.offsetBy(dx: -body.minX, dy: -body.minY) },
                                     range: 0...Double(plan.dies.count), radius: ChipPackage.dieRadius))
                .placed(in: body)
                .blendMode(.screen)
                .animation(Design.Motion.respectingAccessibility(.easeOut(duration: 1.2)), value: celsius)
                .allowsHitTesting(false)
        }
        ForEach(Array(plan.clusters.enumerated()), id: \.offset) { index, cluster in
            ChipCoreLights(block: cluster.block, picture: art.clusters[index],
                           loads: Array((cores[cluster.kind] ?? []).dropFirst(cluster.first)),
                           tint: Tint.cores(cluster.kind), scale: displayScale)
        }
        // One utilisation for the whole GPU, so one light in the shape of its cores.
        ForEach(Array(plan.gpu.enumerated()), id: \.offset) { index, block in
            if let picture = art.gpu[index] {
                ChipLight(picture: picture, tint: Tint.gpu, load: gpu?.utilization ?? 0, scale: displayScale)
                    .placed(in: ChipPixels.snapped(block.frame, scale: displayScale))
            }
        }
        if let memory {
            let fill = Self.memoryFill(memory, cells: plan.memoryCells.count)
            ChipCells(cells: plan.memoryCells, range: 0...fill.app, radius: 1)
                .fill(Tint.app)
            ChipCells(cells: plan.memoryCells, range: fill.app...fill.wired, radius: 1)
                .fill(Tint.wired)
            ChipCells(cells: plan.memoryCells, range: fill.wired...fill.compressed, radius: 1)
                .fill(Tint.compressed)
            // Pressure is the reading that says the memory is short, and it takes the
            // colour the rest of the panel gives it, on the modules' edge.
            if let color = Self.pressureColor(memory) {
                ForEach(Array(plan.modules.enumerated()), id: \.offset) { _, module in
                    RoundedRectangle(cornerRadius: ChipPackage.moduleRadius, style: .continuous)
                        .strokeBorder(color, lineWidth: 1)
                        .shadow(color: color.opacity(0.8), radius: 4)
                        .placed(in: module.frame)
                }
            }
        }
    }

    // MARK: Labels

    @ViewBuilder
    private func labels(_ plan: ChipFloorplan, cores: [CoreKind: [Double]],
                        gpu: GPUDevice?, memory: MemorySnapshot?) -> some View {
        // Each reading is said once: the second die of an Ultra has the names alone.
        ForEach(Array(plan.clusters.enumerated()), id: \.offset) { index, cluster in
            let isFirst = plan.clusters[..<index].allSatisfy { $0.kind != cluster.kind }
            // With one kind of core there is no name for it: they are the processor.
            let tier = CoreTiers.current.levels > 1 ? cluster.kind.tier() : nil
            label(tier.map { plan.compact ? $0.letter : $0.coresLabel } ?? "CPU",
                  isFirst ? Self.mean(cores[cluster.kind] ?? []).map { formatter.percent($0) } : nil,
                  tint: Tint.cores(cluster.kind))
                .placed(in: cluster.block.label, alignment: .leading)
        }
        ForEach(Array(plan.gpu.enumerated()), id: \.offset) { index, block in
            label("GPU", index == 0 ? gpu?.utilization.map { formatter.percent($0) } : nil, tint: Tint.gpu)
                .placed(in: block.label, alignment: .leading)
        }
        if let first = plan.modules.first {
            label("RAM", memory.map { formatter.percent($0.usedFraction) }, tint: Tint.app)
                .placed(in: first.label, alignment: .leading)
        }
        if plan.modules.count > 1 {
            engraved(memory.map { formatter.memory($0.totalBytes) } ?? "")
                .placed(in: plan.modules[plan.modules.count / 2].label, alignment: .leading)
        }
        // The nameplate: what the chip is, and how hot it runs.
        engraved((engine.system.value?.chipName ?? "").uppercased())
            .padding(.leading, 6)
            .padding(.trailing, plan.nameplate == plan.heatplate ? 34 : 4)
            .placed(in: plan.nameplate, alignment: .leading)
        if let celsius = engine.thermal.value?.cpuCelsius {
            Text(formatter.temperature(celsius))
                .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Tint.heat.opacity(0.55 + 0.45 * min(Self.warmth(celsius) * 4, 1)))
                .padding(.trailing, 6)
                .placed(in: plan.heatplate, alignment: .trailing)
        }
    }

    private func label(_ title: String, _ value: String?, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3.5) {
            Text(String(localized: String.LocalizationValue(title)).uppercased())
                .font(.system(size: 8.5, weight: .bold))
                .kerning(0.5)
                .foregroundStyle(tint.opacity(0.9))
            if let value {
                Text(value)
                    .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                    .contentTransition(.numericText())
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    /// Lettering as it is on a part: small capitals, widely spaced, the colour of
    /// the marking and not of the light.
    private func engraved(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 8, weight: .semibold))
            .kerning(0.9)
            .foregroundStyle(.white.opacity(0.42))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private var legend: some View {
        HStack(spacing: Design.Space.s) {
            swatch(Tint.app, "App")
            swatch(Tint.wired, "Wired")
            swatch(Tint.compressed, "Compressed")
            Spacer(minLength: Design.Space.s)
            Text("bright = high load")
        }
        .font(Design.Text.caption)
        .foregroundStyle(Design.Palette.tertiaryText)
        .lineLimit(1)
    }

    private func swatch(_ color: Color, _ title: String) -> some View {
        HStack(spacing: Design.Space.xs) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(localizing: title)
        }
    }

    // MARK: Data

    /// How much of a light shows for a load. Never fully dark, so an idle core is
    /// still a core, and never flat white, so the silicon under it stays visible.
    static func brightness(_ load: Double) -> Double {
        0.04 + 0.84 * min(max(load, 0), 1)
    }

    /// The die's glow for a temperature: nothing below 55 °C, full at 100 °C.
    static func warmth(_ celsius: Double) -> Double {
        0.26 * min(max((celsius - 55) / 45, 0), 1)
    }

    /// Where each kind of memory ends, counted in cells from the first: app, then
    /// wired after it, then compressed. Together they are the memory in use.
    static func memoryFill(_ memory: MemorySnapshot, cells: Int) -> (app: Double, wired: Double, compressed: Double) {
        guard memory.totalBytes > 0 else { return (0, 0, 0) }
        let total = Double(memory.totalBytes)
        let count = Double(cells)
        let app = min(Double(memory.appBytes) / total, 1) * count
        let wired = min(app + Double(memory.wiredBytes) / total * count, count)
        let compressed = min(wired + Double(memory.compressedBytes) / total * count, count)
        return (app, wired, compressed)
    }

    static func pressureColor(_ memory: MemorySnapshot) -> Color? {
        if memory.memoryPressure == .critical || memory.pressureFraction >= 0.85 { return .red }
        if memory.memoryPressure == .warning || memory.pressureFraction >= 0.70 { return .orange }
        return nil
    }

    /// Every core the GPU reports, up to an Ultra's eighty; ten where it reports none.
    static func gpuCoreCount(_ gpu: GPUDevice?) -> Int {
        min(max(gpu?.coreCount ?? 10, 1), 80)
    }

    static func mean(_ loads: [Double]) -> Double? {
        loads.isEmpty ? nil : loads.reduce(0, +) / Double(loads.count)
    }

    /// Per-core busy fractions split by kind. A Mac that does not report kinds puts
    /// every core in the performance cluster.
    static func cores(_ cpu: CPUSnapshot?) -> [CoreKind: [Double]] {
        var cores: [CoreKind: [Double]] = [:]
        for (index, core) in (cpu?.perCore ?? []).enumerated() {
            let kind = cpu.flatMap { index < $0.coreKinds.count ? $0.coreKinds[index] : nil } ?? .unknown
            cores[kind == .unknown ? .performance : kind, default: []].append(core.busy)
        }
        return cores
    }

    private func accessibilitySummary(cpu: CPUSnapshot?, gpu: GPUDevice?, memory: MemorySnapshot?) -> String {
        var parts: [String] = []
        if let cpu { parts.append("CPU \(formatter.percent(cpu.total.busy))") }
        if let utilization = gpu?.utilization { parts.append("GPU \(formatter.percent(utilization))") }
        if let memory { parts.append("memory \(formatter.percent(memory.usedFraction))") }
        return "Live chip: " + parts.joined(separator: ", ")
    }
}

// MARK: - Lights

/// The lights of one cluster, a core to a cell. Each is the one picture of that kind of
/// core, turned the way its core lies.
private struct ChipCoreLights: View {
    let block: ChipFloorplan.Block
    let picture: CGImage?
    let loads: [Double]
    let tint: Color
    let scale: CGFloat

    var body: some View {
        if let picture {
            ForEach(0..<min(block.cells.count, loads.count), id: \.self) { index in
                let flip = block.flip(index)
                ChipLight(picture: picture, tint: tint, load: loads[index], scale: scale)
                    .scaleEffect(x: flip.x ? -1 : 1, y: flip.y ? -1 : 1)
                    .placed(in: ChipPixels.snapped(block.cells[index], scale: scale), alignment: .topLeading)
            }
        }
    }
}

/// Circuits at work: a fade the compositor runs, with a bloom that grows with it.
private struct ChipLight: View {
    let picture: CGImage
    let tint: Color
    let load: Double
    let scale: CGFloat

    var body: some View {
        Image(decorative: picture, scale: scale)
            .opacity(PanelLiveChip.brightness(load))
            .shadow(color: tint.opacity(0.8 * load), radius: 5)
            // Screened over the silicon: light adds to what is under it.
            .blendMode(.screen)
            .animation(Design.Motion.respectingAccessibility(.easeOut(duration: 0.6)), value: load)
            .allowsHitTesting(false)
    }
}

/// A run of cells as one shape: cell `n` is lit when `n` falls inside `range`, and
/// the cell a bound lands in is lit for that fraction of its width.
struct ChipCells: Shape {
    var cells: [CGRect]
    var lower: Double
    var upper: Double
    var radius: CGFloat

    init(cells: [CGRect], range: ClosedRange<Double>, radius: CGFloat) {
        self.cells = cells
        self.lower = range.lowerBound
        self.upper = range.upperBound
        self.radius = radius
    }

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(lower, upper) }
        set { lower = newValue.first; upper = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (index, cell) in cells.enumerated() {
            let from = min(max(lower - Double(index), 0), 1)
            let to = min(max(upper - Double(index), 0), 1)
            guard to > from else { continue }
            let lit = CGRect(x: cell.minX + cell.width * CGFloat(from), y: cell.minY,
                             width: cell.width * CGFloat(to - from), height: cell.height)
            path.addRoundedRect(in: lit, cornerSize: CGSize(width: radius, height: radius))
        }
        return path
    }
}

private extension View {
    /// Sized and moved to `rect` in the chip's own coordinates.
    func placed(in rect: CGRect, alignment: Alignment = .center) -> some View {
        frame(width: rect.width, height: rect.height, alignment: alignment)
            .offset(x: rect.minX, y: rect.minY)
    }
}

// MARK: - Memory rows

/// The word lines of the memory once more, in shadow, over the light: a bank that is in
/// use is a lit array and not a flat patch of colour.
///
/// Shapes and not a `Canvas`: a canvas is drawn with Metal by the app itself, and that
/// aborts on a virtual Mac with an Intel processor (macOS 15, seen in CI).
struct ChipEtching: View, Equatable {
    let cells: [CGRect]

    var body: some View {
        ZStack {
            Lines(cells: cells, isMiddle: false).fill(.black.opacity(0.20))
            Lines(cells: cells, isMiddle: true).fill(.black.opacity(0.38))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Lines: Shape {
        let cells: [CGRect]
        let isMiddle: Bool

        func path(in rect: CGRect) -> Path {
            var path = Path()
            for cell in cells {
                if isMiddle {
                    path.addRect(CGRect(x: cell.minX, y: cell.midY - 0.5, width: cell.width, height: 1))
                } else {
                    for y in stride(from: cell.minY + 1, to: cell.maxY, by: 2) {
                        path.addRect(CGRect(x: cell.minX, y: y, width: cell.width, height: 0.5))
                    }
                }
            }
            return path
        }
    }
}
