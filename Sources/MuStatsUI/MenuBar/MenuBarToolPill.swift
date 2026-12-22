import Foundation
import MuStatsKit

/// One active tool, as the capsule the menu bar draws at the end of its readouts.
///
/// A tool that is off has no pill at all, so the bar is exactly as wide as it was
/// before the tools existed until one of them is switched on.
///
/// Free of AppKit and of `PowerTools` for the reason `MenuBarItemRender` is: the view
/// draws what it is handed, and this can be tested without a screen or a helper.
public struct MenuBarToolPill: Equatable, Sendable {
    public enum Kind: Sendable { case keepAwake, fans, microphone }

    /// What `PowerTools` reports beyond the settings. The settings say what the user
    /// asked for; this says what is really held.
    public struct State: Equatable, Sendable {
        public var keepAwakeActive: Bool
        public var lidClosedActive: Bool

        public init(keepAwakeActive: Bool, lidClosedActive: Bool) {
            self.keepAwakeActive = keepAwakeActive
            self.lidClosedActive = lidClosedActive
        }
    }

    public var kind: Kind
    public var symbolName: String
    public var text: String
    /// The widest string this pill's text can become without changing its shape:
    /// the same text with every digit at its widest. See `reserved(_:)`.
    public var widestText: String
    /// Drawn solid, with the glyph and the text knocked out of it. Keep awake with
    /// the lid closed, the one tool state that should be read at a glance: a Mac shut
    /// in a bag and still running.
    public var isFilled: Bool
    public var accessibilityLabel: String

    /// The pill with no glyph, for a bar the user keeps to words.
    public var withoutIcon: MenuBarToolPill {
        var pill = self
        pill.symbolName = ""
        if text.isEmpty {
            pill.text = "Mic"
            pill.widestText = "Mic"
        }
        return pill
    }

    public init(kind: Kind, symbolName: String, text: String, isFilled: Bool = false,
                accessibilityLabel: String) {
        self.kind = kind
        self.symbolName = symbolName
        self.text = text
        self.widestText = MenuBarToolPill.reserved(text)
        self.isFilled = isFilled
        self.accessibilityLabel = accessibilityLabel
    }

    /// The pills for the tools that are on, keep awake first.
    ///
    /// - Parameter state: what `PowerTools` holds, or nil where there is none (the
    ///   offscreen renderer, the settings preview) and the settings stand in for it.
    public static func pills(general: GeneralSettings, state: State?, now: Date) -> [MenuBarToolPill] {
        var pills: [MenuBarToolPill] = []
        if state?.keepAwakeActive ?? general.keepAwake {
            let lid = state?.lidClosedActive ?? false
            let text: String
            var spoken: String
            if let until = general.keepAwakeUntil {
                text = countdownText(until.timeIntervalSince(now))
                spoken = "Keep awake, \(text) left"
            } else if let process = general.keepAwakeWhile {
                // Not for ever, and for how long nobody knows.
                text = "…"
                spoken = "Keep awake until \(process.name) quits"
            } else {
                text = "∞"
                spoken = "Keep awake, always"
            }
            if lid { spoken += ", lid closed" }
            pills.append(MenuBarToolPill(kind: .keepAwake, symbolName: "cup.and.saucer.fill",
                                         text: text, isFilled: lid, accessibilityLabel: spoken))
        }
        // The setting, not the helper's reading: asking the helper is a round trip to
        // a privileged process, and `PowerTools` already puts the setting back to zero
        // whenever the helper refuses or lets go.
        if general.fanPercent > 0 {
            let text = fanText(general.fanPercent)
            pills.append(MenuBarToolPill(kind: .fans, symbolName: "fan.fill", text: text,
                                         accessibilityLabel: "Fans \(text)"))
        }
        // Its glyph says it all: a word beside it would only make the bar longer.
        if general.microphoneMuted {
            pills.append(MenuBarToolPill(kind: .microphone, symbolName: "mic.slash.fill", text: "",
                                         accessibilityLabel: "Microphone muted"))
        }
        return pills
    }

    /// The time left at the minute: "2h 59", "45m", "<1m".
    ///
    /// Seconds are rounded up before the minutes are cut off, exactly as the panel's
    /// countdown does, so the two never disagree about which minute it is: the pill
    /// says "2h 59" for as long as the panel says "2h 59m" and anything.
    public static func countdownText(_ interval: TimeInterval) -> String {
        let total = wholeSeconds(interval)
        let hours = total / 3600, minutes = total % 3600 / 60
        if hours > 0 { return "\(hours)h \(minutes < 10 ? "0" : "")\(minutes)" }
        if minutes > 0 { return "\(minutes)m" }
        return "<1m"
    }

    /// "40%", and "Max" at the top, where the helper stops holding a share and hands
    /// the fans their full speed.
    public static func fanText(_ percent: Int) -> String {
        percent >= 100 ? "Max" : "\(max(percent, 0))%"
    }

    /// When `countdownText` next changes for a session ending at `until`, or nil when
    /// it has said its last ("<1m" stays until the session ends and the pill goes).
    ///
    /// This is the only moment the countdown needs the bar redrawn, and the status
    /// item sleeps until exactly then instead of ticking.
    public static func nextCountdownChange(until: Date, now: Date) -> Date? {
        let minutes = wholeSeconds(until.timeIntervalSince(now)) / 60
        guard minutes > 0 else { return nil }
        // The text is the minute `total` falls in, so it changes when the rounded-up
        // seconds reach the last second of the minute below.
        return until.addingTimeInterval(-TimeInterval(minutes * 60 - 1))
    }

    private static func wholeSeconds(_ interval: TimeInterval) -> Int {
        guard interval.isFinite else { return 0 }
        return max(Int(interval.rounded(.up)), 0)
    }

    /// The text with every digit a nine. Reserving its width is what keeps the pill
    /// from breathing as the minutes count down in a face whose digits are not all
    /// one width; the pill still narrows when the text changes shape, "1h 00" to
    /// "59m", which happens once an hour at most.
    static func reserved(_ text: String) -> String {
        String(text.map { $0.isWholeNumber ? "9" : $0 })
    }
}
