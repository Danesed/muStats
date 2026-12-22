import AppKit

/// The trackpad's answer to a gesture, on a Mac with a Force Touch trackpad and nothing on
/// any other.
///
/// Chosen by hand, trying each on a real trackpad: a light tap as a button goes down and at
/// each stop of a lever, a firm one where the lever lands.
@MainActor
public enum Haptics {
    enum Strength { case light, firm }

    /// The user's setting, asked at each tap. Set once by the app.
    public static var isEnabled: () -> Bool = { true }

    /// Tests count taps here instead of feeling them.
    static var perform: (Strength) -> Void = { strength in
        if strength == .firm, TrackpadMotor.tap(6) { return }
        NSHapticFeedbackManager.defaultPerformer.perform(strength == .firm ? .levelChange : .alignment, performanceTime: .now)
    }

    /// Closer together than this, the taps of a lever are felt as a rattle.
    static let gap: Duration = .milliseconds(150)
    private static var last: ContinuousClock.Instant?

    /// A button going down, a switch, a choice.
    static func tap() {
        if isEnabled() { perform(.light) }
    }

    /// Something moving under the finger: a lever on its scale, a row in its list.
    static func move(_ strength: Strength = .light, at now: ContinuousClock.Instant = .now) {
        guard isEnabled() else { return }
        if let last, now >= last, now - last < gap { return }
        last = now
        perform(strength)
    }
}

/// When a lever is felt: at each stop it passes, and firmly as it drops into one of its
/// ends or is let go somewhere new.
struct LeverTouch {
    private let start: Double
    private let last: Int
    private var stop: Int?
    private var landed: Int?

    init(from position: Double, last: Int) {
        start = position
        self.last = last
    }

    private func isStart(_ stop: Int) -> Bool { abs(Double(stop) - start) < 0.02 }

    /// The lever is over `stop` now. What is to be felt, if anything.
    mutating func moved(to stop: Int) -> Haptics.Strength? {
        guard stop != self.stop else { return nil }
        let isPress = self.stop == nil
        self.stop = stop
        landed = nil
        if isPress, isStart(stop) { return nil }
        guard stop == 0 || stop == last else { return .light }
        landed = stop
        return .firm
    }

    /// The finger lifts. True when the lever is somewhere new and has not landed yet.
    func released() -> Bool {
        guard let stop else { return false }
        return landed != stop && !isStart(stop)
    }
}
