import SwiftUI
import AppKit
import MuStatsKit

// MARK: - Slider

/// A lever in a slot with a printed scale under it, the way a wind-up wall timer or
/// a car's blower control is built: every stop has its tick, the named ones have
/// their word, and the one position that is not a point on the scale has a pocket of
/// its own, cut apart from the run. Always is not a longer time and Auto is not a
/// slower fan, so the lever leaves the run to reach them.
///
/// Dragging moves the lever from stop to stop; the last one pulls it in from a little
/// way off, so the far right end is easy to land on and stays put. The trackpad taps
/// lightly at each stop and firmly where the lever lands. The value is committed once,
/// when the finger lifts: the helper and the power manager hear one decision,
/// not a stream.
///
/// At rest the lever sits at `position`, which may fall between stops: that is how
/// the keep-awake countdown walks it back down the scale as the time runs out.
struct StopSlider: View {
    /// Which end of the slot is cut off from the run. None where every stop is a point on
    /// the scale.
    enum Pocket { case leading, trailing, none }

    let count: Int
    let position: Double
    let label: String
    /// What is printed under each stop. A stop with nil gets the short tick of a
    /// division between two named ones.
    var marks: [String?] = []
    /// In half the width there is room for the lever and not for its scale.
    @Environment(\.toolIsCompact) private var isCompact
    var pocket: Pocket = .trailing
    /// A lever with many stops and no words shows only some of its ticks.
    var tickEvery = 1
    /// False in a column of levers over one printed scale: a comb of ticks under each is
    /// more marks than readings.
    var showsTicks = true
    /// False while something that is not on the scale decides: the lever waits where it is,
    /// with no colour behind it and no word printed darker, and still takes a finger.
    var decides = true
    /// The scale's lettering: the smallest tier in the panel, a step up in Settings,
    /// where everything around it is larger.
    var markFont: Font = Design.Text.micro
    let valueText: (Int) -> String
    var onPreview: (Int?) -> Void = { _ in }
    let onCommit: (Int) -> Void

    @State private var dragIndex: Int?
    @State private var touch: LeverTouch?
    /// The stop just let go of, held until the setting it asked for comes back as
    /// `position`. Without it the lever spent one frame at the old value, which the
    /// release animation then turned into a lurch back and forth.
    @State private var released: Int?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Compact: a short lever in a thin slot, the words close under their ticks.
    private static let leverWidth: CGFloat = 8
    private static let leverHeight: CGFloat = 14
    private static let slot: CGFloat = 3
    /// How far the slot runs past the centre of its end stops: a whole lever's
    /// width, so half a lever of slot shows either side of one resting there and
    /// the pocket reads as a place to park, not as a dot behind the lever.
    fileprivate static let cap: CGFloat = 8
    private static let tickTop: CGFloat = 12
    private static let markTop: CGFloat = 17
    fileprivate static let markWidth: CGFloat = 60
    /// With no words to print, the plate ends under its ticks: a column of levers
    /// prints the words once, in a `StopScale` under the last of them.
    private var height: CGFloat {
        if isCompact { return Self.leverHeight }
        return marks.contains { $0 != nil } ? 29 : showsTicks ? 18 : Self.leverHeight
    }
    /// How close to the right end, as a share of the track, the last stop takes over.
    private static let endPull = 0.94

    private var last: Int { max(count - 1, 1) }
    private var shown: Double {
        if let stop = dragIndex ?? released { return Double(stop) }
        return min(max(position, 0), Double(last))
    }
    /// The stop the lever is resting on, if it is on one: its word is printed darker.
    private var restingStop: Int? {
        guard decides || dragIndex != nil || released != nil else { return nil }
        let nearest = shown.rounded()
        return abs(shown - nearest) < 0.02 ? Int(nearest) : nil
    }

    /// Quick and without overshoot while the finger decides; a one-second glide when
    /// only the clock moves the lever, so a countdown slides instead of stepping.
    private var motion: Animation? {
        if reduceMotion { return nil }
        return dragIndex != nil || released != nil ? .snappy(duration: 0.16, extraBounce: 0) : .linear(duration: 1)
    }

