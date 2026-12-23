import AppKit
import CoreText
import MuStatsKit
import SwiftUI

/// The battery drawings other than the system's own. Each has a fixed width, so the menu
/// bar never moves with the charge, and says the same things: how full, charging or held,
/// low, and the percentage when the user wants it, inside where it fits and beside it
/// where it does not.
struct BatteryArt {
    enum Glyph { case bolt, plug }

    let look: BatteryLook
    let charge: Double
    let glyph: Glyph?
    /// The digits, without the sign. Nil when the user has turned them off.
    let digits: String?
    /// The bar's colour, and the one for the charge, which can be red or yellow.
    let mark: NSColor
    let ink: NSColor
    let scale: CGFloat
    let context: CGContext

    static let trackAlpha: CGFloat = 0.4
    private static let textGap: CGFloat = 4
    private static let ringDiameter: CGFloat = 19
    private static let discDiameter: CGFloat = 16
    private static let line: CGFloat = 2.2
    private static let body = CGSize(width: 23, height: 12)
    private static let steps = 4, cells = 5
    private static let numberSize: CGFloat = 11.5
    private static let boltSlot: CGFloat = 7

    // MARK: Size

    static func width(_ look: BatteryLook, showsPercentage: Bool) -> CGFloat {
        let art: CGFloat
        switch look {
        case .system, .outline: return 0
        case .ring, .gauge: return ringDiameter
        case .disc: return discDiameter
        case .number: return ceil(textWidth("100", size: numberSize, weight: .medium)) + boltSlot
        case .pie: art = discDiameter
        case .vertical: art = 10
        case .segments: art = body.width + 2.5
        case .signal: art = CGFloat(steps) * 4.5 - 1.5
        case .dots: art = CGFloat(cells) * 6 - 2
        case .slider: art = 26
        }
        return showsPercentage ? art + textGap + besideWidth : art
    }

    static let besideWidth = ceil(textWidth("100%", size: Design.MenuBar.valueFontSize, weight: .regular))

    // MARK: Drawing

    /// Draws at `x`, centred on `midY`. Inside a layer, since the glyphs are cut out of
    /// what is under them.
    func draw(x: CGFloat, midY: CGFloat, height: CGFloat) {
        let width = Self.width(look, showsPercentage: digits != nil)
        let box = CGRect(x: x, y: midY - height / 2, width: width, height: height)
        context.saveGState()
        context.clip(to: box.insetBy(dx: -2, dy: 0))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer {
            context.endTransparencyLayer()
            context.restoreGState()
        }
        switch look {
        case .system, .outline: break
        case .ring: arc(CGPoint(x: box.midX, y: midY), from: .pi / 2, sweep: 2 * .pi)
        case .gauge: arc(CGPoint(x: box.midX, y: midY - 1), from: .pi * 1.25, sweep: 1.5 * .pi)
        case .disc: disc(CGPoint(x: box.midX, y: midY))
        case .pie: pie(CGPoint(x: x + Self.discDiameter / 2, y: midY))
        case .vertical: vertical(x, midY)
        case .segments: segments(x, midY)
        case .signal: signal(x, midY)
        case .dots: dots(x, midY)
        case .slider: slider(x, midY)
        case .number: number(box)
        }
        switch look {
        case .pie, .vertical, .segments, .signal, .dots, .slider:
            guard let digits else { break }
            let size = Design.MenuBar.valueFontSize
            let text = digits + "%"
            // Right-aligned, as every number in the bar is.
            write(text, at: CGPoint(x: box.maxX - Self.textWidth(text, size: size, weight: .regular) / 2, y: midY),
                  size: size, weight: .regular)
        default: break
        }
    }

    /// A stroke as long as the charge. Closed it is the ring, and open at the bottom the
    /// gauge, with the bolt in the opening.
    private func arc(_ center: CGPoint, from start: CGFloat, sweep: CGFloat) {
        let radius = (Self.ringDiameter - Self.line) / 2
        context.setLineWidth(Self.line)
        context.setLineCap(.round)
        func stroke(_ share: Double, _ color: CGColor) {
            guard share > 0 else { return }
            context.setStrokeColor(color)
            context.addArc(center: center, radius: radius, startAngle: start,
                           endAngle: start - sweep * share, clockwise: true)
            context.strokePath()
        }
        // The dimmed part is under the whole of it: two round ends would overlap.
        stroke(1, dimmed)
        clear { stroke(charge, mark.withAlphaComponent(1).cgColor) }
        stroke(charge, ink.cgColor)
        let isOpen = sweep < 2 * .pi
        if let digits {
            write(digits, at: CGPoint(x: center.x, y: center.y + (isOpen ? 0.5 : 0)), size: digits.count > 2 ? 6.5 : 8.5, weight: .semibold)
            if let glyph {
                cut(glyph, at: CGPoint(x: center.x, y: center.y + (isOpen ? 1.8 - radius : radius - 1)), size: 0.45, halo: 1)
            }
        } else if let glyph {
            cut(glyph, at: center, size: 0.72, halo: 0)
        }
    }

