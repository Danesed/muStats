import SwiftUI
import MuStatsKit

/// What the settings of every panel tab begin with, always the same way: whether the tab
/// is in the panel, then what is in it and in what order. This switch is the only one the
/// tab has.
struct PanelTabSections<Elements: View>: View {
    /// Nil for Now, which the panel cannot do without.
    let isShown: Binding<Bool>?
    /// How the elements are arranged.
    var hint = "Click to show or hide. Drag to reorder."
    @ViewBuilder let elements: Elements

    var body: some View {
        let isOn = isShown?.wrappedValue ?? true
        Section {
            Toggle("Show this tab in the panel", isOn: isShown ?? .constant(true))
                .disabled(isShown == nil)
        } footer: {
            if isShown == nil { SettingsFootnote("This tab is always in the panel.") }
        }
        Section {
            elements
                .disabled(!isOn)
                .opacity(isOn ? 1 : 0.5)
        } header: {
            Text("In This Tab")
        } footer: {
            SettingsFootnote(hint)
        }
    }
}

/// The elements of a tab as a list: a click shows or hides one, a drag moves it. The last
/// one shown stays, since a tab with nothing in it is a tab to turn off.
struct PanelElementList<Item: Hashable>: View {
    let settings: SettingsStore
    let items: [Item]
    let hidden: WritableKeyPath<PanelSettings, Set<Item>>
    let order: WritableKeyPath<PanelSettings, [Item]>
    let label: (Item) -> (title: String, symbol: String)

    var body: some View {
        let out = settings.settings.panel[keyPath: hidden]
        let shown = items.filter { !out.contains($0) }
        ArrangeList(items: items, rowHeight: 30, font: .body,
                    entry: { item in
                        let (title, symbol) = label(item)
                        return .init(title: title, symbol: symbol, isOn: !out.contains(item), isLocked: shown == [item])
                    },
                    toggle: { item in
                        settings.update {
                            if $0.panel[keyPath: hidden].remove(item) == nil { $0.panel[keyPath: hidden].insert(item) }
                        }
                    },
                    reorder: { next in settings.update { $0.panel[keyPath: order] = next } })
    }
}

/// Settings > Today.
struct TodayPane: View {
    let settings: SettingsStore

    var body: some View {
        Form {
            PanelTabSections(isShown: settings.binding(\.panel.showsToday)) {
                PanelElementList(settings: settings, items: settings.settings.panel.orderedToday,
                                 hidden: \.hiddenToday, order: \.todayOrder) { ($0.label, $0.symbolName) }
            }
        }
        .settingsFormStyle()
    }
}

/// Settings > Chip.
struct ChipPane: View {
    let settings: SettingsStore

    var body: some View {
        Form {
            PanelTabSections(isShown: settings.binding(\.panel.showsLiveChip)) {
                PanelElementList(settings: settings, items: settings.settings.panel.orderedChip,
                                 hidden: \.hiddenChip, order: \.chipOrder) { ($0.label, $0.symbolName) }
            }
        }
        .settingsFormStyle()
    }
}
