import AppKit
import SwiftUI
import MuStatsKit

/// Opens the real panel on fixture data and checks that its window fits what is in it.
///
/// The offscreen renderer lays the panel out by itself, so it cannot see the one thing
/// that has differed between versions of macOS: whether the window follows its content.
/// A window that opens short leaves the reader scrolling a list there was room for.
/// This drives the same controller a click drives, and measures the list and the window
/// AppKit ended up with.
@MainActor
public enum PanelSelfCheck {

    public struct Result: Sendable {
        public let state: String
        /// Nil when the window fits; otherwise what is wrong with it.
        public let problem: String?
        public let height: CGFloat
        /// How long the window took to fit, in seconds.
        public let settledAfter: TimeInterval
    }

    /// How long a state may take to settle. Generous: a loaded CI machine is slow, and
    /// a window that never fits is the defect looked for, not one that fits late.
    private static let patience: TimeInterval = 5
    /// Sub-point rounding, and the hairline a scroll view may keep.
    private static let tolerance: CGFloat = 2

    /// Runs every state on `screen`, telling `report` about each as it is done.
    @discardableResult
    public static func run(on screen: NSScreen, report: (Result) -> Void = { _ in }) async -> [Result] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("muStats-panel-check-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // The controller records when its panel was last closed; that belongs to the
        // user's panel, not to this one.
        let lastHidden = UserDefaults.standard.object(forKey: PanelController.lastHiddenKey)
        defer { UserDefaults.standard.set(lastHidden, forKey: PanelController.lastHiddenKey) }

        let settings = SettingsStore(directory: directory)
        settings.update {
            $0.panel.showsToday = true
            $0.panel.showsLiveChip = true
            $0.panel.showsTools = true
            $0.panel.showsExtras = true
        }
        let engine = MetricsEngine(settingsStore: settings)
        engine.loadFixture(snapshot: SnapshotFixtures.nominal, history: SnapshotFixtures.history(),
                           dayHistory: SnapshotFixtures.dayHistory(),
                           monthHistory: SnapshotFixtures.monthHistory())
        engine.staleOverride = false

        var results: [Result] = []
        func note(_ result: Result) {
            results.append(result)
            report(result)
        }
        let visible = screen.visibleFrame
        let anchor = NSRect(x: visible.midX, y: visible.maxY, width: 30, height: 22)
        let controller = PanelController(engine: engine, settings: settings)

        controller.show(anchoredTo: anchor, on: screen)
        note(await settle("first opening", controller, anchor, screen))

        for module in PanelModule.allCases {
            controller.toggle(module: module, anchoredTo: anchor, on: screen)
            note(await settle("\(module.rawValue) opened", controller, anchor, screen))
            controller.toggle(module: module, anchoredTo: anchor, on: screen)
            note(await settle("\(module.rawValue) closed", controller, anchor, screen))
        }
        for (name, tab) in [("today", PanelTab.today), ("chip", .chip), ("tools", .tools), ("extras", .extras), ("now", .now)] {
            controller.layout?.selectedTab = tab
            note(await settle("\(name) tab", controller, anchor, screen))
        }

        // Today and Chip with their pieces moved and hidden.
        for (name, order, hidden) in [("today, chart last", [TodayPart.events, .processes, .chart], []),
                                      ("today, chart between", [.events, .chart, .processes], []),
                                      ("today without the chart", [], [TodayPart.chart]),
                                      ("today, chart alone", [], [.events, .processes])] {
            controller.layout?.selectedTab = .today
            settings.update { $0.panel.todayOrder = order; $0.panel.hiddenToday = Set(hidden) }
            note(await settle(name, controller, anchor, screen))
        }
        settings.update { $0.panel.todayOrder = []; $0.panel.hiddenToday = [] }
        controller.layout?.selectedTab = .chip
        settings.update { $0.panel.hiddenChip = [.drawing] }
        note(await settle("chip legend alone", controller, anchor, screen))
        settings.update { $0.panel.hiddenChip = [] }

        // The tab goes when its last switch does, and the panel falls back to Now.
        controller.layout?.selectedTab = .extras
        settings.update { $0.panel.hiddenExtras = Set(PanelExtra.allCases).subtracting([.hideDesktopIcons]) }
        note(await settle("one extra", controller, anchor, screen))
        settings.update { $0.panel.hiddenExtras = Set(PanelExtra.allCases) }
        note(await settle("every extra hidden", controller, anchor, screen))
        settings.update { $0.panel.hiddenExtras = [] }

        // With fewer tools, then with none, which leaves one line.
        controller.layout?.selectedTab = .tools
        settings.update { $0.panel.hiddenTools = [.keepAwake, .sound] }
        note(await settle("tools with two hidden", controller, anchor, screen))
        for size in ToolSize.allCases {
            settings.update { $0.panel.toolSizes = Dictionary(uniqueKeysWithValues: PanelTool.allCases.map { ($0, size) }) }
            note(await settle("\(size.rawValue) tools", controller, anchor, screen))
        }
        settings.update { $0.panel.toolSizes = [:] }
        settings.update { $0.panel.hiddenTools = Set(PanelTool.allCases) }
        note(await settle("every tool hidden", controller, anchor, screen))
        settings.update { $0.panel.hiddenTools = [] }
        controller.layout?.selectedTab = .now
        note(await settle("back to now", controller, anchor, screen))

        // The rows change while the panel is shut: the height measured at the next
        // opening is the one from before, unless the panel is measured again.
        controller.hide()
        settings.update { $0.panel.collapsedModules.subtract([.memory]) }
        controller.show(anchoredTo: anchor, on: screen)
        note(await settle("opened after a change while closed", controller, anchor, screen))

        // A new controller has no window yet, the state after a launch.
        controller.hide()
        let fresh = PanelController(engine: engine, settings: settings)
        fresh.show(anchoredTo: anchor, on: screen)
        note(await settle("first opening with a module open", fresh, anchor, screen))
        fresh.hide()

        // Every module open is taller than any display: the window stops at the bottom
        // of the screen and the list scrolls.
        settings.update { $0.panel.collapsedModules = [] }
        let full = PanelController(engine: engine, settings: settings)
        full.show(anchoredTo: anchor, on: screen)
        note(await settle("every module open", full, anchor, screen))
        full.hide()

        // A short display, by hanging the panel lower on this one.
        let low = NSRect(x: visible.midX, y: visible.minY + min(520, visible.height), width: 30, height: 22)
        let short = PanelController(engine: engine, settings: settings)
        short.show(anchoredTo: low, on: screen)
        note(await settle("every module open, short screen", short, low, screen))
        short.hide()
        return results
    }

