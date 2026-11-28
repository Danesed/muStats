import SwiftUI
import AppKit
import MuStatsKit

// MARK: - Haptics

/// The trackpad's answer to a slider, on a Mac with a Force Touch trackpad and
/// nothing on any other: a light tick at every stop and a firmer one at the two
/// ends, so Off, Always, Auto and Max are felt as much as seen.
enum Haptics {
    static func stop(atEnd: Bool) {
        NSHapticFeedbackManager.defaultPerformer.perform(atEnd ? .levelChange : .alignment,
                                                         performanceTime: .now)
    }
}

// MARK: - Slider

/// A slider of a few named stops. Dragging moves the thumb from stop to stop with a
/// tick for each; the last stop pulls the thumb in from a little way off, so the far
/// right end is easy to land on and stays put. The value is committed once, when the
/// finger lifts: the helper and the power manager hear one decision, not a stream.
///
/// At rest the thumb sits at `position`, which may fall between stops: that is how
/// the keep-awake countdown walks the thumb back down as the time runs out.
struct StopSlider: View {
    let count: Int
    let position: Double
    let label: String
    let valueText: (Int) -> String
    var onPreview: (Int?) -> Void = { _ in }
    let onCommit: (Int) -> Void

    @State private var dragIndex: Int?
    /// The stop just let go of, held until the setting it asked for comes back as
    /// `position`. Without it the thumb spent one frame at the old value, which the
    /// release animation then turned into a lurch back and forth.
    @State private var released: Int?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Compact: a hairline track and a small thumb, with a taller strip around them
    /// to catch the pointer.
    private static let thumb: CGFloat = 12
    private static let track: CGFloat = 3
    private static let height: CGFloat = 16
    /// How close to the right end, as a share of the track, the last stop takes over.
    private static let endPull = 0.94

    private var last: Int { max(count - 1, 1) }
    private var shown: Double {
        if let stop = dragIndex ?? released { return Double(stop) }
        return min(max(position, 0), Double(last))
    }

    /// Snappy and without overshoot while the finger decides; a one-second glide when
    /// only the clock moves the thumb, so a countdown slides instead of stepping.
    private var motion: Animation? {
        if reduceMotion { return nil }
        return dragIndex != nil || released != nil ? .snappy(duration: 0.16, extraBounce: 0) : .linear(duration: 1)
    }

    var body: some View {
        GeometryReader { geometry in
            let usable = max(geometry.size.width - Self.thumb, 1)
            let x = usable * shown / Double(last)
            ZStack(alignment: .leading) {
                // No marks on the track: the stops are felt in the trackpad and read in
                // the row's status, not drawn.
                Capsule()
                    .fill(Design.Palette.track)
                    .frame(height: Self.track)
                    .padding(.horizontal, Self.thumb / 2)
                Capsule()
                    .fill(isEnabled ? Design.Palette.accent : Design.Palette.tertiaryText)
                    .frame(width: x, height: Self.track)
                    .padding(.leading, Self.thumb / 2)
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                    .frame(width: Self.thumb, height: Self.thumb)
                    .scaleEffect(dragIndex == nil ? 1 : 1.15)
                    .offset(x: x)
            }
            .frame(height: Self.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        var share = Double((value.location.x - Self.thumb / 2) / usable)
                        share = min(max(share, 0), 1)
                        if share >= Self.endPull { share = 1 }
                        let stop = Int((share * Double(last)).rounded())
                        if stop != dragIndex {
                            Haptics.stop(atEnd: stop == 0 || stop == last)
                            dragIndex = stop
                            onPreview(stop)
                        }
                    }
                    .onEnded { _ in
                        if let stop = dragIndex {
                            released = stop
                            onCommit(stop)
                        }
                        dragIndex = nil
                        onPreview(nil)
                    }
            )
        }
        .frame(height: Self.height)
        .opacity(isEnabled ? 1 : 0.5)
        .animation(motion, value: shown)
        .animation(reduceMotion ? nil : .snappy(duration: 0.12, extraBounce: 0), value: dragIndex == nil)
        // The setting has answered: from here the thumb follows it again.
        .onChange(of: position) { released = nil }
        .accessibilityElement()
        .accessibilityLabel(Text(localizing: label))
        .accessibilityValue(Text(verbatim: valueText(Int(shown.rounded()))))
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

// MARK: - Keep awake scale

/// Off, then the durations, then Always at the far right.
@MainActor
enum KeepAwakeScale {
    /// Minutes for each stop. 0 is Off; nil, the last, is Always.
    static let stops: [Int?] = [0, 15, 30, 60, 120, 180, 240, 360, 480, nil]
    static var count: Int { stops.count }

    /// Where the thumb sits: on a stop, or between two while a session runs down.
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

    /// What the row says at rest: Off, Always, or the time left to the second,
    /// "2h 59m 59s", counting from the moment the thumb was let go.
    static func status(_ general: GeneralSettings, now: Date) -> String {
        guard general.keepAwake else { return String(localized: "Off") }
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

    /// What a stop is called while the thumb is on it.
    static func name(_ stop: Int) -> String {
        guard stop >= 0, stop < count else { return "" }
        guard let minutes = stops[stop] else { return String(localized: "Always") }
        if minutes == 0 { return String(localized: "Off") }
        if minutes < 60 { return String(localized: "\(minutes) min") }
        return String(localized: "\(minutes / 60) h")
    }

    /// The setting a released thumb asks for. The timer starts now.
    static func apply(_ stop: Int, to settings: SettingsStore) {
        guard stop >= 0, stop < count else { return }
        settings.update { s in
            switch stops[stop] {
            case 0?:
                s.general.keepAwake = false
                s.general.keepAwakeUntil = nil
            case let minutes?:
                s.general.keepAwake = true
                s.general.keepAwakeUntil = Date().addingTimeInterval(TimeInterval(minutes) * 60)
            case nil:
                s.general.keepAwake = true
                s.general.keepAwakeUntil = nil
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

    /// "Auto", "40%" or "Max", with the speed it means when the helper has said
    /// what the fans' range is.
    static func name(_ share: Int, status: FanStatus?) -> String {
        if share <= 0 { return String(localized: "Auto") }
        let words = share >= 100 ? String(localized: "Max") : "\(share)%"
        guard let rpm = status?.fans.first?.rpm(atShare: share) else { return words }
        return "\(words) · \(rpm.formatted()) rpm"
    }
}
