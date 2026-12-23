import SwiftUI
import MuStatsKit

/// The extras: whether their tab is in the panel, which ones it has and in what order,
/// and the switches themselves, so one left out of the panel can still be turned off.
struct ExtrasPane: View {
    let settings: SettingsStore

    @State private var hidesIcons = false

    var body: some View {
        Form {
            PanelTabSections(isShown: settings.binding(\.panel.showsExtras)) {
                PanelElementList(settings: settings, items: settings.settings.panel.orderedExtras,
                                 hidden: \.hiddenExtras, order: \.extraOrder) { ($0.label, $0.symbolName) }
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
