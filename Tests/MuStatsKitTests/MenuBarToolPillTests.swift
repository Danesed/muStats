import Foundation
import Testing
@testable import MuStatsKit
@testable import MuStatsUI

@Suite("Menu bar tool pills")
struct MenuBarToolPillTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func model(_ settings: Settings,
                       state: MenuBarToolPill.State? = nil) -> MenuBarRenderModel {
        MenuBarRenderModel(snapshot: SnapshotFixtures.nominal, history: MetricHistory(),
                           settings: settings, isStale: false, toolState: state, now: now)
    }

    @Test("the time left is told at the minute")
    func countdownText() {
        #expect(MenuBarToolPill.countdownText(179 * 60) == "2h 59")
        #expect(MenuBarToolPill.countdownText(125 * 60) == "2h 05")
        #expect(MenuBarToolPill.countdownText(45 * 60) == "45m")
        #expect(MenuBarToolPill.countdownText(60) == "1m")
        #expect(MenuBarToolPill.countdownText(59) == "<1m")
        #expect(MenuBarToolPill.countdownText(-5) == "<1m")
    }

    @Test("the fan share is a percentage, and Max at the top")
    func fanText() {
        #expect(MenuBarToolPill.fanText(40) == "40%")
        #expect(MenuBarToolPill.fanText(100) == "Max")
    }

    @Test("a tool that is off has no pill")
    func offDrawsNothing() {
        #expect(model(Settings()).tools.isEmpty)
    }

    @Test("a timed session, an endless one and the fans each get their pill")
    func pills() {
        var settings = Settings()
        settings.general.keepAwake = true
        settings.general.keepAwakeUntil = now.addingTimeInterval(179 * 60)
        settings.general.fanPercent = 40
        #expect(model(settings).tools.map(\.text) == ["2h 59", "40%"])
        #expect(model(settings).tools.map(\.isFilled) == [false, false])

        settings.general.keepAwakeUntil = nil
        settings.general.fanPercent = 0
        #expect(model(settings).tools.map(\.text) == ["∞"])
    }

    @Test("the lid held closed fills the pill, and a refused session draws none")
    func reportedState() {
        var settings = Settings()
        settings.general.keepAwake = true
        let held = model(settings, state: .init(keepAwakeActive: true, lidClosedActive: true))
        #expect(held.tools.first?.isFilled == true)
        let refused = model(settings, state: .init(keepAwakeActive: false, lidClosedActive: false))
        #expect(refused.tools.isEmpty)
    }

    @Test("the setting turns the pills off, and is on in a file that predates it")
    func setting() throws {
        var settings = Settings()
        settings.general.fanPercent = 100
        settings.menuBar.showsActiveTools = false
        #expect(model(settings).tools.isEmpty)
        let old = try JSONDecoder().decode(MenuBarSettings.self, from: Data("{}".utf8))
        #expect(old.showsActiveTools)
    }

    @Test("the next redraw is the moment the minute changes, and none in the last one")
    func nextChange() throws {
        let until = now.addingTimeInterval(45 * 60 - 20)
        let next = try #require(MenuBarToolPill.nextCountdownChange(until: until, now: now))
        #expect(MenuBarToolPill.countdownText(until.timeIntervalSince(now)) == "44m")
        #expect(MenuBarToolPill.countdownText(until.timeIntervalSince(next) + 0.5) == "44m")
        #expect(MenuBarToolPill.countdownText(until.timeIntervalSince(next)) == "43m")
        // Under a minute a whole minute away from the first, not a tick apart.
        #expect(next.timeIntervalSince(now) == 41)
        #expect(MenuBarToolPill.nextCountdownChange(until: now.addingTimeInterval(30), now: now) == nil)
    }

    @Test("with separate items the pills ride on the last readout only")
    @MainActor
    func separateItems() {
        var settings = Settings()
        settings.general.fanPercent = 40
        let whole = model(settings)
        let first = StatusItemController.slice(whole, readout: whole.items.first?.id)
        let last = StatusItemController.slice(whole, readout: whole.items.last?.id)
        #expect(first.tools.isEmpty)
        #expect(last.tools.count == 1)
    }

    @Test("a pill that is off leaves the item's width alone, and one that is on widens it")
    @MainActor
    func width() {
        let view = MenuBarContentView(frame: .zero)
        view.update(with: model(Settings()))
        let bare = view.intrinsicContentSize.width
        var hidden = Settings()
        hidden.general.fanPercent = 40
        hidden.menuBar.showsActiveTools = false
        view.update(with: model(hidden))
        #expect(view.intrinsicContentSize.width == bare)
        var shown = hidden
        shown.menuBar.showsActiveTools = true
        view.update(with: model(shown))
        #expect(view.intrinsicContentSize.width > bare)
    }

    @Test("icons are on unless turned off, and off leaves the text alone")
    func toolIconsSetting() throws {
        let old = try JSONDecoder().decode(MenuBarSettings.self, from: Data("{}".utf8))
        #expect(old.showsToolIcons)
        var settings = Settings()
        settings.general.fanPercent = 40
        settings.menuBar.showsToolIcons = false
        let model = MenuBarRenderModel(snapshot: .empty, history: MetricHistory(), settings: settings,
                                       isStale: false)
        #expect(model.tools.map(\.symbolName) == [""])
        #expect(model.tools.map(\.text) == ["40%"])
    }

}