    var body: some View {
        GeometryReader { geometry in
            let usable = max(geometry.size.width - Self.cap * 2, 1)
            let slotShape = ScaleSlot(shown: Double(last), last: last, pocket: pocket,
                                      cap: Self.cap, thickness: Self.slot, filled: false)
            ZStack(alignment: .topLeading) {
                slotShape
                    .fill(Design.Palette.track)
                    .frame(height: Self.leverHeight)
                if decides || dragIndex != nil || released != nil {
                    ScaleSlot(shown: shown, last: last, pocket: pocket,
                              cap: Self.cap, thickness: Self.slot, filled: true)
                        .fill(isEnabled ? Design.Palette.accent : Design.Palette.tertiaryText)
                        .frame(height: Self.leverHeight)
                }

                ForEach(0..<count, id: \.self) { stop in
                    let x = Self.cap + usable * Double(stop) / Double(last)
                    let named = stop < marks.count && marks[stop] != nil
                    if showsTicks, !isCompact, stop % tickEvery == 0 {
                        Rectangle()
                            .fill(Design.Palette.tertiaryText)
                            .frame(width: 1, height: named || marks.isEmpty ? 5 : 3)
                            .offset(x: x - 0.5, y: Self.tickTop)
                    }
                    if named, !isCompact, let mark = marks[stop] {
                        // The two end words sit flush with the plate's edges, as on a
                        // printed scale; centred on their ticks they would hang off it.
                        let edge: Alignment = stop == 0 ? .leading : stop == last ? .trailing : .center
                        Text(verbatim: mark)
                            .font(markFont.weight(stop == restingStop ? .semibold : .regular))
                            .foregroundStyle(stop == restingStop ? Design.Palette.primaryText
                                                                  : Design.Palette.secondaryText)
                            .lineLimit(1)
                            .fixedSize()
                            .frame(width: Self.markWidth, alignment: edge)
                            .offset(x: stop == 0 ? 0
                                       : stop == last ? geometry.size.width - Self.markWidth
                                       : x - Self.markWidth / 2,
                                    y: Self.markTop)
                    }
                }

                Lever(held: dragIndex != nil)
                    .frame(width: Self.leverWidth, height: Self.leverHeight)
                    .offset(x: Self.cap + usable * shown / Double(last) - Self.leverWidth / 2)
            }
            .frame(width: geometry.size.width, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        var share = Double((value.location.x - Self.cap) / usable)
                        share = min(max(share, 0), 1)
                        if share >= Self.endPull { share = 1 }
                        let stop = Int((share * Double(last)).rounded())
                        if stop != dragIndex {
                            if touch == nil { TrackpadMotor.prepare() }
                            var touch = touch ?? LeverTouch(from: position, last: last)
                            if let felt = touch.moved(to: stop) { Haptics.move(felt) }
                            self.touch = touch
                            dragIndex = stop
                            onPreview(stop)
                        }
                    }
                    .onEnded { _ in
                        if touch?.released() == true { Haptics.move(.firm) }
                        touch = nil
                        if let stop = dragIndex {
                            released = stop
                            onCommit(stop)
                        }
                        dragIndex = nil
                        onPreview(nil)
                    }
            )
        }
        .frame(height: height)
        .opacity(isEnabled ? 1 : 0.5)
        .animation(motion, value: shown)
        // The setting has answered: from here the lever follows it again.
        .onChange(of: position) { released = nil }
        .onChange(of: decides) { released = nil }
        .accessibilityElement()
        .accessibilityLabel(Text(localizing: label))
        .accessibilityValue(Text(verbatim: decides ? valueText(Int(shown.rounded())) : ""))
        .accessibilityAdjustableAction { direction in
            let current = Int(position.rounded())
            switch direction {
            case .increment: onCommit(min(current + 1, last))
            case .decrement: onCommit(max(current - 1, 0))
            @unknown default: break
            }
        }
    }
}

/// The words of a scale with no lever over them: printed once under a column of
/// levers that share it, on the same geometry as `StopSlider`, so each word sits
/// under the tick it names in every row above.
struct StopScale: View {
    let marks: [String?]
    var markFont: Font = Design.Text.micro

