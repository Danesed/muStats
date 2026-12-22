import SwiftUI

/// What the die sits on: the green-black substrate with its traces and capacitors, and
/// the memory packages beside it. Plain Core Graphics into the chip's one bitmap.
enum ChipPackage {
    static let dieRadius: CGFloat = 2.5
    static let moduleRadius: CGFloat = 3
    static let boardRadius: CGFloat = 12

    private static func colour(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
    private static func white(_ alpha: CGFloat) -> CGColor { colour(1, 1, 1, alpha) }
    private static let gold = (red: CGFloat(0.80), green: CGFloat(0.66), blue: CGFloat(0.40))

    private static func fill(_ path: CGPath, _ colours: [CGColor], from start: CGPoint, to end: CGPoint,
                             in context: CGContext) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: colours as CFArray, locations: nil) else { return }
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(gradient, start: start, end: end,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    private static func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        let radius = min(radius, rect.width / 2, rect.height / 2)
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    // MARK: Board

    static func board(_ plan: ChipFloorplan, in context: CGContext, scale: CGFloat) {
        let rect = CGRect(origin: .zero, size: plan.size)
        let shape = rounded(rect, boardRadius)
        fill(shape, [colour(0.085, 0.125, 0.118), colour(0.040, 0.062, 0.062)],
             from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY), in: context)
        context.saveGState()
        context.addPath(shape)
        context.clip()
        traces(plan, in: context, scale: scale)
        capacitors(plan, in: context)
        context.restoreGState()
        context.addPath(rounded(rect.insetBy(dx: 0.5, dy: 0.5), boardRadius - 0.5))
        context.setStrokeColor(white(0.14))
        context.setLineWidth(1)
        context.strokePath()
    }

    /// The wiring under the solder mask: bundles that leave the silicon and turn at 45°, and
    /// the buses to the memory, which are the densest thing on a real package.
    private static func traces(_ plan: ChipFloorplan, in context: CGContext, scale: CGFloat) {
        var random = ChipRandom(seed: 17)
        let hair = max(1 / scale, 0.5)
        context.setLineWidth(hair)
        context.setStrokeColor(colour(0.42, 0.62, 0.54, 0.16))
        let body = plan.body
        for edge in edges(plan) {
            let length = edge.isVertical ? body.height : body.width
            var at: CGFloat = 8
            while at < length - 12 {
                let lines = 3 + Int(random.next() * 4)
                let lean: CGFloat = random.next() < 0.5 ? -1 : 1
                for line in 0..<lines {
                    let offset = at + CGFloat(line) * 1.8
                    let turn = 2.5 + CGFloat(line) * 0.6
                    // As far as the board goes, where a small chip leaves more of it.
                    let reach = max(edge.reach, 14) + 3
                    func point(_ along: CGFloat, _ out: CGFloat) -> CGPoint {
                        switch edge {
                        case .left: return CGPoint(x: body.minX - out, y: body.minY + along)
                        case .top: return CGPoint(x: body.minX + along, y: body.minY - out)
                        case .bottom: return CGPoint(x: body.minX + along, y: body.maxY + out)
                        }
                    }
                    context.move(to: point(offset, 0))
                    context.addLine(to: point(offset, turn))
                    context.addLine(to: point(offset + lean * (14 - turn), 14))
                    if reach > 17 { context.addLine(to: point(offset + lean * (14 - turn), reach)) }
                }
                at += CGFloat(lines) * 1.8 + 5 + CGFloat(random.next()) * 9
            }
        }
        context.strokePath()

        context.setStrokeColor(colour(gold.red, gold.green, gold.blue, 0.34))
        for module in plan.modules {
            let isLeft = module.frame.midX < body.midX
            let from = isLeft ? module.frame.maxX : body.maxX
            let to = isLeft ? body.minX : module.frame.minX
            var y = module.frame.minY + module.frame.height * 0.14
            var line = 0
            while y < module.frame.maxY - module.frame.height * 0.14 {
                // A gap every eight lines: a byte lane.
                if line % 9 != 8 {
                    context.move(to: CGPoint(x: from, y: y))
                    context.addLine(to: CGPoint(x: to, y: y))
                }
                line += 1
                y += 1.5
            }
        }
        context.strokePath()
    }