    /// Fills from the bottom, like a glass.
    private func disc(_ center: CGPoint) {
        let box = CGRect(x: center.x - Self.discDiameter / 2, y: center.y - Self.discDiameter / 2,
                         width: Self.discDiameter, height: Self.discDiameter)
        let level = CGRect(x: box.minX, y: box.minY, width: box.width, height: snap(box.height * charge))
        context.saveGState()
        context.addEllipse(in: box)
        context.clip()
        fill(level, rest: box)
        context.restoreGState()
        if let glyph {
            cut(glyph, at: center, size: 0.8, halo: 1)
        } else if let digits {
            write(digits, at: center, size: digits.count > 2 ? 6.5 : 8.5, weight: .bold, cutFrom: level)
        }
    }

    private func pie(_ center: CGPoint) {
        let radius = Self.discDiameter / 2
        func slice(_ from: Double, _ to: Double, _ color: CGColor) {
            guard to > from else { return }
            context.move(to: center)
            context.addArc(center: center, radius: radius, startAngle: .pi / 2 - 2 * .pi * from,
                           endAngle: .pi / 2 - 2 * .pi * to, clockwise: true)
            context.closePath()
            context.setFillColor(color)
            context.fillPath()
        }
        slice(charge, 1, dimmed)
        slice(0, charge, ink.cgColor)
        if let glyph { cut(glyph, at: center, size: 0.8, halo: 1) }
    }

    private func vertical(_ x: CGFloat, _ midY: CGFloat) {
        let body = CGRect(x: x, y: snap(midY - 8.5), width: 10, height: 14.5)
        context.setFillColor(dimmed)
        context.addPath(Path(roundedRect: CGRect(x: body.midX - 2, y: body.maxY + 1, width: 4, height: 1.5),
                             cornerRadius: 0.75).cgPath)
        context.fillPath()
        context.saveGState()
        context.addPath(Path(roundedRect: body, cornerRadius: 3, style: .continuous).cgPath)
        context.clip()
        fill(CGRect(x: body.minX, y: body.minY, width: body.width, height: snap(max(body.height * charge, charge > 0 ? 2 : 0))),
             rest: body)
        context.restoreGState()
        if let glyph { cut(glyph, at: CGPoint(x: body.midX, y: body.midY), size: 0.72, halo: 1) }
    }

    /// The system's shape in five cells.
    private func segments(_ x: CGFloat, _ midY: CGFloat) {
        let body = CGRect(x: x, y: snap(midY - Self.body.height / 2), width: Self.body.width, height: Self.body.height)
        context.setFillColor(dimmed)
        context.addPath(Path(roundedRect: CGRect(x: body.maxX + 1, y: midY - 2, width: 1.5, height: 4), cornerRadius: 0.75).cgPath)
        context.fillPath()
        context.saveGState()
        context.addPath(Path(roundedRect: body, cornerRadius: 3.75, style: .continuous).cgPath)
        context.clip()
        // On whole pixels at 2x: 3.5, 3.5, 3, 3.5, 3.5 with a gap of 1.5.
        var left = body.minX
        for (index, width) in [CGFloat(3.5), 3.5, 3, 3.5, 3.5].enumerated() {
            context.setFillColor(index < lit(of: Self.cells) ? ink.cgColor : dimmed)
            context.fill(CGRect(x: left, y: body.minY, width: width, height: body.height))
            left += width + 1.5
        }
        context.restoreGState()
        if let glyph { cut(glyph, at: CGPoint(x: body.midX, y: body.midY), size: 1, halo: 1.15) }
    }