    /// Waits for the window to fit and to stay that way for a few looks in a row.
    private static func settle(_ state: String, _ controller: PanelController,
                               _ anchor: NSRect, _ screen: NSScreen) async -> Result {
        let began = Date()
        var fits = 0
        var problem: String?
        while Date().timeIntervalSince(began) < patience {
            try? await Task.sleep(for: .milliseconds(50))
            // Any click elsewhere closes the panel, as it should; this one is reopened.
            if !controller.isVisible { controller.show(anchoredTo: anchor, on: screen) }
            problem = Self.problem(with: controller, anchor: anchor, screen: screen)
            fits = problem == nil ? fits + 1 : 0
            if fits == 5 { break }
        }
        return Result(state: state, problem: fits > 0 ? nil : problem ?? "the panel did not stay open",
                      height: controller.window?.frame.height ?? 0,
                      settledAfter: Date().timeIntervalSince(began))
    }

    private static func problem(with controller: PanelController, anchor: NSRect,
                                screen: NSScreen) -> String? {
        guard let window = controller.window, let scroll = scrollView(in: window.contentView),
              let document = scroll.documentView else { return "the panel has no list" }
        let list = document.frame.height
        let room = scroll.contentView.bounds.height
        let visible = screen.visibleFrame
        let atCeiling = window.frame.minY <= visible.minY + Design.Space.m + tolerance
        func points(_ value: CGFloat) -> String { "\(Int(value.rounded())) pt" }

        if list > room + tolerance, !atCeiling {
            return "the list is \(points(list)) and the window shows \(points(room)), with room left below"
        }
        if list < room - tolerance {
            return "the window leaves \(points(room - list)) empty under the list"
        }
        if abs(document.frame.width - PanelSettings.width) > tolerance {
            return "the list is \(points(document.frame.width)) wide instead of \(points(PanelSettings.width))"
        }
        if !visible.insetBy(dx: -tolerance, dy: -tolerance).contains(window.frame) {
            return "the window leaves the screen: \(window.frame)"
        }
        return nil
    }

    private static func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let found = scrollView(in: subview) { return found }
        }
        return nil
    }
}
