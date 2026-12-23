import Testing
import AppKit
@testable import MuStatsKit
@testable import MuStatsUI

/// Settings > Now: what the user hides stays hidden, and costs nothing to read.
@MainActor
@Suite("What the panel shows")
struct PanelDisplayTests {

    @Test("a settings file from before the Panel tab shows everything")
    func olderFileShowsEverything() throws {
        let panel = try JSONDecoder().decode(PanelSettings.self, from: Data(#"{"showsToday":true}"#.utf8))
        #expect(panel.statusLine == .always)
        #expect(panel.hiddenModules.isEmpty)
        #expect(PanelElement.allCases.allSatisfy(panel.shows))
    }

    @Test("a piece a newer build removed is dropped, the rest kept")
    func unknownElementIsDropped() throws {
        let json = #"{"hiddenElements":["cpuLoad","somethingRemoved"],"statusLine":"whenNotable"}"#
        let panel = try JSONDecoder().decode(PanelSettings.self, from: Data(json.utf8))
        #expect(panel.hiddenElements == [.cpuLoad])
        #expect(panel.statusLine == .whenNotable)
    }

    @Test("choices survive a round trip through the settings file")
    func roundTrip() throws {
        var panel = PanelSettings()
        panel.statusLine = .never
        panel.hiddenModules = [.gpu]
        panel.hiddenElements = [.networkLatency, .moduleSparklines]
        let decoded = try JSONDecoder().decode(PanelSettings.self, from: JSONEncoder().encode(panel))
        #expect(decoded == panel)
    }

    @Test("a hidden module leaves the panel and its sources, but keeps its place")
    func hiddenModule() {
        var settings = Settings()
        settings.panel.moduleOrder = [.battery, .cpu, .gpu]
        settings.panel.hiddenModules = [.gpu]
        #expect(!settings.panel.visibleModules.contains(.gpu))
        #expect(settings.panel.orderedModules.prefix(3) == [.battery, .cpu, .gpu])
        #expect(!settings.requiredSources(panelVisible: true).contains(.gpu))

        // Reordering while it is hidden does not lose it.
        let order = settings.panel.moduleOrder(moving: .cpu, before: .battery)
        #expect(order.contains(.gpu))
    }

    @Test("an open module asks for processes only while it lists them")
    func processesFollowTheToggle() {
        var panel = PanelSettings()
        #expect(PanelRootView.detailSources(for: [.cpu], panel: panel) == [.cpu, .processes])
        panel.hiddenElements = [.cpuProcesses]
        #expect(PanelRootView.detailSources(for: [.cpu], panel: panel) == [.cpu])
        // The process module is its list, so it always reads it.
        #expect(PanelRootView.detailSources(for: [.processes], panel: panel) == [.processes])
    }

    @Test("the status line follows the user's choice")
    func statusLine() {
        #expect(PanelRootView.showsStatusLine(.always, level: .none))
        #expect(!PanelRootView.showsStatusLine(.whenNotable, level: .none))
        #expect(PanelRootView.showsStatusLine(.whenNotable, level: .warning))
        #expect(!PanelRootView.showsStatusLine(.never, level: .critical))
    }

    @Test("every piece of a module's detail belongs to exactly one module")
    func elementsAreGrouped() {
        let inModules = PanelModule.allCases.flatMap(PanelElement.inside)
        let panelWide = PanelElement.allCases.filter { $0.module == nil }
        #expect(inModules.count + panelWide.count == PanelElement.allCases.count)
        #expect(Set(inModules).count == inModules.count)
    }

    @Test("restoring the Panel tab keeps the order and the open module")
    func resetKeepsLayout() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelDisplayTests-\(UUID().uuidString)")
        let store = SettingsStore(directory: directory)
        store.update {
            $0.panel.moduleOrder = [.disk, .cpu]
            $0.panel.hiddenElements = [.cpuCores]
            $0.panel.statusLine = .never
        }
        store.resetSection(.panel)
        #expect(store.settings.panel.moduleOrder == [.disk, .cpu])
        #expect(store.settings.panel.hiddenElements.isEmpty)
        #expect(store.settings.panel.statusLine == .always)
    }

    @Test("each tab restores its own choices and leaves the other tabs alone")
    func resetIsPerTab() throws {
        let store = SettingsStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelDisplayTests-\(UUID().uuidString)"))
        store.update {
            $0.panel.showsToday = false
            $0.panel.todayOrder = [.processes]
            $0.panel.hiddenToday = [.chart]
            $0.panel.showsLiveChip = true
            $0.panel.hiddenChip = [.legend]
            $0.panel.showsTools = false
            $0.panel.showsExtras = false
        }
        let chosen = store.settings.panel
        #expect(chosen.visibleToday == [.processes, .events] && chosen.visibleChip == [.drawing])
        #expect(try JSONDecoder().decode(PanelSettings.self, from: JSONEncoder().encode(chosen)) == chosen)
        store.resetSection(.panel)
        #expect(store.settings.panel == chosen)
        store.resetSection(.today)
        #expect(store.settings.panel.showsToday && store.settings.panel.visibleToday == TodayPart.allCases)
        #expect(store.settings.panel.hiddenChip == [.legend] && !store.settings.panel.showsTools)
        store.resetSection(.chip)
        #expect(!store.settings.panel.showsLiveChip && store.settings.panel.visibleChip == ChipPart.allCases)
        store.resetSection(.tools)
        store.resetSection(.extras)
        #expect(store.settings.panel == PanelSettings())
    }

    @Test("network summary reserves the widest rate per direction so numbers stay put")
    func networkSummaryReservesFixedWidth() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelDisplayTests-Net-\(UUID().uuidString)")
        let engine = MetricsEngine(settingsStore: SettingsStore(directory: dir))
        engine.ingest(SnapshotFixtures.nominal)

        for unit in NetworkRateUnit.allCases {
            let formatter = MetricFormatter(networkUnit: unit)
            let summary = PanelSummary.make(for: .network, engine: engine, formatter: formatter)
            #expect(summary.reservedReadingText == formatter.widestSample(for: .networkThroughput))
        }
    }

    @Test("panel caption column stays fixed across changing live readings")
    func captionColumnWidthIsStable() {
        let formatter = MetricFormatter()
        let modules = PanelModule.allCases
        let widths = [SnapshotFixtures.nominal, SnapshotFixtures.underLoad,
                      SnapshotFixtures.charging, SnapshotFixtures.charged].map { snapshot -> CGFloat in
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PanelDisplayTests-Caption-\(UUID().uuidString)")
            let engine = MetricsEngine(settingsStore: SettingsStore(directory: dir))
            engine.ingest(snapshot)
            let summaries = modules.map { PanelSummary.make(for: $0, engine: engine, formatter: formatter) }
            return PanelSummary.captionColumnWidth(for: modules, summaries: summaries, formatter: formatter)
        }
        #expect(Set(widths).count == 1)
        #expect((widths.first ?? 0) > 0)
    }

    @Test("a remembered caption width is the width of the text itself")
    func rememberedWidths() {
        let font = NSFont.monospacedDigitSystemFont(ofSize: Design.Text.captionSize, weight: .regular)
        for text in ["load 3.7", "load 8.1", "pressure 32%", "11.7 W out", "ventola 27%", "37% liberi", ""] {
            let measured = (text as NSString).size(withAttributes: [.font: font]).width
            #expect(abs(PanelTextWidth.caption(text) - measured) < 0.01, "\(text)")
        }
    }
}
