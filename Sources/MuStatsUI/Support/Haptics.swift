import AppKit

/// The trackpad's answer to what the finger does, on a Mac with a Force Touch trackpad and
/// nothing on any other. AppKit has three taps, and a pattern is more than one of them.
///
/// The rule for when: a finger moved something and it took. Never for something that
/// happened by itself, and never for a pointer that is only passing over.
@MainActor
public enum Haptics {
    /// The user's setting, asked at each tap. Set once by the app.
    public static var isEnabled: () -> Bool = { true }

    /// Tests count taps here instead of feeling them.
    static var perform: (NSHapticFeedbackManager.FeedbackPattern) -> Void = {
        NSHapticFeedbackManager.defaultPerformer.perform($0, performanceTime: .now)
    }

    private static func play(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        if isEnabled() { perform(pattern) }
    }

    /// A step: a stop of a lever, a row that gives way, a tab.
    static func tick() { play(.alignment) }

    /// Something switched, opened or picked up.
    static func tap() { play(.generic) }

    /// Arrived: the end of a lever, a row put down.
    static func thud() { play(.levelChange) }

    /// Done, and worth being told without looking: two taps close together.
    static func success() {
        thud()
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            thud()
        }
    }

    static func stop(atEnd: Bool) { atEnd ? thud() : tick() }
}
