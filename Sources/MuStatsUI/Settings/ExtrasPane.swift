import SwiftUI
import MuStatsKit

/// The extras: whether their tab is in the panel, which ones it has and in what order,
/// and the switches themselves, so one left out of the panel can still be turned off.
struct ExtrasPane: View {
    let settings: SettingsStore

    @State private var hidesIcons = false

    private var panel: PanelSettings { settings.settings.panel }

    var body: some View {
        Form {
            Section {
                Toggle("Show the Extras tab", isOn: settings.binding(\.panel.showsExtras))
                ArrangeList(items: panel.orderedExtras, rowHeight: 30, font: .body,
                            entry: { .init(title: $0.label, symbol: $0.symbolName,
                                           isOn: !panel.hiddenExtras.contains($0), isLocked: false) },
                            toggle: { extra in
                                settings.update {
                                    if $0.panel.hiddenExtras.remove(extra) == nil { $0.panel.hiddenExtras.insert(extra) }
                                }
                            },
                            reorder: { order in settings.update { $0.panel.extraOrder = order } })
                    .disabled(!panel.showsExtras)
                    .opacity(panel.showsExtras ? 1 : 0.5)
            } header: {
                Text("Extras in the Panel")
            } footer: {
                SettingsFootnote("Click to show or hide. Drag to reorder.")
            }

            Section {
                ForEach(PanelExtra.allCases) { extra in
                    switch extra {
                    case .blockMusic:
                        Toggle(isOn: settings.binding(\.general.blocksMusic)) { words(extra) }
                    case .hideDesktopIcons:
                        Toggle(isOn: Binding(get: { hidesIcons }, set: { hidesIcons = $0; DesktopIcons.areHidden = $0 })) { words(extra) }
                    case .lockKeyboard:
                        LabeledContent { Button("Lock") { KeyboardLock.shared.lock() } } label: { words(extra) }
                    }
                }
            } header: {
                Text("On or Off")
            } footer: {
                SettingsFootnote("An extra that is on stays on when it is hidden. Lock Keyboard can have a key combination in Shortcuts.")
            }
        }
        .settingsFormStyle()
        .onAppear { hidesIcons = DesktopIcons.areHidden }
    }

    private func words(_ extra: PanelExtra) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(localizing: extra.label)
            Text(localizing: extra.note)
                .font(.callout)
                .foregroundStyle(Design.Palette.secondaryText)
        }
    }
}