    /// Four columns, each taller than the last. The bolt has the empty corner over them.
    private func signal(_ x: CGFloat, _ midY: CGFloat) {
        for index in 0..<Self.steps {
            let column = CGRect(x: x + CGFloat(index) * 4.5, y: snap(midY - 7), width: 3, height: 5 + CGFloat(index) * 3)
            context.setFillColor(index < lit(of: Self.steps) ? ink.cgColor : dimmed)
            context.addPath(Path(roundedRect: column, cornerRadius: 1).cgPath)
            context.fillPath()
        }
        if let glyph { cut(glyph, at: CGPoint(x: x + 3.5, y: midY + 4), size: 0.55, halo: 1) }
    }

    private func dots(_ x: CGFloat, _ midY: CGFloat) {
        for index in 0..<Self.cells {
            context.setFillColor(index < lit(of: Self.cells) ? ink.cgColor : dimmed)
            context.fillEllipse(in: CGRect(x: x + CGFloat(index) * 6, y: midY - 2, width: 4, height: 4))
        }
        if let glyph { cut(glyph, at: CGPoint(x: x + 14, y: midY), size: 0.8, halo: 1.15) }
    }

    /// A line with a knob at the charge. The bolt is cut out of the knob, which grows for it.
    private func slider(_ x: CGFloat, _ midY: CGFloat) {
        let track = CGRect(x: x, y: midY - 1.5, width: 26, height: 3)
        let diameter: CGFloat = glyph == nil ? 9 : 13
        let center = CGPoint(x: snap(x + diameter / 2 + (track.width - diameter) * charge), y: midY)
        context.saveGState()
        context.addPath(Path(roundedRect: track, cornerRadius: 1.5).cgPath)
        context.clip()
        fill(CGRect(x: track.minX, y: track.minY, width: center.x - x, height: track.height), rest: track)
        context.restoreGState()
        func circle(_ diameter: CGFloat) {
            context.fillEllipse(in: CGRect(x: center.x - diameter / 2, y: midY - diameter / 2, width: diameter, height: diameter))
        }
        clear { circle(diameter + 2.5) }
        context.setFillColor(ink.cgColor)
        circle(diameter)
        if let glyph { clear { Self.fill(glyph, at: center, size: 0.68, in: context) } }
    }

    /// The digits over a line as long as the charge.
    private func number(_ box: CGRect) {
        let track = CGRect(x: box.minX, y: snap(box.midY - 7.5), width: box.width, height: 2.5)
        context.saveGState()
        context.addPath(Path(roundedRect: track, cornerRadius: 1.25).cgPath)
        context.clip()
        fill(CGRect(x: track.minX, y: track.minY, width: snap(track.width * charge), height: track.height), rest: track)
        context.restoreGState()
        let text = digits ?? String(Int((charge * 100).rounded()))
        let width = Self.textWidth(text, size: Self.numberSize, weight: .medium)
        let slot = glyph == nil ? 0 : Self.boltSlot
        let left = box.midX - (width + slot) / 2
        if let glyph { cut(glyph, at: CGPoint(x: left + 2.5, y: box.midY + 2), size: 0.6, halo: 0) }
        write(text, at: CGPoint(x: left + slot + width / 2, y: box.midY + 2), size: Self.numberSize, weight: .medium)
    }

    // MARK: Parts

    private var dimmed: CGColor { mark.withAlphaComponent(mark.alphaComponent * Self.trackAlpha).cgColor }

