import AppKit

/// The trackpad's answer to a gesture, on a Mac with a Force Touch trackpad and nothing on
/// any other.
///
/// One gesture, one tap, and always the same firm one. A row of light ticks, one for every
/// step the finger passes, does not read as steps: it reads as a buzz.
@MainActor
public enum Haptics {
    /// The user's setting, asked at each tap. Set once by the app.
    public static var isEnabled: () -> Bool = { true }

    /// Tests count taps here instead of feeling them.
    static var perform: () -> Void = {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    /// Closer together than this, two taps are felt as one that rattles.
    static let gap: Duration = .milliseconds(150)
    private static var last: ContinuousClock.Instant?

    /// Something the finger did has taken: a switch, a tab, a lever that lands.
    static func tap(at now: ContinuousClock.Instant = .now) {
        guard isEnabled() else { return }
        if let last, now >= last, now - last < gap { return }
        last = now
        perform()
    }
}

/// When a lever is felt: as it drops into one of its ends, or else where it is let go.
/// Never on the way.
struct LeverTouch {
    private let start: Double
    private let last: Int
    private var stop: Int?
    private var felt: Int?

    init(from position: Double, last: Int) {
        start = position
        self.last = last
    }

    private func isStart(_ stop: Int) -> Bool { abs(Double(stop) - start) < 0.02 }

    /// The lever is over `stop` now. True when that is to be felt.
    mutating func moved(to stop: Int) -> Bool {
        defer { self.stop = stop }
        guard stop != self.stop, stop == 0 || stop == last, !(self.stop == nil && isStart(stop)) else {
            if stop != self.stop { felt = nil }
            return false
        }
        felt = stop
        return true
    }

    /// The finger lifts. True when the lever moved and its place was not felt yet.
    func released() -> Bool {
        guard let stop else { return false }
        return felt != stop && !isStart(stop)
    }
}