    var body: some View {
        GeometryReader { geometry in
            let last = max(marks.count - 1, 1)
            let usable = max(geometry.size.width - StopSlider.cap * 2, 1)
            ZStack(alignment: .topLeading) {
                ForEach(0..<marks.count, id: \.self) { stop in
                    if let mark = marks[stop] {
                        let x = StopSlider.cap + usable * Double(stop) / Double(last)
                        let edge: Alignment = stop == 0 ? .leading : stop == last ? .trailing : .center
                        Text(verbatim: mark)
                            .font(markFont)
                            .foregroundStyle(Design.Palette.secondaryText)
                            .lineLimit(1)
                            .fixedSize()
                            .frame(width: StopSlider.markWidth, alignment: edge)
                            .offset(x: stop == 0 ? 0
                                       : stop == last ? geometry.size.width - StopSlider.markWidth
                                       : x - StopSlider.markWidth / 2)
                    }
                }
            }
        }
        .frame(height: 12)
        // The levers above say their own values.
        .accessibilityHidden(true)
    }
}

/// The slot the lever rides in, or the part of it the lever has passed. One shape
/// for both, animated on the lever's own position, so the coloured part ends under
/// the lever on every frame of a move instead of racing it.
private struct ScaleSlot: Shape {
    var shown: Double
    let last: Int
    let pocket: StopSlider.Pocket
    let cap: CGFloat
    let thickness: CGFloat
    let filled: Bool

    var animatableData: Double {
        get { shown }
        set { shown = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let usable = max(rect.width - cap * 2, 1)
        func x(_ stop: Double) -> CGFloat { cap + usable * stop / Double(last) }
        func piece(_ from: CGFloat, _ to: CGFloat) -> Path {
            guard to - from >= thickness else { return Path() }
            return Path(roundedRect: CGRect(x: from, y: rect.midY - thickness / 2,
                                            width: to - from, height: thickness),
                        cornerRadius: thickness / 2)
        }
        // The run is the scale proper; the pocket is the one stop set apart from it.
        let runFirst: Double = pocket == .leading ? 1 : 0
        let runLast: Double = pocket == .trailing ? Double(last - 1) : Double(last)
        let pocketStop: Double = pocket == .leading ? 0 : Double(last)
        let runStart = x(runFirst) - cap, runEnd = x(runLast) + cap

        var path = Path()
        if !filled {
            path.addPath(piece(runStart, runEnd))
            if pocket != .none { path.addPath(piece(x(pocketStop) - cap, x(pocketStop) + cap)) }
            return path
        }
        // Coloured up to the lever. Auto's pocket never is: the fans are not ours
        // there. Always's is, with the whole run behind it.
        if shown >= runFirst, shown > 0 {
            path.addPath(piece(runStart, min(x(shown), runEnd)))
        }
        if pocket == .trailing, shown > Double(last) - 0.5 {
            path.addPath(piece(x(pocketStop) - cap, x(pocketStop) + cap))
        }
        return path
    }
}

/// The part the finger takes: a flat cap with one index line, not a round knob. It
/// has to point at a tick, and a circle points at nothing.
private struct Lever: View {
    let held: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(Color.white)
            .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5))
            .overlay(Rectangle()
                .fill(Color.black.opacity(held ? 0.75 : 0.45))
                .frame(width: 1, height: 8))
            .shadow(color: .black.opacity(held ? 0.32 : 0.22), radius: held ? 2 : 1, y: held ? 1 : 0.5)
    }
}

// MARK: - Keep awake scale

/// Off, then the durations, then Always at the far right.
@MainActor
enum KeepAwakeScale {
    /// Minutes for each stop. 0 is Off; nil, the last, is Always.
    static let stops: [Int?] = [0, 15, 30, 60, 120, 180, 240, 360, 480, nil]
    static var count: Int { stops.count }

    /// Where the lever sits: on a stop, or between two while a session runs down.
    static func position(_ general: GeneralSettings, now: Date) -> Double {
        guard general.keepAwake else { return 0 }
        guard let until = general.keepAwakeUntil else { return Double(count - 1) }
        let left = max(until.timeIntervalSince(now) / 60, 0)
        let minutes = stops.compactMap { $0 }
        for i in 0..<(minutes.count - 1) where left <= Double(minutes[i + 1]) {
            let span = Double(minutes[i + 1] - minutes[i])
            return Double(i) + (left - Double(minutes[i])) / span
        }
        return Double(minutes.count - 1)
    }

