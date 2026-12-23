import AppKit
import MuStatsKit

/// The Wi-Fi drawings. The waves and the two links of the hotspot are the system's symbols;
/// the shapes that only say how much are the battery's.
@MainActor
struct WiFiArt {
    let state: MenuBarItemRender.WiFiState
    let mark: NSColor
    let scale: CGFloat
    let context: CGContext

    /// Fitted to the pixels of the icon of macOS 27, which stands over the middle.
    /// A whole point: macOS shows one drawing on every display, and half of one blurs at 1x.
    private static let symbolSize: CGFloat = 15
    private static let symbolRise: CGFloat = 1
    private static let wedge = CGSize(width: 18, height: 13)
    private static let badge = CGSize(width: 23, height: 15)
    private static let gap: CGFloat = 4

    private enum Part { case symbol(String, Double), wedge, badge, shape(BatteryLook) }

    /// What is drawn, left to right. With no connection every look is the barred waves, and
    /// on a hotspot the links take the place of the waves, as in macOS.
    private static func parts(_ state: MenuBarItemRender.WiFiState) -> [Part] {
        guard state.isConnected else { return [.symbol("wifi.slash", 1)] }
        let links = Part.symbol("personalhotspot", 1)
        func shape(_ look: BatteryLook) -> [Part] { (state.isHotspot ? [links] : []) + [.shape(look)] }
        switch state.look {
        case .system: return [state.isHotspot ? links : .symbol("wifi", state.level ?? 0)]
        case .wedge: return [state.isHotspot ? links : .wedge]
        case .radio: return [state.isHotspot ? links : .symbol("dot.radiowaves.left.and.right", state.level ?? 0)]
        case .badge: return [.badge]
        // The links go in the middle.
        case .ring: return [.shape(.ring)]
        case .gauge: return [.shape(.gauge)]
        case .disc: return shape(.disc)
        case .pie: return shape(.pie)
        case .signal: return shape(.signal)
        case .dots: return shape(.dots)
        case .slider: return shape(.slider)
        case .number: return shape(.number)
        }
    }

    /// These have no room inside: the number is text beside them.
    static func besideText(_ state: MenuBarItemRender.WiFiState) -> String? {
        guard state.isConnected, [.system, .wedge, .radio, .badge].contains(state.look) else { return nil }
        return state.digits.map { $0 + "%" }
    }

    static func width(_ state: MenuBarItemRender.WiFiState) -> CGFloat {
        let parts = parts(state)
        let art = parts.reduce(CGFloat(parts.count - 1) * gap) { $0 + width($1, state) }
        return besideText(state) == nil ? art : art + gap + BatteryArt.besideWidth
    }

    private static func width(_ part: Part, _ state: MenuBarItemRender.WiFiState) -> CGFloat {
        switch part {
        case .symbol(let name, _): ceil(symbol(name, 1)?.size.width ?? 0)
        case .wedge: wedge.width
        case .badge: badge.width
        case .shape(let look): BatteryArt.width(look, showsPercentage: state.digits != nil)
        }
    }

    func draw(x: CGFloat, midY: CGFloat, height: CGFloat) {
        var left = x
        let parts = Self.parts(state)
        // Beside another shape it is on the middle, as the shape is.
        let rise = parts.count == 1 ? Self.symbolRise : 0
        for part in parts {
            let width = Self.width(part, state)
            switch part {
            case .symbol(let name, let value): draw(name, value, center: CGPoint(x: left + width / 2, y: midY + rise), size: 1)
            case .wedge: drawWedge(left, midY)
            case .badge: drawBadge(left, midY)
            case .shape(let look):
                let isRound = look == .ring || look == .gauge
                BatteryArt(look: look, charge: state.level ?? 0, glyph: nil,
                           digits: isRound && state.isHotspot ? nil : state.digits,
                           mark: mark, ink: mark, scale: scale, context: context)
                    .draw(x: left, midY: midY, height: height)
                if isRound, state.isHotspot { draw("personalhotspot", 1, center: CGPoint(x: left + width / 2, y: midY), size: 0.54) }
            }
            left += width + Self.gap
        }
        if let text = Self.besideText(state) {
            BatteryArt.writeBeside(text, right: left + BatteryArt.besideWidth, midY: midY, color: mark, scale: scale, in: context)
        }
    }

    /// Fills from the point outwards, as the waves do.
    private func drawWedge(_ x: CGFloat, _ midY: CGFloat) {
        let tip = CGPoint(x: x + Self.wedge.width / 2, y: midY - Self.wedge.height / 2)
        func sector(_ radius: CGFloat, _ alpha: CGFloat) {
            guard radius > 0 else { return }
            context.move(to: tip)
            context.addArc(center: tip, radius: radius, startAngle: .pi * 0.75, endAngle: .pi * 0.25, clockwise: true)
            context.closePath()
            context.setFillColor(mark.withAlphaComponent(mark.alphaComponent * alpha).cgColor)
            context.fillPath()
        }
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        sector(Self.wedge.height, BatteryArt.trackAlpha)
        context.setBlendMode(.copy)
        sector(Self.wedge.height * (state.level ?? 0), 1)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// A solid body with the symbol cut out of it, as the pills of the tools are.
    private func drawBadge(_ x: CGFloat, _ midY: CGFloat) {
        let body = CGRect(x: x, y: ((midY - Self.badge.height / 2) * scale).rounded() / scale,
                          width: Self.badge.width, height: Self.badge.height)
        guard let image = Self.symbol(state.isHotspot ? "personalhotspot" : "wifi", state.isHotspot ? 1 : state.level ?? 0) else { return }
        let extent = CGSize(width: image.size.width * 0.71, height: image.size.height * 0.71)
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(mark.cgColor)
        context.addPath(CGPath(roundedRect: body, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil))
        context.fillPath()
        image.draw(in: CGRect(x: body.midX - extent.width / 2, y: body.midY - extent.height / 2,
                              width: extent.width, height: extent.height),
                   from: .zero, operation: .destinationOut, fraction: 1)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// The symbol's own opacity says which waves are lit; the colour is laid over it.
    private func draw(_ name: String, _ value: Double, center: CGPoint, size: CGFloat) {
        guard let image = Self.symbol(name, value) else { return }
        let extent = CGSize(width: image.size.width * size, height: image.size.height * size)
        let box = CGRect(x: ((center.x - extent.width / 2) * scale).rounded() / scale,
                         y: ((center.y - extent.height / 2) * scale).rounded() / scale,
                         width: extent.width, height: extent.height)
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        image.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1)
        context.setBlendMode(.sourceIn)
        context.setFillColor(mark.cgColor)
        context.fill(box.insetBy(dx: -1, dy: -1))
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private static var symbols: [String: NSImage] = [:]

    private static func symbol(_ name: String, _ value: Double) -> NSImage? {
        // Three waves, so four pictures at most.
        let lit = (min(max(value, 0), 1) * 3).rounded(.up) / 3
        let key = "\(name) \(lit)"
        if let image = symbols[key] { return image }
        let image = NSImage(systemSymbolName: name, variableValue: lit, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: symbolSize, weight: .medium))
        symbols[key] = image
        return image
    }
}
