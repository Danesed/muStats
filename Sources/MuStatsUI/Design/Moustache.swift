import SwiftUI

/// The moustache in μStats. "mu-stats" said aloud is half a moustache already, so it turns
/// up where nobody is told about it: on the About logo, after seven taps.
///
/// Every style is the same number of curves, so one can turn into the next.
enum Moustache: Int, CaseIterable {
    case handlebar = 1, walrus, dali, pencil

    /// The box it is drawn in, y pointing down.
    static let box = CGSize(width: 24, height: 10)

    /// The right half, from the top of the middle round the tip to the bottom of the
    /// middle: a start, then five cubics of two controls and an end. The left half is this
    /// mirrored, so the two sides can never drift apart.
    var points: [CGFloat] {
        switch self {
        case .handlebar:
            [12, 3, 13.6, 1.2, 16.6, 1.4, 18.4, 3.6, 19.6, 5.0, 21.6, 5.0, 22.2, 3.4, 22.5, 2.6, 22.2, 1.8, 21.4, 1.7,
             23.4, 1.0, 24.4, 4.6, 22.0, 6.6, 19.6, 8.6, 15.6, 8.0, 12, 5.8]
        case .walrus:
            [12, 1.8, 13.8, 0.2, 18.0, 0.4, 20.2, 2.8, 21.6, 4.4, 22.6, 6.4, 22.8, 8.8, 22.8, 9.6, 22.2, 10, 21.4, 9.8,
             20.4, 9.5, 19.4, 8.6, 18.2, 8.4, 16.2, 8.0, 13.8, 8.4, 12, 7.0]
        case .dali:
            [12, 6.4, 14.0, 5.2, 17.0, 6.4, 19.4, 4.6, 21.2, 3.2, 22.4, 1.6, 23.2, 0.2, 23.4, 0, 23.7, 0.1, 23.6, 0.5,
             23.0, 3.0, 21.8, 5.4, 19.8, 6.8, 17.4, 8.6, 14.0, 9.0, 12, 8.0]
        case .pencil:
            [12, 4.6, 14.5, 3.0, 17.5, 3.2, 20.0, 5.2, 20.6, 5.7, 21.2, 6.2, 21.7, 6.8, 21.9, 7.1, 21.7, 7.4, 21.3, 7.3,
             20.4, 7.0, 19.6, 6.5, 18.6, 6.1, 16.4, 5.3, 14.0, 5.4, 12, 6.4]
        }
    }
}

struct MoustacheShape: Shape {
    var animatableData: Points

    init(_ style: Moustache) { animatableData = Points(values: style.points) }

    func path(in rect: CGRect) -> Path {
        let values = animatableData.values
        guard values.count >= 32 else { return Path() }
        func place(_ index: Int, mirrored: Bool) -> CGPoint {
            let x = values[index * 2], y = values[index * 2 + 1]
            return CGPoint(x: rect.minX + (mirrored ? Moustache.box.width - x : x) * rect.width / Moustache.box.width,
                           y: rect.minY + y * rect.height / Moustache.box.height)
        }
        var path = Path()
        path.move(to: place(0, mirrored: false))
        for index in stride(from: 1, through: 13, by: 3) {
            path.addCurve(to: place(index + 2, mirrored: false),
                          control1: place(index, mirrored: false), control2: place(index + 1, mirrored: false))
        }
        for index in stride(from: 13, through: 1, by: -3) {
            path.addCurve(to: place(index - 1, mirrored: true),
                          control1: place(index + 1, mirrored: true), control2: place(index, mirrored: true))
        }
        path.closeSubpath()
        return path
    }

    /// The outline as one long vector, which is what lets a style turn into another.
    struct Points: VectorArithmetic {
        var values: [CGFloat]
        static let zero = Points(values: [])