    /// What the row says at rest: Off, Always, the app it waits for, or the time left to
    /// the second, "2h 59m 59s", counting from the moment the lever was let go.
    static func status(_ general: GeneralSettings, now: Date) -> String {
        guard general.keepAwake else { return String(localized: "Off") }
        if let process = general.keepAwakeWhile { return String(localized: "Until \(process.name) quits") }
        guard let until = general.keepAwakeUntil else { return String(localized: "Always") }
        return countdown(until.timeIntervalSince(now))
    }

    /// Hours, minutes and seconds, the smaller units padded so the width holds still.
    static func countdown(_ interval: TimeInterval) -> String {
        let total = max(Int(interval.rounded(.up)), 0)
        let h = total / 3600, m = total % 3600 / 60, s = total % 60
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        if h > 0 { return "\(h)h \(two(m))m \(two(s))s" }
        if m > 0 { return "\(m)m \(two(s))s" }
        return "\(s)s"
    }

    /// What a stop is called while the lever is on it.
    static func name(_ stop: Int) -> String {
        guard stop >= 0, stop < count else { return "" }
        guard let minutes = stops[stop] else { return String(localized: "Always") }
        if minutes == 0 { return String(localized: "Off") }
        if minutes < 60 { return String(localized: "\(minutes) min") }
        return String(localized: "\(minutes / 60) h")
    }

    /// What is printed under a stop: the countdown's own short units, so the scale
    /// and the time above it read as one instrument.
    static var marks: [String?] {
        stops.map { minutes in
            guard let minutes else { return String(localized: "Always") }
            if minutes == 0 { return String(localized: "Off") }
            return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
        }
    }

    /// When a session set to this stop now would end. Nil for Off and Always.
    static func end(ofStop stop: Int, from now: Date) -> Date? {
        guard stop >= 0, stop < count, let minutes = stops[stop], minutes > 0 else { return nil }
        return now.addingTimeInterval(TimeInterval(minutes) * 60)
    }

    /// The setting a released lever asks for. The timer starts now.
    static func apply(_ stop: Int, to settings: SettingsStore) {
        guard stop >= 0, stop < count else { return }
        settings.update { s in
            switch stops[stop] {
            case 0?: s.general.keepAwakeSession = .off
            case let minutes?:
                s.general.keepAwakeSession = .until(Date().addingTimeInterval(TimeInterval(minutes) * 60))
            case nil: s.general.keepAwakeSession = .always
            }
        }
    }
}

// MARK: - Fan scale

/// Auto, then a tenth of the fans' range at a time, then Max at the far right.
enum FanScale {
    static let stops = [0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100]
    static var count: Int { stops.count }

    static func position(_ share: Int) -> Double {
        Double(stops.lastIndex { $0 <= share } ?? 0)
    }

    static func share(_ stop: Int) -> Int { stops[min(max(stop, 0), count - 1)] }

    /// Every stop has a tick; every other one has its number, as a ruler does.
    static var marks: [String?] {
        stops.map { share in
            if share == 0 { return String(localized: "Auto") }
            if share == 100 { return String(localized: "Max") }
            return share % 20 == 0 ? "\(share)" : nil
        }
    }

    /// "Auto", "40%" or "Max".
    static func words(_ share: Int) -> String {
        if share <= 0 { return String(localized: "Auto") }
        return share >= 100 ? String(localized: "Max") : "\(share)%"
    }

    /// The speed a share means, once the helper has said what the fans' range is.
    static func speed(_ share: Int, status: FanStatus?) -> String? {
        guard share > 0, let rpm = status?.fans.first?.rpm(atShare: share) else { return nil }
        return "\(rpm.formatted()) rpm"
    }

    /// The two together, "40% · 2,604 rpm", for a row that has one line for both.
    static func name(_ share: Int, status: FanStatus?) -> String {
        guard let speed = speed(share, status: status) else { return words(share) }
        return "\(words(share)) · \(speed)"
    }
}
