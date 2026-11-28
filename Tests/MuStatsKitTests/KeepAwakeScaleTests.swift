import Testing
@testable import MuStatsUI

@Suite("Keep awake scale")
@MainActor
struct KeepAwakeScaleTests {

    @Test("the countdown reads hours, minutes and seconds, padded")
    func countdown() {
        #expect(KeepAwakeScale.countdown(3 * 3600) == "3h 00m 00s")
        #expect(KeepAwakeScale.countdown(3 * 3600 - 1) == "2h 59m 59s")
        #expect(KeepAwakeScale.countdown(65) == "1m 05s")
        #expect(KeepAwakeScale.countdown(9) == "9s")
        #expect(KeepAwakeScale.countdown(-4) == "0s")
        // A session set a few milliseconds ago still shows its whole length.
        #expect(KeepAwakeScale.countdown(3 * 3600 - 0.004) == "3h 00m 00s")
    }
}