    private func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }

    /// How many of `count` pieces are lit: any charge lights one.
    private func lit(of count: Int) -> Int { Int((charge * Double(count)).rounded(.up)) }

    private func fill(_ level: CGRect, rest: CGRect) {
        context.setFillColor(dimmed)
        context.fill(rest)
        clear { context.fill(level) }
        context.setFillColor(ink.cgColor)
        context.fill(level)
    }

    private func clear(_ body: () -> Void) {
        context.setBlendMode(.clear)
        body()
        context.setBlendMode(.normal)
    }

    private func cut(_ glyph: Glyph, at center: CGPoint, size: CGFloat, halo: CGFloat) {
        Self.cut(glyph, at: center, size: size, halo: halo, color: ink, in: context)
    }

    /// Text centred on `center` by the height of its digits. Over `region` it is cut out
    /// of the charge, and painted everywhere else.
    private func write(_ text: String, at center: CGPoint, size: CGFloat, weight: NSFont.Weight, cutFrom region: CGRect? = nil) {
        let font = Self.font(size, weight)
        let origin = CGPoint(x: center.x - Self.textWidth(text, size: size, weight: weight) / 2,
                             y: snap(center.y - font.capHeight / 2))
        func paint() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: text, attributes: [.font: font, .foregroundColor: mark]))
            context.textPosition = origin
            CTLineDraw(line, context)
        }
        guard let region else { return paint() }
        context.saveGState()
        context.clip(to: region)
        clear(paint)
        context.restoreGState()
        context.saveGState()
        context.clip(to: CGRect(x: region.minX - 4, y: region.maxY, width: region.width + 8, height: 40))
        paint()
        context.restoreGState()
    }

    /// The number beside a drawing, right-aligned as every number in the bar is.
    static func writeBeside(_ text: String, right: CGFloat, midY: CGFloat, color: NSColor, scale: CGFloat, in context: CGContext) {
        let size = Design.MenuBar.valueFontSize
        BatteryArt(look: .pie, charge: 0, glyph: nil, digits: nil, mark: color, ink: color, scale: scale, context: context)
            .write(text, at: CGPoint(x: right - textWidth(text, size: size, weight: .regular) / 2, y: midY),
                   size: size, weight: .regular)
    }

    private static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    private static func textWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font(size, weight)]).width
    }

    // MARK: Glyphs

    private static func fill(_ glyph: Glyph, at center: CGPoint, size: CGFloat, in context: CGContext) {
        var place = CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: size, y: size)
        guard let path = (glyph == .bolt ? bolt : plug).copy(using: &place) else { return }
        context.addPath(path)
        context.fillPath()
    }

    /// Clears the gap around a glyph, then paints the glyph in it. At size 1 it is as large
    /// as in the system's battery.
    static func cut(_ glyph: Glyph, at center: CGPoint, size: CGFloat, halo: CGFloat, color: NSColor, in context: CGContext) {
        var place = CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: size, y: size)
        guard let path = (glyph == .bolt ? bolt : plug).copy(using: &place) else { return }
        if halo > 0 {
            context.setBlendMode(.clear)
            context.setLineJoin(.round)
            context.setLineWidth(halo * 2)
            context.addPath(path)
            context.drawPath(using: .fillStroke)
            context.setBlendMode(.normal)
        }
        context.setFillColor(color.cgColor)
        context.addPath(path)
        context.fillPath()
    }

    /// Measured off `battery-bolt-large` in ControlCenter.app, y up, from the centre. One
    /// shape and not a stroke over a fill, which would show: the bar's ink is translucent.
    private static let bolt: CGPath = {
        let path = CGMutablePath()
        path.addLines(between: [
            CGPoint(x: 1.85, y: 6.35), CGPoint(x: -4.08, y: -0.87), CGPoint(x: 0.16, y: -0.87),
            CGPoint(x: -1.85, y: -6.35), CGPoint(x: 4.08, y: 0.87), CGPoint(x: -0.16, y: 0.87),
        ])
        path.closeSubpath()
        return path.union(path.copy(strokingWithWidth: 1, lineCap: .round, lineJoin: .round, miterLimit: 1))
    }()

    /// `battery-plug-large`: two pins, a body that ends in a half circle, and the cable.
    private static let plug: CGPath = {
        let path = CGMutablePath()
        for pin in [CGFloat(-2.6), 0.8] {
            path.addRoundedRect(in: CGRect(x: pin, y: 3.4, width: 1.8, height: 4.25), cornerWidth: 0.9, cornerHeight: 0.9)
        }
        path.move(to: CGPoint(x: 0, y: 4.5))
        path.addArc(tangent1End: CGPoint(x: 4.35, y: 4.5), tangent2End: CGPoint(x: 4.35, y: 2), radius: 0.6)
        path.addLine(to: CGPoint(x: 4.35, y: 2))
        path.addArc(center: CGPoint(x: 0, y: 2), radius: 4.35, startAngle: 0, endAngle: .pi, clockwise: true)
        path.addArc(tangent1End: CGPoint(x: -4.35, y: 4.5), tangent2End: CGPoint(x: 0, y: 4.5), radius: 0.6)
        path.closeSubpath()
        path.addRoundedRect(in: CGRect(x: -1.25, y: -6.95, width: 2.5, height: 5.2), cornerWidth: 0.55, cornerHeight: 0.55)
        return path.normalized(using: .winding)
    }()
}