    /// The edges of the silicon with no memory against them, and how much board is beyond.
    private enum Edge {
        case left(CGFloat), top(CGFloat), bottom(CGFloat)
        var isVertical: Bool { if case .left = self { return true } else { return false } }
        var reach: CGFloat {
            switch self { case .left(let reach), .top(let reach), .bottom(let reach): return reach }
        }
    }
    private static func edges(_ plan: ChipFloorplan) -> [Edge] {
        let body = plan.body
        let hasMemoryLeft = plan.modules.contains { $0.frame.midX < body.midX }
        return (hasMemoryLeft ? [] : [.left(body.minX)]) + [.top(body.minY), .bottom(plan.size.height - body.maxY)]
    }

    /// Where two dies meet: a strip of fine bright wires, closer than any on the board.
    static func join(_ frame: CGRect, in context: CGContext, scale: CGFloat) {
        context.setFillColor(colour(0.05, 0.05, 0.05))
        context.fill(frame)
        let hair = 1 / scale
        let across = frame.width > frame.height
        let length = across ? frame.width : frame.height
        var at: CGFloat = 0
        var line = 0
        while at < length {
            // Every ninth is a gap, and one in four of the rest catches more light.
            if line % 9 != 8 {
                context.setFillColor(colour(gold.red, gold.green, gold.blue, line % 4 == 0 ? 0.95 : 0.55))
                context.fill(across ? CGRect(x: frame.minX + at, y: frame.minY, width: hair, height: frame.height)
                                    : CGRect(x: frame.minX, y: frame.minY + at, width: frame.width, height: hair))
            }
            line += 1
            at += 2 * hair
        }
    }

