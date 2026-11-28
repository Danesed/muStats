import Testing
@testable import MuStatsKit

@Suite("Power tools")
struct PowerToolsTests {

    @Test("a status reply with two fans parses into state, rpm and mode")
    func parsesStatus() throws {
        let status = try #require(FanControlClient.parseStatus("state max\nfan0 5800 1\nfan1 6100 1"))
        #expect(status.engaged)
        #expect(status.fans == [.init(index: 0, rpm: 5800, mode: 1), .init(index: 1, rpm: 6100, mode: 1)])
        #expect(status.error == nil)
    }

    @Test("the helper's error line survives with its spaces")
    func parsesError() throws {
        let status = try #require(FanControlClient.parseStatus("state auto\nerror fan 0 did not take the override"))
        #expect(!status.engaged)
        #expect(status.error == "fan 0 did not take the override")
    }

    @Test("a reply without a state line is not a status")
    func rejectsGarbage() {
        #expect(FanControlClient.parseStatus("ok") == nil)
        #expect(FanControlClient.parseStatus("") == nil)
    }

    @Test("a bundle path with quotes cannot break out of the privileged command")
    @MainActor
    func quotesThePath() {
        let path = #"/Applications/my "odd" app's copy\x.app/Contents/Resources/MuStatsFanHelper"#
        let shell = PowerTools.shellQuoted(path)
        #expect(shell == #"'/Applications/my "odd" app'\''s copy\x.app/Contents/Resources/MuStatsFanHelper'"#)
        let script = PowerTools.appleScriptQuoted(shell + " --install")
        // Inside an AppleScript string every quote and backslash is escaped, so the
        // string ends only where the app means it to.
        #expect(script == #"'/Applications/my \"odd\" app'\\''s copy\\x.app/Contents/Resources/MuStatsFanHelper' --install"#)
    }
}
