import Foundation
import IOKit.pwr_mgt

/// Holds the Mac awake while it is asked to.
///
/// Two power assertions, not one: `caffeinate` with no flags stops the Mac itself
/// from idling into sleep but lets the display darken, and a display that has gone
/// dark reads as off to anyone who asked the machine to stay on. The session here
/// holds system sleep and display sleep apart, so each can be released alone, and
/// writes the reason in words the panel's own "Keeping the Mac awake" list will
/// show back to the user.
///
/// The assertions live exactly as long as the object does: released on stop, and
/// released by the power manager itself if the process dies, which is the failure
/// mode a crashed keeper must have — the Mac goes back to normal on its own.
public final class KeepAwake: @unchecked Sendable {

    public private(set) var isActive = false
    private var systemAssertion: IOPMAssertionID = 0
    private var displayAssertion: IOPMAssertionID = 0

    /// The words powerd shows for the session, in `pmset -g assertions` and in the
    /// panel's sleep-blocker list. Written as the user would say it, because that
    /// list is where the user meets it.
    static let reason = "Keep-awake is on"

    public init() {}

    /// Take both assertions. Idempotent: a second start while active keeps the one
    /// session, because two assertions for one intention would list the app twice.
    @discardableResult
    public func start() -> Bool {
        guard !isActive else { return true }

        var systemID: IOPMAssertionID = 0
        let systemResult = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            Self.reason as CFString,
            &systemID)
        guard systemResult == kIOReturnSuccess else { return false }

        var displayID: IOPMAssertionID = 0
        let displayResult = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            Self.reason as CFString,
            &displayID)
        if displayResult != kIOReturnSuccess {
            // Half a session is worse than none: a Mac that stays up while its
            // display sleeps is what caffeinate already does, and the point of the
            // feature is doing better than that.
            IOPMAssertionRelease(systemID)
            return false
        }

        systemAssertion = systemID
        displayAssertion = displayID
        isActive = true
        return true
    }

    public func stop() {
        if systemAssertion != 0 {
            IOPMAssertionRelease(systemAssertion)
            systemAssertion = 0
        }
        if displayAssertion != 0 {
            IOPMAssertionRelease(displayAssertion)
            displayAssertion = 0
        }
        isActive = false
    }

    deinit {
        stop()
    }
}