    /// The capacitors that steady the supply: rows of them around the die.
    private static func capacitors(_ plan: ChipFloorplan, in context: CGContext) {
        let die = plan.body
        func part(_ centre: CGPoint, across: Bool) {
            let size = across ? CGSize(width: 5, height: 2.6) : CGSize(width: 2.6, height: 5)
            let rect = CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2,
                              width: size.width, height: size.height)
            context.setFillColor(colour(0, 0, 0, 0.45))
            context.fill(rect.offsetBy(dx: 0.5, dy: 0.8))
            context.setFillColor(colour(0.36, 0.29, 0.22))
            context.fill(rect)
            context.setFillColor(colour(0.66, 0.67, 0.68))
            let cap: CGFloat = 1.2
            if across {
                context.fill(CGRect(x: rect.minX, y: rect.minY, width: cap, height: rect.height))
                context.fill(CGRect(x: rect.maxX - cap, y: rect.minY, width: cap, height: rect.height))
            } else {
                context.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: cap))
                context.fill(CGRect(x: rect.minX, y: rect.maxY - cap, width: rect.width, height: cap))
            }
            context.setFillColor(white(0.20))
            context.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 0.5))
        }
        let away: CGFloat = 5.6
        let hasMemoryLeft = plan.modules.contains { $0.frame.midX < die.midX }
        let groups: [CGFloat] = die.width < 180 ? [0.25, 0.75] : [0.16, 0.50, 0.84]
        for group in groups {
            for step in -2...2 {
                let x = die.minX + die.width * group + CGFloat(step) * 7
                part(CGPoint(x: x, y: die.minY - away), across: true)
                part(CGPoint(x: x, y: die.maxY + away), across: true)
                // A second row where a smaller chip leaves room for one.
                if die.minY > 20 {
                    part(CGPoint(x: x, y: die.minY - away - 7), across: true)
                    part(CGPoint(x: x, y: die.maxY + away + 7), across: true)
                }
            }
        }
        if !hasMemoryLeft {
            for group in [0.27, 0.73] as [CGFloat] {
                for step in -2...2 {
                    part(CGPoint(x: die.minX - away, y: die.minY + die.height * group + CGFloat(step) * 7), across: false)
                }
            }
        }
        // Pin one: a gold triangle, so the part goes on the right way round.
        context.setFillColor(colour(gold.red, gold.green, gold.blue, 0.75))
        context.move(to: CGPoint(x: 5.5, y: plan.size.height - 10.5))
        context.addLine(to: CGPoint(x: 5.5, y: plan.size.height - 5.5))
        context.addLine(to: CGPoint(x: 10.5, y: plan.size.height - 5.5))
        context.closePath()
        context.fillPath()
    }

    // MARK: Die

    /// Sets the die down: its shadow, the picture, the seal ring and the light on its edge.
    static func mount(_ image: CGImage, at frame: CGRect, in context: CGContext) {
        let shape = rounded(frame, dieRadius)
        context.saveGState()
        // The shadow is in the bitmap's own space, where up is positive.
        context.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: colour(0, 0, 0, 0.9))
        context.addPath(shape)
        context.setFillColor(colour(0.03, 0.035, 0.05))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(shape)
        context.clip()
        context.saveGState()
        // A picture is drawn upside down in a flipped space unless it is turned back.
        context.translateBy(x: frame.minX, y: frame.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(origin: .zero, size: frame.size))
        context.restoreGState()
        // One soft band of light across the polished face.
        if let sheen = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [white(0), white(0.085), white(0)] as CFArray,
                                  locations: [0.18, 0.34, 0.52]) {
            context.setBlendMode(.screen)
            context.drawLinearGradient(sheen, start: frame.origin, end: CGPoint(x: frame.maxX, y: frame.maxY),
                                       options: [])
        }
        context.restoreGState()

        // The seal ring, and the sawn edge catching the light.
        context.addPath(rounded(frame.insetBy(dx: 1.25, dy: 1.25), dieRadius - 1))
        context.setStrokeColor(colour(gold.red, gold.green, gold.blue, 0.30))
        context.setLineWidth(0.5)
        context.strokePath()
        let ring = rounded(frame, dieRadius).copy(strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter, miterLimit: 4)
        fill(ring, [white(0.55), white(0.08)], from: frame.origin, to: CGPoint(x: frame.maxX, y: frame.maxY),
             in: context)
    }

    // MARK: Memory

    /// A memory package: black moulded resin with a window onto its banks of cells.
    static func module(_ module: ChipFloorplan.Block, in context: CGContext, scale: CGFloat) {
        let frame = module.frame
        let shape = rounded(frame, moduleRadius)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: colour(0, 0, 0, 0.85))
        context.addPath(shape)
        context.setFillColor(colour(0.07, 0.075, 0.08))
        context.fillPath()
        context.restoreGState()
        fill(shape, [colour(0.135, 0.14, 0.15), colour(0.062, 0.066, 0.074)],
             from: frame.origin, to: CGPoint(x: frame.maxX, y: frame.maxY), in: context)

        // Moulded resin is not smooth: a grain one pixel fine.
        context.saveGState()
        context.addPath(shape)
        context.clip()
        var random = ChipRandom(seed: 23)
        let grain = 1 / scale
        for shade in [white(0.05), colour(0, 0, 0, 0.16)] {
            let specks = (0..<Int(frame.width * frame.height * 0.27)).map { _ in
                CGRect(x: frame.minX + CGFloat(random.next()) * frame.width,
                       y: frame.minY + CGFloat(random.next()) * frame.height, width: grain, height: grain)
            }
            context.setFillColor(shade)
            context.fill(specks)
        }
        context.restoreGState()

        for cell in module.cells { bank(cell, in: context, scale: scale) }

        // The dimple the mould leaves in one corner, to say which way round it goes.
        let dimple = CGRect(x: frame.maxX - 9.5, y: frame.minY + 6, width: 4, height: 4)
        context.setFillColor(colour(0, 0, 0, 0.45))
        context.fillEllipse(in: dimple)
        context.setStrokeColor(white(0.14))
        context.setLineWidth(0.5)
        context.strokeEllipse(in: dimple)
        let ring = shape.copy(strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter, miterLimit: 4)
        fill(ring, [white(0.26), white(0.04)], from: frame.origin, to: CGPoint(x: frame.maxX, y: frame.maxY),
             in: context)
    }

    /// One bank, dark: fine word lines, with the sense amplifiers across the middle.
    private static func bank(_ cell: CGRect, in context: CGContext, scale: CGFloat) {
        context.setFillColor(colour(0.13, 0.145, 0.17))
        context.fill(cell)
        context.setFillColor(white(0.055))
        let hair = 1 / scale
        var y = cell.minY + hair
        while y < cell.maxY {
            context.fill(CGRect(x: cell.minX, y: y, width: cell.width, height: hair))
            y += 2 * hair
        }
        context.setFillColor(colour(0, 0, 0, 0.40))
        context.fill(CGRect(x: cell.minX, y: cell.midY - hair, width: cell.width, height: 2 * hair))
    }
}
