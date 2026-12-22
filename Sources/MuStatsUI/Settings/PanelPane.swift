import SwiftUI
import MuStatsKit

/// What the drop-down panel shows: the status line, the tabs, the modules and their order,
/// and module by module, every piece of an open module's detail.
struct PanelPane: View {
    let settings: SettingsStore

    private var panel: PanelSettings { settings.settings.panel }

    var body: some View {
        Form {
            Section {
                Picker("Show the status line", selection: settings.binding(\.panel.statusLine)) {
                    ForEach(PanelStatusLine.allCases, id: \.self) { mode in
                        Text(localizing: mode.label).tag(mode)
                    }
                }
                Toggle("Open on the module that needs attention", isOn: settings.binding(\.panel.opensOnAlert))
            } header: {
                Text("Status Line")
            } footer: {
                SettingsFootnote("The first line of Now: what needs attention, or that nothing does.")
            }

            Section {
                Toggle("Today", isOn: settings.binding(\.panel.showsToday))
                Toggle("Chip", isOn: settings.binding(\.panel.showsLiveChip))
                Toggle("Tools", isOn: settings.binding(\.panel.showsTools))
            } header: {
                Text("Tabs")
            } footer: {
                SettingsFootnote("A tool that is on stays on when its tab is hidden.")
            }

            Section {
                elementToggle(.moduleSparklines)
                elementToggle(.moduleCaptions)
                elementToggle(.moduleUsual)
                elementToggle(.moduleCalm)
                Toggle("Gauges under the module rows", isOn: settings.binding(\.panel.showsGauges))
                Toggle("History charts in open modules", isOn: settings.binding(\.panel.showsHistoryChart))
                Picker("Default range", selection: settings.binding(\.panel.defaultHistoryRange)) {
                    ForEach(HistoryRange.allCases, id: \.self) { range in
                        Text(range.label(historyDuration: settings.settings.charts.historyDuration)).tag(range)
                    }
                }
                .disabled(!panel.showsHistoryChart)
            } header: {
                Text("Module Rows")
            }

            Section {
                modules
            } header: {
                Text("Modules")
            } footer: {
                SettingsFootnote("Click to show or hide. Drag to reorder.")
            }

            ForEach(panel.visibleModules.filter(hasDetail), id: \.self) { module in
                moduleSection(module)
            }
        }
        .settingsFormStyle()
    }

    /// Which modules are in the panel, and in what order: the panel's own drag, in a list.
    private var modules: some View {
        SettingsListBox {
            ArrangeList(items: panel.orderedModules, rowHeight: 30, font: .body,
                        entry: { module in
                            let shown = !panel.hiddenModules.contains(module)
                            // An empty Now tab is a panel with nothing in it.
                            return .init(title: module.label, symbol: module.symbolName, isOn: shown,
                                         isLocked: shown && panel.visibleModules == [module])
                        },
                        toggle: { module in
                            settings.update {
                                if $0.panel.hiddenModules.remove(module) == nil { $0.panel.hiddenModules.insert(module) }
                            }
                        },
                        reorder: { order in settings.update { $0.panel.moduleOrder = order } })
                .padding(Design.Space.xxs)
        }
    }

    private func hasDetail(_ module: PanelModule) -> Bool {
        module == .network || !PanelElement.inside(module).isEmpty
    }

    /// Each piece of one module's detail.
    private func moduleSection(_ module: PanelModule) -> some View {
        Section {
            ForEach(PanelElement.inside(module), id: \.self) { elementToggle($0) }
            if module == .network {
                Toggle("Listening ports and Docker", isOn: Binding(
                    get: { panel.developerToolsShown },
                    set: { value in
                        Haptics.tap()
                        settings.update { $0.panel.showsDeveloperTools = value }
                    }))
            }
        } header: {
            Label {
                Text(localizing: module.label)
            } icon: {
                Image(systemName: module.symbolName)
            }
        } footer: {
            if let note = footnote(for: module) { SettingsFootnote(note) }
        }
    }

    private func elementToggle(_ element: PanelElement) -> some View {
        Toggle(isOn: Binding(
            get: { panel.shows(element) },
            set: { on in
                Haptics.tap()
                settings.update { s in
                    if on { s.panel.hiddenElements.remove(element) } else { s.panel.hiddenElements.insert(element) }
                }
            })) {
            Text(localizing: element.label)
        }
    }

    /// Where hiding a piece also stops a reading, the footnote says so.
    private func footnote(for module: PanelModule) -> String? {
        switch module {
        case .cpu, .memory, .disk, .battery:
            return "Without Top processes, μStats does not read the process list for it."
        case .network:
            return "Without Latency, nothing is pinged."
        default:
            return nil
        }
    }
}
