import Testing
import Foundation
@testable import MuStatsKit

@Suite("Power tools")
struct PowerToolsTests {

    @Test("a status reply with two fans parses into state, rpm and mode")
    func parsesStatus() throws {
        let status = try #require(FanControlClient.parseStatus("state set 40\nfan0 2604 1 1200 4710\nfan1 2742 1 1300 4980"))
        #expect(status.percent == 40)
        #expect(status.fans == [.init(index: 0, rpm: 2604, mode: 1, minRPM: 1200, maxRPM: 4710),
                                .init(index: 1, rpm: 2742, mode: 1, minRPM: 1300, maxRPM: 4980)])
        #expect(status.fans[0].rpm(atShare: 40) == 2604)
        #expect(status.fans[0].rpm(atShare: 100) == 4710)
        #expect(status.error == nil)
    }

    @Test("a 0.2.4 helper's reply still parses, with no fan range")
    func parsesOldStatus() throws {
        let status = try #require(FanControlClient.parseStatus("state max\nfan0 5800 1"))
        #expect(status.percent == 100)
        #expect(status.fans[0].maxRPM == nil)
        #expect(status.fans[0].rpm(atShare: 50) == nil)
    }

    @Test("the helper's error line survives with its spaces")
    func parsesError() throws {
        let status = try #require(FanControlClient.parseStatus("state auto\nerror fan 0 did not take the override"))
        #expect(!status.engaged)
        #expect(status.error == "fan 0 did not take the override")
    }

    @Test("0.2.4's fans switch becomes the maximum share")
    func migratesFansMaximum() throws {
        let on = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"fansMaximum":true}"#.utf8))
        #expect(on.fanPercent == 100)
        let off = try JSONDecoder().decode(GeneralSettings.self, from: Data("{}".utf8))
        #expect(off.fanPercent == 0)
        let clamped = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"fanPercent":400}"#.utf8))
        #expect(clamped.fanPercent == 100)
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

    @Test("the Tools tab is shown unless the user hides it")
    func toolsTabDefault() throws {
        let panel = try JSONDecoder().decode(PanelSettings.self, from: Data("{}".utf8))
        #expect(panel.showsTools)
        let hidden = try JSONDecoder().decode(PanelSettings.self, from: Data(#"{"showsTools":false}"#.utf8))
        #expect(!hidden.showsTools)
    }

    @Test("settings saved by a version with widgets still load, the rest intact")
    func oldWidgetKeyIgnored() throws {
        let json = #"{"schemaVersion":1,"general":{"keepAwake":true},"widgets":{"ringsFollowMenuBar":false}}"#
        let settings = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(settings.general.keepAwake)
    }


    @Test("the helper's lid line reports whether sleep is held off")
    func parsesLid() throws {
        let held = try #require(FanControlClient.parseStatus("state auto\nlid 1"))
        #expect(held.lidHeld)
        #expect(held.fans.isEmpty)
        let free = try #require(FanControlClient.parseStatus("state set 40\nfan0 2604 1 1200 4710\nlid 0"))
        #expect(!free.lidHeld)
        #expect(free.percent == 40)
        // The 0.2.5 helper sends no lid line: nothing is held.
        let old = try #require(FanControlClient.parseStatus("state auto\nfan0 1700 3 1200 4710"))
        #expect(!old.lidHeld)
    }

    @Test("lid-closed mode is off unless chosen, and survives a round trip")
    func lidSetting() throws {
        let fresh = try JSONDecoder().decode(GeneralSettings.self, from: Data("{}".utf8))
        #expect(!fresh.keepAwakeLidClosed)
        var chosen = fresh
        chosen.keepAwakeLidClosed = true
        let back = try JSONDecoder().decode(GeneralSettings.self, from: JSONEncoder().encode(chosen))
        #expect(back.keepAwakeLidClosed)
    }

}