        private static func merge(_ a: Points, _ b: Points, _ sign: CGFloat) -> Points {
            var merged = a.values
            if merged.count < b.values.count {
                merged += [CGFloat](repeating: 0, count: b.values.count - merged.count)
            }
            for (index, value) in b.values.enumerated() { merged[index] += sign * value }
            return Points(values: merged)
        }
        static func + (a: Points, b: Points) -> Points { merge(a, b, 1) }
        static func - (a: Points, b: Points) -> Points { merge(a, b, -1) }
        mutating func scale(by factor: Double) {
            for index in values.indices { values[index] *= CGFloat(factor) }
        }
        var magnitudeSquared: Double {
            var sum = 0.0
            for value in values { sum += Double(value * value) }
            return sum
        }
    }
}

/// The About logo, with something to find.
///
/// Seven taps grow a moustache, each one after that turns it into another, and the tap
/// after the last drops it. The μ moves up to make room: they are the same colour, and one
/// over the other is a blot.
struct MoustacheLogo: View {
    let size: CGFloat

    @AppStorage("moustache") private var worn = 0
    @State private var taps = 0
    @State private var isFalling = false

    static let tapsToGrow = 7

    /// `MUSTATS_RENDER_MOUSTACHE=2` draws a style in a render.
    private static let rendered = ProcessInfo.processInfo.environment["MUSTATS_RENDER_MOUSTACHE"].flatMap(Int.init)

    private var style: Moustache? { Moustache(rawValue: Self.rendered ?? worn) }
    private var hasMoustache: Bool { style != nil && !isFalling }

    var body: some View {
        // The frame of the logo and the μ inside it, cut apart at the empty space between.
        let inside = size * 0.5
        ZStack {
            LogoMark(size: size)
                .mask {
                    Rectangle().overlay { Rectangle().frame(width: inside, height: inside).blendMode(.destinationOut) }
                        .compositingGroup()
                }
            LogoMark(size: size)
                .mask { Rectangle().frame(width: inside, height: inside) }
                .scaleEffect(hasMoustache ? 0.84 : 1)
                .offset(y: hasMoustache ? -size * 0.1 : 0)
                .modifier(Wobble(trigger: taps, strength: Double(min(taps, Self.tapsToGrow)) * 1.6))
            MoustacheShape(style ?? .handlebar)
                .frame(width: size * 0.52, height: size * 0.52 / 2.4)
                .scaleEffect(style == nil ? 0.05 : 1)
                .rotationEffect(.degrees(isFalling ? 38 : 0))
                .offset(y: size * (isFalling ? 0.62 : 0.175))
                .opacity(style == nil || isFalling ? 0 : 1)
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .accessibilityHidden(true)
    }

    private func tap() {
        guard !isFalling else { return }
        let spring = Design.Motion.respectingAccessibility(.spring(duration: 0.45, bounce: 0.35))
        guard let style else {
            taps += 1
            guard taps >= Self.tapsToGrow else { return taps > 3 ? Haptics.tap() : Haptics.tick() }
            Haptics.success()
            taps = 0
            withAnimation(spring) { worn = Moustache.handlebar.rawValue }
            return
        }
        if let next = Moustache(rawValue: style.rawValue + 1) {
            Haptics.tap()
            withAnimation(spring) { worn = next.rawValue }
        } else {
            Haptics.thud()
            withAnimation(Design.Motion.respectingAccessibility(.easeIn(duration: 0.35))) { isFalling = true } completion: {
                worn = 0
                isFalling = false
            }
        }
    }
}

/// A shake, stronger with each tap: something is about to give.
private struct Wobble: ViewModifier {
    let trigger: Int
    let strength: Double

    func body(content: Content) -> some View {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            content
        } else {
            content.keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, angle in
                view.rotationEffect(.degrees(angle))
            } keyframes: { _ in
                KeyframeTrack {
                    CubicKeyframe(-strength, duration: 0.06)
                    CubicKeyframe(strength * 0.7, duration: 0.08)
                    SpringKeyframe(0, duration: 0.3, spring: .init(duration: 0.25, bounce: 0.5))
                }
            }
        }
    }
}
